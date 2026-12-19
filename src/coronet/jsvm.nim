## PocketBase-style JS hooks (phase A: core VM, console, error classes,
## onBootstrap and routerAdd). See tmp/prompts/jsvm.md for the overall spec.

import std/[os, json, strutils, tables, algorithm]
import regex
import ./core/[types, app, logs, request]
import ./tools/hook as hookmod
import ./jsvm/[quickjs, config, vm, utils_binds]
import ./jsvm/models as jsvmModels
import ./jsvm/app_binds as jsvmAppBinds
import ./jsvm/hooks_binds as jsvmHooksBinds
import ./jsvm/router_binds as jsvmRouterBinds
import ./jsvm/typesdts as jsvmTypesDts

export config.JsvmConfig, config.defaultJsvmConfig, config.DefaultJsvmHooksFilesPattern,
       config.DefaultJsvmTimeoutMs, config.DefaultJsvmMemoryLimitMb,
       config.DefaultJsvmHttpMaxConcurrent

export vm.JsVm, vm.JsError, vm.JsNativeFn, vm.newJsVm, vm.close, vm.evalString,
       vm.evalFile, vm.callFunction, vm.callGlobal, vm.jsonToJs, vm.jsToJson,
       vm.toJs, vm.fromJs, vm.holdValue, vm.heldValue, vm.dupHeld,
       vm.defineFunction, vm.wrapRef, vm.registerWrapperClass, vm.classId,
       vm.getWrapped, vm.jsFree, vm.jsToString, vm.setGlobal,
       vm.getGlobalProperty, vm.getProperty, vm.setProperty,
       vm.isPromise, vm.isPromisePending, vm.attachPromiseHandlers,
       vm.drainPendingJobs, vm.drainJobsLogged, vm.valueToException,
       vm.newPromiseCapability, vm.rejectPromiseCapability, vm.newJsErrorValue,
       quickjs.JSValue, quickjs.JS_RunGC, quickjs.qjs_sizeof_jsvalue

const Prelude = """

function __sentenize(s) {
  s = String(s).trim();
  if (s === "") return "";
  s = s.charAt(0).toUpperCase() + s.slice(1);
  var last = s.charAt(s.length - 1);
  if (last !== "." && last !== "?" && last !== "!") s += ".";
  return s;
}
var __httpStatusTexts = {
  400: "Bad Request", 401: "Unauthorized", 402: "Payment Required",
  403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed",
  406: "Not Acceptable", 407: "Proxy Authentication Required",
  408: "Request Timeout", 409: "Conflict", 410: "Gone",
  411: "Length Required", 412: "Precondition Failed",
  413: "Request Entity Too Large", 414: "Request-URI Too Long",
  415: "Unsupported Media Type", 416: "Requested Range Not Satisfiable",
  417: "Expectation Failed", 418: "I'm a teapot", 422: "Unprocessable Entity",
  429: "Too Many Requests", 500: "Internal Server Error",
  501: "Not Implemented", 502: "Bad Gateway", 503: "Service Unavailable",
  504: "Gateway Timeout", 505: "HTTP Version Not Supported"
};
function __httpStatusText(status) {
  return __httpStatusTexts[status] || "";
}
function __safeErrorsData(data) {
  if (data === null || data === undefined) return {};
  if (typeof data !== "object" || Array.isArray(data)) return {};
  var out = {};
  var keys = Object.keys(data);
  for (var i = 0; i < keys.length; i++) {
    var k = keys[i];
    var v = data[k];
    if (v !== null && typeof v === "object" && !Array.isArray(v)) {
      out[k] = __safeErrorsData(v);
    } else {
      out[k] = { code: "validation_invalid_value", message: "Invalid value." };
    }
  }
  return out;
}

class ApiError extends Error {
  constructor(status, message, data) {
    if (status === undefined || status === null) status = 0;
    status = Number(status);
    if (!Number.isFinite(status)) status = 0;
    status = status | 0;
    if (message === undefined || message === null) message = "";
    message = String(message);
    if (message === "") message = __httpStatusText(status);
    super(__sentenize(message));
    this.name = "ApiError";
    this.status = status;
    this.data = __safeErrorsData(data);
    Object.defineProperty(this, "__pbApiError", { value: true, enumerable: false });
  }
}
class BadRequestError extends ApiError {
  constructor(message, data) {
    if (message === undefined || message === null || String(message) === "") {
      message = "Something went wrong while processing your request.";
    }
    super(400, message, data);
    this.name = "BadRequestError";
  }
}
class NotFoundError extends ApiError {
  constructor(message, data) {
    if (message === undefined || message === null || String(message) === "") {
      message = "The requested resource wasn't found.";
    }
    super(404, message, data);
    this.name = "NotFoundError";
  }
}
class ForbiddenError extends ApiError {
  constructor(message, data) {
    if (message === undefined || message === null || String(message) === "") {
      message = "You are not allowed to perform this request.";
    }
    super(403, message, data);
    this.name = "ForbiddenError";
  }
}
class UnauthorizedError extends ApiError {
  constructor(message, data) {
    if (message === undefined || message === null || String(message) === "") {
      message = "Missing or invalid authentication.";
    }
    super(401, message, data);
    this.name = "UnauthorizedError";
  }
}
class TooManyRequestsError extends ApiError {
  constructor(message, data) {
    if (message === undefined || message === null || String(message) === "") {
      message = "Too Many Requests.";
    }
    super(429, message, data);
    this.name = "TooManyRequestsError";
  }
}
class InternalServerError extends ApiError {
  constructor(message, data) {
    if (message === undefined || message === null || String(message) === "") {
      message = "Something went wrong while processing your request.";
    }
    super(500, message, data);
    this.name = "InternalServerError";
  }
}
globalThis.ApiError = ApiError;
globalThis.BadRequestError = BadRequestError;
globalThis.NotFoundError = NotFoundError;
globalThis.ForbiddenError = ForbiddenError;
globalThis.UnauthorizedError = UnauthorizedError;
globalThis.TooManyRequestsError = TooManyRequestsError;
globalThis.InternalServerError = InternalServerError;

function __pbFormatValue(v) {
  if (typeof v === "string") return v;
  if (v === undefined) return "undefined";
  if (v === null) return "null";
  if (v instanceof Error) return v.stack || (v.name + ": " + v.message);
  if (typeof v === "object") {
    try { return JSON.stringify(v); } catch (e) { return String(v); }
  }
  return String(v);
}
function __pbFormatArgs(args) {
  var parts = [];
  for (var i = 0; i < args.length; i++) {
    parts.push(__pbFormatValue(args[i]));
  }
  return parts.join(" ");
}
globalThis.console = {
  log: function() { __consoleLog("log", __pbFormatArgs(arguments)); },
  info: function() { __consoleLog("info", __pbFormatArgs(arguments)); },
  warn: function() { __consoleLog("warn", __pbFormatArgs(arguments)); },
  error: function() { __consoleLog("error", __pbFormatArgs(arguments)); },
  debug: function() { __consoleLog("debug", __pbFormatArgs(arguments)); }
};

globalThis.__pbParseQuery = function(raw) {
  var values = {};
  var dec = function(x) {
    try { return decodeURIComponent(x.replace(/\+/g, " ")); } catch (_) { return x; }
  };
  String(raw || "").split("&").forEach(function(pair) {
    if (!pair) return;
    var i = pair.indexOf("=");
    var k = dec(i < 0 ? pair : pair.slice(0, i));
    var v = i < 0 ? "" : dec(pair.slice(i + 1));
    (values[k] = values[k] || []).push(v);
  });
  return {
    get: function(k) { var a = values[String(k)]; return a && a.length ? a[0] : ""; },
    getAll: function(k) { return (values[String(k)] || []).slice(); },
    has: function(k) { return Object.prototype.hasOwnProperty.call(values, String(k)); },
    encode: function() {
      return Object.keys(values).sort().map(function(k) {
        return values[k].map(function(v) {
          return encodeURIComponent(k) + "=" + encodeURIComponent(v);
        }).join("&");
      }).join("&");
    }
  };
};

globalThis.__pbMakeRequest = function(e) {
  var path = e.__reqPath();
  var rawQuery = e.__reqRawQuery();
  var url = {
    scheme: "",
    host: "",
    path: path,
    rawQuery: rawQuery,
    toString: function() {
      var s = path;
      if (rawQuery) s += "?" + rawQuery;
      return s;
    },
    string: function() { return this.toString(); },
    // Go url.Values: get(k) ("" when missing), getAll(k), has(k), encode()
    query: function() { return __pbParseQuery(rawQuery); }
  };
  return {
    method: e.__reqMethod(),
    url: url,
    header: {
      get: function(name) { return e.__reqHeaderGet(String(name)); }
    },
    pathValue: function(name) { return e.__reqPathValue(String(name)); },
    formValue: function(name) { return e.__reqFormValue(String(name)); }
  };
};
"""

type
  JsvmState = ref object
    vm: JsVm
    closed: bool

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

# ---------------------------------------------------------------------------
# native globals

proc logJsError(app: App, context: string, err: ref JsError) =
  let text = errorText(err)
  if app != nil:
    try:
      app.logError(context, %*{
        "error": err.msg,
        "name": err.jsName,
        "stack": err.stack
      })
    except CatchableError:
      discard
    if app.config.isDev:
      stderr.writeLine("[coronet] " & context & ": " & text)
  else:
    stderr.writeLine("[coronet] " & context & ": " & text)

proc consoleLogProc(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let level = argString(vm, args, 0, "log")
  let msg = argString(vm, args, 1, "")
  let app = vm.app
  if app != nil:
    case level
    of "debug": app.logDebug(msg)
    of "warn": app.logWarn(msg)
    of "error": app.logError(msg)
    else: app.logInfo(msg)
    if app.config.isDev:
      stdout.writeLine(msg)
      stdout.flushFile()
  else:
    stdout.writeLine(msg)
    stdout.flushFile()
  qjs_undefined()

proc sleepProc(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ms = argInt(vm, args, 0, 0)
  if ms > 0:
    os.sleep(ms)
  qjs_undefined()

proc routerAddProc(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  if args.len < 3:
    raise newException(JsError, "routerAdd expects method, path and handler")
  let httpMethod = argString(vm, args, 0)
  let routePath = argString(vm, args, 1)
  let handler = argAt(args, 2)
  if httpMethod.len == 0 or routePath.len == 0:
    raise newException(JsError, "routerAdd method and path must be non-empty")
  if not isCallable(vm, handler):
    raise newException(JsError, "routerAdd handler must be a function")
  let app = vm.app
  if app.isNil:
    raise newException(JsError, "routerAdd requires an app")
  let handlerIdx = vm.holdValue(handler)
  let m = httpMethod.toUpperAscii
  let p = routePath
  let capturedVm = vm
  let action = proc (ev: RequestEvent) =
    if capturedVm.closed:
      raise newApiError(500, "Something went wrong while processing your request.", newJObject())
    let cls = capturedVm.classId("RequestEvent")
    let eObj = wrapRef(capturedVm, ev, cls)
    try:
      let reqObj = capturedVm.callGlobal("__pbMakeRequest", [eObj])
      try:
        capturedVm.setProperty(eObj, "request", reqObj)
      except CatchableError:
        jsFree(capturedVm, reqObj)
        raise
      let fn = capturedVm.heldValue(handlerIdx)
      let res = capturedVm.callFunction(fn, qjs_undefined(), [eObj])
      jsFree(capturedVm, res)
    except CatchableError as err:
      if err of ApiError:
        raise err
      elif err of JsError:
        logJsError(app, "JS route handler error", (ref JsError)(err))
        raise newApiError(400, "Something went wrong while processing your request.", newJObject())
      else:
        raise err
    finally:
      jsFree(capturedVm, eObj)
  discard app.router.route(m, p, action)
  qjs_undefined()

proc onBootstrapProc(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  if args.len < 1 or not isCallable(vm, argAt(args, 0)):
    raise newException(JsError, "onBootstrap expects a handler function")
  let app = vm.app
  if app.isNil:
    raise newException(JsError, "onBootstrap requires an app")
  let handlerIdx = vm.holdValue(argAt(args, 0))
  let capturedVm = vm
  discard app.onBootstrap.bindFn(proc (e: BootstrapEvent) =
    if capturedVm.closed: return
    let cls = capturedVm.classId("BootstrapEvent")
    let eObj = wrapRef(capturedVm, e, cls)
    try:
      let fn = capturedVm.heldValue(handlerIdx)
      let res = capturedVm.callFunction(fn, qjs_undefined(), [eObj])
      jsFree(capturedVm, res)
    except CatchableError as err:
      if err of JsError:
        logJsError(app, "JS onBootstrap error", (ref JsError)(err))
      raise err
    finally:
      jsFree(capturedVm, eObj))
  qjs_undefined()

# ---------------------------------------------------------------------------
# event classes

proc eventOf[T](vm: JsVm, thisVal: JSValue, className: string): T =
  let cls = vm.classId(className)
  result = getWrapped[T](vm, thisVal, cls)
  if result.isNil:
    raise newException(JsError, "invalid event receiver")

proc reqEventJson(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = eventOf[RequestEvent](vm, thisVal, "RequestEvent")
  let status = argInt(vm, args, 0, 0)
  let data = if args.len >= 2: vm.jsToJson(argAt(args, 1)) else: newJNull()
  ev.json(status, data)
  qjs_undefined()

proc reqEventString(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = eventOf[RequestEvent](vm, thisVal, "RequestEvent")
  let status = argInt(vm, args, 0, 200)
  let s = argString(vm, args, 1, "")
  ev.str(status, s)
  qjs_undefined()

proc reqEventHtml(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = eventOf[RequestEvent](vm, thisVal, "RequestEvent")
  let status = argInt(vm, args, 0, 200)
  let s = argString(vm, args, 1, "")
  ev.html(status, s)
  qjs_undefined()

proc reqEventNoContent(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = eventOf[RequestEvent](vm, thisVal, "RequestEvent")
  let status = argInt(vm, args, 0, 204)
  ev.noContent(status)
  qjs_undefined()

proc reqEventRedirect(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = eventOf[RequestEvent](vm, thisVal, "RequestEvent")
  let status = argInt(vm, args, 0, 302)
  let url = argString(vm, args, 1, "")
  ev.redirect(status, url)
  qjs_undefined()

proc reqEventNext(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = eventOf[RequestEvent](vm, thisVal, "RequestEvent")
  hookmod.next(ev)
  qjs_undefined()

proc reqEventMethod(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = eventOf[RequestEvent](vm, thisVal, "RequestEvent")
  vm.newString(if ev.request.isNil: "" else: ev.request.httpMethod)

proc reqEventScheme(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = eventOf[RequestEvent](vm, thisVal, "RequestEvent")
  vm.newString(if ev.request.isNil: "" else: ev.request.scheme)

proc reqEventHost(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = eventOf[RequestEvent](vm, thisVal, "RequestEvent")
  vm.newString(if ev.request.isNil: "" else: ev.request.host)

proc reqEventPath(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = eventOf[RequestEvent](vm, thisVal, "RequestEvent")
  vm.newString(if ev.request.isNil: "" else: ev.request.path)

proc reqEventRawQuery(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = eventOf[RequestEvent](vm, thisVal, "RequestEvent")
  vm.newString(if ev.request.isNil: "" else: ev.request.rawQuery)

proc reqEventHeaderGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = eventOf[RequestEvent](vm, thisVal, "RequestEvent")
  let name = argString(vm, args, 0, "")
  var value = ""
  if not ev.request.isNil and not ev.request.headers.isNil and name.len > 0:
    for k, v in ev.request.headers:
      if cmpIgnoreCase(k, name) == 0:
        value = $v
        break
  vm.newString(value)

proc reqEventPathValue(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = eventOf[RequestEvent](vm, thisVal, "RequestEvent")
  let name = argString(vm, args, 0, "")
  vm.newString(ev.pathParam(name))

proc reqEventFormValue(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = eventOf[RequestEvent](vm, thisVal, "RequestEvent")
  let name = argString(vm, args, 0, "")
  vm.newString(ev.queryParam(name))

proc bootstrapEventNext(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = eventOf[BootstrapEvent](vm, thisVal, "BootstrapEvent")
  hookmod.next(ev)
  qjs_undefined()

proc setupEvents(vm: JsVm) =
  if not vm.classIds.hasKey("RequestEvent"):
    let reqCls = registerWrapperClass[RequestEvent](vm, "RequestEvent")
    discard reqCls
  if not vm.classIds.hasKey("BootstrapEvent"):
    let bootCls = registerWrapperClass[BootstrapEvent](vm, "BootstrapEvent")
    discard bootCls
  let reqCls = vm.classId("RequestEvent")
  vm.setPrototypeMethod(reqCls, "json", reqEventJson, 2)
  vm.setPrototypeMethod(reqCls, "string", reqEventString, 2)
  vm.setPrototypeMethod(reqCls, "html", reqEventHtml, 2)
  vm.setPrototypeMethod(reqCls, "noContent", reqEventNoContent, 1)
  vm.setPrototypeMethod(reqCls, "redirect", reqEventRedirect, 2)
  vm.setPrototypeMethod(reqCls, "next", reqEventNext, 0)
  vm.setPrototypeMethod(reqCls, "__reqMethod", reqEventMethod, 0)
  vm.setPrototypeMethod(reqCls, "__reqScheme", reqEventScheme, 0)
  vm.setPrototypeMethod(reqCls, "__reqHost", reqEventHost, 0)
  vm.setPrototypeMethod(reqCls, "__reqPath", reqEventPath, 0)
  vm.setPrototypeMethod(reqCls, "__reqRawQuery", reqEventRawQuery, 0)
  vm.setPrototypeMethod(reqCls, "__reqHeaderGet", reqEventHeaderGet, 1)
  vm.setPrototypeMethod(reqCls, "__reqPathValue", reqEventPathValue, 1)
  vm.setPrototypeMethod(reqCls, "__reqFormValue", reqEventFormValue, 1)
  let bootCls = vm.classId("BootstrapEvent")
  vm.setPrototypeMethod(bootCls, "next", bootstrapEventNext, 0)

proc setupGlobals(vm: JsVm, hooksDir: string) =
  vm.setGlobal("__hooks", vm.newString(hooksDir))
  vm.defineFunction("__consoleLog", consoleLogProc, 2)
  vm.defineFunction("sleep", sleepProc, 1)
  let res = vm.evalString(Prelude, "<jsvm prelude>")
  jsFree(vm, res)
  jsvmModels.setupModels(vm)
  jsvmAppBinds.setupAppBinds(vm)
  jsvmHooksBinds.setupHooksBinds(vm)
  jsvmRouterBinds.setupRouterBinds(vm)
  setupUtilsBinds(vm)

# ---------------------------------------------------------------------------
# hook file loading

proc loadHooks(vm: JsVm, app: App, config: JsvmConfig) =
  var rx: Regex2
  try:
    rx = re2(config.hooksFilesPattern)
  except RegexError as e:
    raise newException(ValueError, "invalid hooksFilesPattern: " & e.msg)
  var files: seq[string]
  for kind, path in walkDir(config.hooksDir):
    if kind in {pcDir, pcLinkToDir}:
      continue
    let name = extractFilename(path)
    if name.contains(rx):
      files.add name
  files.sort()
  for name in files:
    if name.endsWith(".pb.ts"):
      if app != nil:
        app.logWarn("Skipping TypeScript hook file (only .pb.js is executed)",
                    %*{"file": name})
      else:
        stderr.writeLine("[coronet] skipping TypeScript hook file ", name)
      continue
    let path = config.hooksDir / name
    try:
      let res = vm.evalFile(path)
      jsFree(vm, res)
    except CatchableError as err:
      let msg = "failed to run hooks file " & name & ": " & err.msg
      var stack = ""
      if err of JsError:
        stack = (ref JsError)(err).stack
        logJsError(app, "JS hooks load error", (ref JsError)(err))
      elif app != nil:
        try:
          app.logError(msg, %*{"error": err.msg})
        except CatchableError:
          discard
      stderr.writeLine("[coronet] " & msg)
      if stack.len > 0:
        stderr.writeLine(stack)
      let wrapped = newException(JsError, msg)
      wrapped.stack = stack
      raise wrapped

proc registerJsvm*(app: App, config = defaultJsvmConfig()) =
  ## Registers the JS hooks plugin on `app`. Does nothing when the hooks
  ## directory does not exist (no QuickJS runtime is created).
  if app.isNil:
    raise newException(ValueError, "registerJsvm requires an app")
  var cfg = config
  if cfg.hooksDir.len == 0:
    cfg.hooksDir = parentDir(absolutePath(app.config.dataDir)) / "pb_hooks"
  else:
    cfg.hooksDir = absolutePath(cfg.hooksDir)
  if cfg.hooksFilesPattern.len == 0:
    cfg.hooksFilesPattern = DefaultJsvmHooksFilesPattern
  if not dirExists(cfg.hooksDir):
    return

  # Editor types for hook files, like PocketBase's pb_data/types.d.ts.
  try:
    writeTypesDts(app.config.dataDir)
  except CatchableError as err:
    app.logWarn("could not write types.d.ts", %*{"error": err.msg})

  let vm = newJsVm(app, cfg)
  let state = JsvmState(vm: vm, closed: false)
  discard app.onTerminate.bindFn(proc (e: TerminateEvent) =
    try:
      e.next()
    finally:
      if not state.closed:
        state.closed = true
        close(state.vm))

  try:
    setupGlobals(vm, cfg.hooksDir)
    loadHooks(vm, app, cfg)
  except CatchableError:
    if not state.closed:
      state.closed = true
      close(vm)
    raise
