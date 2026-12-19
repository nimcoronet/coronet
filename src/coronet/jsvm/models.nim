## JS wrappers for PocketBase core objects (Record, Collection), events and
## request-event helpers. Phase B1: models + event classes.

import std/[json, tables, strutils, options, math]
import ./vm, ./quickjs
import ../core/types as coreTypes
import ../core/records as coreRecords
import ../core/collections as coreCollections
import ../core/collections_db as coreCollectionsDb
import ../core/fields as coreFields
import ../core/expand as coreExpand
import ../core/request
import ../core/app as coreApp
import ../core/logs as coreLogs
import ../apis/helpers as apiHelpers
import ../tools/[datetime, router, hook]

export vm, quickjs

# ---------------------------------------------------------------------------
# small argument helpers

proc argAt*(args: seq[JSValue], i: int): JSValue {.inline.} =
  if i < args.len: args[i] else: qjs_undefined()

proc isCallable*(vm: JsVm, v: JSValue): bool =
  jsIsObject(v) and jsIsFunction(vm.ctx, v)

proc argString*(vm: JsVm, args: seq[JSValue], i: int,
                default = ""): string =
  let v = argAt(args, i)
  if jsIsUndefined(v) or jsIsNull(v):
    return default
  vm.jsToString(v)

proc argInt*(vm: JsVm, args: seq[JSValue], i: int, default = 0): int =
  let v = argAt(args, i)
  if jsIsUndefined(v) or jsIsNull(v):
    return default
  int(vm.jsToInt32(v))

proc argBool*(vm: JsVm, args: seq[JSValue], i: int, default = false): bool =
  let v = argAt(args, i)
  if jsIsUndefined(v) or jsIsNull(v):
    return default
  vm.jsToBool(v)

proc logJsError*(app: App, context: string, err: ref JsError) =
  ## Logs a JS error with its stack (and prints it in dev mode).
  if err.isNil: return
  let text = errorText(err)
  if app != nil:
    try:
      coreLogs.logError(app, context, %*{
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

proc makeGoNoRows*(): ref JsError =
  newJsGoError("sql: no rows in result set")

# forward declarations
proc wrapRecord*(vm: JsVm, r: Record): JSValue
proc wrapRecordOrNull*(vm: JsVm, r: Record): JSValue
proc wrapCollection*(vm: JsVm, c: Collection): JSValue
proc wrapCollectionOrNull*(vm: JsVm, c: Collection): JSValue
proc unwrapRecord*(vm: JsVm, v: JSValue): Record
proc unwrapCollection*(vm: JsVm, v: JSValue): Collection
proc getRequestEvent*(vm: JsVm, v: JSValue): RequestEvent
proc syncEventFromJs*(vm: JsVm, obj: JSValue)
proc syncCollectionFromJs*(vm: JsVm, obj: JSValue)
proc makeRequestInfoObj(vm: JsVm, info: RequestInfo): JSValue
proc wrapEvent*(vm: JsVm, ev: HookEvent, className: string): JSValue

# ---------------------------------------------------------------------------
# low-level JS helpers

proc jsDup(vm: JsVm, v: JSValue): JSValue {.inline.} =
  JS_DupValue(vm.ctx, v)

proc hiddenName(field: string): string = "__pbc_" & field

proc hasHidden(vm: JsVm, obj: JSValue, hidden: string): bool =
  let v = vm.getProperty(obj, hidden)
  result = not jsIsUndefined(v)
  jsFree(vm, v)

proc getHidden(vm: JsVm, obj: JSValue, hidden: string): JSValue =
  vm.getProperty(obj, hidden)

proc setHidden(vm: JsVm, obj: JSValue, hidden: string, v: JSValue) =
  ## Stores a copy of `v` (owned) into the hidden cache property.
  vm.setProperty(obj, hidden, v)

proc hiddenJsonGet(vm: JsVm, thisVal: JSValue, hidden: string,
                   node: JsonNode): JSValue =
  let cached = vm.getProperty(thisVal, hidden)
  if not jsIsUndefined(cached):
    return cached
  jsFree(vm, cached)
  let v = vm.jsonToJs(node)
  let ret = jsDup(vm, v)
  vm.setProperty(thisVal, hidden, v)
  ret

proc hiddenJsonSet(vm: JsVm, thisVal: JSValue, hidden: string,
                   value: JSValue, target: var JsonNode) =
  target = vm.jsToJson(value)
  vm.setProperty(thisVal, hidden, jsDup(vm, value))

proc hiddenJsonSync(vm: JsVm, thisVal: JSValue, hidden: string,
                    target: var JsonNode) =
  if not hasHidden(vm, thisVal, hidden): return
  let v = getHidden(vm, thisVal, hidden)
  try:
    target = vm.jsToJson(v)
  finally:
    jsFree(vm, v)

proc jsArrayGet(vm: JsVm, arr: JSValue, i: int): JSValue =
  result = JS_GetPropertyUint32(vm.ctx, arr, uint32(i))
  if jsIsException(result):
    let exc = JS_GetException(vm.ctx)
    jsFree(vm, exc)
    raise newException(JsError, "failed to read JS array element")

proc jsArrayLen(vm: JsVm, arr: JSValue): int =
  let lv = vm.getProperty(arr, "length")
  defer: jsFree(vm, lv)
  if jsIsUndefined(lv) or jsIsNull(lv): return 0
  let n = vm.jsToInt32(lv)
  if n < 0: 0 else: int(n)

proc stringsToJs*(vm: JsVm, values: openArray[string]): JSValue =
  result = vm.newArray()
  for i, s in values:
    let sv = vm.newString(s)
    if JS_SetPropertyUint32(vm.ctx, result, uint32(i), sv) < 0:
      raise newException(JsError, "failed to build JS array")

proc recordsToJs*(vm: JsVm, recs: seq[Record]): JSValue =
  result = vm.newArray()
  for i, r in recs:
    let rv = wrapRecordOrNull(vm, r)
    if JS_SetPropertyUint32(vm.ctx, result, uint32(i), rv) < 0:
      raise newException(JsError, "failed to build JS array")

proc collectionsToJs*(vm: JsVm, cols: seq[Collection]): JSValue =
  result = vm.newArray()
  for i, c in cols:
    let cv = wrapCollectionOrNull(vm, c)
    if JS_SetPropertyUint32(vm.ctx, result, uint32(i), cv) < 0:
      raise newException(JsError, "failed to build JS array")

proc unwrapRecordArray(vm: JsVm, arr: JSValue): seq[Record] =
  result = @[]
  if not jsIsObject(arr) or not jsIsArray(arr): return
  let n = jsArrayLen(vm, arr)
  for i in 0 ..< n:
    let item = jsArrayGet(vm, arr, i)
    try:
      let r = unwrapRecord(vm, item)
      if not r.isNil: result.add r
    except CatchableError:
      discard
    finally:
      jsFree(vm, item)

proc unwrapCollectionArray(vm: JsVm, arr: JSValue): seq[Collection] =
  result = @[]
  if not jsIsObject(arr) or not jsIsArray(arr): return
  let n = jsArrayLen(vm, arr)
  for i in 0 ..< n:
    let item = jsArrayGet(vm, arr, i)
    try:
      let c = unwrapCollection(vm, item)
      if not c.isNil: result.add c
    except CatchableError:
      discard
    finally:
      jsFree(vm, item)

proc unwrapStringArray(vm: JsVm, arr: JSValue): seq[string] =
  result = @[]
  if not jsIsObject(arr) or not jsIsArray(arr): return
  let n = jsArrayLen(vm, arr)
  for i in 0 ..< n:
    let item = jsArrayGet(vm, arr, i)
    try:
      if not jsIsUndefined(item) and not jsIsNull(item):
        result.add vm.jsToString(item)
    finally:
      jsFree(vm, item)

proc jsStringArraySet(strings: seq[string]): JsonNode =
  result = newJArray()
  for s in strings: result.add newJString(s)

proc hiddenStringsGet(vm: JsVm, thisVal: JSValue, hidden: string,
                      values: seq[string]): JSValue =
  let cached = vm.getProperty(thisVal, hidden)
  if not jsIsUndefined(cached):
    return cached
  jsFree(vm, cached)
  let v = stringsToJs(vm, values)
  let ret = jsDup(vm, v)
  vm.setProperty(thisVal, hidden, v)
  ret

proc hiddenStringsSet(vm: JsVm, thisVal: JSValue, hidden: string,
                      value: JSValue, target: var seq[string]) =
  target = unwrapStringArray(vm, value)
  vm.setProperty(thisVal, hidden, jsDup(vm, value))

proc hiddenStringsSync(vm: JsVm, thisVal: JSValue, hidden: string,
                       target: var seq[string]) =
  if not hasHidden(vm, thisVal, hidden): return
  let v = getHidden(vm, thisVal, hidden)
  try:
    target = unwrapStringArray(vm, v)
  finally:
    jsFree(vm, v)

proc hiddenRecordsGet(vm: JsVm, thisVal: JSValue, hidden: string,
                      recs: seq[Record]): JSValue =
  let cached = vm.getProperty(thisVal, hidden)
  if not jsIsUndefined(cached):
    return cached
  jsFree(vm, cached)
  let v = recordsToJs(vm, recs)
  let ret = jsDup(vm, v)
  vm.setProperty(thisVal, hidden, v)
  ret

proc hiddenRecordsSet(vm: JsVm, thisVal: JSValue, hidden: string,
                      value: JSValue, target: var seq[Record]) =
  target = unwrapRecordArray(vm, value)
  vm.setProperty(thisVal, hidden, jsDup(vm, value))

proc hiddenRecordsSync(vm: JsVm, thisVal: JSValue, hidden: string,
                       target: var seq[Record]) =
  if not hasHidden(vm, thisVal, hidden): return
  let v = getHidden(vm, thisVal, hidden)
  try:
    target = unwrapRecordArray(vm, v)
  finally:
    jsFree(vm, v)

proc hiddenCollectionsGet(vm: JsVm, thisVal: JSValue, hidden: string,
                          cols: seq[Collection]): JSValue =
  let cached = vm.getProperty(thisVal, hidden)
  if not jsIsUndefined(cached):
    return cached
  jsFree(vm, cached)
  let v = collectionsToJs(vm, cols)
  let ret = jsDup(vm, v)
  vm.setProperty(thisVal, hidden, v)
  ret

proc hiddenCollectionsSync(vm: JsVm, thisVal: JSValue, hidden: string,
                           target: var seq[Collection]) =
  if not hasHidden(vm, thisVal, hidden): return
  let v = getHidden(vm, thisVal, hidden)
  try:
    target = unwrapCollectionArray(vm, v)
  finally:
    jsFree(vm, v)

# ---------------------------------------------------------------------------
# plain object helpers (Mailer messages, request info, logger args...)

proc addrToJs(vm: JsVm, name, address: string): JSValue =
  result = vm.newObject()
  vm.setProperty(result, "name", vm.newString(name))
  vm.setProperty(result, "address", vm.newString(address))

proc addrListToJs(vm: JsVm, list: seq[(string, string)]): JSValue =
  result = vm.newArray()
  for i, (name, address) in list:
    let o = addrToJs(vm, name, address)
    if JS_SetPropertyUint32(vm.ctx, result, uint32(i), o) < 0:
      raise newException(JsError, "failed to build address array")

proc parseAddrList(vm: JsVm, v: JSValue): seq[(string, string)] =
  result = @[]
  if jsIsUndefined(v) or jsIsNull(v): return
  if jsIsObject(v) and jsIsArray(v):
    let n = jsArrayLen(vm, v)
    for i in 0 ..< n:
      let item = jsArrayGet(vm, v, i)
      try:
        if jsIsObject(item):
          let nv = vm.getProperty(item, "name")
          let av = vm.getProperty(item, "address")
          let name = if jsIsUndefined(nv) or jsIsNull(nv): "" else: vm.jsToString(nv)
          let address = if jsIsUndefined(av) or jsIsNull(av): "" else: vm.jsToString(av)
          jsFree(vm, nv); jsFree(vm, av)
          result.add((name, address))
        elif not jsIsUndefined(item) and not jsIsNull(item):
          result.add(("", vm.jsToString(item)))
      finally:
        jsFree(vm, item)
  elif jsIsObject(v):
    let nv = vm.getProperty(v, "name")
    let av = vm.getProperty(v, "address")
    let name = if jsIsUndefined(nv) or jsIsNull(nv): "" else: vm.jsToString(nv)
    let address = if jsIsUndefined(av) or jsIsNull(av): "" else: vm.jsToString(av)
    jsFree(vm, nv); jsFree(vm, av)
    result.add((name, address))
  else:
    result.add(("", vm.jsToString(v)))

proc mailMessageToJs(vm: JsVm, msg: MailMessage): JSValue =
  result = vm.newObject()
  vm.setProperty(result, "from", addrToJs(vm, msg.fromName, msg.fromAddress))
  vm.setProperty(result, "to", addrListToJs(vm, msg.to))
  vm.setProperty(result, "cc", addrListToJs(vm, msg.cc))
  vm.setProperty(result, "bcc", addrListToJs(vm, msg.bcc))
  vm.setProperty(result, "subject", vm.newString(msg.subject))
  vm.setProperty(result, "html", vm.newString(msg.html))
  vm.setProperty(result, "text", vm.newString(msg.text))
  var headers = vm.newObject()
  for (k, v) in msg.headers:
    vm.setProperty(headers, k, vm.newString(v))
  vm.setProperty(result, "headers", headers)
  # attachments exposed as a simple map of filename -> empty object is not
  # very useful; expose names array for now.
  var atts = vm.newArray()
  for i, a in msg.attachments:
    let o = vm.newObject()
    vm.setProperty(o, "filename", vm.newString(a.filename))
    vm.setProperty(o, "contentType", vm.newString(a.contentType))
    vm.setProperty(o, "content", vm.newString(a.content))
    if JS_SetPropertyUint32(vm.ctx, atts, uint32(i), o) < 0:
      raise newException(JsError, "failed to build attachments")
  vm.setProperty(result, "attachments", atts)

proc updateMailMessageFromJs(vm: JsVm, obj: JSValue, msg: var MailMessage) =
  if not jsIsObject(obj): return
  var v = vm.getProperty(obj, "from")
  if not jsIsUndefined(v) and not jsIsNull(v):
    let addrs = parseAddrList(vm, v)
    if addrs.len > 0:
      msg.fromName = addrs[0][0]
      msg.fromAddress = addrs[0][1]
  jsFree(vm, v)
  v = vm.getProperty(obj, "to")
  if not jsIsUndefined(v): msg.to = parseAddrList(vm, v)
  jsFree(vm, v)
  v = vm.getProperty(obj, "cc")
  if not jsIsUndefined(v): msg.cc = parseAddrList(vm, v)
  jsFree(vm, v)
  v = vm.getProperty(obj, "bcc")
  if not jsIsUndefined(v): msg.bcc = parseAddrList(vm, v)
  jsFree(vm, v)
  v = vm.getProperty(obj, "subject")
  if not jsIsUndefined(v): msg.subject = if jsIsNull(v): "" else: vm.jsToString(v)
  jsFree(vm, v)
  v = vm.getProperty(obj, "html")
  if not jsIsUndefined(v): msg.html = if jsIsNull(v): "" else: vm.jsToString(v)
  jsFree(vm, v)
  v = vm.getProperty(obj, "text")
  if not jsIsUndefined(v): msg.text = if jsIsNull(v): "" else: vm.jsToString(v)
  jsFree(vm, v)
  v = vm.getProperty(obj, "headers")
  if jsIsObject(v) and not jsIsNull(v):
    try:
      let node = vm.jsToJson(v)
      if node.kind == JObject:
        var hs: seq[(string, string)] = @[]
        for k, hv in node:
          if hv.kind == JString: hs.add((k, hv.str))
          else: hs.add((k, $hv))
        msg.headers = hs
    except CatchableError:
      discard
  jsFree(vm, v)

# ---------------------------------------------------------------------------
# Record wrapper

proc requireRecord(vm: JsVm, v: JSValue): Record =
  let r = unwrapRecord(vm, v)
  if r.isNil:
    raise newException(JsError, "invalid Record receiver")
  r

proc recordOriginal(r: Record): Record =
  if r.isNil or r.collection.isNil:
    return nil
  result = coreRecords.newRecord(r.collection)
  if r.original != nil and r.original.kind == JObject:
    for k, v in r.original:
      result.data[k] = v.copy()
    result.original = r.original.copy()
    let idv = result.data.getOrDefault("id")
    if not idv.isNil and idv.kind == JString and idv.str.len > 0:
      result.isNew = false

proc recordFromExpandJson(app: App, fallback: Collection,
                          relField: string, node: JsonNode): Record =
  if node.isNil or node.kind != JObject: return nil
  var coll: Collection = nil
  if node.hasKey("collectionId") and node["collectionId"].kind == JString:
    if app != nil:
      coll = coreCollectionsDb.findCollection(app, node["collectionId"].str)
  if coll.isNil and not fallback.isNil:
    let f = coreCollections.getField(fallback, relField)
    if f != nil and f of RelationField:
      let rf = RelationField(f)
      if app != nil and rf.collectionId.len > 0:
        coll = coreCollectionsDb.findCollection(app, rf.collectionId)
    if coll.isNil:
      coll = fallback
  result = Record(collection: coll, data: newJObject(), isNew: false)
  for k, v in node:
    if k in ["collectionId", "collectionName"]: continue
    if k == "expand":
      if v.kind == JObject: result.expand = v.copy()
      continue
    result.data[k] = v.copy()
  result.original = result.data.copy()

proc recGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  vm.jsonToJs(coreRecords.get(r, argString(vm, args, 0)))

proc recGetRaw(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  vm.jsonToJs(coreRecords.get(r, argString(vm, args, 0)))

proc recSet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  let key = argString(vm, args, 0)
  let val = if args.len >= 2: vm.jsToJson(args[1]) else: newJNull()
  coreRecords.set(r, key, val)
  qjs_undefined()

proc recSetRaw(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  let key = argString(vm, args, 0)
  let val = if args.len >= 2: vm.jsToJson(args[1]) else: newJNull()
  if r.data.isNil or r.data.kind != JObject: r.data = newJObject()
  r.data[key] = val
  qjs_undefined()

proc recLoad(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  let v = argAt(args, 0)
  if not jsIsUndefined(v) and not jsIsNull(v):
    let node = vm.jsToJson(v)
    if node.kind == JObject:
      for k, val in node:
        coreRecords.set(r, k, val.copy())
  qjs_undefined()

proc recGetString(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  vm.newString(coreRecords.getString(r, argString(vm, args, 0)))

proc recGetInt(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  vm.newInt(int64(coreRecords.getInt(r, argString(vm, args, 0))))

proc recGetFloat(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  vm.newFloat(coreRecords.getFloat(r, argString(vm, args, 0)))

proc recGetBool(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  vm.newBool(coreRecords.getBool(r, argString(vm, args, 0)))

proc recGetStringSlice(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  stringsToJs(vm, coreRecords.getStrings(r, argString(vm, args, 0)))

proc recGetDateTime(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  let raw = coreRecords.getString(r, argString(vm, args, 0))
  if raw.len == 0:
    return vm.newString("")
  try:
    let d = parsePbDate(raw)
    if d.isSet:
      return vm.newString(($d).replace(" ", "T"))
  except CatchableError:
    discard
  vm.newString(raw)

proc recGetRawOrGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  recGet(vm, thisVal, args)

proc recSetEmail(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  coreRecords.set(r, FieldNameEmail, newJString(argString(vm, args, 0)))
  qjs_undefined()

proc recEmail(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  vm.newString(r.email())

proc recVerified(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  vm.newBool(r.verified())

proc recSetVerified(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  coreRecords.set(r, FieldNameVerified, newJBool(argBool(vm, args, 0)))
  qjs_undefined()

proc recSetPassword(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  coreRecords.setPassword(r, argString(vm, args, 0))
  qjs_undefined()

proc recValidatePassword(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  vm.newBool(coreRecords.validatePassword(r, argString(vm, args, 0)))

proc recTokenKey(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  vm.newString(r.tokenKey())

proc recSetTokenKey(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  coreRecords.set(r, FieldNameTokenKey, newJString(argString(vm, args, 0)))
  qjs_undefined()

proc recRefreshTokenKey(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  coreRecords.refreshTokenKey(r)
  qjs_undefined()

proc recCollection(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  wrapCollectionOrNull(vm, r.collection)

proc recIsNew(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  vm.newBool(r.isNew)

proc recIsSuperuser(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  vm.newBool(isSuperuser(r))

proc recTableName(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  vm.newString(if r.collection.isNil: "" else: r.collection.name)

proc recPublicExport(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  vm.jsonToJs(coreRecords.recordToJson(r, false))

proc recToJSON(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  vm.jsonToJs(coreRecords.recordToJson(r, false))

proc recOriginal(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  wrapRecordOrNull(vm, recordOriginal(r))

proc recExpandedOne(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  let rel = argString(vm, args, 0)
  if r.expand == nil or r.expand.kind != JObject: return jsNull()
  let v = r.expand.getOrDefault(rel)
  if v.isNil or v.kind == JNull: return jsNull()
  let node = if v.kind == JArray: (if v.len > 0: v[0] else: nil) else: v
  wrapRecordOrNull(vm, recordFromExpandJson(vm.app, r.collection, rel, node))

proc recExpandedAll(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  let rel = argString(vm, args, 0)
  result = vm.newArray()
  if r.expand == nil or r.expand.kind != JObject: return
  let v = r.expand.getOrDefault(rel)
  if v.isNil or v.kind == JNull: return
  if v.kind == JArray:
    for i, item in v.elems:
      let rec = recordFromExpandJson(vm.app, r.collection, rel, item)
      if rec.isNil: continue
      if JS_SetPropertyUint32(vm.ctx, result, uint32(i), wrapRecord(vm, rec)) < 0:
        raise newException(JsError, "failed to build record array")
  else:
    let rec = recordFromExpandJson(vm.app, r.collection, rel, v)
    if not rec.isNil:
      if JS_SetPropertyUint32(vm.ctx, result, 0, wrapRecord(vm, rec)) < 0:
        raise newException(JsError, "failed to build record array")

proc recExpand(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  if r.expand != nil: vm.jsonToJs(r.expand) else: vm.newObject()

proc recSetExpand(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  if args.len == 0 or jsIsUndefined(args[0]) or jsIsNull(args[0]):
    r.expand = nil
  else:
    let n = vm.jsToJson(args[0])
    if n.kind == JObject: r.expand = n else: r.expand = nil
  qjs_undefined()

proc recIdGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  vm.newString(r.id)

proc recIdSet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  coreRecords.set(r, "id", newJString(argString(vm, args, 0)))
  qjs_undefined()

proc recWithCustomData(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  qjs_undefined()

proc recHide(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  for i in 0 ..< args.len:
    let k = argString(vm, args, i)
    if k.len > 0: r.customVisibility[k] = false
  wrapRecord(vm, r)

proc recUnhide(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  for i in 0 ..< args.len:
    let k = argString(vm, args, i)
    if k.len > 0: r.customVisibility[k] = true
  wrapRecord(vm, r)

proc recIgnoreEmailVisibility(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let r = requireRecord(vm, thisVal)
  r.ignoreEmailVisibility = argBool(vm, args, 0)
  wrapRecord(vm, r)

proc newRecordProc(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  var coll: Collection = nil
  if args.len >= 1 and not jsIsUndefined(args[0]) and not jsIsNull(args[0]):
    if jsIsObject(args[0]):
      coll = unwrapCollection(vm, args[0])
    elif jsIsString(args[0]) and vm.app != nil:
      coll = coreCollectionsDb.findCollection(vm.app, vm.jsToString(args[0]))
  var r: Record
  if not coll.isNil:
    r = coreRecords.newRecord(coll)
  else:
    r = Record(data: newJObject(), isNew: true)
  if args.len >= 2 and not jsIsUndefined(args[1]) and not jsIsNull(args[1]):
    let node = vm.jsToJson(args[1])
    if node.kind == JObject:
      for k, v in node:
        coreRecords.set(r, k, v.copy())
  wrapRecord(vm, r)

proc newCollectionProc(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  if args.len < 1 or jsIsUndefined(args[0]) or jsIsNull(args[0]):
    return wrapCollection(vm, coreCollections.newCollection(CollectionTypeBase, ""))
  if jsIsObject(args[0]):
    let existing = unwrapCollection(vm, args[0])
    if not existing.isNil:
      return wrapCollection(vm, coreCollections.copyCollection(existing))
  let node = vm.jsToJson(args[0])
  if node.kind != JObject:
    raise newException(JsError, "invalid collection data")
  try:
    wrapCollection(vm, coreCollections.collectionFromJson(node))
  except ValueError as e:
    raise newException(JsError, e.msg)

proc setupRecordClass(vm: JsVm) =
  let cls = registerWrapperClass[Record](vm, "Record")
  vm.setPrototypeMethod(cls, "get", recGet, 1)
  vm.setPrototypeMethod(cls, "getRaw", recGetRaw, 1)
  vm.setPrototypeMethod(cls, "set", recSet, 2)
  vm.setPrototypeMethod(cls, "setRaw", recSetRaw, 2)
  vm.setPrototypeMethod(cls, "load", recLoad, 1)
  vm.setPrototypeMethod(cls, "getString", recGetString, 1)
  vm.setPrototypeMethod(cls, "getInt", recGetInt, 1)
  vm.setPrototypeMethod(cls, "getInt64", recGetInt, 1)
  vm.setPrototypeMethod(cls, "getFloat", recGetFloat, 1)
  vm.setPrototypeMethod(cls, "getBool", recGetBool, 1)
  vm.setPrototypeMethod(cls, "getStringSlice", recGetStringSlice, 1)
  vm.setPrototypeMethod(cls, "getDateTime", recGetDateTime, 1)
  vm.setPrototypeMethod(cls, "setEmail", recSetEmail, 1)
  vm.setPrototypeMethod(cls, "email", recEmail, 0)
  vm.setPrototypeMethod(cls, "setEmailVisibility", proc (vm: JsVm, tv: JSValue,
      args: seq[JSValue]): JSValue =
      let r = requireRecord(vm, tv)
      coreRecords.set(r, FieldNameEmailVisibility, newJBool(argBool(vm, args, 0)))
      qjs_undefined(), 1)
  vm.setPrototypeMethod(cls, "emailVisibility", proc (vm: JsVm, tv: JSValue,
      args: seq[JSValue]): JSValue =
      let r = requireRecord(vm, tv)
      vm.newBool(coreRecords.getBool(r, FieldNameEmailVisibility)), 0)
  vm.setPrototypeMethod(cls, "verified", recVerified, 0)
  vm.setPrototypeMethod(cls, "setVerified", recSetVerified, 1)
  vm.setPrototypeMethod(cls, "setPassword", recSetPassword, 1)
  vm.setPrototypeMethod(cls, "validatePassword", recValidatePassword, 1)
  vm.setPrototypeMethod(cls, "tokenKey", recTokenKey, 0)
  vm.setPrototypeMethod(cls, "setTokenKey", recSetTokenKey, 1)
  vm.setPrototypeMethod(cls, "refreshTokenKey", recRefreshTokenKey, 0)
  vm.setPrototypeMethod(cls, "collection", recCollection, 0)
  vm.setPrototypeMethod(cls, "isNew", recIsNew, 0)
  vm.setPrototypeMethod(cls, "isSuperuser", recIsSuperuser, 0)
  vm.setPrototypeMethod(cls, "tableName", recTableName, 0)
  vm.setPrototypeMethod(cls, "publicExport", recPublicExport, 0)
  vm.setPrototypeMethod(cls, "toJSON", recToJSON, 0)
  vm.setPrototypeMethod(cls, "original", recOriginal, 0)
  vm.setPrototypeMethod(cls, "expandedOne", recExpandedOne, 1)
  vm.setPrototypeMethod(cls, "expandedAll", recExpandedAll, 1)
  vm.setPrototypeMethod(cls, "expand", recExpand, 0)
  vm.setPrototypeMethod(cls, "setExpand", recSetExpand, 1)
  vm.setPrototypeMethod(cls, "hide", recHide, 1)
  vm.setPrototypeMethod(cls, "unhide", recUnhide, 1)
  vm.setPrototypeMethod(cls, "ignoreEmailVisibility", recIgnoreEmailVisibility, 1)
  vm.setPrototypeMethod(cls, "withCustomData", recWithCustomData, 1)
  vm.setPrototypeAccessor(cls, "id", recIdGet, recIdSet)

proc collRuleGet(c: Collection, name: string): Option[string] =
  case name
  of "listRule": c.listRule
  of "viewRule": c.viewRule
  of "createRule": c.createRule
  of "updateRule": c.updateRule
  of "deleteRule": c.deleteRule
  of "authRule": c.authRule
  of "manageRule": c.manageRule
  else: none(string)

proc collRuleSet(c: Collection, name: string, val: Option[string]) =
  case name
  of "listRule": c.listRule = val
  of "viewRule": c.viewRule = val
  of "createRule": c.createRule = val
  of "updateRule": c.updateRule = val
  of "deleteRule": c.deleteRule = val
  of "authRule": c.authRule = val
  of "manageRule": c.manageRule = val
  else: discard

proc makeRuleGetter(rn: string): JsNativeFn =
  result = proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
    let c = unwrapCollection(vm, thisVal)
    if c.isNil: raise newException(JsError, "invalid Collection receiver")
    let opt = collRuleGet(c, rn)
    if opt.isSome: vm.newString(opt.get) else: jsNull()

proc makeRuleSetter(rn: string): JsNativeFn =
  result = proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
    let c = unwrapCollection(vm, thisVal)
    if c.isNil: raise newException(JsError, "invalid Collection receiver")
    let v = argAt(args, 0)
    if jsIsUndefined(v) or jsIsNull(v):
      collRuleSet(c, rn, none(string))
    else:
      collRuleSet(c, rn, some(vm.jsToString(v)))
    qjs_undefined()

proc setupCollectionClass(vm: JsVm) =
  let cls = registerWrapperClass[Collection](vm, "Collection")
  for ruleName in ["listRule", "viewRule", "createRule", "updateRule",
                   "deleteRule", "authRule", "manageRule"]:
    vm.setPrototypeAccessor(cls, ruleName, makeRuleGetter(ruleName),
                            makeRuleSetter(ruleName))

  proc strFieldGetter(field: string): JsNativeFn =
    result = proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
      let c = unwrapCollection(vm, thisVal)
      if c.isNil: raise newException(JsError, "invalid Collection receiver")
      case field
      of "id": vm.newString(c.id)
      of "name": vm.newString(c.name)
      of "type": vm.newString(c.kind)
      of "viewQuery": vm.newString(c.viewQuery)
      of "created": vm.newString(c.created)
      of "updated": vm.newString(c.updated)
      else: vm.newString("")

  proc strFieldSetter(field: string): JsNativeFn =
    result = proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
      let c = unwrapCollection(vm, thisVal)
      if c.isNil: raise newException(JsError, "invalid Collection receiver")
      let s = argString(vm, args, 0)
      case field
      of "id": c.id = s
      of "name": c.name = s
      of "type": c.kind = s
      of "viewQuery": c.viewQuery = s
      else: discard
      qjs_undefined()

  for f in ["id", "name", "type", "viewQuery", "created", "updated"]:
    let fn = f
    let g = strFieldGetter(fn)
    let s = if fn in ["created", "updated"]: nil else: strFieldSetter(fn)
    vm.setPrototypeAccessor(cls, fn, g, s)

  vm.setPrototypeAccessor(cls, "system",
    proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
      let c = unwrapCollection(vm, thisVal)
      if c.isNil: raise newException(JsError, "invalid Collection receiver")
      vm.newBool(c.system),
    proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
      let c = unwrapCollection(vm, thisVal)
      if c.isNil: raise newException(JsError, "invalid Collection receiver")
      c.system = argBool(vm, args, 0)
      qjs_undefined())

  # fields (cached JS array; synced before save)
  vm.setPrototypeAccessor(cls, "fields",
    proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
      let c = unwrapCollection(vm, thisVal)
      if c.isNil: raise newException(JsError, "invalid Collection receiver")
      hiddenJsonGet(vm, thisVal, hiddenName("fields"),
                    coreFields.fieldsToJson(c.fields)),
    proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
      let c = unwrapCollection(vm, thisVal)
      if c.isNil: raise newException(JsError, "invalid Collection receiver")
      let v = argAt(args, 0)
      let node = vm.jsToJson(v)
      try:
        c.fields = coreFields.fieldsFromJson(node)
      except ValueError as e:
        raise newException(JsError, e.msg)
      vm.setProperty(thisVal, hiddenName("fields"), jsDup(vm, v))
      qjs_undefined())

  # indexes (cached JS array; synced before save)
  vm.setPrototypeAccessor(cls, "indexes",
    proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
      let c = unwrapCollection(vm, thisVal)
      if c.isNil: raise newException(JsError, "invalid Collection receiver")
      hiddenStringsGet(vm, thisVal, hiddenName("indexes"), c.indexes),
    proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
      let c = unwrapCollection(vm, thisVal)
      if c.isNil: raise newException(JsError, "invalid Collection receiver")
      let v = argAt(args, 0)
      c.indexes = unwrapStringArray(vm, v)
      vm.setProperty(thisVal, hiddenName("indexes"), jsDup(vm, v))
      qjs_undefined())

  vm.setPrototypeMethod(cls, "tableName", proc (vm: JsVm, tv: JSValue,
      args: seq[JSValue]): JSValue =
      let c = unwrapCollection(vm, tv)
      if c.isNil: raise newException(JsError, "invalid Collection receiver")
      vm.newString(c.name), 0)
  vm.setPrototypeMethod(cls, "isBase", proc (vm: JsVm, tv: JSValue,
      args: seq[JSValue]): JSValue =
      vm.newBool(isBase(unwrapCollection(vm, tv))), 0)
  vm.setPrototypeMethod(cls, "isAuth", proc (vm: JsVm, tv: JSValue,
      args: seq[JSValue]): JSValue =
      vm.newBool(isAuth(unwrapCollection(vm, tv))), 0)
  vm.setPrototypeMethod(cls, "isView", proc (vm: JsVm, tv: JSValue,
      args: seq[JSValue]): JSValue =
      vm.newBool(isView(unwrapCollection(vm, tv))), 0)
  vm.setPrototypeMethod(cls, "toJSON", proc (vm: JsVm, tv: JSValue,
      args: seq[JSValue]): JSValue =
      let c = unwrapCollection(vm, tv)
      if c.isNil: raise newException(JsError, "invalid Collection receiver")
      vm.jsonToJs(coreCollections.collectionToJson(c, false)), 0)
  vm.setPrototypeMethod(cls, "string", proc (vm: JsVm, tv: JSValue,
      args: seq[JSValue]): JSValue =
      let c = unwrapCollection(vm, tv)
      if c.isNil: raise newException(JsError, "invalid Collection receiver")
      vm.newString($coreCollections.collectionToJson(c, false)), 0)

proc wrapRecord*(vm: JsVm, r: Record): JSValue =
  if r.isNil: return jsNull()
  wrapRef(vm, r, vm.classId("Record"))

proc wrapRecordOrNull*(vm: JsVm, r: Record): JSValue =
  if r.isNil: jsNull() else: wrapRecord(vm, r)

proc wrapCollection*(vm: JsVm, c: Collection): JSValue =
  if c.isNil: return jsNull()
  wrapRef(vm, c, vm.classId("Collection"))

proc wrapCollectionOrNull*(vm: JsVm, c: Collection): JSValue =
  if c.isNil: jsNull() else: wrapCollection(vm, c)

proc unwrapRecord*(vm: JsVm, v: JSValue): Record =
  let cls = vm.classId("Record")
  if not jsIsObject(v): return nil
  let p = JS_GetOpaque(v, cls)
  if p == nil: return nil
  cast[Record](p)

proc unwrapCollection*(vm: JsVm, v: JSValue): Collection =
  let cls = vm.classId("Collection")
  if not jsIsObject(v): return nil
  let p = JS_GetOpaque(v, cls)
  if p == nil: return nil
  cast[Collection](p)

proc syncCollectionFromJs*(vm: JsVm, obj: JSValue) =
  let c = unwrapCollection(vm, obj)
  if c.isNil: return
  if hasHidden(vm, obj, hiddenName("fields")):
    let v = getHidden(vm, obj, hiddenName("fields"))
    try:
      let node = vm.jsToJson(v)
      try:
        c.fields = coreFields.fieldsFromJson(node)
      except ValueError:
        discard
    finally:
      jsFree(vm, v)
  if hasHidden(vm, obj, hiddenName("indexes")):
    let v = getHidden(vm, obj, hiddenName("indexes"))
    try:
      c.indexes = unwrapStringArray(vm, v)
    finally:
      jsFree(vm, v)

# ---------------------------------------------------------------------------
# Event class names and helpers

const
  EventClassNames* = [
    "BootstrapEvent", "ServeEvent", "TerminateEvent", "SettingsReloadEvent",
    "BackupEvent", "ModelEvent", "ModelErrorEvent",
    "RecordEvent", "RecordErrorEvent", "RecordEnrichEvent",
    "CollectionEvent", "CollectionErrorEvent",
    "MailerEvent", "MailerRecordEvent",
    "RequestEvent", "RecordRequestEvent", "RecordsListRequestEvent",
    "RecordAuthRequestEvent", "RecordAuthFlowRequestEvent",
    "CollectionRequestEvent", "CollectionsListRequestEvent",
    "SettingsRequestEvent", "FileTokenRequestEvent", "FileDownloadRequestEvent",
    "RealtimeConnectRequestEvent", "RealtimeSubscribeRequestEvent",
    "RealtimeMessageEvent", "BatchRequestEvent"
  ]

  RequestEventClassNames* = [
    "RequestEvent", "RecordRequestEvent", "RecordsListRequestEvent",
    "RecordAuthRequestEvent", "RecordAuthFlowRequestEvent",
    "CollectionRequestEvent", "CollectionsListRequestEvent",
    "SettingsRequestEvent", "FileTokenRequestEvent", "FileDownloadRequestEvent",
    "RealtimeConnectRequestEvent", "RealtimeSubscribeRequestEvent",
    "BatchRequestEvent"
  ]

proc classIdGuard(vm: JsVm, thisVal: JSValue, allowed: openArray[string]): JSClassID =
  if not jsIsObject(thisVal):
    raise newException(JsError, "invalid event receiver")
  let cid = JS_GetClassID(thisVal)
  for n in allowed:
    if vm.classIds.hasKey(n) and vm.classIds[n] == cid:
      return cid
  raise newException(JsError, "invalid event receiver")

proc eventPtr(vm: JsVm, thisVal: JSValue): pointer =
  let cid = classIdGuard(vm, thisVal, EventClassNames)
  let p = JS_GetOpaque(thisVal, cid)
  if p == nil: raise newException(JsError, "invalid event receiver")
  p

proc getRequestEvent*(vm: JsVm, v: JSValue): RequestEvent =
  let cid = classIdGuard(vm, v, RequestEventClassNames)
  let p = JS_GetOpaque(v, cid)
  if p == nil: raise newException(JsError, "invalid request event receiver")
  cast[RequestEvent](p)

proc eventAppGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  result = vm.getGlobalProperty("$app")
  if jsIsUndefined(result):
    jsFree(vm, result)
    result = jsNull()

proc eventNext(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  syncEventFromJs(vm, thisVal)
  let ev = cast[HookEvent](eventPtr(vm, thisVal))
  hook.next(ev)
  qjs_undefined()

proc errorToJs(vm: JsVm, err: ref Exception): JSValue =
  if err.isNil: return jsNull()
  let obj = JS_NewError(vm.ctx)
  if jsIsException(obj): return obj
  discard JS_SetPropertyStr(vm.ctx, obj, "message".cstring, vm.newString(err.msg))
  var name = "GoError"
  if err of ApiError: name = "ApiError"
  elif err of JsError:
    let je = (ref JsError)(err)
    if je.jsName.len > 0: name = je.jsName
  discard JS_SetPropertyStr(vm.ctx, obj, "name".cstring, vm.newString(name))
  if err of ApiError:
    let ae = (ref ApiError)(err)
    discard JS_SetPropertyStr(vm.ctx, obj, "status".cstring, vm.newInt32(int32(ae.status)))
    discard JS_SetPropertyStr(vm.ctx, obj, "data".cstring, vm.jsonToJs(ae.data))
  result = obj

# ---------------------------------------------------------------------------
# Event field accessors (generic per event type)

proc evModelGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let e = cast[ModelEvent](eventPtr(vm, thisVal))
  if e.model.kind == mkRecord:
    wrapRecordOrNull(vm, e.model.record)
  else:
    wrapCollectionOrNull(vm, e.model.collection)

proc evBackupNameGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let e = cast[BackupEvent](eventPtr(vm, thisVal))
  vm.newString(e.name)

proc evBackupNameSet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let e = cast[BackupEvent](eventPtr(vm, thisVal))
  e.name = argString(vm, args, 0)
  qjs_undefined()

proc evBackupExcludeGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let e = cast[BackupEvent](eventPtr(vm, thisVal))
  hiddenStringsGet(vm, thisVal, hiddenName("exclude"), e.exclude)

proc evBackupExcludeSet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let e = cast[BackupEvent](eventPtr(vm, thisVal))
  let v = argAt(args, 0)
  hiddenStringsSet(vm, thisVal, hiddenName("exclude"), v, e.exclude)
  qjs_undefined()

# generic accessors for event record/collection fields
proc evRecordGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let p = eventPtr(vm, thisVal)
  let cid = JS_GetClassID(thisVal)
  var rec: Record = nil
  if cid == vm.classId("ModelEvent") or cid == vm.classId("ModelErrorEvent"): return jsNull()
  if cid == vm.classId("RecordEvent") or cid == vm.classId("RecordErrorEvent"):
    rec = cast[RecordEvent](p).record
  elif cid == vm.classId("RecordEnrichEvent"):
    rec = cast[RecordEnrichEvent](p).record
  elif cid == vm.classId("MailerRecordEvent"):
    rec = cast[MailerRecordEvent](p).record
  elif cid == vm.classId("RecordRequestEvent"):
    rec = cast[RecordRequestEvent](p).record
  elif cid == vm.classId("RecordsListRequestEvent"):
    return jsNull()
  elif cid == vm.classId("RecordAuthRequestEvent"):
    rec = cast[RecordAuthRequestEvent](p).record
  elif cid == vm.classId("RecordAuthFlowRequestEvent"):
    rec = cast[RecordAuthFlowRequestEvent](p).record
  elif cid == vm.classId("FileTokenRequestEvent"):
    rec = cast[FileTokenRequestEvent](p).record
  elif cid == vm.classId("FileDownloadRequestEvent"):
    rec = cast[FileDownloadRequestEvent](p).record
  wrapRecordOrNull(vm, rec)

proc evRecordSet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let p = eventPtr(vm, thisVal)
  let cid = JS_GetClassID(thisVal)
  var rec: Record = nil
  if args.len > 0 and not jsIsUndefined(args[0]) and not jsIsNull(args[0]):
    rec = unwrapRecord(vm, args[0])
    if rec.isNil: raise newException(JsError, "expected a Record")
  if cid == vm.classId("RecordEvent") or cid == vm.classId("RecordErrorEvent"):
    cast[RecordEvent](p).record = rec
  elif cid == vm.classId("RecordEnrichEvent"):
    cast[RecordEnrichEvent](p).record = rec
  elif cid == vm.classId("MailerRecordEvent"):
    cast[MailerRecordEvent](p).record = rec
  elif cid == vm.classId("RecordRequestEvent"):
    cast[RecordRequestEvent](p).record = rec
  elif cid == vm.classId("RecordAuthRequestEvent"):
    cast[RecordAuthRequestEvent](p).record = rec
  elif cid == vm.classId("RecordAuthFlowRequestEvent"):
    cast[RecordAuthFlowRequestEvent](p).record = rec
  elif cid == vm.classId("FileTokenRequestEvent"):
    cast[FileTokenRequestEvent](p).record = rec
  elif cid == vm.classId("FileDownloadRequestEvent"):
    cast[FileDownloadRequestEvent](p).record = rec
  qjs_undefined()

proc evCollectionGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let p = eventPtr(vm, thisVal)
  let cid = JS_GetClassID(thisVal)
  var col: Collection = nil
  if cid == vm.classId("CollectionEvent") or cid == vm.classId("CollectionErrorEvent"):
    col = cast[CollectionEvent](p).collection
  elif cid == vm.classId("RecordRequestEvent"):
    col = cast[RecordRequestEvent](p).collection
  elif cid == vm.classId("RecordsListRequestEvent"):
    col = cast[RecordsListRequestEvent](p).collection
  elif cid == vm.classId("RecordAuthRequestEvent"):
    col = cast[RecordAuthRequestEvent](p).collection
  elif cid == vm.classId("RecordAuthFlowRequestEvent"):
    col = cast[RecordAuthFlowRequestEvent](p).collection
  elif cid == vm.classId("CollectionRequestEvent"):
    col = cast[CollectionRequestEvent](p).collection
  elif cid == vm.classId("FileDownloadRequestEvent"):
    col = cast[FileDownloadRequestEvent](p).collection
  wrapCollectionOrNull(vm, col)

proc evCollectionSet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let p = eventPtr(vm, thisVal)
  let cid = JS_GetClassID(thisVal)
  var col: Collection = nil
  if args.len > 0 and not jsIsUndefined(args[0]) and not jsIsNull(args[0]):
    col = unwrapCollection(vm, args[0])
    if col.isNil: raise newException(JsError, "expected a Collection")
  if cid == vm.classId("CollectionEvent") or cid == vm.classId("CollectionErrorEvent"):
    cast[CollectionEvent](p).collection = col
  elif cid == vm.classId("RecordRequestEvent"):
    cast[RecordRequestEvent](p).collection = col
  elif cid == vm.classId("RecordsListRequestEvent"):
    cast[RecordsListRequestEvent](p).collection = col
  elif cid == vm.classId("RecordAuthRequestEvent"):
    cast[RecordAuthRequestEvent](p).collection = col
  elif cid == vm.classId("RecordAuthFlowRequestEvent"):
    cast[RecordAuthFlowRequestEvent](p).collection = col
  elif cid == vm.classId("CollectionRequestEvent"):
    cast[CollectionRequestEvent](p).collection = col
  elif cid == vm.classId("FileDownloadRequestEvent"):
    cast[FileDownloadRequestEvent](p).collection = col
  qjs_undefined()

proc evErrorGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let p = eventPtr(vm, thisVal)
  let cid = JS_GetClassID(thisVal)
  var err: ref Exception = nil
  if cid == vm.classId("RecordErrorEvent"):
    err = cast[RecordErrorEvent](p).error
  elif cid == vm.classId("ModelErrorEvent"):
    err = cast[ModelErrorEvent](p).error
  elif cid == vm.classId("CollectionErrorEvent"):
    err = cast[CollectionErrorEvent](p).error
  errorToJs(vm, err)

proc evTags(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let p = eventPtr(vm, thisVal)
  let cid = JS_GetClassID(thisVal)
  var tags: seq[string] = @[]
  if cid == vm.classId("RecordEvent") or cid == vm.classId("RecordErrorEvent"):
    tags = tags(cast[RecordEvent](p))
  elif cid == vm.classId("RecordEnrichEvent"):
    tags = tags(cast[RecordEnrichEvent](p))
  elif cid == vm.classId("CollectionEvent") or cid == vm.classId("CollectionErrorEvent"):
    tags = tags(cast[CollectionEvent](p))
  elif cid == vm.classId("ModelEvent") or cid == vm.classId("ModelErrorEvent"):
    tags = tags(cast[ModelEvent](p))
  elif cid == vm.classId("MailerRecordEvent"):
    tags = tags(cast[MailerRecordEvent](p))
  elif cid == vm.classId("RecordRequestEvent"):
    tags = tags(cast[RecordRequestEvent](p))
  elif cid == vm.classId("RecordsListRequestEvent"):
    tags = tags(cast[RecordsListRequestEvent](p))
  elif cid == vm.classId("RecordAuthRequestEvent"):
    tags = tags(cast[RecordAuthRequestEvent](p))
  elif cid == vm.classId("RecordAuthFlowRequestEvent"):
    tags = tags(cast[RecordAuthFlowRequestEvent](p))
  elif cid == vm.classId("FileTokenRequestEvent"):
    tags = tags(cast[FileTokenRequestEvent](p))
  elif cid == vm.classId("FileDownloadRequestEvent"):
    tags = tags(cast[FileDownloadRequestEvent](p))
  stringsToJs(vm, tags)

proc evRequestInfoGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let p = eventPtr(vm, thisVal)
  let cid = JS_GetClassID(thisVal)
  var info: RequestInfo = nil
  if cid == vm.classId("RecordEvent") or cid == vm.classId("RecordErrorEvent"):
    info = cast[RecordEvent](p).requestInfo
  elif cid == vm.classId("RecordEnrichEvent"):
    info = cast[RecordEnrichEvent](p).requestInfo
  elif cid == vm.classId("ModelEvent") or cid == vm.classId("ModelErrorEvent"):
    info = cast[ModelEvent](p).requestInfo
  if info.isNil: jsNull() else: makeRequestInfoObj(vm, info)

proc evTypeGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  jsNull()

# --- records/collections list events

proc evRecordsGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let e = cast[RecordsListRequestEvent](eventPtr(vm, thisVal))
  hiddenRecordsGet(vm, thisVal, hiddenName("records"), e.records)

proc evRecordsSet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let e = cast[RecordsListRequestEvent](eventPtr(vm, thisVal))
  let v = argAt(args, 0)
  hiddenRecordsSet(vm, thisVal, hiddenName("records"), v, e.records)
  qjs_undefined()

proc evResultGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let p = eventPtr(vm, thisVal)
  let cid = JS_GetClassID(thisVal)
  var node: JsonNode = nil
  if cid == vm.classId("RecordsListRequestEvent"):
    node = cast[RecordsListRequestEvent](p).result
  elif cid == vm.classId("CollectionsListRequestEvent"):
    node = cast[CollectionsListRequestEvent](p).result
  hiddenJsonGet(vm, thisVal, hiddenName("result"), node)

proc evResultSet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let p = eventPtr(vm, thisVal)
  let cid = JS_GetClassID(thisVal)
  let v = argAt(args, 0)
  if cid == vm.classId("RecordsListRequestEvent"):
    let e = cast[RecordsListRequestEvent](p)
    hiddenJsonSet(vm, thisVal, hiddenName("result"), v, e.result)
  elif cid == vm.classId("CollectionsListRequestEvent"):
    let e = cast[CollectionsListRequestEvent](p)
    hiddenJsonSet(vm, thisVal, hiddenName("result"), v, e.result)
  qjs_undefined()

proc evCollectionsGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let e = cast[CollectionsListRequestEvent](eventPtr(vm, thisVal))
  hiddenCollectionsGet(vm, thisVal, hiddenName("collections"), e.collections)

proc evCollectionsSet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let e = cast[CollectionsListRequestEvent](eventPtr(vm, thisVal))
  let v = argAt(args, 0)
  e.collections = unwrapCollectionArray(vm, v)
  vm.setProperty(thisVal, hiddenName("collections"), jsDup(vm, v))
  qjs_undefined()

proc evJsonSyncedGet(field: string): JsNativeFn =
  result = proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
    let p = eventPtr(vm, thisVal)
    let cid = JS_GetClassID(thisVal)
    var node: JsonNode = nil
    case field
    of "meta":
      if cid == vm.classId("RecordAuthRequestEvent"):
        node = cast[RecordAuthRequestEvent](p).meta
      elif cid == vm.classId("MailerRecordEvent"):
        node = cast[MailerRecordEvent](p).meta
    of "data":
      if cid == vm.classId("RecordAuthFlowRequestEvent"):
        node = cast[RecordAuthFlowRequestEvent](p).data
    of "oldSettings":
      if cid == vm.classId("SettingsRequestEvent"):
        node = cast[SettingsRequestEvent](p).oldSettings
    of "newSettings":
      if cid == vm.classId("SettingsRequestEvent"):
        node = cast[SettingsRequestEvent](p).newSettings
    of "batch":
      if cid == vm.classId("BatchRequestEvent"):
        node = cast[BatchRequestEvent](p).batch
    hiddenJsonGet(vm, thisVal, hiddenName(field), node)

proc evJsonSyncedSet(field: string): JsNativeFn =
  result = proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
    let p = eventPtr(vm, thisVal)
    let cid = JS_GetClassID(thisVal)
    let v = argAt(args, 0)
    let node = vm.jsToJson(v)
    case field
    of "meta":
      if cid == vm.classId("RecordAuthRequestEvent"):
        cast[RecordAuthRequestEvent](p).meta = node
      elif cid == vm.classId("MailerRecordEvent"):
        cast[MailerRecordEvent](p).meta = node
    of "data":
      if cid == vm.classId("RecordAuthFlowRequestEvent"):
        cast[RecordAuthFlowRequestEvent](p).data = node
    of "oldSettings":
      if cid == vm.classId("SettingsRequestEvent"):
        cast[SettingsRequestEvent](p).oldSettings = node
    of "newSettings":
      if cid == vm.classId("SettingsRequestEvent"):
        cast[SettingsRequestEvent](p).newSettings = node
    of "batch":
      if cid == vm.classId("BatchRequestEvent"):
        cast[BatchRequestEvent](p).batch = node
    vm.setProperty(thisVal, hiddenName(field), jsDup(vm, v))
    qjs_undefined()

proc evStrFieldGet(field: string): JsNativeFn =
  result = proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
    let p = eventPtr(vm, thisVal)
    let cid = JS_GetClassID(thisVal)
    var s = ""
    case field
    of "token":
      if cid == vm.classId("RecordAuthRequestEvent"):
        s = cast[RecordAuthRequestEvent](p).token
      elif cid == vm.classId("FileTokenRequestEvent"):
        s = cast[FileTokenRequestEvent](p).token
    of "authMethod":
      if cid == vm.classId("RecordAuthRequestEvent"):
        s = cast[RecordAuthRequestEvent](p).authMethod
    of "servedPath":
      if cid == vm.classId("FileDownloadRequestEvent"):
        s = cast[FileDownloadRequestEvent](p).servedPath
    of "servedName":
      if cid == vm.classId("FileDownloadRequestEvent"):
        s = cast[FileDownloadRequestEvent](p).servedName
    of "name":
      if cid == vm.classId("RealtimeMessageEvent"):
        s = cast[RealtimeMessageEvent](p).name
    of "data":
      if cid == vm.classId("RealtimeMessageEvent"):
        s = cast[RealtimeMessageEvent](p).data
    vm.newString(s)

proc evStrFieldSet(field: string): JsNativeFn =
  result = proc (vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
    let p = eventPtr(vm, thisVal)
    let cid = JS_GetClassID(thisVal)
    let s = argString(vm, args, 0)
    case field
    of "token":
      if cid == vm.classId("RecordAuthRequestEvent"):
        cast[RecordAuthRequestEvent](p).token = s
      elif cid == vm.classId("FileTokenRequestEvent"):
        cast[FileTokenRequestEvent](p).token = s
    of "authMethod":
      if cid == vm.classId("RecordAuthRequestEvent"):
        cast[RecordAuthRequestEvent](p).authMethod = s
    of "servedPath":
      if cid == vm.classId("FileDownloadRequestEvent"):
        cast[FileDownloadRequestEvent](p).servedPath = s
    of "servedName":
      if cid == vm.classId("FileDownloadRequestEvent"):
        cast[FileDownloadRequestEvent](p).servedName = s
    of "name":
      if cid == vm.classId("RealtimeMessageEvent"):
        cast[RealtimeMessageEvent](p).name = s
    of "data":
      if cid == vm.classId("RealtimeMessageEvent"):
        cast[RealtimeMessageEvent](p).data = s
    qjs_undefined()

proc evSubscriptionsGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let e = cast[RealtimeSubscribeRequestEvent](eventPtr(vm, thisVal))
  hiddenStringsGet(vm, thisVal, hiddenName("subscriptions"), e.subscriptions)

proc evSubscriptionsSet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let e = cast[RealtimeSubscribeRequestEvent](eventPtr(vm, thisVal))
  let v = argAt(args, 0)
  hiddenStringsSet(vm, thisVal, hiddenName("subscriptions"), v, e.subscriptions)
  qjs_undefined()

proc evIdleTimeoutGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let e = cast[RealtimeConnectRequestEvent](eventPtr(vm, thisVal))
  vm.newInt(int64(e.idleTimeoutMs))

proc evIdleTimeoutSet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let e = cast[RealtimeConnectRequestEvent](eventPtr(vm, thisVal))
  e.idleTimeoutMs = argInt(vm, args, 0)
  qjs_undefined()

proc clientToJs(vm: JsVm, client: RealtimeClient): JSValue =
  if client.isNil: return jsNull()
  result = vm.newObject()
  vm.setProperty(result, "id", vm.newString(client.id))
  vm.setProperty(result, "auth", wrapRecordOrNull(vm, client.auth))
  vm.setProperty(result, "closed", vm.newBool(client.closed))

proc evClientGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let p = eventPtr(vm, thisVal)
  let cid = JS_GetClassID(thisVal)
  var c: RealtimeClient = nil
  if cid == vm.classId("RealtimeConnectRequestEvent"):
    c = cast[RealtimeConnectRequestEvent](p).client
  elif cid == vm.classId("RealtimeSubscribeRequestEvent"):
    c = cast[RealtimeSubscribeRequestEvent](p).client
  elif cid == vm.classId("RealtimeMessageEvent"):
    c = cast[RealtimeMessageEvent](p).client
  clientToJs(vm, c)

proc evFileFieldGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let e = cast[FileDownloadRequestEvent](eventPtr(vm, thisVal))
  if e.fileField.isNil: return jsNull()
  vm.jsonToJs(coreFields.fieldToJson(e.fileField))

proc evServeAddressGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let e = cast[ServeEvent](eventPtr(vm, thisVal))
  vm.newString(e.address)

proc evIsRestartGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let e = cast[TerminateEvent](eventPtr(vm, thisVal))
  vm.newBool(e.isRestart)

proc evIsRestartSet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let e = cast[TerminateEvent](eventPtr(vm, thisVal))
  e.isRestart = argBool(vm, args, 0)
  qjs_undefined()

proc evAuthGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let e = getRequestEvent(vm, thisVal)
  wrapRecordOrNull(vm, e.auth)

proc evAuthSet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let e = getRequestEvent(vm, thisVal)
  let v = argAt(args, 0)
  if jsIsUndefined(v) or jsIsNull(v):
    e.auth = nil
  else:
    e.auth = unwrapRecord(vm, v)
  qjs_undefined()

proc evMessageGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let p = eventPtr(vm, thisVal)
  let cid = JS_GetClassID(thisVal)
  var msg: MailMessage
  if cid == vm.classId("MailerRecordEvent"):
    msg = cast[MailerRecordEvent](p).message
  else:
    msg = cast[MailerEvent](p).message
  let cached = vm.getProperty(thisVal, hiddenName("message"))
  if not jsIsUndefined(cached): return cached
  jsFree(vm, cached)
  let v = mailMessageToJs(vm, msg)
  let ret = jsDup(vm, v)
  vm.setProperty(thisVal, hiddenName("message"), v)
  ret

proc evMessageSet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let p = eventPtr(vm, thisVal)
  let cid = JS_GetClassID(thisVal)
  let v = argAt(args, 0)
  if jsIsObject(v) and not jsIsNull(v):
    if cid == vm.classId("MailerRecordEvent"):
      var msg = cast[MailerRecordEvent](p).message
      updateMailMessageFromJs(vm, v, msg)
      cast[MailerRecordEvent](p).message = msg
    else:
      var msg = cast[MailerEvent](p).message
      updateMailMessageFromJs(vm, v, msg)
      cast[MailerEvent](p).message = msg
  vm.setProperty(thisVal, hiddenName("message"), jsDup(vm, v))
  qjs_undefined()

# --- RequestEvent helpers

proc reqEventNext(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  syncEventFromJs(vm, thisVal)
  let ev = getRequestEvent(vm, thisVal)
  hook.next(ev)
  qjs_undefined()

proc reqEventJson(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = getRequestEvent(vm, thisVal)
  let status = argInt(vm, args, 0, 0)
  let data = if args.len >= 2: vm.jsToJson(argAt(args, 1)) else: newJNull()
  json(ev, status, data)
  qjs_undefined()

proc reqEventString(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = getRequestEvent(vm, thisVal)
  let status = argInt(vm, args, 0, 200)
  str(ev, status, argString(vm, args, 1))
  qjs_undefined()

proc reqEventHtml(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = getRequestEvent(vm, thisVal)
  let status = argInt(vm, args, 0, 200)
  html(ev, status, argString(vm, args, 1))
  qjs_undefined()

proc reqEventNoContent(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = getRequestEvent(vm, thisVal)
  noContent(ev, argInt(vm, args, 0, 204))
  qjs_undefined()

proc reqEventRedirect(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = getRequestEvent(vm, thisVal)
  let status = argInt(vm, args, 0, 302)
  let url = argString(vm, args, 1, "")
  redirect(ev, status, url)
  qjs_undefined()

proc reqEventMethod(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = getRequestEvent(vm, thisVal)
  vm.newString(if ev.request.isNil: "" else: ev.request.httpMethod)

proc reqEventScheme(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = getRequestEvent(vm, thisVal)
  vm.newString(if ev.request.isNil: "" else: ev.request.scheme)

proc reqEventHost(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = getRequestEvent(vm, thisVal)
  vm.newString(if ev.request.isNil: "" else: ev.request.host)

proc reqEventPath(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = getRequestEvent(vm, thisVal)
  vm.newString(if ev.request.isNil: "" else: ev.request.path)

proc reqEventRawQuery(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = getRequestEvent(vm, thisVal)
  vm.newString(if ev.request.isNil: "" else: ev.request.rawQuery)

proc reqEventHeaderGet(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = getRequestEvent(vm, thisVal)
  let name = argString(vm, args, 0)
  vm.newString(header(ev, name))

proc reqEventPathValue(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = getRequestEvent(vm, thisVal)
  vm.newString(pathParam(ev, argString(vm, args, 0)))

proc reqEventFormValue(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = getRequestEvent(vm, thisVal)
  vm.newString(queryParam(ev, argString(vm, args, 0)))

proc reqEventRequestInfo(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = getRequestEvent(vm, thisVal)
  let info = requestInfo(ev)
  makeRequestInfoObj(vm, info)

proc reqEventHasSuperuser(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = getRequestEvent(vm, thisVal)
  vm.newBool(isSuperuser(ev.auth))

proc reqEventIsTls(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = getRequestEvent(vm, thisVal)
  vm.newBool(not ev.request.isNil and
             ev.request.scheme.toLowerAscii == "https")

proc reqEventRealIp(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = getRequestEvent(vm, thisVal)
  vm.newString(apiHelpers.realIp(ev))

proc reqEventRemoteIp(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = getRequestEvent(vm, thisVal)
  vm.newString(apiHelpers.remoteIp(ev))

proc reqEventBindBody(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let ev = getRequestEvent(vm, thisVal)
  let body = body(ev)
  if args.len >= 1 and jsIsObject(args[0]) and not jsIsNull(args[0]) and
     not jsIsFunction(vm.ctx, args[0]):
    if body != nil and body.kind == JObject:
      for k, v in body:
        vm.setProperty(args[0], k, vm.jsonToJs(v))
  qjs_undefined()

proc reqEventGetRequest(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  let cached = vm.getProperty(thisVal, hiddenName("request"))
  if not jsIsUndefined(cached): return cached
  jsFree(vm, cached)
  let reqObj = vm.callGlobal("__pbMakeRequest", [thisVal])
  let ret = jsDup(vm, reqObj)
  vm.setProperty(thisVal, hiddenName("request"), reqObj)
  ret

proc makeRequestInfoObj(vm: JsVm, info: RequestInfo): JSValue =
  if info.isNil: return jsNull()
  let obj = vm.newObject()
  var q = if info.query.isNil: newJObject() else: info.query
  var h = if info.headers.isNil: newJObject() else: info.headers
  var b = if info.body.isNil: newJObject() else: info.body
  vm.setProperty(obj, "query", vm.jsonToJs(q))
  vm.setProperty(obj, "headers", vm.jsonToJs(h))
  vm.setProperty(obj, "body", vm.jsonToJs(b))
  vm.setProperty(obj, "auth", wrapRecordOrNull(vm, info.auth))
  vm.setProperty(obj, "method", vm.newString(info.httpMethod))
  vm.setProperty(obj, "context", vm.newString(info.context))
  let infoCopy = info
  vm.defineMethod(obj, "hasSuperuserAuth", proc (vm: JsVm, tv: JSValue,
      args: seq[JSValue]): JSValue =
      # read the auth property from the JS object (so mutations are visible)
      let av = vm.getProperty(tv, "auth")
      defer: jsFree(vm, av)
      if jsIsUndefined(av) or jsIsNull(av): return vm.newBool(false)
      let r = unwrapRecord(vm, av)
      if not r.isNil: vm.newBool(isSuperuser(r))
      else: vm.newBool(isSuperuser(infoCopy.auth)), 0)
  vm.defineMethod(obj, "clone", proc (vm: JsVm, tv: JSValue,
      args: seq[JSValue]): JSValue =
      let c = RequestInfo(httpMethod: infoCopy.httpMethod,
        context: infoCopy.context, query: infoCopy.query,
        headers: infoCopy.headers, body: infoCopy.body, auth: infoCopy.auth)
      makeRequestInfoObj(vm, c), 0)
  result = obj

proc installRequestEventMembers(vm: JsVm, cls: JSClassID) =
  vm.setPrototypeMethod(cls, "json", reqEventJson, 2)
  vm.setPrototypeMethod(cls, "string", reqEventString, 2)
  vm.setPrototypeMethod(cls, "html", reqEventHtml, 2)
  vm.setPrototypeMethod(cls, "noContent", reqEventNoContent, 1)
  vm.setPrototypeMethod(cls, "redirect", reqEventRedirect, 2)
  vm.setPrototypeMethod(cls, "requestInfo", reqEventRequestInfo, 0)
  vm.setPrototypeMethod(cls, "hasSuperuserAuth", reqEventHasSuperuser, 0)
  vm.setPrototypeMethod(cls, "isTLS", reqEventIsTls, 0)
  vm.setPrototypeMethod(cls, "realIP", reqEventRealIp, 0)
  vm.setPrototypeMethod(cls, "remoteIP", reqEventRemoteIp, 0)
  vm.setPrototypeMethod(cls, "bindBody", reqEventBindBody, 1)
  vm.setPrototypeMethod(cls, "next", reqEventNext, 0)
  vm.setPrototypeAccessor(cls, "auth", evAuthGet, evAuthSet)
  vm.setPrototypeAccessor(cls, "request", reqEventGetRequest)
  vm.setPrototypeAccessor(cls, "app", eventAppGet)
  # internal helpers used by the JS prelude request object
  vm.setPrototypeMethod(cls, "__reqMethod", reqEventMethod, 0)
  vm.setPrototypeMethod(cls, "__reqScheme", reqEventScheme, 0)
  vm.setPrototypeMethod(cls, "__reqHost", reqEventHost, 0)
  vm.setPrototypeMethod(cls, "__reqPath", reqEventPath, 0)
  vm.setPrototypeMethod(cls, "__reqRawQuery", reqEventRawQuery, 0)
  vm.setPrototypeMethod(cls, "__reqHeaderGet", reqEventHeaderGet, 1)
  vm.setPrototypeMethod(cls, "__reqPathValue", reqEventPathValue, 1)
  vm.setPrototypeMethod(cls, "__reqFormValue", reqEventFormValue, 1)

proc registerCommonEvent(vm: JsVm, name: string): JSClassID =
  result = registerWrapperClass[HookEvent](vm, name)
  vm.setPrototypeMethod(result, "next", eventNext, 0)
  vm.setPrototypeAccessor(result, "app", eventAppGet)

# ---------------------------------------------------------------------------
# Event sync (JS mutations of cached fields -> Nim)

proc syncEventFromJs*(vm: JsVm, obj: JSValue) =
  if not jsIsObject(obj): return
  let cid = JS_GetClassID(obj)

  if cid == vm.classId("RecordsListRequestEvent"):
    let e = cast[RecordsListRequestEvent](eventPtr(vm, obj))
    hiddenRecordsSync(vm, obj, hiddenName("records"), e.records)
    hiddenJsonSync(vm, obj, hiddenName("result"), e.result)
    if hasHidden(vm, obj, hiddenName("collections")):
      discard
  elif cid == vm.classId("CollectionsListRequestEvent"):
    let e = cast[CollectionsListRequestEvent](eventPtr(vm, obj))
    hiddenCollectionsSync(vm, obj, hiddenName("collections"), e.collections)
    hiddenJsonSync(vm, obj, hiddenName("result"), e.result)
  elif cid == vm.classId("RecordAuthRequestEvent"):
    let e = cast[RecordAuthRequestEvent](eventPtr(vm, obj))
    hiddenJsonSync(vm, obj, hiddenName("meta"), e.meta)
  elif cid == vm.classId("MailerRecordEvent"):
    let e = cast[MailerRecordEvent](eventPtr(vm, obj))
    hiddenJsonSync(vm, obj, hiddenName("meta"), e.meta)
    if hasHidden(vm, obj, hiddenName("message")):
      let v = getHidden(vm, obj, hiddenName("message"))
      try:
        var msg = e.message
        updateMailMessageFromJs(vm, v, msg)
        e.message = msg
      finally:
        jsFree(vm, v)
  elif cid == vm.classId("MailerEvent"):
    let e = cast[MailerEvent](eventPtr(vm, obj))
    if hasHidden(vm, obj, hiddenName("message")):
      let v = getHidden(vm, obj, hiddenName("message"))
      try:
        var msg = e.message
        updateMailMessageFromJs(vm, v, msg)
        e.message = msg
      finally:
        jsFree(vm, v)
  elif cid == vm.classId("RecordAuthFlowRequestEvent"):
    let e = cast[RecordAuthFlowRequestEvent](eventPtr(vm, obj))
    hiddenJsonSync(vm, obj, hiddenName("data"), e.data)
  elif cid == vm.classId("SettingsRequestEvent"):
    let e = cast[SettingsRequestEvent](eventPtr(vm, obj))
    hiddenJsonSync(vm, obj, hiddenName("oldSettings"), e.oldSettings)
    hiddenJsonSync(vm, obj, hiddenName("newSettings"), e.newSettings)
  elif cid == vm.classId("BatchRequestEvent"):
    let e = cast[BatchRequestEvent](eventPtr(vm, obj))
    hiddenJsonSync(vm, obj, hiddenName("batch"), e.batch)
  elif cid == vm.classId("BackupEvent"):
    let e = cast[BackupEvent](eventPtr(vm, obj))
    hiddenStringsSync(vm, obj, hiddenName("exclude"), e.exclude)
  elif cid == vm.classId("RealtimeSubscribeRequestEvent"):
    let e = cast[RealtimeSubscribeRequestEvent](eventPtr(vm, obj))
    hiddenStringsSync(vm, obj, hiddenName("subscriptions"), e.subscriptions)

# ---------------------------------------------------------------------------
# Event class setup

proc setupEventClasses(vm: JsVm) =
  # plain hook-event classes
  discard registerCommonEvent(vm, "BootstrapEvent")
  let serveCls = registerCommonEvent(vm, "ServeEvent")
  vm.setPrototypeAccessor(serveCls, "address", evServeAddressGet)
  let termCls = registerCommonEvent(vm, "TerminateEvent")
  vm.setPrototypeAccessor(termCls, "isRestart", evIsRestartGet, evIsRestartSet)
  discard registerCommonEvent(vm, "SettingsReloadEvent")

  let backupCls = registerCommonEvent(vm, "BackupEvent")
  vm.setPrototypeAccessor(backupCls, "name", evBackupNameGet, evBackupNameSet)
  vm.setPrototypeAccessor(backupCls, "exclude", evBackupExcludeGet, evBackupExcludeSet)

  let modelCls = registerCommonEvent(vm, "ModelEvent")
  vm.setPrototypeAccessor(modelCls, "model", evModelGet)
  vm.setPrototypeMethod(modelCls, "tags", evTags, 0)
  let modelErrCls = registerCommonEvent(vm, "ModelErrorEvent")
  vm.setPrototypeAccessor(modelErrCls, "model", evModelGet)
  vm.setPrototypeAccessor(modelErrCls, "error", evErrorGet)
  vm.setPrototypeMethod(modelErrCls, "tags", evTags, 0)

  let recCls = registerCommonEvent(vm, "RecordEvent")
  vm.setPrototypeAccessor(recCls, "record", evRecordGet, evRecordSet)
  vm.setPrototypeAccessor(recCls, "requestInfo", evRequestInfoGet)
  vm.setPrototypeMethod(recCls, "tags", evTags, 0)
  let recErrCls = registerCommonEvent(vm, "RecordErrorEvent")
  vm.setPrototypeAccessor(recErrCls, "record", evRecordGet, evRecordSet)
  vm.setPrototypeAccessor(recErrCls, "error", evErrorGet)
  vm.setPrototypeAccessor(recErrCls, "requestInfo", evRequestInfoGet)
  vm.setPrototypeMethod(recErrCls, "tags", evTags, 0)
  let enrichCls = registerCommonEvent(vm, "RecordEnrichEvent")
  vm.setPrototypeAccessor(enrichCls, "record", evRecordGet, evRecordSet)
  vm.setPrototypeAccessor(enrichCls, "requestInfo", evRequestInfoGet)
  vm.setPrototypeMethod(enrichCls, "tags", evTags, 0)

  let collCls = registerCommonEvent(vm, "CollectionEvent")
  vm.setPrototypeAccessor(collCls, "collection", evCollectionGet, evCollectionSet)
  vm.setPrototypeMethod(collCls, "tags", evTags, 0)
  let collErrCls = registerCommonEvent(vm, "CollectionErrorEvent")
  vm.setPrototypeAccessor(collErrCls, "collection", evCollectionGet, evCollectionSet)
  vm.setPrototypeAccessor(collErrCls, "error", evErrorGet)
  vm.setPrototypeMethod(collErrCls, "tags", evTags, 0)

  # mailer
  let mailerCls = registerCommonEvent(vm, "MailerEvent")
  vm.setPrototypeAccessor(mailerCls, "message", evMessageGet, evMessageSet)
  let mailerRecCls = registerCommonEvent(vm, "MailerRecordEvent")
  vm.setPrototypeAccessor(mailerRecCls, "message", evMessageGet, evMessageSet)
  vm.setPrototypeAccessor(mailerRecCls, "record", evRecordGet, evRecordSet)
  vm.setPrototypeAccessor(mailerRecCls, "meta",
    evJsonSyncedGet("meta"), evJsonSyncedSet("meta"))
  vm.setPrototypeMethod(mailerRecCls, "tags", evTags, 0)

  # request events
  let reqCls = registerWrapperClass[HookEvent](vm, "RequestEvent")
  installRequestEventMembers(vm, reqCls)

  let recReqCls = registerWrapperClass[HookEvent](vm, "RecordRequestEvent")
  installRequestEventMembers(vm, recReqCls)
  vm.setPrototypeAccessor(recReqCls, "collection", evCollectionGet, evCollectionSet)
  vm.setPrototypeAccessor(recReqCls, "record", evRecordGet, evRecordSet)
  vm.setPrototypeMethod(recReqCls, "tags", evTags, 0)

  let recListCls = registerWrapperClass[HookEvent](vm, "RecordsListRequestEvent")
  installRequestEventMembers(vm, recListCls)
  vm.setPrototypeAccessor(recListCls, "collection", evCollectionGet, evCollectionSet)
  vm.setPrototypeAccessor(recListCls, "records", evRecordsGet, evRecordsSet)
  vm.setPrototypeAccessor(recListCls, "result", evResultGet, evResultSet)
  vm.setPrototypeMethod(recListCls, "tags", evTags, 0)

  let recAuthCls = registerWrapperClass[HookEvent](vm, "RecordAuthRequestEvent")
  installRequestEventMembers(vm, recAuthCls)
  vm.setPrototypeAccessor(recAuthCls, "collection", evCollectionGet, evCollectionSet)
  vm.setPrototypeAccessor(recAuthCls, "record", evRecordGet, evRecordSet)
  vm.setPrototypeAccessor(recAuthCls, "token",
    evStrFieldGet("token"), evStrFieldSet("token"))
  vm.setPrototypeAccessor(recAuthCls, "authMethod",
    evStrFieldGet("authMethod"), evStrFieldSet("authMethod"))
  vm.setPrototypeAccessor(recAuthCls, "meta",
    evJsonSyncedGet("meta"), evJsonSyncedSet("meta"))
  vm.setPrototypeMethod(recAuthCls, "tags", evTags, 0)

  let recFlowCls = registerWrapperClass[HookEvent](vm, "RecordAuthFlowRequestEvent")
  installRequestEventMembers(vm, recFlowCls)
  vm.setPrototypeAccessor(recFlowCls, "collection", evCollectionGet, evCollectionSet)
  vm.setPrototypeAccessor(recFlowCls, "record", evRecordGet, evRecordSet)
  vm.setPrototypeAccessor(recFlowCls, "data",
    evJsonSyncedGet("data"), evJsonSyncedSet("data"))
  vm.setPrototypeMethod(recFlowCls, "tags", evTags, 0)

  let collReqCls = registerWrapperClass[HookEvent](vm, "CollectionRequestEvent")
  installRequestEventMembers(vm, collReqCls)
  vm.setPrototypeAccessor(collReqCls, "collection", evCollectionGet, evCollectionSet)
  vm.setPrototypeMethod(collReqCls, "tags", evTags, 0)

  let collListCls = registerWrapperClass[HookEvent](vm, "CollectionsListRequestEvent")
  installRequestEventMembers(vm, collListCls)
  vm.setPrototypeAccessor(collListCls, "collections", evCollectionsGet, evCollectionsSet)
  vm.setPrototypeAccessor(collListCls, "result", evResultGet, evResultSet)

  let settingsCls = registerWrapperClass[HookEvent](vm, "SettingsRequestEvent")
  installRequestEventMembers(vm, settingsCls)
  vm.setPrototypeAccessor(settingsCls, "oldSettings",
    evJsonSyncedGet("oldSettings"), evJsonSyncedSet("oldSettings"))
  vm.setPrototypeAccessor(settingsCls, "newSettings",
    evJsonSyncedGet("newSettings"), evJsonSyncedSet("newSettings"))

  let fileTokCls = registerWrapperClass[HookEvent](vm, "FileTokenRequestEvent")
  installRequestEventMembers(vm, fileTokCls)
  vm.setPrototypeAccessor(fileTokCls, "record", evRecordGet, evRecordSet)
  vm.setPrototypeAccessor(fileTokCls, "token",
    evStrFieldGet("token"), evStrFieldSet("token"))
  vm.setPrototypeMethod(fileTokCls, "tags", evTags, 0)

  let fileDlCls = registerWrapperClass[HookEvent](vm, "FileDownloadRequestEvent")
  installRequestEventMembers(vm, fileDlCls)
  vm.setPrototypeAccessor(fileDlCls, "collection", evCollectionGet, evCollectionSet)
  vm.setPrototypeAccessor(fileDlCls, "record", evRecordGet, evRecordSet)
  vm.setPrototypeAccessor(fileDlCls, "fileField", evFileFieldGet)
  vm.setPrototypeAccessor(fileDlCls, "servedPath",
    evStrFieldGet("servedPath"), evStrFieldSet("servedPath"))
  vm.setPrototypeAccessor(fileDlCls, "servedName",
    evStrFieldGet("servedName"), evStrFieldSet("servedName"))
  vm.setPrototypeMethod(fileDlCls, "tags", evTags, 0)

  let rtConnCls = registerWrapperClass[HookEvent](vm, "RealtimeConnectRequestEvent")
  installRequestEventMembers(vm, rtConnCls)
  vm.setPrototypeAccessor(rtConnCls, "client", evClientGet)
  vm.setPrototypeAccessor(rtConnCls, "idleTimeout",
    evIdleTimeoutGet, evIdleTimeoutSet)
  vm.setPrototypeAccessor(rtConnCls, "idleTimeoutMs",
    evIdleTimeoutGet, evIdleTimeoutSet)

  let rtSubCls = registerWrapperClass[HookEvent](vm, "RealtimeSubscribeRequestEvent")
  installRequestEventMembers(vm, rtSubCls)
  vm.setPrototypeAccessor(rtSubCls, "client", evClientGet)
  vm.setPrototypeAccessor(rtSubCls, "subscriptions",
    evSubscriptionsGet, evSubscriptionsSet)

  let rtMsgCls = registerCommonEvent(vm, "RealtimeMessageEvent")
  vm.setPrototypeAccessor(rtMsgCls, "client", evClientGet)
  vm.setPrototypeAccessor(rtMsgCls, "name",
    evStrFieldGet("name"), evStrFieldSet("name"))
  vm.setPrototypeAccessor(rtMsgCls, "data",
    evStrFieldGet("data"), evStrFieldSet("data"))

  let batchCls = registerWrapperClass[HookEvent](vm, "BatchRequestEvent")
  installRequestEventMembers(vm, batchCls)
  vm.setPrototypeAccessor(batchCls, "batch",
    evJsonSyncedGet("batch"), evJsonSyncedSet("batch"))

proc wrapEvent*(vm: JsVm, ev: HookEvent, className: string): JSValue =
  let cls = vm.classId(className)
  wrapRef(vm, ev, cls)

# ---------------------------------------------------------------------------
# Public setup

proc setupModels*(vm: JsVm) =
  ## Registers Record/Collection wrapper classes, event classes and the
  ## Record/Collection JS constructors.
  setupRecordClass(vm)
  setupCollectionClass(vm)
  setupEventClasses(vm)
  vm.defineFunction("__pbNewRecord", newRecordProc, 2)
  vm.defineFunction("__pbNewCollection", newCollectionProc, 1)
  let res = vm.evalString("""
globalThis.Record = function(collection, data) { return __pbNewRecord(collection, data); };
globalThis.Collection = function(data) { return __pbNewCollection(data); };
""", "<jsvm models>")
  jsFree(vm, res)
