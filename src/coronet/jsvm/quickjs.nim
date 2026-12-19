## Raw QuickJS-ng v0.18.0 bindings (vendored amalgamation, no libc addon).

import std/os

const jsvmCurrentDir = currentSourcePath().parentDir
{.passC: "-I" & jsvmCurrentDir.}
{.compile: "../vendor/quickjs/quickjs-amalgam.c".}
{.compile: "shim.c".}
when not defined(windows):
  {.passL: "-lm".}

type
  JSRuntime* {.importc: "JSRuntime", incompleteStruct, header: "shim.h".} = object
  JSContext* {.importc: "JSContext", incompleteStruct, header: "shim.h".} = object
  JSRuntimePtr* = ptr JSRuntime
  JSContextPtr* = ptr JSContext

  JSValue* {.importc: "JSValue", header: "shim.h", bycopy.} = object
    u*: uint64
    tag*: int64

  JSClassID* = uint32
  JSAtom* = uint32

  QjsFinalizer* = proc (rt: JSRuntimePtr, val: JSValue) {.cdecl.}
  QjsInterruptHandler* = proc (ctx: JSContextPtr, opaque: pointer): cint {.cdecl.}
  QjsCFunctionData* = proc (ctx: JSContextPtr, thisVal: JSValue, argc: cint,
                            argv: ptr JSValue, magic: cint,
                            funcData: ptr JSValue): JSValue {.cdecl.}

const
  JS_TAG_BIG_INT* = -9
  JS_TAG_SYMBOL* = -8
  JS_TAG_STRING* = -7
  JS_TAG_STRING_ROPE* = -6
  JS_TAG_MODULE* = -3
  JS_TAG_FUNCTION_BYTECODE* = -2
  JS_TAG_OBJECT* = -1
  JS_TAG_INT* = 0
  JS_TAG_BOOL* = 1
  JS_TAG_NULL* = 2
  JS_TAG_UNDEFINED* = 3
  JS_TAG_UNINITIALIZED* = 4
  JS_TAG_CATCH_OFFSET* = 5
  JS_TAG_EXCEPTION* = 6
  JS_TAG_SHORT_BIG_INT* = 7
  JS_TAG_FLOAT64* = 8

  JS_EVAL_TYPE_GLOBAL* = 0
  JS_EVAL_TYPE_MODULE* = 1
  JS_EVAL_FLAG_STRICT* = 1 shl 3
  JS_EVAL_FLAG_COMPILE_ONLY* = 1 shl 5

  JS_PROP_CONFIGURABLE* = 1 shl 0
  JS_PROP_WRITABLE* = 1 shl 1
  JS_PROP_ENUMERABLE* = 1 shl 2
  JS_PROP_C_W_E* = JS_PROP_CONFIGURABLE or JS_PROP_WRITABLE or JS_PROP_ENUMERABLE
  JS_PROP_THROW* = 1 shl 14

  JS_GPN_STRING_MASK* = 1 shl 0
  JS_GPN_SYMBOL_MASK* = 1 shl 1
  JS_GPN_ENUM_ONLY* = 1 shl 4

  JS_PROMISE_NOT_A_PROMISE* = -1
  JS_PROMISE_PENDING* = 0
  JS_PROMISE_FULFILLED* = 1
  JS_PROMISE_REJECTED* = 2

# ---------------------------------------------------------------------------
# shim wrappers (static inline helpers + small struct wrappers)

{.push importc, cdecl, header: "shim.h".}
proc qjs_undefined*(): JSValue
proc qjs_null*(): JSValue
proc qjs_exception*(): JSValue
proc qjs_new_bool*(ctx: JSContextPtr, v: cint): JSValue
proc qjs_new_int32*(ctx: JSContextPtr, v: int32): JSValue
proc qjs_new_int64*(ctx: JSContextPtr, v: int64): JSValue
proc qjs_new_float64*(ctx: JSContextPtr, v: float64): JSValue
proc qjs_get_tag*(v: JSValue): cint
proc qjs_get_int*(v: JSValue): int32
proc qjs_get_bool*(v: JSValue): cint
proc qjs_get_float64*(v: JSValue): float64
proc qjs_get_ptr*(v: JSValue): pointer
proc qjs_is_exception*(v: JSValue): cint
proc qjs_is_undefined*(v: JSValue): cint
proc qjs_is_null*(v: JSValue): cint
proc qjs_is_bool*(v: JSValue): cint
proc qjs_is_number*(v: JSValue): cint
proc qjs_is_string*(v: JSValue): cint
proc qjs_is_object*(v: JSValue): cint
proc qjs_is_function*(ctx: JSContextPtr, v: JSValue): cint
proc qjs_is_array*(v: JSValue): cint
proc qjs_dup_value*(ctx: JSContextPtr, v: JSValue): JSValue
proc qjs_free_value*(ctx: JSContextPtr, v: JSValue)
proc qjs_sizeof_jsvalue*(): csize_t
proc qjs_new_class_id*(rt: JSRuntimePtr): JSClassID
proc qjs_register_class*(rt: JSRuntimePtr, id: JSClassID, name: cstring,
                         finalizer: QjsFinalizer): cint
proc qjs_new_cfunction_data*(ctx: JSContextPtr, fn: QjsCFunctionData,
                             name: cstring, length: cint, magic: cint,
                             dataLen: cint, data: ptr JSValue): JSValue
proc qjs_throw_error*(ctx: JSContextPtr, msg: cstring): JSValue
proc qjs_define_getset*(ctx: JSContextPtr, obj: JSValue, name: cstring,
                        getter, setter: JSValue, flags: cint): cint
{.pop.}

# ---------------------------------------------------------------------------
# QuickJS API (all symbols are C linkage from the amalgamation)

{.push importc, cdecl, header: "shim.h".}
proc JS_NewRuntime*(): JSRuntimePtr
proc JS_FreeRuntime*(rt: JSRuntimePtr)
proc JS_SetMemoryLimit*(rt: JSRuntimePtr, limit: csize_t)
proc JS_SetMaxStackSize*(rt: JSRuntimePtr, stackSize: csize_t)
proc JS_RunGC*(rt: JSRuntimePtr)
proc JS_SetRuntimeOpaque*(rt: JSRuntimePtr, opaque: pointer)
proc JS_GetRuntimeOpaque*(rt: JSRuntimePtr): pointer
proc JS_SetInterruptHandler*(rt: JSRuntimePtr, cb: QjsInterruptHandler, opaque: pointer)

proc JS_NewContext*(rt: JSRuntimePtr): JSContextPtr
proc JS_FreeContext*(ctx: JSContextPtr)
proc JS_GetRuntime*(ctx: JSContextPtr): JSRuntimePtr

proc JS_Eval*(ctx: JSContextPtr, input: cstring, inputLen: csize_t,
              filename: cstring, evalFlags: cint): JSValue
proc JS_Call*(ctx: JSContextPtr, funcObj: JSValue, thisObj: JSValue,
              argc: cint, argv: ptr JSValue): JSValue
proc JS_CallConstructor*(ctx: JSContextPtr, funcObj: JSValue,
                         argc: cint, argv: ptr JSValue): JSValue
proc JS_GetException*(ctx: JSContextPtr): JSValue
proc JS_HasException*(ctx: JSContextPtr): bool
proc JS_Throw*(ctx: JSContextPtr, obj: JSValue): JSValue
proc JS_NewError*(ctx: JSContextPtr): JSValue
proc JS_IsError*(val: JSValue): bool
proc JS_IsInstanceOf*(ctx: JSContextPtr, val: JSValue, obj: JSValue): cint

proc JS_GetGlobalObject*(ctx: JSContextPtr): JSValue
proc JS_GetPropertyStr*(ctx: JSContextPtr, thisObj: JSValue,
                        prop: cstring): JSValue
proc JS_SetPropertyStr*(ctx: JSContextPtr, thisObj: JSValue,
                        prop: cstring, val: JSValue): cint
proc JS_GetPropertyUint32*(ctx: JSContextPtr, thisObj: JSValue,
                           idx: uint32): JSValue
proc JS_SetPropertyUint32*(ctx: JSContextPtr, thisObj: JSValue,
                           idx: uint32, val: JSValue): cint
proc JS_NewObject*(ctx: JSContextPtr): JSValue
proc JS_NewObjectProto*(ctx: JSContextPtr, proto: JSValue): JSValue
proc JS_NewArray*(ctx: JSContextPtr): JSValue
proc JS_SetPrototype*(ctx: JSContextPtr, obj: JSValue, protoVal: JSValue): cint
proc JS_GetPrototype*(ctx: JSContextPtr, val: JSValue): JSValue
proc JS_IsFunction*(ctx: JSContextPtr, val: JSValue): bool
proc JS_IsArray*(val: JSValue): bool

proc JS_NewStringLen*(ctx: JSContextPtr, s: cstring, len: csize_t): JSValue
proc JS_ToCStringLen2*(ctx: JSContextPtr, plen: ptr csize_t, val: JSValue,
                       cesu8: bool): cstring
proc JS_FreeCString*(ctx: JSContextPtr, cstr: cstring)
proc JS_ToInt32*(ctx: JSContextPtr, pres: ptr int32, val: JSValue): cint
proc JS_ToFloat64*(ctx: JSContextPtr, pres: ptr float64, val: JSValue): cint
proc JS_ToBool*(ctx: JSContextPtr, val: JSValue): cint
proc JS_ToObject*(ctx: JSContextPtr, val: JSValue): JSValue
proc JS_ToString*(ctx: JSContextPtr, val: JSValue): JSValue
proc JS_GetLength*(ctx: JSContextPtr, obj: JSValue, res: ptr int64): cint

proc JS_ParseJSON*(ctx: JSContextPtr, buf: cstring, bufLen: csize_t,
                   filename: cstring): JSValue
proc JS_JSONStringify*(ctx: JSContextPtr, obj: JSValue,
                       replacer: JSValue, space0: JSValue): JSValue

proc JS_NewClassID*(rt: JSRuntimePtr, pclassId: ptr JSClassID): JSClassID
proc JS_NewClass*(rt: JSRuntimePtr, classId: JSClassID,
                  classDef: pointer): cint
proc JS_GetClassID*(val: JSValue): JSClassID
proc JS_SetClassProto*(ctx: JSContextPtr, classId: JSClassID, obj: JSValue)
proc JS_GetClassProto*(ctx: JSContextPtr, classId: JSClassID): JSValue
proc JS_NewObjectClass*(ctx: JSContextPtr, classId: JSClassID): JSValue
proc JS_SetOpaque*(obj: JSValue, opaque: pointer): cint
proc JS_GetOpaque*(obj: JSValue, classId: JSClassID): pointer
proc JS_GetOpaque2*(ctx: JSContextPtr, obj: JSValue, classId: JSClassID): pointer

proc JS_GetOwnPropertyNames*(ctx: JSContextPtr, ptab: ptr pointer,
                             plen: ptr uint32, obj: JSValue, flags: cint): cint
proc JS_FreePropertyEnum*(ctx: JSContextPtr, tab: pointer, len: uint32)

proc JS_DupValue*(ctx: JSContextPtr, val: JSValue): JSValue
proc JS_FreeValue*(ctx: JSContextPtr, val: JSValue)
proc JS_IsLiveObject*(rt: JSRuntimePtr, obj: JSValue): bool
proc JS_NewPromiseCapability*(ctx: JSContextPtr,
                              resolvingFuncs: ptr JSValue): JSValue
proc JS_PromiseThen*(ctx: JSContextPtr, promise: JSValue,
                     onFulfilled: JSValue, onRejected: JSValue): JSValue
proc JS_PromiseState*(ctx: JSContextPtr, promise: JSValue): cint
proc JS_IsPromise*(val: JSValue): bool
proc JS_ExecutePendingJob*(rt: JSRuntimePtr,
                           pctx: ptr JSContextPtr): cint
{.pop.}

# ---------------------------------------------------------------------------
# convenient Nim-side constructors / predicates

proc jsUndefined*(): JSValue {.inline.} = qjs_undefined()
proc jsNull*(): JSValue {.inline.} = qjs_null()
proc jsException*(): JSValue {.inline.} = qjs_exception()

proc jsNewString*(ctx: JSContextPtr, s: string): JSValue =
  JS_NewStringLen(ctx, s.cstring, csize_t(s.len))

proc jsIsException*(v: JSValue): bool {.inline.} = qjs_is_exception(v) != 0
proc jsIsUndefined*(v: JSValue): bool {.inline.} = qjs_is_undefined(v) != 0
proc jsIsNull*(v: JSValue): bool {.inline.} = qjs_is_null(v) != 0
proc jsIsBool*(v: JSValue): bool {.inline.} = qjs_is_bool(v) != 0
proc jsIsNumber*(v: JSValue): bool {.inline.} = qjs_is_number(v) != 0
proc jsIsString*(v: JSValue): bool {.inline.} = qjs_is_string(v) != 0
proc jsIsObject*(v: JSValue): bool {.inline.} = qjs_is_object(v) != 0
proc jsIsFunction*(ctx: JSContextPtr, v: JSValue): bool =
  qjs_is_function(ctx, v) != 0
proc jsIsArray*(v: JSValue): bool {.inline.} = qjs_is_array(v) != 0
proc jsGetTag*(v: JSValue): cint {.inline.} = qjs_get_tag(v)
proc jsIsPromise*(v: JSValue): bool {.inline.} = JS_IsPromise(v)
proc jsDupValue*(ctx: JSContextPtr, v: JSValue): JSValue =
  qjs_dup_value(ctx, v)
proc jsFreeValue*(ctx: JSContextPtr, v: JSValue) =
  qjs_free_value(ctx, v)
