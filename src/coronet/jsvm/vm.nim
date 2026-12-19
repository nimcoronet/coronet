## Core JS VM wrapper around QuickJS-ng: values, conversions, calls, timeout,
## hosted Nim callbacks and GC-safe wrapped Nim ref objects.

import std/[json, tables, monotimes, times, os]
import quickjs, config
import ../core/[types, logs]

export quickjs

type
  JsError* = object of CatchableError
    ## A JavaScript exception (not a PocketBase ApiError).
    stack*: string
    jsName*: string

  JsNativeFn* = proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue {.closure.}

  JsPending* = ref object
    ## A pending JS promise capability (e.g. an in-flight `$http.send`).
    vm*: JsVm
    resolve*: JSValue
    reject*: JSValue
    settled*: bool
    cancelled*: bool
    freed*: bool
    onCancel*: proc () {.closure.}

  PromiseCapability* = object
    promise*: JSValue
    resolve*: JSValue
    reject*: JSValue

  JsVm* = ref object
    rt*: JSRuntimePtr
    ctx*: JSContextPtr
    app*: App
    config*: JsvmConfig
    closed*: bool
    callDepth*: int
    deadlineActive*: bool
    deadline*: MonoTime
    timedOut*: bool
    held*: seq[JSValue]            ## owned JS values kept alive until close()
    nativeFns*: seq[JsNativeFn]
    classIds*: Table[string, JSClassID]
    classFinalizers*: Table[JSClassID, proc (vm: JsVm, opaque: pointer) {.closure.}]
    pendingOps*: seq[JsPending]
    closeCallbacks*: seq[proc () {.closure.}]
    draining*: bool
    warnedTransactionalHooks*: Table[string, bool]

proc callFunction*(vm: JsVm, fn: JSValue, thisVal: JSValue,
                   args: openArray[JSValue]): JSValue

# ---------------------------------------------------------------------------
# small low-level helpers

proc jsDup(vm: JsVm, v: JSValue): JSValue {.inline.} =
  qjs_dup_value(vm.ctx, v)

proc jsFree*(vm: JsVm, v: JSValue) {.inline.} =
  if vm.ctx != nil:
    qjs_free_value(vm.ctx, v)

proc jsTag(v: JSValue): int {.inline.} =
  int(qjs_get_tag(v))

proc newJsError(message = "", jsName = "", stack = ""): ref JsError =
  result = newException(JsError, message)
  result.jsName = jsName
  result.stack = stack

proc errorText*(e: ref JsError): string =
  result = ""
  if e.jsName.len > 0 and e.jsName != "Error":
    result = e.jsName & ": "
  result.add e.msg
  if e.stack.len > 0:
    result.add "\n" & e.stack

# ---------------------------------------------------------------------------
# timeout interrupt

proc interruptHandler(ctx: JSContextPtr, opaque: pointer): cint {.cdecl.} =
  if opaque == nil: return 0
  let vm = cast[JsVm](opaque)
  if vm.deadlineActive and getMonoTime() > vm.deadline:
    vm.timedOut = true
    return 1
  0

proc beginInvocation(vm: JsVm) =
  if vm.callDepth == 0:
    vm.timedOut = false
    if vm.config.timeoutMs > 0:
      vm.deadline = getMonoTime() + initDuration(milliseconds = vm.config.timeoutMs)
      vm.deadlineActive = true
    else:
      vm.deadlineActive = false
  inc vm.callDepth

proc endInvocation(vm: JsVm) =
  dec vm.callDepth
  if vm.callDepth == 0:
    vm.deadlineActive = false

# ---------------------------------------------------------------------------
# property / string conversion helpers

proc rawToString(vm: JsVm, v: JSValue): string =
  ## Converts v to a Nim string; returns "" on conversion error (exception is
  ## consumed and discarded).
  var len: csize_t = 0
  let p = JS_ToCStringLen2(vm.ctx, addr len, v, false)
  if p == nil:
    if JS_HasException(vm.ctx):
      let exc = JS_GetException(vm.ctx)
      jsFree(vm, exc)
    return ""
  result = newString(len.int)
  if len > 0:
    copyMem(addr result[0], p, len.int)
  JS_FreeCString(vm.ctx, p)

proc pendingExceptionToNim(vm: JsVm): ref Exception

proc jsToString*(vm: JsVm, v: JSValue): string =
  var len: csize_t = 0
  let p = JS_ToCStringLen2(vm.ctx, addr len, v, false)
  if p == nil:
    raise pendingExceptionToNim(vm)
  result = newString(len.int)
  if len > 0:
    copyMem(addr result[0], p, len.int)
  JS_FreeCString(vm.ctx, p)

proc jsToBool*(vm: JsVm, v: JSValue): bool =
  let r = JS_ToBool(vm.ctx, v)
  if r < 0:
    raise pendingExceptionToNim(vm)
  r != 0

proc jsToNumber*(vm: JsVm, v: JSValue): float64 =
  if qjs_get_tag(v) == JS_TAG_INT:
    return float64(qjs_get_int(v))
  var f: float64 = 0
  if JS_ToFloat64(vm.ctx, addr f, v) < 0:
    raise pendingExceptionToNim(vm)
  f

proc jsToInt*(vm: JsVm, v: JSValue): int64 =
  if qjs_get_tag(v) == JS_TAG_INT:
    return int64(qjs_get_int(v))
  var f: float64 = 0
  if JS_ToFloat64(vm.ctx, addr f, v) < 0:
    raise pendingExceptionToNim(vm)
  int64(f)

proc jsToInt32*(vm: JsVm, v: JSValue): int32 =
  if qjs_get_tag(v) == JS_TAG_INT:
    return qjs_get_int(v)
  var x: int32 = 0
  if JS_ToInt32(vm.ctx, addr x, v) < 0:
    raise pendingExceptionToNim(vm)
  x

# ---------------------------------------------------------------------------
# JSON <-> JS conversion

proc newString*(vm: JsVm, s: string): JSValue =
  JS_NewStringLen(vm.ctx, s.cstring, csize_t(s.len))

proc newInt*(vm: JsVm, x: int64): JSValue =
  qjs_new_int64(vm.ctx, x)

proc newInt32*(vm: JsVm, x: int32): JSValue =
  qjs_new_int32(vm.ctx, x)

proc newFloat*(vm: JsVm, x: float64): JSValue =
  qjs_new_float64(vm.ctx, x)

proc newBool*(vm: JsVm, x: bool): JSValue =
  qjs_new_bool(vm.ctx, cint(ord(x)))

proc newObject*(vm: JsVm): JSValue =
  result = JS_NewObject(vm.ctx)
  if jsIsException(result):
    raise pendingExceptionToNim(vm)

proc newArray*(vm: JsVm): JSValue =
  result = JS_NewArray(vm.ctx)
  if jsIsException(result):
    raise pendingExceptionToNim(vm)

proc jsonToJs*(vm: JsVm, node: JsonNode): JSValue =
  ## Converts a JsonNode to an owned JSValue. Objects/arrays go through
  ## JS_ParseJSON; scalars use direct fast paths.
  if node.isNil:
    return qjs_null()
  case node.kind
  of JNull:
    result = qjs_null()
  of JBool:
    result = vm.newBool(node.bval)
  of JInt:
    result = vm.newInt(node.getBiggestInt().int64)
  of JFloat:
    result = vm.newFloat(node.fnum)
  of JString:
    result = vm.newString(node.str)
  of JArray, JObject:
    let raw = $node
    result = JS_ParseJSON(vm.ctx, raw.cstring, csize_t(raw.len), "<json>")
    if jsIsException(result):
      raise pendingExceptionToNim(vm)

proc jsToJson*(vm: JsVm, v: JSValue): JsonNode =
  ## Converts any JSValue to a JsonNode (does not free v).
  let tag = jsTag(v)
  if tag == JS_TAG_UNDEFINED or tag == JS_TAG_NULL:
    return newJNull()
  if tag == JS_TAG_BOOL:
    return newJBool(qjs_get_bool(v) != 0)
  if tag == JS_TAG_INT:
    return newJInt(int64(qjs_get_int(v)))
  if tag == JS_TAG_STRING or tag == JS_TAG_STRING_ROPE:
    var len: csize_t = 0
    let p = JS_ToCStringLen2(vm.ctx, addr len, v, false)
    if p == nil:
      raise pendingExceptionToNim(vm)
    var s = newString(len.int)
    if len > 0:
      copyMem(addr s[0], p, len.int)
    JS_FreeCString(vm.ctx, p)
    return newJString(s)
  # objects, arrays, floats (JSON formatting semantics), functions...
  let jsonVal = JS_JSONStringify(vm.ctx, v, qjs_undefined(), qjs_undefined())
  if jsIsException(jsonVal):
    raise pendingExceptionToNim(vm)
  if jsIsUndefined(jsonVal) or jsIsNull(jsonVal):
    jsFree(vm, jsonVal)
    return newJNull()
  var len: csize_t = 0
  let p = JS_ToCStringLen2(vm.ctx, addr len, jsonVal, false)
  if p == nil:
    jsFree(vm, jsonVal)
    raise pendingExceptionToNim(vm)
  var raw = newString(len.int)
  if len > 0:
    copyMem(addr raw[0], p, len.int)
  JS_FreeCString(vm.ctx, p)
  jsFree(vm, jsonVal)
  result = parseJson(raw)

proc toJs*(vm: JsVm, node: JsonNode): JSValue =
  ## Alias for jsonToJs.
  vm.jsonToJs(node)

proc fromJs*(vm: JsVm, v: JSValue): JsonNode =
  ## Alias for jsToJson.
  vm.jsToJson(v)

# ---------------------------------------------------------------------------
# properties and globals

proc getProperty*(vm: JsVm, obj: JSValue, name: string): JSValue =
  ## Owned property value; raises on exception.
  result = JS_GetPropertyStr(vm.ctx, obj, name.cstring)
  if jsIsException(result):
    raise pendingExceptionToNim(vm)

proc setProperty*(vm: JsVm, obj: JSValue, name: string, value: JSValue) =
  ## Consumes `value`.
  if JS_SetPropertyStr(vm.ctx, obj, name.cstring, value) < 0:
    raise pendingExceptionToNim(vm)

proc getGlobal*(vm: JsVm): JSValue =
  result = JS_GetGlobalObject(vm.ctx)
  if jsIsException(result):
    raise pendingExceptionToNim(vm)

proc setGlobal*(vm: JsVm, name: string, value: JSValue) =
  ## Consumes `value`.
  let g = vm.getGlobal()
  defer: jsFree(vm, g)
  vm.setProperty(g, name, value)

proc getGlobalProperty*(vm: JsVm, name: string): JSValue =
  let g = vm.getGlobal()
  defer: jsFree(vm, g)
  result = vm.getProperty(g, name)

proc getPropertyStr*(vm: JsVm, obj: JSValue, name: string): string =
  let v = vm.getProperty(obj, name)
  defer: jsFree(vm, v)
  result = vm.jsToString(v)

proc hasProperty*(vm: JsVm, obj: JSValue, name: string): bool =
  let v = vm.getProperty(obj, name)
  defer: jsFree(vm, v)
  not jsIsUndefined(v) and not jsIsException(v)

proc newArrayValue*(vm: JsVm, values: openArray[JSValue]): JSValue =
  ## Creates an array taking ownership of all values.
  result = vm.newArray()
  for i, v in values:
    if JS_SetPropertyUint32(vm.ctx, result, uint32(i), v) < 0:
      raise pendingExceptionToNim(vm)
  # JS_SetPropertyUint32 consumes the values; make sure SetLength not needed
  # (setting index i extends the array automatically in QuickJS).

proc callMethod*(vm: JsVm, obj: JSValue, name: string,
                 args: openArray[JSValue] = []): JSValue =
  ## Calls obj.name(...args) with the JS_calling rules; args are borrowed.
  let fn = vm.getProperty(obj, name)
  try:
    if not jsIsFunction(vm.ctx, fn):
      raise newJsError(name & " is not a function", "TypeError")
    result = vm.callFunction(fn, obj, args)
  finally:
    jsFree(vm, fn)

# ---------------------------------------------------------------------------
# held values

proc holdValue*(vm: JsVm, v: JSValue): int =
  ## Keeps an owned duplicate of v alive until close(); returns its handle.
  vm.held.add jsDup(vm, v)
  result = vm.held.high

proc heldValue*(vm: JsVm, idx: int): JSValue =
  ## Borrowed handled value; valid until close().
  if idx < 0 or idx >= vm.held.len:
    raise newException(JsError, "invalid held JS value index")
  result = vm.held[idx]

proc dupHeld*(vm: JsVm, idx: int): JSValue =
  jsDup(vm, vm.heldValue(idx))

# ---------------------------------------------------------------------------
# exception conversion (JS -> Nim)

proc isApiErrorInstance(vm: JsVm, v: JSValue): bool =
  if not jsIsObject(v): return false
  let g = JS_GetGlobalObject(vm.ctx)
  defer: jsFree(vm, g)
  let ctor = JS_GetPropertyStr(vm.ctx, g, "ApiError".cstring)
  defer: jsFree(vm, ctor)
  if not jsIsException(ctor) and jsIsObject(ctor):
    let r = JS_IsInstanceOf(vm.ctx, v, ctor)
    if r < 0:
      let exc = JS_GetException(vm.ctx)
      jsFree(vm, exc)
    elif r == 1:
      return true
  # Nim-created ApiError objects carry an internal marker so the roundtrip
  # works even in a bare VM without the JS prelude classes.
  let marker = JS_GetPropertyStr(vm.ctx, v, "__pbApiError".cstring)
  if jsIsException(marker):
    let exc = JS_GetException(vm.ctx)
    jsFree(vm, exc)
    return false
  defer: jsFree(vm, marker)
  if jsIsUndefined(marker) or jsIsNull(marker) or jsIsBool(marker) and qjs_get_bool(marker) == 0:
    return false
  let b = JS_ToBool(vm.ctx, marker)
  if b < 0:
    let exc = JS_GetException(vm.ctx)
    jsFree(vm, exc)
    return false
  b != 0

proc extractApiError(vm: JsVm, exc: JSValue): ref ApiError =
  var status = 400
  var message = ""
  var data = newJObject()

  let statusV = JS_GetPropertyStr(vm.ctx, exc, "status".cstring)
  if not jsIsException(statusV) and not jsIsUndefined(statusV):
    try:
      let s = vm.jsToInt32(statusV)
      status = int(s)
    except CatchableError:
      discard
  if not jsIsException(statusV):
    jsFree(vm, statusV)

  let msgV = JS_GetPropertyStr(vm.ctx, exc, "message".cstring)
  if not jsIsException(msgV):
    message = rawToString(vm, msgV)
    jsFree(vm, msgV)

  let dataV = JS_GetPropertyStr(vm.ctx, exc, "data".cstring)
  if not jsIsException(dataV):
    if not jsIsUndefined(dataV) and not jsIsNull(dataV):
      try:
        let node = vm.jsToJson(dataV)
        if node.kind == JObject:
          data = node
      except CatchableError:
        discard
    jsFree(vm, dataV)

  result = newApiError(status, message, data)

proc newJsGoError*(message: string): ref JsError =
  ## A Go-style error exposed to JS as an Error whose name is "GoError".
  result = newException(JsError, message)
  result.jsName = "GoError"

proc takeException(vm: JsVm): ref Exception =
  ## Reads and clears the pending JS exception, converting it to a Nim
  ## exception (ApiError for PocketBase error instances, JsError otherwise).
  let exc = JS_GetException(vm.ctx)
  defer: jsFree(vm, exc)

  if vm.timedOut:
    vm.timedOut = false
    let e = newJsError("JS execution timeout", "InternalError")
    return e

  if isApiErrorInstance(vm, exc):
    return extractApiError(vm, exc)

  var jsName = ""
  var msg = ""
  var stack = ""
  if jsIsObject(exc):
    let nameV = JS_GetPropertyStr(vm.ctx, exc, "name".cstring)
    if not jsIsException(nameV):
      jsName = rawToString(vm, nameV)
      jsFree(vm, nameV)
    let msgV = JS_GetPropertyStr(vm.ctx, exc, "message".cstring)
    if not jsIsException(msgV):
      msg = rawToString(vm, msgV)
      jsFree(vm, msgV)
    let stackV = JS_GetPropertyStr(vm.ctx, exc, "stack".cstring)
    if not jsIsException(stackV):
      stack = rawToString(vm, stackV)
      jsFree(vm, stackV)
    if msg.len == 0 and not jsIsUndefined(exc):
      msg = rawToString(vm, exc)
  else:
    msg = rawToString(vm, exc)
  if msg.len == 0:
    msg = "Unknown JavaScript error"
  result = newJsError(msg, jsName, stack)

proc valueToException*(vm: JsVm, v: JSValue): ref Exception =
  ## Converts a JS value (typically a promise rejection reason) to a Nim
  ## exception without consuming `v`: ApiError for PocketBase errors, JsError
  ## otherwise.
  if jsIsObject(v) and isApiErrorInstance(vm, v):
    return extractApiError(vm, v)
  var jsName = ""
  var msg = ""
  var stack = ""
  if jsIsObject(v):
    let nameV = JS_GetPropertyStr(vm.ctx, v, "name".cstring)
    if not jsIsException(nameV):
      jsName = rawToString(vm, nameV)
      jsFree(vm, nameV)
    let msgV = JS_GetPropertyStr(vm.ctx, v, "message".cstring)
    if not jsIsException(msgV):
      msg = rawToString(vm, msgV)
      jsFree(vm, msgV)
    let stackV = JS_GetPropertyStr(vm.ctx, v, "stack".cstring)
    if not jsIsException(stackV):
      stack = rawToString(vm, stackV)
      jsFree(vm, stackV)
    if msg.len == 0 and not jsIsUndefined(v):
      msg = rawToString(vm, v)
  else:
    msg = rawToString(vm, v)
  if msg.len == 0:
    msg = "Unknown JavaScript error"
  result = newJsError(msg, jsName, stack)

proc newJsErrorValue*(vm: JsVm, message: string,
                      name = "Error"): JSValue =
  ## Creates an owned JS Error value (not thrown). Returns JS_EXCEPTION only
  ## on allocation failure.
  result = JS_NewError(vm.ctx)
  if jsIsException(result):
    return result
  discard JS_SetPropertyStr(vm.ctx, result, "message".cstring,
                            vm.newString(message))
  if name.len > 0 and name != "Error":
    discard JS_SetPropertyStr(vm.ctx, result, "name".cstring,
                              vm.newString(name))

proc isPromise*(v: JSValue): bool {.inline.} = jsIsPromise(v)

proc isPromisePending*(vm: JsVm, v: JSValue): bool =
  JS_PromiseState(vm.ctx, v) == JS_PROMISE_PENDING

proc newPromiseCapability*(vm: JsVm): PromiseCapability =
  var fns: array[2, JSValue]
  let p = JS_NewPromiseCapability(vm.ctx, addr fns[0])
  if jsIsException(p):
    raise pendingExceptionToNim(vm)
  result = PromiseCapability(promise: p, resolve: fns[0], reject: fns[1])

proc rejectPromiseCapability*(vm: JsVm, cap: PromiseCapability,
                              message: string) =
  ## Rejects a fresh capability with a JS Error (consumes resolve/reject,
  ## leaves `cap.promise` owned by the caller).
  if vm.closed or vm.ctx == nil: return
  var errVal = vm.newJsErrorValue(message)
  if jsIsException(errVal):
    let exc = JS_GetException(vm.ctx)
    jsFree(vm, exc)
    errVal = vm.newString(message)
  if not jsIsException(errVal):
    var arg = errVal
    let r = JS_Call(vm.ctx, cap.reject, qjs_undefined(), 1, addr arg)
    if jsIsException(r):
      let exc = JS_GetException(vm.ctx)
      jsFree(vm, exc)
    else:
      jsFree(vm, r)
    jsFree(vm, errVal)
  jsFree(vm, cap.resolve)
  jsFree(vm, cap.reject)

proc newPending*(vm: JsVm, resolve, reject: JSValue): JsPending =
  ## Takes ownership of resolve/reject and tracks the operation until it is
  ## settled or the VM closes.
  result = JsPending(vm: vm, resolve: resolve, reject: reject)
  vm.pendingOps.add result

proc settlePending*(vm: JsVm, op: JsPending, reject: bool, value: JSValue) =
  ## Settles the promise tracked by `op`; consumes `value`. Safe to call on an
  ## already-settled/cancelled operation (the value is freed when possible).
  if op.isNil: return
  if op.settled:
    if not vm.closed and vm.ctx != nil: jsFree(vm, value)
    return
  op.settled = true
  if not vm.closed and vm.ctx != nil and not op.cancelled:
    var arg = value
    let fn = if reject: op.reject else: op.resolve
    let r = JS_Call(vm.ctx, fn, qjs_undefined(), 1, addr arg)
    if jsIsException(r):
      let exc = JS_GetException(vm.ctx)
      jsFree(vm, exc)
    else:
      jsFree(vm, r)
  if not vm.closed and vm.ctx != nil:
    jsFree(vm, value)
    if not op.freed:
      op.freed = true
      jsFree(vm, op.resolve)
      jsFree(vm, op.reject)
      op.resolve = qjs_undefined()
      op.reject = qjs_undefined()
  for i in 0 ..< vm.pendingOps.len:
    if vm.pendingOps[i] == op:
      vm.pendingOps.delete(i)
      break

proc addCloseCallback*(vm: JsVm, cb: proc () {.closure.}) =
  if cb != nil: vm.closeCallbacks.add cb

proc pendingExceptionToNim(vm: JsVm): ref Exception =
  if not JS_HasException(vm.ctx):
    if vm.timedOut:
      vm.timedOut = false
      return newJsError("JS execution timeout", "InternalError")
    return newJsError("JavaScript exception")
  result = takeException(vm)

# ---------------------------------------------------------------------------
# Nim exceptions -> JS errors (inside native callbacks)

proc makeApiErrorObject(vm: JsVm, status: int, message: string,
                        data: JsonNode): JSValue =
  let err = JS_NewError(vm.ctx)
  if jsIsException(err):
    return jsException()
  discard JS_SetPropertyStr(vm.ctx, err, "message".cstring,
                            vm.newString(message))
  discard JS_SetPropertyStr(vm.ctx, err, "status".cstring,
                            vm.newInt32(int32(status)))
  var dataJs: JSValue
  try:
    dataJs = vm.jsonToJs(if data.isNil: newJObject() else: data)
  except CatchableError:
    dataJs = vm.newObject()
  discard JS_SetPropertyStr(vm.ctx, err, "data".cstring, dataJs)
  discard JS_SetPropertyStr(vm.ctx, err, "__pbApiError".cstring, qjs_new_bool(vm.ctx, 1))
  # Make it an ApiError instance so JS `instanceof ApiError` / rethrowing works.
  let g = JS_GetGlobalObject(vm.ctx)
  if not jsIsException(g):
    let ctor = JS_GetPropertyStr(vm.ctx, g, "ApiError".cstring)
    if not jsIsException(ctor) and jsIsObject(ctor):
      let proto = JS_GetPropertyStr(vm.ctx, ctor, "prototype".cstring)
      if not jsIsException(proto) and jsIsObject(proto):
        discard JS_SetPrototype(vm.ctx, err, proto)
      if not jsIsException(proto):
        jsFree(vm, proto)
    if not jsIsException(ctor):
      jsFree(vm, ctor)
    jsFree(vm, g)
  result = err

proc throwApiErrorToJs(vm: JsVm, err: ref ApiError): JSValue =
  let obj = makeApiErrorObject(vm, err.status, err.msg, err.data)
  if jsIsException(obj):
    return obj
  result = JS_Throw(vm.ctx, obj)

proc throwNamedJsError(vm: JsVm, msg, jsName: string): JSValue =
  let obj = JS_NewError(vm.ctx)
  if jsIsException(obj):
    return obj
  discard JS_SetPropertyStr(vm.ctx, obj, "message".cstring, vm.newString(msg))
  if jsName.len > 0 and jsName != "Error":
    discard JS_SetPropertyStr(vm.ctx, obj, "name".cstring, vm.newString(jsName))
  result = JS_Throw(vm.ctx, obj)

proc throwNimExceptionToJs(vm: JsVm, err: ref Exception): JSValue =
  if err of ApiError:
    return throwApiErrorToJs(vm, (ref ApiError)(err))
  if err of JsError:
    let je = (ref JsError)(err)
    if je.jsName.len > 0 and je.jsName != "Error":
      return throwNamedJsError(vm, je.msg, je.jsName)
  result = qjs_throw_error(vm.ctx, err.msg.cstring)

# ---------------------------------------------------------------------------
# native JS functions backed by Nim closures

proc nativeTrampoline(ctx: JSContextPtr, thisVal: JSValue, argc: cint,
                      argv: ptr JSValue, magic: cint,
                      funcData: ptr JSValue): JSValue {.cdecl.} =
  let rt = JS_GetRuntime(ctx)
  let vm = cast[JsVm](JS_GetRuntimeOpaque(rt))
  if vm.isNil or vm.closed:
    return qjs_throw_error(ctx, "JS VM is closed".cstring)
  try:
    let data = cast[ptr UncheckedArray[JSValue]](funcData)
    let idx = int(qjs_get_int(data[0]))
    if idx < 0 or idx >= vm.nativeFns.len:
      return qjs_throw_error(ctx, "invalid native function handle".cstring)
    var args = newSeq[JSValue](int(argc))
    if argc > 0:
      let arr = cast[ptr UncheckedArray[JSValue]](argv)
      for i in 0 ..< int(argc):
        args[i] = arr[i]
    result = vm.nativeFns[idx](vm, thisVal, args)
  except CatchableError as err:
    result = throwNimExceptionToJs(vm, err)
  except Defect as err:
    result = qjs_throw_error(ctx, err.msg.cstring)

proc newNativeFunction*(vm: JsVm, name: string, fn: JsNativeFn,
                        length = 0): JSValue =
  ## Creates an owned JS function calling the Nim closure `fn`.
  if vm.closed or vm.ctx == nil:
    raise newException(JsError, "JS VM is closed")
  let idx = vm.nativeFns.len
  vm.nativeFns.add fn
  var data = qjs_new_int32(vm.ctx, int32(idx))
  result = qjs_new_cfunction_data(vm.ctx, nativeTrampoline, name.cstring,
                                  cint(length), 0, 1, addr data)
  if jsIsException(result):
    vm.nativeFns.setLen(idx)
    raise pendingExceptionToNim(vm)

proc defineFunction*(vm: JsVm, name: string, fn: JsNativeFn, length = 0) =
  let f = vm.newNativeFunction(name, fn, length)
  vm.setGlobal(name, f)

proc attachPromiseHandlers*(vm: JsVm, promise: JSValue,
                            onFulfilled, onRejected: JsNativeFn) =
  ## Attaches native handlers to a JS promise. The handlers receive the
  ## settled value/reason in args[0] (borrowed). Nim exceptions from them are
  ## swallowed and logged so the derived promise never rejects unhandled.
  if vm.closed or vm.ctx == nil or not jsIsPromise(promise): return
  let wrap = proc (label: string, fn: JsNativeFn): JSValue =
    result = vm.newNativeFunction(label,
      proc (v: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
        try:
          if fn != nil: result = fn(v, tv, args)
          else: result = qjs_undefined()
        except CatchableError as err:
          if v.app != nil:
            try:
              logs.logError(v.app, "JS promise callback error",
                             %*{"error": err.msg})
            except CatchableError: discard
          result = qjs_undefined()
        except Defect as err:
          if v.app != nil:
            try:
              logs.logError(v.app, "JS promise callback error",
                             %*{"error": err.msg})
            except CatchableError: discard
          result = qjs_undefined(), 1)
  let f = wrap("onFulfilled", onFulfilled)
  let r = wrap("onRejected", onRejected)
  try:
    let derived = JS_PromiseThen(vm.ctx, promise, f, r)
    if jsIsException(derived):
      let exc = JS_GetException(vm.ctx)
      jsFree(vm, exc)
    else:
      jsFree(vm, derived)
  finally:
    jsFree(vm, f)
    jsFree(vm, r)

proc drainPendingJobs*(vm: JsVm): seq[ref Exception] =
  ## Runs QuickJS pending promise jobs until the queue is empty, under the
  ## script timeout. Returns any job exceptions (already cleared from the JS
  ## context) for the caller to log.
  result = @[]
  if vm.isNil or vm.closed or vm.ctx == nil or vm.rt == nil or vm.draining:
    return
  vm.draining = true
  vm.beginInvocation()
  try:
    while not vm.closed and vm.ctx != nil and vm.rt != nil:
      var jctx: JSContextPtr = nil
      let r = JS_ExecutePendingJob(vm.rt, addr jctx)
      if r == 0:
        break
      if r < 0:
        if jctx == vm.ctx and JS_HasException(vm.ctx):
          let wasTimeout = vm.timedOut
          let e = takeException(vm)
          result.add e
          if wasTimeout:
            break
        else:
          break
  finally:
    vm.endInvocation()
    vm.draining = false

proc drainJobsLogged*(vm: JsVm) =
  ## Drains pending QuickJS jobs and logs any job exceptions.
  if vm.isNil or vm.closed: return
  for e in vm.drainPendingJobs():
    var data = %*{}
    var text = ""
    if e of JsError:
      let je = (ref JsError)(e)
      data["error"] = %je.msg
      data["name"] = %je.jsName
      data["stack"] = %je.stack
      text = errorText(je)
    elif not e.isNil:
      data["error"] = %e.msg
      text = e.msg
    if vm.app != nil:
      try:
        logs.logError(vm.app, "JS unhandled promise error", data)
      except CatchableError: discard
      if vm.app.config.isDev:
        stderr.writeLine("[coronet] JS unhandled promise error: " & text)
    else:
      stderr.writeLine("[coronet] JS unhandled promise error: " & text)

proc defineMethod*(vm: JsVm, obj: JSValue, name: string, fn: JsNativeFn,
                   length = 0) =
  let f = vm.newNativeFunction(name, fn, length)
  vm.setProperty(obj, name, f)

proc definePropertyGetSet*(vm: JsVm, obj: JSValue, name: string,
                           getter: JsNativeFn, setter: JsNativeFn = nil) =
  var g = qjs_undefined()
  var s = qjs_undefined()
  if getter != nil:
    g = vm.newNativeFunction("get " & name, getter, 0)
  if setter != nil:
    s = vm.newNativeFunction("set " & name, setter, 1)
  let flags = JS_PROP_CONFIGURABLE or JS_PROP_ENUMERABLE
  if qjs_define_getset(vm.ctx, obj, name.cstring, g, s, cint(flags)) < 0:
    raise pendingExceptionToNim(vm)

proc setPrototypeAccessor*(vm: JsVm, classId: JSClassID, name: string,
                           getter: JsNativeFn, setter: JsNativeFn = nil) =
  let proto = JS_GetClassProto(vm.ctx, classId)
  if jsIsException(proto):
    raise pendingExceptionToNim(vm)
  try:
    vm.definePropertyGetSet(proto, name, getter, setter)
  finally:
    jsFree(vm, proto)

proc isNoRowsError*(err: ref Exception): bool =
  err != nil and err of JsError and err.msg == "sql: no rows in result set"

# ---------------------------------------------------------------------------
# classes / wrapped Nim refs

proc jsClassFinalizer(rt: JSRuntimePtr, val: JSValue) {.cdecl.} =
  let opaqueVm = JS_GetRuntimeOpaque(rt)
  if opaqueVm == nil: return
  let vm = cast[JsVm](opaqueVm)
  let cid = JS_GetClassID(val)
  let p = JS_GetOpaque(val, cid)
  if p == nil: return
  if vm.classFinalizers.hasKey(cid):
    try:
      vm.classFinalizers[cid](vm, p)
    except CatchableError:
      discard
    except Defect:
      discard

proc registerWrapperClass*[T: ref object](vm: JsVm, name: string,
    finalize: proc (vm: JsVm, value: T) = nil): JSClassID =
  ## Registers a JS class wrapping Nim ref T. The class finalizer GC_unrefs
  ## the Nim object and calls `finalize` first. Reuses an existing name.
  if vm.classIds.hasKey(name):
    return vm.classIds[name]
  let cid = qjs_new_class_id(vm.rt)
  let fin = proc (vm: JsVm, opaque: pointer) =
    let r = cast[T](opaque)
    if finalize != nil:
      finalize(vm, r)
    GC_unref(r)
  vm.classFinalizers[cid] = fin
  let rc = qjs_register_class(vm.rt, cid, name.cstring, jsClassFinalizer)
  if rc != 0:
    vm.classFinalizers.del(cid)
    raise newException(JsError, "JS_NewClass failed for " & name)
  let proto = JS_NewObject(vm.ctx)
  if jsIsException(proto):
    raise pendingExceptionToNim(vm)
  JS_SetClassProto(vm.ctx, cid, proto)
  vm.classIds[name] = cid
  result = cid

proc classId*(vm: JsVm, name: string): JSClassID =
  if not vm.classIds.hasKey(name):
    raise newException(JsError, "JS class not registered: " & name)
  vm.classIds[name]

proc wrapRef*[T: ref object](vm: JsVm, value: T,
                             classId: JSClassID): JSValue =
  ## Wraps a Nim ref in a JS object of the given wrapper class. The class
  ## must have been registered with registerWrapperClass[T]. GC_ref is
  ## balanced by GC_unref in the class finalizer.
  let obj = JS_NewObjectClass(vm.ctx, classId)
  if jsIsException(obj):
    raise pendingExceptionToNim(vm)
  if not value.isNil:
    GC_ref(value)
    if JS_SetOpaque(obj, cast[pointer](value)) != 0:
      GC_unref(value)
      jsFree(vm, obj)
      raise newException(JsError, "JS_SetOpaque failed")
  result = obj

proc getWrapped*[T: ref object](vm: JsVm, obj: JSValue,
                                classId: JSClassID): T =
  ## Returns the wrapped Nim ref (borrowed; nil if not of this class).
  let p = JS_GetOpaque(obj, classId)
  if p == nil: return nil
  result = cast[T](p)

proc setPrototypeMethod*(vm: JsVm, classId: JSClassID, name: string,
                         fn: JsNativeFn, length = 0) =
  let proto = JS_GetClassProto(vm.ctx, classId)
  if jsIsException(proto):
    raise pendingExceptionToNim(vm)
  try:
    let f = vm.newNativeFunction(name, fn, length)
    if JS_SetPropertyStr(vm.ctx, proto, name.cstring, f) < 0:
      raise pendingExceptionToNim(vm)
  finally:
    jsFree(vm, proto)

# ---------------------------------------------------------------------------
# VM lifecycle

proc newJsVm*(app: App = nil, config = defaultJsvmConfig()): JsVm =
  result = JsVm(app: app, config: config)
  result.rt = JS_NewRuntime()
  if result.rt == nil:
    raise newException(JsError, "JS_NewRuntime failed")
  if result.config.memoryLimitMb > 0:
    JS_SetMemoryLimit(result.rt, csize_t(result.config.memoryLimitMb) * 1024 * 1024)
  JS_SetRuntimeOpaque(result.rt, cast[pointer](result))
  JS_SetInterruptHandler(result.rt, interruptHandler, cast[pointer](result))
  result.ctx = JS_NewContext(result.rt)
  if result.ctx == nil:
    JS_FreeRuntime(result.rt)
    result.rt = nil
    raise newException(JsError, "JS_NewContext failed")

proc close*(vm: JsVm) =
  ## Frees every JSValue we hold, the context and the runtime. Idempotent.
  if vm.isNil or vm.closed: return
  vm.closed = true
  for cb in vm.closeCallbacks:
    if cb != nil:
      try: cb()
      except CatchableError: discard
      except Defect: discard
  vm.closeCallbacks.setLen(0)
  # Cancel pending async operations without touching JS after the context is
  # freed: close their sockets/timers and release their resolving functions.
  if vm.ctx != nil:
    for op in vm.pendingOps:
      if op.isNil or op.settled: continue
      op.settled = true
      op.cancelled = true
      if op.onCancel != nil:
        try: op.onCancel()
        except CatchableError: discard
      if not op.freed:
        op.freed = true
        if not jsIsUndefined(op.resolve): jsFree(vm, op.resolve)
        if not jsIsUndefined(op.reject): jsFree(vm, op.reject)
        op.resolve = qjs_undefined()
        op.reject = qjs_undefined()
  vm.pendingOps.setLen(0)
  if vm.ctx != nil:
    for v in vm.held:
      qjs_free_value(vm.ctx, v)
    vm.held.setLen(0)
    JS_FreeContext(vm.ctx)
    vm.ctx = nil
  if vm.rt != nil:
    let rt = vm.rt
    JS_FreeRuntime(rt)
    vm.rt = nil
  vm.nativeFns.setLen(0)
  vm.classFinalizers.clear()
  vm.classIds.clear()
  vm.warnedTransactionalHooks.clear()

# ---------------------------------------------------------------------------
# evaluation and calls

proc evalString*(vm: JsVm, src: string, name = "eval"): JSValue =
  ## Evaluates a top-level script. Returns an owned JSValue; raises ApiError
  ## for thrown PocketBase error instances and JsError otherwise.
  if vm.closed or vm.ctx == nil:
    raise newException(JsError, "JS VM is closed")
  vm.beginInvocation()
  try:
    let res = JS_Eval(vm.ctx, src.cstring, csize_t(src.len), name.cstring,
                      cint(JS_EVAL_TYPE_GLOBAL))
    if jsIsException(res):
      raise pendingExceptionToNim(vm)
    result = res
  finally:
    vm.endInvocation()

proc evalFile*(vm: JsVm, path: string): JSValue =
  let src = readFile(path)
  var name = path
  try:
    name = absolutePath(path)
  except CatchableError:
    discard
  vm.evalString(src, name)

proc callFunction*(vm: JsVm, fn: JSValue, thisVal: JSValue,
                   args: openArray[JSValue]): JSValue =
  ## Calls a JS function; returns an owned JSValue. Raises ApiError/JsError
  ## on a JS exception. Nested calls keep the outer timeout deadline.
  if vm.closed or vm.ctx == nil:
    raise newException(JsError, "JS VM is closed")
  vm.beginInvocation()
  try:
    var argv: ptr JSValue = nil
    if args.len > 0:
      argv = cast[ptr JSValue](unsafeAddr args[0])
    let res = JS_Call(vm.ctx, fn, thisVal, cint(args.len), argv)
    if jsIsException(res):
      raise pendingExceptionToNim(vm)
    result = res
  finally:
    vm.endInvocation()

proc callFunction*(vm: JsVm, fn: JSValue,
                   args: openArray[JSValue] = []): JSValue =
  vm.callFunction(fn, qjs_undefined(), args)

proc callGlobal*(vm: JsVm, name: string,
                 args: openArray[JSValue] = []): JSValue =
  let fn = vm.getGlobalProperty(name)
  try:
    if not jsIsFunction(vm.ctx, fn):
      raise newException(JsError, "'" & name & "' is not a function")
    result = vm.callFunction(fn, qjs_undefined(), args)
  finally:
    jsFree(vm, fn)
