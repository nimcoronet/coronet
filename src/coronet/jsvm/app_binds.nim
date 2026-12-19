## `$app` bindings for the PocketBase-compatible JS hooks API (B1 subset).

import std/json
import ./vm, ./models
import ../core/types
import ../core/records as coreRecords
import ../core/collections as coreCollections
import ../core/collections_db as coreCollectionsDb
import ../core/resolver as coreResolver
import ../core/tokens as coreTokens
import ../core/logs as coreLogs

export vm, models

proc resolveCollectionArg*(vm: JsVm, v: JSValue): Collection =
  if jsIsObject(v):
    let c = unwrapCollection(vm, v)
    if not c.isNil: return c
    raise newException(JsError,
      "unknown collection identifier - must be collection model, id or name")
  if jsIsString(v):
    let s = vm.jsToString(v)
    let app = vm.app
    if app != nil:
      result = coreCollectionsDb.findCollection(app, s)
    if result.isNil:
      raise makeGoNoRows()
    return result
  raise newException(JsError,
    "unknown collection identifier - must be collection model, id or name")

proc isJsArray(v: JSValue): bool {.inline.} = jsIsArray(v)

proc jsArrayLen(vm: JsVm, arr: JSValue): int =
  let lv = vm.getProperty(arr, "length")
  defer: jsFree(vm, lv)
  if jsIsUndefined(lv) or jsIsNull(lv): return 0
  let n = vm.jsToInt32(lv)
  if n < 0: 0 else: int(n)

proc jsArrayElem(vm: JsVm, arr: JSValue, i: int): JSValue =
  result = JS_GetPropertyUint32(vm.ctx, arr, uint32(i))
  if jsIsException(result):
    let exc = JS_GetException(vm.ctx)
    jsFree(vm, exc)
    raise newException(JsError, "failed to read JS array element")

proc arrayStrings(vm: JsVm, v: JSValue): seq[string] =
  result = @[]
  if not isJsArray(v): return
  let n = jsArrayLen(vm, v)
  for i in 0 ..< n:
    let item = jsArrayElem(vm, v, i)
    try:
      if not jsIsUndefined(item) and not jsIsNull(item):
        result.add vm.jsToString(item)
    finally:
      jsFree(vm, item)

proc paramsArg(vm: JsVm, args: seq[JSValue], i: int): JsonNode =
  let v = argAt(args, i)
  if jsIsUndefined(v) or jsIsNull(v): return nil
  result = vm.jsToJson(v)
  if result.kind != JObject: return nil

proc appFindRecordById(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
  let app = vm.app
  let c = resolveCollectionArg(vm, argAt(args, 0))
  let id = argString(vm, args, 1)
  let r = coreRecords.findRecordById(app, c.id, id)
  if r.isNil: raise makeGoNoRows()
  wrapRecord(vm, r)

proc appFindRecordsByIds(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
  let app = vm.app
  let c = resolveCollectionArg(vm, argAt(args, 0))
  let ids = arrayStrings(vm, argAt(args, 1))
  let recs = coreRecords.findRecordsByIds(app, c.id, ids)
  recordsToJs(vm, recs)

proc appFindFirstRecordByData(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
  let app = vm.app
  let c = resolveCollectionArg(vm, argAt(args, 0))
  let key = argString(vm, args, 1)
  if c.getField(key).isNil:
    raise newException(JsError, "invalid or missing field " & key)
  let v = argAt(args, 2)
  let node = if jsIsUndefined(v) or jsIsNull(v): newJNull() else: vm.jsToJson(v)
  let r = coreRecords.findFirstRecordByData(app, c.id, key, node)
  if r.isNil: raise makeGoNoRows()
  wrapRecord(vm, r)

proc appFindFirstRecordByFilter(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
  let app = vm.app
  let c = resolveCollectionArg(vm, argAt(args, 0))
  let filter = argString(vm, args, 1)
  let params = paramsArg(vm, args, 2)
  var r: Record
  try:
    r = coreResolver.findFirstRecordByFilter(app, c, filter, params)
  except ValueError as e:
    raise newException(JsError, e.msg)
  if r.isNil: raise makeGoNoRows()
  wrapRecord(vm, r)

proc appFindRecordsByFilter(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
  let app = vm.app
  let c = resolveCollectionArg(vm, argAt(args, 0))
  let filter = argString(vm, args, 1)
  let sort = argString(vm, args, 2)
  let limit = argInt(vm, args, 3, 0)
  let offset = argInt(vm, args, 4, 0)
  let params = paramsArg(vm, args, 5)
  var recs: seq[Record]
  try:
    recs = coreResolver.findRecordsByFilter(app, c, filter, sort, limit, offset, params)
  except ValueError as e:
    raise newException(JsError, e.msg)
  recordsToJs(vm, recs)

proc appCountRecords(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
  let app = vm.app
  let c = resolveCollectionArg(vm, argAt(args, 0))
  var filter = ""
  var params: JsonNode = nil
  if args.len >= 2:
    let a1 = args[1]
    if jsIsString(a1):
      filter = vm.jsToString(a1)
      params = paramsArg(vm, args, 2)
    elif jsIsObject(a1):
      params = paramsArg(vm, args, 1)
  var recs: seq[Record]
  try:
    recs = coreResolver.findRecordsByFilter(app, c, filter, "", 0, 0, params)
  except ValueError as e:
    raise newException(JsError, e.msg)
  vm.newInt(int64(recs.len))

proc appFindAuthRecordByEmail(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
  let app = vm.app
  let c = resolveCollectionArg(vm, argAt(args, 0))
  if not c.isAuth:
    raise newException(JsError, "\"" & c.name & "\" is not an auth collection")
  let email = argString(vm, args, 1)
  let r = coreRecords.findAuthRecordByEmail(app, c.id, email)
  if r.isNil: raise makeGoNoRows()
  wrapRecord(vm, r)

proc appFindAuthRecordByToken(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
  let app = vm.app
  let token = argString(vm, args, 0)
  if token.len == 0:
    raise newException(JsError, "missing token")
  var types: seq[string] = @[]
  for i in 1 ..< args.len:
    types.add argString(vm, args, i)
  var r: Record = nil
  if types.len == 0:
    r = coreTokens.findRecordByToken(app, token)
  else:
    r = coreTokens.findRecordByToken(app, token, types)
  if r.isNil:
    raise newException(JsError, "invalid token")
  wrapRecord(vm, r)

proc appFindCollectionByNameOrId(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
  let app = vm.app
  let a0 = argAt(args, 0)
  if jsIsObject(a0):
    let c = unwrapCollection(vm, a0)
    if not c.isNil: return wrapCollection(vm, c)
  if not jsIsString(a0) and not jsIsObject(a0):
    return jsNull()
  let name = vm.jsToString(a0)
  let c = if app == nil: nil else: coreCollectionsDb.findCollection(app, name)
  if c.isNil: raise makeGoNoRows()
  wrapCollection(vm, c)

proc appSave(vm: JsVm, tv: JSValue, args: seq[JSValue], validate: bool): JSValue =
  let app = vm.app
  let v = argAt(args, 0)
  if not jsIsObject(v):
    raise newException(JsError, "unsupported model type")
  let rec = unwrapRecord(vm, v)
  if not rec.isNil:
    coreRecords.saveRecord(app, rec, validate = validate)
    return qjs_undefined()
  let col = unwrapCollection(vm, v)
  if not col.isNil:
    syncCollectionFromJs(vm, v)
    coreCollectionsDb.saveCollection(app, col)
    return qjs_undefined()
  raise newException(JsError, "unsupported model type")

proc appSaveProc(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
  appSave(vm, tv, args, true)

proc appSaveNoValidateProc(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
  appSave(vm, tv, args, false)

proc appDelete(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
  let app = vm.app
  let v = argAt(args, 0)
  if not jsIsObject(v):
    raise newException(JsError, "unsupported model type")
  let rec = unwrapRecord(vm, v)
  if not rec.isNil:
    coreRecords.deleteRecord(app, rec)
    return qjs_undefined()
  let col = unwrapCollection(vm, v)
  if not col.isNil:
    coreCollectionsDb.deleteCollection(app, col)
    return qjs_undefined()
  raise newException(JsError, "unsupported model type")

proc appSettings(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
  let app = vm.app
  if app == nil or app.settings.isNil: return vm.newObject()
  vm.jsonToJs(app.settings)

proc logWithArgs(vm: JsVm, app: App, args: seq[JSValue],
                 level: string): JSValue =
  var msg = ""
  if args.len >= 1:
    msg = argString(vm, args, 0)
  var data = newJObject()
  var i = 1
  while i + 1 < args.len:
    let k = if jsIsUndefined(args[i]) or jsIsNull(args[i]): "" else: vm.jsToString(args[i])
    let v = if jsIsUndefined(args[i + 1]): newJNull() else: vm.jsToJson(args[i + 1])
    if k.len > 0: data[k] = v
    i += 2
  if i < args.len:
    data["!BADKEY"] = if jsIsUndefined(args[i]): newJNull() else: vm.jsToJson(args[i])
  if app != nil:
    case level
    of "debug": coreLogs.logDebug(app, msg, data)
    of "warn": coreLogs.logWarn(app, msg, data)
    of "error": coreLogs.logError(app, msg, data)
    else: coreLogs.logInfo(app, msg, data)
  qjs_undefined()

proc makeLoggerMethod(app: App, lvl: string): JsNativeFn =
  result = proc (vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
    logWithArgs(vm, app, args, lvl)

proc makeLoggerObj(vm: JsVm, app: App): JSValue =
  result = vm.newObject()
  for level in ["debug", "info", "warn", "error"]:
    vm.defineMethod(result, level, makeLoggerMethod(app, level), 1)

proc appLogger(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
  makeLoggerObj(vm, vm.app)

proc appIsDev(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
  let app = vm.app
  vm.newBool(app != nil and app.config.isDev)

proc appDataDir(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
  let app = vm.app
  vm.newString(if app == nil: "" else: app.config.dataDir)

proc appIsBootstrapped(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
  let app = vm.app
  vm.newBool(app != nil and app.bootstrapped)

proc appCountRecordsPub(vm: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
  appCountRecords(vm, tv, args)

proc setupAppBinds*(vm: JsVm) =
  let obj = vm.newObject()
  vm.defineMethod(obj, "findRecordById", appFindRecordById, 2)
  vm.defineMethod(obj, "findRecordsByIds", appFindRecordsByIds, 2)
  vm.defineMethod(obj, "findFirstRecordByData", appFindFirstRecordByData, 3)
  vm.defineMethod(obj, "findFirstRecordByFilter", appFindFirstRecordByFilter, 2)
  vm.defineMethod(obj, "findRecordsByFilter", appFindRecordsByFilter, 5)
  vm.defineMethod(obj, "countRecords", appCountRecordsPub, 1)
  vm.defineMethod(obj, "findAuthRecordByEmail", appFindAuthRecordByEmail, 2)
  vm.defineMethod(obj, "findAuthRecordByToken", appFindAuthRecordByToken, 1)
  vm.defineMethod(obj, "findCollectionByNameOrId",
                  appFindCollectionByNameOrId, 1)
  vm.defineMethod(obj, "save", appSaveProc, 1)
  vm.defineMethod(obj, "saveNoValidate", appSaveNoValidateProc, 1)
  vm.defineMethod(obj, "delete", appDelete, 1)
  vm.defineMethod(obj, "settings", appSettings, 0)
  vm.defineMethod(obj, "logger", appLogger, 0)
  vm.defineMethod(obj, "isDev", appIsDev, 0)
  vm.defineMethod(obj, "dataDir", appDataDir, 0)
  vm.defineMethod(obj, "isBootstrapped", appIsBootstrapped, 0)
  vm.setGlobal("$app", obj)
