## Router, middleware and `$apis` bindings for the PocketBase-compatible
## JS hooks API (B1 subset).

import std/strutils
import ./vm, ./models, ./app_binds
import ../core/types
import ../core/request
import ../tools/router
import ../apis/middlewares as apiMw
from ../apis/records_crud import enrichRecord

export vm, models

proc makeMiddlewareJs(vm: JsVm, funcVal: JSValue, priority: int,
                      id: string): JSValue =
  ## Builds a Middleware-shaped JS object (calls the JS constructor helper).
  let pv = vm.newInt(int64(priority))
  let iv = vm.newString(id)
  try:
    result = vm.callGlobal("Middleware", [funcVal, pv, iv])
  finally:
    jsFree(vm, pv)
    jsFree(vm, iv)

proc jsMiddlewareFn(vm: JsVm, fn: JSValue): proc (ev: RequestEvent) {.closure.} =
  let capturedVm = vm
  let idx = vm.holdValue(fn)
  let name = "JS middleware"
  result = proc (ev: RequestEvent) =
    if capturedVm.closed: return
    let cls = capturedVm.classId("RequestEvent")
    let eObj = wrapRef(capturedVm, ev, cls)
    try:
      let f = capturedVm.heldValue(idx)
      let res = capturedVm.callFunction(f, qjs_undefined(), [eObj])
      jsFree(capturedVm, res)
    except ApiError as err:
      raise err
    except JsError as err:
      logJsError(capturedVm.app, name, err)
      if isNoRowsError(err):
        raise newApiError(404, "The requested resource wasn't found.")
      raise newApiError(400, "Something went wrong while processing your request.")
    finally:
      jsFree(capturedVm, eObj)

proc middlewareToJs(vm: JsVm, m: Middleware[RequestEvent]): JSValue =
  let fn = vm.newNativeFunction("middleware",
    proc (vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
      let ev = getRequestEvent(vm, argAt(args, 0))
      m.fn(ev)
      qjs_undefined(), 1)
  try:
    result = makeMiddlewareJs(vm, fn, m.priority, m.id)
  finally:
    jsFree(vm, fn)

proc extractMiddleware(vm: JsVm, v: JSValue): Middleware[RequestEvent] =
  if not jsIsObject(v):
    raise newException(JsError, "middleware must be a function or Middleware")
  var fnVal = v
  var ownedFn = false
  var priority = 0
  var id = ""
  let marker = vm.getProperty(v, "__pbMiddleware")
  let isM = not jsIsUndefined(marker) and vm.jsToBool(marker)
  jsFree(vm, marker)
  if isM:
    let fv = vm.getProperty(v, "func")
    if not isCallable(vm, fv):
      jsFree(vm, fv)
      raise newException(JsError, "missing or invalid Middleware function")
    fnVal = fv
    ownedFn = true
    let pv = vm.getProperty(v, "priority")
    if not jsIsUndefined(pv) and not jsIsNull(pv):
      priority = int(vm.jsToInt32(pv))
    jsFree(vm, pv)
    let iv = vm.getProperty(v, "id")
    if not jsIsUndefined(iv) and not jsIsNull(iv):
      id = vm.jsToString(iv)
    jsFree(vm, iv)
  elif not isCallable(vm, v):
    raise newException(JsError, "middleware must be a function or Middleware")
  try:
    result = Middleware[RequestEvent](id: id, priority: priority,
                                      fn: jsMiddlewareFn(vm, fnVal))
  finally:
    if ownedFn: jsFree(vm, fnVal)

proc extractMiddlewares(vm: JsVm, args: seq[JSValue],
                        start: int): seq[Middleware[RequestEvent]] =
  result = @[]
  for i in start ..< args.len:
    result.add extractMiddleware(vm, args[i])

proc routerAddProc(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
  if args.len < 3:
    raise newException(JsError, "routerAdd expects method, path and handler")
  let httpMethod = argString(vm, args, 0)
  let path = argString(vm, args, 1)
  if httpMethod.len == 0 or path.len == 0:
    raise newException(JsError, "routerAdd method and path must be non-empty")
  let handlerVal = args[2]
  if not isCallable(vm, handlerVal):
    raise newException(JsError, "routerAdd handler must be a function")
  let app = vm.app
  if app.isNil:
    raise newException(JsError, "routerAdd requires an app")
  let capturedVm = vm
  let handlerIdx = vm.holdValue(handlerVal)
  let action = proc (ev: RequestEvent) =
    if capturedVm.closed:
      raise newApiError(500, "Something went wrong while processing your request.")
    let cls = capturedVm.classId("RequestEvent")
    let eObj = wrapRef(capturedVm, ev, cls)
    try:
      let fn = capturedVm.heldValue(handlerIdx)
      let res = capturedVm.callFunction(fn, qjs_undefined(), [eObj])
      jsFree(capturedVm, res)
    except ApiError as err:
      raise err
    except JsError as err:
      logJsError(capturedVm.app, "JS route handler error", err)
      if isNoRowsError(err):
        raise newApiError(404, "The requested resource wasn't found.")
      raise newApiError(400, "Something went wrong while processing your request.")
    finally:
      jsFree(capturedVm, eObj)
  let mws = extractMiddlewares(vm, args, 3)
  let route = app.router.route(httpMethod.toUpperAscii, path, action)
  for m in mws:
    discard route.bindMw(m)
  qjs_undefined()

proc routerUseProc(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
  let app = vm.app
  if app.isNil:
    raise newException(JsError, "routerUse requires an app")
  for m in extractMiddlewares(vm, args, 0):
    discard app.router.bindMw(m)
  qjs_undefined()

proc setupApis(vm: JsVm) =
  let obj = vm.newObject()

  proc mwGetter(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
    middlewareToJs(vm, apiMw.requireGuestOnly())

  vm.defineMethod(obj, "requireGuestOnly",
    proc (vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
      middlewareToJs(vm, apiMw.requireGuestOnly()), 0)

  vm.defineMethod(obj, "requireSuperuserAuth",
    proc (vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
      middlewareToJs(vm, apiMw.requireSuperuserAuth()), 0)

  vm.defineMethod(obj, "requireAuth",
    proc (vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
      var cols: seq[string] = @[]
      for i in 0 ..< args.len:
        if not jsIsUndefined(args[i]) and not jsIsNull(args[i]):
          cols.add vm.jsToString(args[i])
      middlewareToJs(vm, apiMw.requireAuth(cols)), 0)

  vm.defineMethod(obj, "requireSuperuserOrOwnerAuth",
    proc (vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
      let param = if args.len >= 1 and not jsIsUndefined(args[0]) and
                     not jsIsNull(args[0]): vm.jsToString(args[0]) else: "id"
      middlewareToJs(vm, apiMw.requireSuperuserOrOwnerAuth(param)), 1)

  vm.defineMethod(obj, "requireSameCollectionContextAuth",
    proc (vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
      let param = if args.len >= 1 and not jsIsUndefined(args[0]) and
                     not jsIsNull(args[0]): vm.jsToString(args[0]) else: "collection"
      middlewareToJs(vm, apiMw.requireSameCollectionContextAuth(param)), 1)

  vm.defineMethod(obj, "bodyLimit",
    proc (vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
      let bytes = argInt(vm, args, 0, 0)
      middlewareToJs(vm, apiMw.bodyLimit(bytes)), 1)

  vm.defineMethod(obj, "skipSuccessActivityLog",
    proc (vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
      middlewareToJs(vm, apiMw.skipSuccessActivityLog()), 0)

  vm.defineMethod(obj, "enrichRecord",
    proc (vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
      if args.len < 2:
        raise newException(JsError, "enrichRecord expects an event and a record")
      let ev = getRequestEvent(vm, args[0])
      let rec = unwrapRecord(vm, args[1])
      if rec.isNil:
        raise newException(JsError, "enrichRecord expects a Record")
      var expands: seq[string] = @[]
      for i in 2 ..< args.len:
        if not jsIsUndefined(args[i]) and not jsIsNull(args[i]):
          expands.add vm.jsToString(args[i])
      enrichRecord(ev, rec, expands)
      qjs_undefined(), 3)

  vm.setGlobal("$apis", obj)

proc setupRouterBinds*(vm: JsVm) =
  let res = vm.evalString("""
globalThis.Middleware = function(func, priority, id) {
  if (typeof func === "string") {
    func = (0, eval)("(" + func + ")");
  }
  var p = (priority === undefined || priority === null) ? 0 : (Number(priority) | 0);
  var i = (id === undefined || id === null) ? "" : String(id);
  return { func: func, priority: p, id: i, __pbMiddleware: true };
};
""", "<jsvm middleware>")
  jsFree(vm, res)
  vm.defineFunction("routerAdd", routerAddProc, 3)
  vm.defineFunction("routerUse", routerUseProc, 0)
  setupApis(vm)
