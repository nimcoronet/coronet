## Utility JS bindings shared by all hook VMs: `$security`, `$os`, `$http.sendSync`,
## `cronAdd`/`cronRemove`, `require`, `toString`/`toBytes` and the hooks watcher.
##
## `$http.sendSync` is deliberately BLOCKING: it uses std/httpclient on the
## event-loop thread, so the whole single-threaded server pauses while the
## request is in flight (default timeout 10 seconds, clamped to at most 120).
## `$http.send` is async and returns a JS Promise (uses AsyncHttpClient, default
## timeout 30 seconds, clamped to at most 120, with a configurable concurrency
## cap `JsvmConfig.httpMaxConcurrent`; excess calls queue up to 1024 and are
## rejected with a clear error beyond that).

import std/[os, json, tables, strutils, random, httpclient, httpcore,
            asyncdispatch]
import nimcrypto as nc
import ./vm
import ./config
import ./watch
import ../core/[types, logs]
import ../tools/security
import ../tools/randomregex
import ../tools/cron

# ---------------------------------------------------------------------------
# small argument helpers

proc argAt(args: seq[JSValue], i: int): JSValue {.inline.} =
  if i < args.len: args[i] else: qjs_undefined()

proc argString(vm: JsVm, args: seq[JSValue], i: int,
               default = ""): string =
  let v = argAt(args, i)
  if jsIsUndefined(v) or jsIsNull(v):
    return default
  vm.jsToString(v)

proc argInt(vm: JsVm, args: seq[JSValue], i: int, default = 0): int =
  let v = argAt(args, i)
  if jsIsUndefined(v) or jsIsNull(v):
    return default
  int(vm.jsToInt32(v))

proc isCallable(vm: JsVm, v: JSValue): bool =
  jsIsObject(v) and jsIsFunction(vm.ctx, v)

proc getOptProperty(vm: JsVm, obj: JSValue, name: string): JSValue =
  vm.getProperty(obj, name)

proc propString(vm: JsVm, obj: JSValue, name: string, default = ""): string =
  let v = vm.getProperty(obj, name)
  try:
    if jsIsUndefined(v) or jsIsNull(v):
      return default
    result = vm.jsToString(v)
  finally:
    vm.jsFree(v)

proc propInt(vm: JsVm, obj: JSValue, name: string, default = 0): int =
  let v = vm.getProperty(obj, name)
  try:
    if jsIsUndefined(v) or jsIsNull(v):
      return default
    result = int(vm.jsToInt32(v))
  finally:
    vm.jsFree(v)

# ---------------------------------------------------------------------------
# $security

proc bytesToHex(data: openArray[byte]): string =
  const hexChars = "0123456789abcdef"
  result = newStringOfCap(data.len * 2)
  for b in data:
    result.add hexChars[int(b shr 4)]
    result.add hexChars[int(b and 0x0F'u8)]

proc hmacSha512Hex(data, key: string): string =
  let d = nc.sha512.hmac(key, data)
  bytesToHex(d.data)

proc pseudorandomStringWithAlphabet(length: int, alphabet: string): string =
  if length <= 0:
    return ""
  if alphabet.len == 0:
    raise newException(ValueError, "alphabet must not be empty")
  result = newStringOfCap(length)
  for _ in 0 ..< length:
    result.add alphabet[rand(alphabet.len - 1)]

proc securityProc(hashFn: proc (s: string): string): JsNativeFn =
  result = proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
    vm.newString(hashFn(argString(vm, args, 0, "")))

proc hmacProc(fn: proc (text, key: string): string): JsNativeFn =
  result = proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
    let text = argString(vm, args, 0, "")
    let key = argString(vm, args, 1, "")
    vm.newString(fn(text, key))

proc setupSecurity(vm: JsVm) =
  let obj = vm.newObject()
  vm.setGlobal("$security", jsDupValue(vm.ctx, obj))

  vm.defineMethod(obj, "md5", securityProc(security.md5), 1)
  vm.defineMethod(obj, "sha256", securityProc(security.sha256), 1)
  vm.defineMethod(obj, "sha512", securityProc(security.sha512), 1)
  vm.defineMethod(obj, "hs256", hmacProc(security.hmacSha256), 2)
  vm.defineMethod(obj, "hs512", hmacProc(hmacSha512Hex), 2)

  vm.defineMethod(obj, "equal", proc (vm: JsVm, thisVal: JSValue,
                                      args: seq[JSValue]): JSValue =
    let a = argString(vm, args, 0, "")
    let b = argString(vm, args, 1, "")
    vm.newBool(security.equal(a, b)), 2)

  vm.defineMethod(obj, "randomString", proc (vm: JsVm, thisVal: JSValue,
                                              args: seq[JSValue]): JSValue =
    let n = argInt(vm, args, 0, 0)
    vm.newString(security.randomString(n)), 1)

  vm.defineMethod(obj, "randomStringWithAlphabet",
    proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
      let n = argInt(vm, args, 0, 0)
      let alphabet = argString(vm, args, 1, "")
      vm.newString(security.randomStringWithAlphabet(n, alphabet)), 2)

  vm.defineMethod(obj, "randomStringByRegex",
    proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
      let pattern = argString(vm, args, 0, "")
      vm.newString(generateRandomByPattern(pattern)), 1)

  vm.defineMethod(obj, "pseudorandomString",
    proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
      let n = argInt(vm, args, 0, 0)
      vm.newString(security.pseudorandomString(n)), 1)

  vm.defineMethod(obj, "pseudorandomStringWithAlphabet",
    proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
      let n = argInt(vm, args, 0, 0)
      let alphabet = argString(vm, args, 1, "")
      vm.newString(pseudorandomStringWithAlphabet(n, alphabet)), 2)

  vm.defineMethod(obj, "parseUnverifiedJWT",
    proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
      let token = argString(vm, args, 0, "")
      let claims = parseUnverifiedJwt(token)
      vm.jsonToJs(claims), 1)

  vm.defineMethod(obj, "parseJWT",
    proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
      let token = argString(vm, args, 0, "")
      let key = argString(vm, args, 1, "")
      let claims = parseJwt(token, key)
      vm.jsonToJs(claims), 2)

  vm.defineMethod(obj, "createJWT",
    proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
      let payloadV = argAt(args, 0)
      let payload = if jsIsUndefined(payloadV) or jsIsNull(payloadV):
                      newJObject()
                    else:
                      vm.jsToJson(payloadV)
      if payload.kind != JObject:
        raise newException(ValueError, "JWT payload must be a JSON object")
      let key = argString(vm, args, 1, "")
      let duration = int64(argInt(vm, args, 2, 0))
      vm.newString(newJwt(payload, key, duration)), 3)

  vm.defineMethod(obj, "encrypt",
    proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
      let data = argString(vm, args, 0, "")
      let key = argString(vm, args, 1, "")
      vm.newString(security.encrypt(data, key)), 2)

  vm.defineMethod(obj, "decrypt",
    proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
      let data = argString(vm, args, 0, "")
      let key = argString(vm, args, 1, "")
      vm.newString(security.decrypt(data, key)), 2)

  vm.jsFree(obj)

# ---------------------------------------------------------------------------
# $os (getenv only; file/exec helpers are intentionally not exposed)

proc setupOs(vm: JsVm) =
  let obj = vm.newObject()
  vm.setGlobal("$os", jsDupValue(vm.ctx, obj))
  vm.defineMethod(obj, "getenv",
    proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
      let name = argString(vm, args, 0, "")
      vm.newString(getEnv(name, "")), 1)
  vm.jsFree(obj)

# ---------------------------------------------------------------------------
# $http helpers (sendSync blocking; send async promise)

proc canonicalHeaderKey(key: string): string =
  ## Go's textproto.CanonicalMIMEHeaderKey equivalent (lower input from
  ## Nim's HttpHeaders is enough for HTTP response headers).
  result = ""
  var upper = true
  for ch in key.toLowerAscii:
    if ch == '-':
      result.add '-'
      upper = true
    elif upper:
      result.add toUpperAscii(ch)
      upper = false
    else:
      result.add ch

proc jsonScalarToString(v: JsonNode): string =
  if v.isNil:
    return ""
  case v.kind
  of JString: v.str
  of JInt: $v.getBiggestInt()
  of JFloat: $v.getFloat()
  of JBool: (if v.bval: "true" else: "false")
  of JNull: ""
  else: $v

proc parseSetCookie(raw: string): JsonNode =
  result = newJObject()
  result["name"] = %""
  result["value"] = %""
  result["path"] = %""
  result["domain"] = %""
  result["expires"] = newJNull()
  result["rawExpires"] = %""
  result["maxAge"] = %0
  result["secure"] = %false
  result["httpOnly"] = %false
  result["sameSite"] = %""
  result["partitioned"] = %false
  result["raw"] = %raw
  result["unparsed"] = newJArray()

  let parts = raw.split(';')
  if parts.len == 0:
    return
  let first = parts[0]
  let eq = first.find('=')
  if eq >= 0:
    result["name"] = %first[0 ..< eq].strip()
    var value = first[eq + 1 .. ^1].strip()
    if value.len >= 2 and value[0] == '"' and value[^1] == '"':
      value = value[1 ..< value.len - 1]
    result["value"] = %value
  else:
    result["name"] = %first.strip()

  for i in 1 ..< parts.len:
    let part = parts[i].strip()
    if part.len == 0:
      continue
    let sep = part.find('=')
    let attr = (if sep >= 0: part[0 ..< sep] else: part).strip().toLowerAscii
    let val = if sep >= 0: part[sep + 1 .. ^1].strip() else: ""
    case attr
    of "path": result["path"] = %val
    of "domain": result["domain"] = %val
    of "expires":
      result["expires"] = %val
      result["rawExpires"] = %val
    of "max-age":
      try:
        result["maxAge"] = %parseInt(val)
      except ValueError:
        discard
    of "secure": result["secure"] = %true
    of "httponly": result["httpOnly"] = %true
    of "samesite": result["sameSite"] = %val
    of "partitioned": result["partitioned"] = %true
    else: discard

proc propFloat(vm: JsVm, obj: JSValue, name: string, default: float): float =
  let v = vm.getProperty(obj, name)
  try:
    if jsIsUndefined(v) or jsIsNull(v):
      return default
    result = vm.jsToNumber(v)
  except CatchableError:
    result = default
  finally:
    vm.jsFree(v)

proc parseHttpMethod(m: string): HttpMethod =
  case m
  of "GET": HttpGet
  of "HEAD": HttpHead
  of "POST": HttpPost
  of "PUT": HttpPut
  of "DELETE": HttpDelete
  of "TRACE": HttpTrace
  of "OPTIONS": HttpOptions
  of "CONNECT": HttpConnect
  of "PATCH": HttpPatch
  else: raise newException(ValueError, "Invalid HTTP method name: " & m)

type
  HttpSpec = object
    url: string
    httpMethod: HttpMethod
    body: string
    headers: HttpHeaders
    timeoutMs: int

proc parseHttpConfig(vm: JsVm, cfg: JSValue, defaultTimeoutSec: int,
                     procName: string): HttpSpec =
  let url = propString(vm, cfg, "url", "")
  if url.len == 0:
    raise newException(JsError, procName & ": missing url")
  var methodStr = propString(vm, cfg, "method", "GET")
  if methodStr.len == 0: methodStr = "GET"
  let httpMethod = parseHttpMethod(methodStr.toUpperAscii)

  var timeoutSec = propFloat(vm, cfg, "timeout", float(defaultTimeoutSec))
  if timeoutSec != timeoutSec or timeoutSec <= 0:
    timeoutSec = float(defaultTimeoutSec)
  if timeoutSec > 120:
    timeoutSec = 120.0
  let timeoutMs = max(1, int(timeoutSec * 1000.0))

  var bodyStr = ""
  let bodyV = getOptProperty(vm, cfg, "body")
  try:
    if not jsIsUndefined(bodyV) and not jsIsNull(bodyV):
      bodyStr = vm.jsToString(bodyV)
  finally:
    vm.jsFree(bodyV)
  # Legacy PB `data` map: JSON encoded when no body was supplied.
  if bodyStr.len == 0:
    let dataV = getOptProperty(vm, cfg, "data")
    try:
      if not jsIsUndefined(dataV) and not jsIsNull(dataV):
        let node = vm.jsToJson(dataV)
        if node.kind == JObject:
          bodyStr = $node
    finally:
      vm.jsFree(dataV)

  let reqHeaders = newHttpHeaders()
  let headersV = getOptProperty(vm, cfg, "headers")
  try:
    if not jsIsUndefined(headersV) and not jsIsNull(headersV) and
       jsIsObject(headersV) and not jsIsArray(headersV):
      let node = vm.jsToJson(headersV)
      if node.kind == JObject:
        for k, v in node.pairs:
          if v.kind == JArray:
            for item in v:
              reqHeaders.add(k, jsonScalarToString(item))
          else:
            reqHeaders.add(k, jsonScalarToString(v))
  finally:
    vm.jsFree(headersV)

  result = HttpSpec(url: url, httpMethod: httpMethod, body: bodyStr,
                    headers: reqHeaders, timeoutMs: timeoutMs)

proc buildHttpResult(vm: JsVm, statusCode: int, rawBody: string,
                     respHeaders: HttpHeaders): JSValue =
  var headersNode = newJObject()
  for k, vals in respHeaders.table:
    let ck = canonicalHeaderKey(k)
    var arr = headersNode{ck}
    if arr.isNil or arr.kind != JArray:
      arr = newJArray()
    for v in vals:
      arr.add %v
    headersNode[ck] = arr

  var cookiesNode = newJObject()
  if respHeaders.hasKey("set-cookie"):
    for rawCookie in seq[string](respHeaders["set-cookie"]):
      let cookie = parseSetCookie(rawCookie)
      if cookie["name"].str.len > 0:
        cookiesNode[cookie["name"].str] = cookie

  var bodyNode = newJArray()
  for ch in rawBody:
    bodyNode.add(%ord(ch))

  var jsonNode: JsonNode = newJNull()
  if rawBody.len > 0:
    try:
      let parsed = parseJson(rawBody)
      if parsed.kind in {JObject, JArray}:
        jsonNode = parsed
    except CatchableError:
      discard

  result = vm.newObject()
  vm.setProperty(result, "statusCode", vm.newInt32(int32(statusCode)))
  vm.setProperty(result, "headers", vm.jsonToJs(headersNode))
  vm.setProperty(result, "cookies", vm.jsonToJs(cookiesNode))
  vm.setProperty(result, "raw", vm.newString(rawBody))
  vm.setProperty(result, "body", vm.jsonToJs(bodyNode))
  vm.setProperty(result, "json", vm.jsonToJs(jsonNode))

proc sendSyncProc(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  if args.len < 1 or not jsIsObject(argAt(args, 0)) or jsIsArray(argAt(args, 0)):
    raise newException(JsError, "$http.sendSync expects a config object")
  let cfg = argAt(args, 0)
  let spec = parseHttpConfig(vm, cfg, 10, "$http.sendSync")

  let client = newHttpClient(timeout = spec.timeoutMs, maxRedirects = 10)
  var resp: httpclient.Response
  try:
    resp = client.request(spec.url, httpMethod = spec.httpMethod,
                          body = spec.body, headers = spec.headers)
  finally:
    client.close()

  result = buildHttpResult(vm, int(resp.code), resp.body, resp.headers)

# ---------------------------------------------------------------------------
# async $http.send (non-blocking; returns a Promise)

const
  DefaultAsyncHttpTimeoutSec = 30
  MaxQueuedHttpCalls = 1024

type
  HttpClientHolder = ref object
    client: AsyncHttpClient

  FetchOutcome = object
    ok: bool
    statusCode: int
    rawBody: string
    headers: HttpHeaders
    errMsg: string

  HttpTask = ref object
    vm: JsVm
    op: JsPending
    spec: HttpSpec
    timeoutMs: int
    state: HttpQueueState
    settled: bool

  HttpQueueState = ref object
    maxConcurrent: int
    active: int
    queue: seq[HttpTask]
    closed: bool

var httpQueueStates = initTable[pointer, HttpQueueState]()

proc pumpHttpQueue(st: HttpQueueState)

proc fetchHttpAsync(spec: HttpSpec,
                    holder: HttpClientHolder): Future[FetchOutcome] {.async.} =
  var client: AsyncHttpClient = nil
  try:
    client = newAsyncHttpClient(maxRedirects = 10)
    holder.client = client
    let respAny = await client.request(spec.url, httpMethod = spec.httpMethod,
                                       body = spec.body, headers = spec.headers)
    if not (respAny of AsyncResponse):
      raise newException(ValueError, "unexpected HTTP response type")
    let resp = AsyncResponse(respAny)
    let rawBody = await resp.body
    result = FetchOutcome(ok: true, statusCode: int(resp.code),
                          rawBody: rawBody, headers: resp.headers)
  except CatchableError as e:
    result = FetchOutcome(ok: false, errMsg: e.msg)
  finally:
    if not client.isNil:
      try: client.close()
      except CatchableError: discard
    if holder.client == client:
      holder.client = nil

proc finishHttpTask(task: HttpTask, ok: bool, outcome: FetchOutcome,
                    errMsg: string) =
  if task.isNil or task.vm.isNil: return
  let vm = task.vm
  if vm.closed or task.op.cancelled: return
  var reject = not ok
  var value: JSValue = qjs_undefined()
  try:
    if ok:
      value = buildHttpResult(vm, outcome.statusCode, outcome.rawBody,
                              outcome.headers)
      if jsIsException(value):
        let exc = JS_GetException(vm.ctx)
        vm.jsFree(exc)
        reject = true
        value = vm.newJsErrorValue("$http.send: failed to build response")
    else:
      value = vm.newJsErrorValue(errMsg)
  except CatchableError as e:
    reject = true
    try:
      value = vm.newJsErrorValue("$http.send: " & e.msg)
    except CatchableError:
      value = qjs_undefined()
  if jsIsException(value):
    let exc = JS_GetException(vm.ctx)
    vm.jsFree(exc)
    value = qjs_undefined()
  vm.settlePending(task.op, reject, value)
  let st = task.state
  if not st.isNil and not st.closed:
    if st.active > 0: dec st.active
    pumpHttpQueue(st)
  vm.drainJobsLogged()

proc startHttpTask(task: HttpTask) =
  let vm = task.vm
  let holder = HttpClientHolder()
  var timerFut: Future[void] = nil
  task.op.onCancel = proc () =
    if not holder.client.isNil:
      try: holder.client.close()
      except CatchableError: discard
    if not timerFut.isNil and not timerFut.finished:
      timerFut.clearCallbacks()
  let f = fetchHttpAsync(task.spec, holder)
  if task.timeoutMs > 0:
    timerFut = sleepAsync(task.timeoutMs)
    timerFut.addCallback(proc () {.closure, gcsafe.} =
      {.cast(gcsafe).}:
        if task.settled: return
        task.settled = true
        if not holder.client.isNil:
          try: holder.client.close()
          except CatchableError: discard
        if vm.closed or task.op.cancelled: return
        finishHttpTask(task, false, FetchOutcome(), "request timeout"))
  f.addCallback(proc (fut: Future[FetchOutcome]) {.closure, gcsafe.} =
    {.cast(gcsafe).}:
      if task.settled: return
      task.settled = true
      if not timerFut.isNil and not timerFut.finished:
        timerFut.clearCallbacks()
      if vm.closed or task.op.cancelled: return
      if fut.failed:
        finishHttpTask(task, false, FetchOutcome(), fut.error.msg)
      else:
        let outcome = fut.read
        if outcome.ok:
          finishHttpTask(task, true, outcome, "")
        else:
          finishHttpTask(task, false, FetchOutcome(), outcome.errMsg))

proc pumpHttpQueue(st: HttpQueueState) =
  if st.isNil or st.closed: return
  while st.active < st.maxConcurrent and st.queue.len > 0:
    let task = st.queue[0]
    st.queue.delete(0)
    if task.vm.isNil or task.vm.closed or task.op.cancelled: continue
    inc st.active
    startHttpTask(task)

proc sendAsyncProc(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let cap = vm.newPromiseCapability()
  if args.len < 1 or not jsIsObject(argAt(args, 0)) or jsIsArray(argAt(args, 0)):
    vm.rejectPromiseCapability(cap, "$http.send expects a config object")
    return cap.promise
  var spec: HttpSpec
  try:
    spec = parseHttpConfig(vm, argAt(args, 0), DefaultAsyncHttpTimeoutSec,
                           "$http.send")
  except CatchableError as err:
    vm.rejectPromiseCapability(cap, err.msg)
    return cap.promise
  let key = cast[pointer](vm)
  var st = httpQueueStates.getOrDefault(key)
  if st.isNil or st.closed:
    let maxConc =
      if vm.config.httpMaxConcurrent > 0: vm.config.httpMaxConcurrent
      else: DefaultJsvmHttpMaxConcurrent
    st = HttpQueueState(maxConcurrent: max(1, maxConc))
    httpQueueStates[key] = st
    vm.addCloseCallback(proc () =
      let s = httpQueueStates.getOrDefault(key)
      if not s.isNil:
        s.closed = true
        s.queue.setLen(0)
      httpQueueStates.del(key))
  if st.queue.len >= MaxQueuedHttpCalls:
    vm.rejectPromiseCapability(cap, "$http.send: too many queued requests")
    return cap.promise
  let op = vm.newPending(cap.resolve, cap.reject)
  let task = HttpTask(vm: vm, op: op, spec: spec, timeoutMs: spec.timeoutMs,
                      state: st)
  st.queue.add task
  pumpHttpQueue(st)
  result = cap.promise

proc setupHttp(vm: JsVm) =
  let obj = vm.newObject()
  vm.setGlobal("$http", jsDupValue(vm.ctx, obj))
  vm.defineMethod(obj, "send", sendAsyncProc, 1)
  vm.defineMethod(obj, "sendSync", sendSyncProc, 1)
  vm.jsFree(obj)

# ---------------------------------------------------------------------------
# cronAdd / cronRemove

proc cronAddProc(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  if args.len < 3:
    raise newException(JsError, "cronAdd expects job id, cron expression and handler")
  let app = vm.app
  if app.isNil:
    raise newException(JsError, "cronAdd requires an app")
  let jobId = argString(vm, args, 0, "")
  let expr = argString(vm, args, 1, "")
  let handler = argAt(args, 2)
  if jobId.len == 0:
    raise newException(JsError, "cronAdd job id must be non-empty")
  if not isCallable(vm, handler):
    raise newException(JsError, "cronAdd handler must be a function")
  let handlerIdx = vm.holdValue(handler)
  let capturedVm = vm
  let capturedApp = app
  app.cron.add(jobId, expr, proc () =
    if capturedVm.closed:
      return
    try:
      let fn = capturedVm.heldValue(handlerIdx)
      let res = capturedVm.callFunction(fn, qjs_undefined(), [])
      try:
        if isPromise(res):
          capturedVm.attachPromiseHandlers(res,
            proc (v: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
              qjs_undefined(),
            proc (v: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
              let reason = if args.len > 0: args[0] else: qjs_undefined()
              var err: ref Exception = nil
              try:
                err = v.valueToException(reason)
              except CatchableError as e:
                err = newException(JsError, e.msg)
              var data = %*{"jobId": jobId, "error": err.msg}
              if err of JsError:
                let je = (ref JsError)(err)
                if je.stack.len > 0:
                  data["stack"] = %je.stack
                if je.jsName.len > 0:
                  data["name"] = %je.jsName
              try:
                capturedApp.logError("[cronAdd] failed to execute cron job", data)
              except CatchableError:
                discard
              if capturedApp.config.isDev:
                stderr.writeLine("[coronet] cronAdd job '" & jobId & "': " &
                                 err.msg)
              qjs_undefined())
      finally:
        capturedVm.jsFree(res)
      capturedVm.drainJobsLogged()
    except CatchableError as err:
      var data = %*{"jobId": jobId, "error": err.msg}
      if err of JsError:
        let je = (ref JsError)(err)
        if je.stack.len > 0:
          data["stack"] = %je.stack
        if je.jsName.len > 0:
          data["name"] = %je.jsName
      try:
        capturedApp.logError("[cronAdd] failed to execute cron job", data)
      except CatchableError:
        discard
      if capturedApp.config.isDev:
        stderr.writeLine("[coronet] cronAdd job '" & jobId & "': " & err.msg)
  )
  qjs_undefined()

proc cronRemoveProc(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  if args.len < 1:
    raise newException(JsError, "cronRemove expects a job id")
  let app = vm.app
  if app.isNil:
    raise newException(JsError, "cronRemove requires an app")
  app.cron.remove(argString(vm, args, 0, ""))
  qjs_undefined()

# ---------------------------------------------------------------------------
# require() — CommonJS for local files under hooksDir only

type
  RequireState = ref object
    rootLex: string       ## lexical absolute hooksDir (normalized)
    rootCanon: string     ## canonical hooksDir (symlinks resolved when possible)
    cache: Table[string, int]   ## canonical module path -> held module object index

when defined(posix):
  proc c_realpath(path: cstring, resolved: cstring): cstring {.
    importc: "realpath", header: "<stdlib.h>".}
  proc c_free(p: pointer) {.importc: "free", header: "<stdlib.h>".}

proc canonicalPath(path: string): string =
  when defined(posix):
    let r = c_realpath(path.cstring, nil)
    if r != nil:
      result = $r
      c_free(cast[pointer](r))
    else:
      result = normalizedPath(absolutePath(path))
  else:
    result = normalizedPath(absolutePath(path))

proc isWithin(root, path: string): bool =
  if root.len == 0: return false
  let sep = $DirSep
  var r = root
  if r.len > 0 and r[^1] == DirSep: r = r[0 ..< r.len - 1]
  if path == r: return true
  path.startsWith(r & sep)

proc resolveModule(st: RequireState, fromDir, spec: string): string =
  if spec.len == 0:
    raise newException(JsError, "require: module path is empty")
  if spec.contains('\0'):
    raise newException(JsError, "require: invalid module path")

  var base: string
  if isAbsolute(spec):
    base = normalizedPath(spec)
  else:
    base = normalizedPath(fromDir / spec)

  if not isWithin(st.rootLex, base) and not isWithin(st.rootCanon, base):
    raise newException(JsError, "require: path escapes hooksDir: " & spec)

  var candidates: seq[string] = @[]
  if dirExists(base):
    candidates.add(base / "index.js")
    candidates.add(base / "index.json")
  else:
    candidates.add(base)
    candidates.add(base & ".js")
    candidates.add(base & ".json")

  for cand in candidates:
    if fileExists(cand) and not dirExists(cand):
      let canon = canonicalPath(cand)
      if canon.len == 0:
        raise newException(JsError, "require: cannot resolve module: " & spec)
      if not isWithin(st.rootCanon, canon):
        raise newException(JsError, "require: path escapes hooksDir: " & spec)
      return canon
  raise newException(JsError, "Cannot find module '" & spec & "'")

proc makeRequireProc(st: RequireState, fromDir: string): JsNativeFn

proc loadJsModule(vm: JsVm, st: RequireState, path: string): JSValue =
  let src = readFile(path)
  let moduleObj = vm.newObject()
  let exportsObj = vm.newObject()
  vm.setProperty(moduleObj, "exports", exportsObj)
  let heldIdx = vm.holdValue(moduleObj)
  st.cache[path] = heldIdx
  try:
    let wrapped = "(function(exports, require, module, __filename, __dirname) {\n" &
                  src & "\n})"
    let fn = vm.evalString(wrapped, path)
    try:
      let argExports = vm.getProperty(moduleObj, "exports")
      let reqFn = vm.newNativeFunction("require",
        makeRequireProc(st, parentDir(path)))
      let fileVal = vm.newString(path)
      let dirVal = vm.newString(parentDir(path))
      try:
        let res = vm.callFunction(fn, qjs_undefined(),
          [argExports, reqFn, moduleObj, fileVal, dirVal])
        vm.jsFree(res)
      finally:
        vm.jsFree(argExports)
        vm.jsFree(reqFn)
        vm.jsFree(fileVal)
        vm.jsFree(dirVal)
    finally:
      vm.jsFree(fn)
    result = vm.getProperty(moduleObj, "exports")
  except CatchableError:
    st.cache.del(path)
    vm.jsFree(moduleObj)
    raise
  vm.jsFree(moduleObj)

proc loadJsonModule(vm: JsVm, st: RequireState, path: string): JSValue =
  let raw = readFile(path)
  var node: JsonNode
  try:
    node = parseJson(raw)
  except CatchableError as e:
    raise newException(JsError, "require: failed to parse JSON module " &
                               path & ": " & e.msg)
  result = vm.jsonToJs(node)
  let moduleObj = vm.newObject()
  vm.setProperty(moduleObj, "exports", jsDupValue(vm.ctx, result))
  discard vm.holdValue(moduleObj)
  vm.jsFree(moduleObj)

proc makeRequireProc(st: RequireState, fromDir: string): JsNativeFn =
  result = proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
    if args.len < 1 or jsIsUndefined(argAt(args, 0)) or jsIsNull(argAt(args, 0)):
      raise newException(JsError, "require expects a module path")
    let spec = vm.jsToString(argAt(args, 0))
    let path = resolveModule(st, fromDir, spec)
    if st.cache.hasKey(path):
      let moduleObj = vm.heldValue(st.cache[path])
      return vm.getProperty(moduleObj, "exports")
    if path.endsWith(".json"):
      return loadJsonModule(vm, st, path)
    loadJsModule(vm, st, path)

proc setupRequire(vm: JsVm) =
  var hooksDir = vm.config.hooksDir
  if hooksDir.len == 0:
    let v = vm.getGlobalProperty("__hooks")
    try:
      if not jsIsUndefined(v) and not jsIsNull(v):
        hooksDir = vm.jsToString(v)
    finally:
      vm.jsFree(v)
  if hooksDir.len == 0:
    hooksDir = "."
  var st = RequireState(
    rootLex: normalizedPath(absolutePath(hooksDir)),
    cache: initTable[string, int]())
  if dirExists(hooksDir):
    st.rootCanon = canonicalPath(hooksDir)
  else:
    st.rootCanon = st.rootLex
  let requireFn = vm.newNativeFunction("require", makeRequireProc(st, st.rootCanon))
  vm.setGlobal("require", requireFn)

# ---------------------------------------------------------------------------
# toString / toBytes

proc toStringProc(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let v = argAt(args, 0)
  if jsIsUndefined(v) or jsIsNull(v):
    return vm.newString("")
  if jsIsString(v):
    return vm.newString(vm.jsToString(v))
  if jsIsArray(v) or jsIsObject(v):
    # Byte arrays (from toBytes or $http.sendSync().body) become a string.
    var isByteArray = jsIsArray(v)
    if isByteArray:
      let lenV = vm.getProperty(v, "length")
      var n = 0
      try: n = int(vm.jsToInt32(lenV)) except CatchableError: n = -1
      vm.jsFree(lenV)
      if n >= 0:
        var buf = newStringOfCap(n)
        for i in 0 ..< n:
          let item = JS_GetPropertyUint32(vm.ctx, v, uint32(i))
          if jsIsException(item):
            isByteArray = false
            break
          try:
            if jsIsNumber(item):
              let x = int(vm.jsToNumber(item))
              if x < 0 or x > 255:
                isByteArray = false
              else:
                buf.add char(x)
            else:
              isByteArray = false
          finally:
            vm.jsFree(item)
          if not isByteArray: break
        if isByteArray:
          return vm.newString(buf)
    # TypedArray / ArrayBuffer / plain objects fall back to JSON.
    let node = vm.jsToJson(v)
    return vm.newString(if node.isNil: "" else: $node)
  # Numbers and booleans: JS string conversion.
  vm.newString(vm.jsToString(v))

proc toBytesProc(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let v = argAt(args, 0)
  var data = ""
  if jsIsUndefined(v) or jsIsNull(v):
    data = ""
  elif jsIsString(v):
    data = vm.jsToString(v)
  elif jsIsArray(v):
    let lenV = vm.getProperty(v, "length")
    var n = 0
    try: n = int(vm.jsToInt32(lenV)) except CatchableError: n = 0
    vm.jsFree(lenV)
    data = newString(n)
    for i in 0 ..< n:
      let item = JS_GetPropertyUint32(vm.ctx, v, uint32(i))
      if jsIsException(item):
        let exc = JS_GetException(vm.ctx)
        vm.jsFree(exc)
        raise newException(JsError, "toBytes: failed to read array item")
      try:
        let x = int(vm.jsToNumber(item))
        data[i] = char(x and 0xFF)
      finally:
        vm.jsFree(item)
  elif jsIsObject(v):
    let node = vm.jsToJson(v)
    data = if node.isNil: "" else: $node
  else:
    data = vm.jsToString(v)

  let arr = vm.newArray()
  for i, ch in data:
    let num = vm.newInt32(int32(ord(ch)))
    if JS_SetPropertyUint32(vm.ctx, arr, uint32(i), num) < 0:
      let exc = JS_GetException(vm.ctx)
      vm.jsFree(exc)
      raise newException(JsError, "toBytes: failed to build array")
  result = arr

# ---------------------------------------------------------------------------
# entry point

proc setupUtilsBinds*(vm: JsVm) =
  ## Registers utility globals ($security, $os, $http.sendSync, cronAdd,
  ## cronRemove, require, toString, toBytes) and starts hooks watching when
  ## enabled.
  setupSecurity(vm)
  setupOs(vm)
  setupHttp(vm)
  vm.defineFunction("cronAdd", cronAddProc, 3)
  vm.defineFunction("cronRemove", cronRemoveProc, 1)
  vm.defineFunction("toString", toStringProc, 2)
  vm.defineFunction("toBytes", toBytesProc, 2)
  setupRequire(vm)
  if vm.app != nil and vm.config.hooksWatch:
    discard startHooksWatch(vm)
