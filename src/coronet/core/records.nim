## Record model, persistence, finders and cascade deletion.
##
## Ports the relevant parts of PocketBase `core/record_model.go`,
## `core/record_model_auth.go`, `core/record_query.go`, `core/db.go` and
## `tools/filesystem/file.go`.

import std/[json, tables, options, strutils, algorithm, math]
import types
import fields
import filesystem
import ../tools/[security, bcrypt, inflector, randomregex, mime]

export types

# ---------------------------------------------------------------------------
# Small JSON helpers

proc ensureData(r: Record) =
  if r.data.isNil or r.data.kind != JObject:
    r.data = newJObject()

proc cloneNode(v: JsonNode): JsonNode =
  if v.isNil: newJNull() else: v.copy()

proc formatFloatCompact(f: float): string =
  if f != f: return "NaN"
  if classify(f) == fcInf: return "+Inf"
  if classify(f) == fcNegInf: return "-Inf"
  if f == trunc(f) and abs(f) < 1.0e15:
    return $int64(f)
  $f

proc jsonToStringNode(v: JsonNode): string =
  if v.isNil: return ""
  case v.kind
  of JString: v.str
  of JInt: $v.getBiggestInt()
  of JFloat: formatFloatCompact(v.getFloat())
  of JBool: (if v.bval: "true" else: "false")
  of JNull: ""
  of JArray, JObject: ""

proc nodeToFloat(v: JsonNode): float =
  if v.isNil: return 0.0
  case v.kind
  of JNull: 0.0
  of JInt: float(v.getBiggestInt())
  of JFloat: v.fnum
  of JBool: (if v.bval: 1.0 else: 0.0)
  of JString:
    let s = v.str.strip
    if s.len == 0: return 0.0
    let low = s.toLowerAscii
    if low in ["inf", "+inf", "infinity", "+infinity"]: return Inf
    if low in ["-inf", "-infinity"]: return NegInf
    if low in ["nan", "+nan", "-nan"]: return NaN
    try:
      parseFloat(s)
    except ValueError:
      0.0
  of JArray, JObject: 0.0

proc nodeToInt(v: JsonNode): int =
  if v.isNil: return 0
  case v.kind
  of JNull: 0
  of JInt: int(v.getBiggestInt())
  of JFloat:
    if v.fnum != v.fnum or v.fnum >= 9.223372036854776e18 or
       v.fnum < -9.223372036854776e18:
      0
    else:
      int(v.fnum)
  of JBool: (if v.bval: 1 else: 0)
  of JString:
    let s = v.str.strip
    if s.len == 0: return 0
    try:
      int(parseBiggestInt(s))
    except ValueError:
      try:
        let f = parseFloat(s)
        if f != f or f >= 9.223372036854776e18 or f < -9.223372036854776e18:
          0
        else:
          int(f)
      except ValueError:
        0
  of JArray, JObject: 0

proc nodeToBool(v: JsonNode): bool =
  if v.isNil: return false
  case v.kind
  of JNull: false
  of JBool: v.bval
  of JInt: v.getBiggestInt() != 0
  of JFloat: v.fnum != 0.0
  of JString:
    v.str in ["1", "t", "T", "TRUE", "true", "True"]
  of JArray, JObject: false

proc jsonToUniqueStrings(raw: JsonNode): seq[string] =
  ## Mirrors PocketBase `list.ToUniqueStringSlice` as used by select/relation/file.
  var vals: seq[string]
  if raw.isNil or raw.kind == JNull:
    discard
  elif raw.kind == JString:
    let s = raw.str
    if s.len > 0:
      if '[' in s:
        try:
          let parsed = parseJson(s)
          if parsed.kind == JArray:
            var allStrings = true
            var tmp: seq[string]
            for e in parsed.elems:
              if e.kind != JString:
                allStrings = false
                break
              tmp.add e.str
            if allStrings:
              vals = tmp
            else:
              vals = @[s]
          else:
            vals = @[s]
        except CatchableError:
          vals = @[s]
      else:
        vals = @[s]
  elif raw.kind == JArray:
    for e in raw.elems:
      vals.add jsonToStringNode(e)
  elif raw.kind in {JInt, JFloat, JBool}:
    vals.add jsonToStringNode(raw)

  var seen: seq[string]
  for v in vals:
    if v.len == 0: continue
    if v in seen: continue
    seen.add v
  result = seen

proc stringArrayJson(values: seq[string]): JsonNode =
  result = newJArray()
  for v in values:
    result.add newJString(v)

proc jsonEq(a, b: JsonNode): bool =
  if a.isNil and b.isNil: return true
  if a.isNil: return b.kind == JNull
  if b.isNil: return a.kind == JNull
  if a.kind != b.kind: return false
  case a.kind
  of JNull: true
  of JBool: a.bval == b.bval
  of JInt: a.getBiggestInt() == b.getBiggestInt()
  of JFloat: a.fnum == b.fnum
  of JString: a.str == b.str
  of JArray:
    if a.elems.len != b.elems.len: return false
    for i in 0 ..< a.elems.len:
      if not jsonEq(a.elems[i], b.elems[i]): return false
    true
  of JObject:
    if a.fields.len != b.fields.len: return false
    for k, v in a.fields:
      if not b.hasKey(k) or not jsonEq(v, b[k]): return false
    true

# ---------------------------------------------------------------------------
# Collection / ID helpers

proc findCollection(app: App, nameOrId: string): Collection =
  if app.isNil or nameOrId.len == 0: return nil
  if app.collectionsById.hasKey(nameOrId):
    return app.collectionsById[nameOrId]
  let low = nameOrId.toLowerAscii
  if app.collectionsByName.hasKey(low):
    return app.collectionsByName[low]
  # fallback: scan ids/names case-insensitively
  if true:
    for c in app.collectionsById.values:
      if not c.isNil and (c.id == nameOrId or c.name.toLowerAscii == low):
        return c
  nil

# ---------------------------------------------------------------------------
# Record construction / accessors

proc newRecord*(c: Collection): Record =
  ## Initializes a new empty record with zero values for every field.
  result = Record(collection: c, data: newJObject(), expand: nil,
                  isNew: true)
  if c.isNil: return
  for f in c.fields:
    if f.isNil: continue
    let v = f.prepareValue(result, nil)
    result.data[f.name] = if v.isNil: newJNull() else: v
  result.original = nil

proc rowValue(row: Row, col: string): DbValue =
  for i, c in row.cols:
    if c == col:
      if i < row.vals.len: return row.vals[i]
      break
  # case-insensitive fallback
  let low = col.toLowerAscii
  for i, c in row.cols:
    if c.toLowerAscii == low:
      if i < row.vals.len: return row.vals[i]
      break
  DbValue(kind: dvNull)

proc recordFromRow*(c: Collection, row: Row): Record =
  ## Builds a record from a DB row via each field's `fromDbValue` and sets
  ## `original` to a snapshot of the loaded data.
  result = Record(collection: c, data: newJObject(), expand: nil,
                  isNew: false)
  if c.isNil: return
  for f in c.fields:
    if f.isNil: continue
    let v = f.fromDbValue(result, rowValue(row, f.name))
    result.data[f.name] = if v.isNil: newJNull() else: v
  result.original = result.data.copy()
  result.isNew = result.id.len == 0

proc get*(r: Record, key: string): JsonNode =
  ## Returns the canonical JSON value for `key`, or JNull when missing.
  if r.isNil: return newJNull()
  if key == FieldNameExpand:
    if r.expand.isNil: return newJNull()
    return r.expand
  if not r.data.isNil and r.data.kind == JObject and r.data.hasKey(key):
    let v = r.data[key]
    return if v.isNil: newJNull() else: v
  if r.original != nil and r.original.kind == JObject and r.original.hasKey(key):
    let v = r.original[key]
    return if v.isNil: newJNull() else: v
  newJNull()

proc getString*(r: Record, key: string): string =
  jsonToStringNode(get(r, key))

proc getInt*(r: Record, key: string): int =
  nodeToInt(get(r, key))

proc getFloat*(r: Record, key: string): float =
  nodeToFloat(get(r, key))

proc getBool*(r: Record, key: string): bool =
  nodeToBool(get(r, key))

proc getStrings*(r: Record, key: string): seq[string] =
  jsonToUniqueStrings(get(r, key))

proc passwordFieldName(r: Record): string =
  if r != nil and not r.collection.isNil:
    for f in r.collection.fields:
      if f of PasswordField:
        return f.name
  FieldNamePassword

proc setPassword*(r: Record, plain: string) =
  ## Hashes the plain password and stores it in the record data, tracking
  ## `plainPassword` and `passwordChanged` for later validation.
  if r.isNil or r.collection.isNil: return
  ensureData(r)
  let fname = passwordFieldName(r)
  var cost = 10
  for f in r.collection.fields:
    if f of PasswordField:
      let pf = PasswordField(f)
      if pf.cost > 0:
        cost = pf.cost
      break
  var hash = ""
  if plain.len > 0:
    hash = bcryptHash(plain, cost)
  r.data[fname] = newJString(hash)
  r.plainPassword = plain
  r.passwordChanged = true

proc validatePassword*(r: Record, plain: string): bool =
  if r.isNil: return false
  let hashNode = get(r, passwordFieldName(r))
  if hashNode.isNil or hashNode.kind != JString or hashNode.str.len == 0:
    return false
  try:
    bcryptVerify(plain, hashNode.str)
  except CatchableError:
    false

proc email*(r: Record): string =
  getString(r, FieldNameEmail)

proc verified*(r: Record): bool =
  getBool(r, FieldNameVerified)

proc tokenKey*(r: Record): string =
  getString(r, FieldNameTokenKey)

proc generateTokenKey(r: Record): string =
  if r != nil and not r.collection.isNil:
    for f in r.collection.fields:
      if f.name == FieldNameTokenKey and f of TextField:
        let tf = TextField(f)
        if tf.autogeneratePattern.len > 0:
          try:
            let generated = generateRandomByPattern(tf.autogeneratePattern)
            if generated.len > 0:
              return generated
          except CatchableError:
            discard
        break
  randomString(50)

proc refreshTokenKey*(r: Record) =
  if r.isNil: return
  ensureData(r)
  r.data[FieldNameTokenKey] = newJString(generateTokenKey(r))

proc isFieldChanged*(r: Record, name: string): bool =
  if r.isNil: return false
  if r.isNew: return true
  let cur = get(r, name)
  if r.original.isNil or r.original.kind != JObject:
    return cur.kind != JNull
  if not r.original.hasKey(name):
    return cur.kind != JNull
  not jsonEq(cur, r.original[name])

proc prunePendingFiles(r: Record, fieldName: string) =
  if r.isNil or not r.newFiles.hasKey(fieldName): return
  let validNames = getStrings(r, fieldName)
  var kept: seq[UploadedFile]
  for u in r.newFiles[fieldName]:
    if u.filename in validNames:
      kept.add u
  if kept.len == 0:
    r.newFiles.del(fieldName)
  else:
    r.newFiles[fieldName] = kept

proc applyMultiModifier(r: Record, f: Field, key: string, val: JsonNode): bool =
  if key != f.name and key != "+" & f.name and key != f.name & "+" and
     key != f.name & "-":
    return false
  let existing = getStrings(r, f.name)
  var resultNames: seq[string]
  if key == f.name:
    resultNames = jsonToUniqueStrings(val)
  else:
    let incoming = jsonToUniqueStrings(val)
    if key == "+" & f.name:
      for v in incoming:
        if v notin resultNames: resultNames.add v
      for v in existing:
        if v notin resultNames: resultNames.add v
    elif key == f.name & "+":
      for v in existing:
        if v notin resultNames: resultNames.add v
      for v in incoming:
        if v notin resultNames: resultNames.add v
    else: # subtract
      for v in existing:
        if v notin incoming and v notin resultNames: resultNames.add v
  var prepared: JsonNode
  if f.isMultiple():
    prepared = f.prepareValue(r, stringArrayJson(resultNames))
  else:
    if resultNames.len > 0:
      prepared = f.prepareValue(r, newJString(resultNames[^1]))
    else:
      prepared = f.prepareValue(r, nil)
  ensureData(r)
  r.data[f.name] = if prepared.isNil: newJNull() else: prepared
  if f of FileField:
    prunePendingFiles(r, f.name)
  true

proc set*(r: Record, key: string, value: JsonNode) =
  ## Sets a field value (normalized through `prepareValue`) and applies
  ## PocketBase-style field modifiers. Unknown keys are ignored.
  if r.isNil or r.collection.isNil: return
  ensureData(r)
  let val = if value.isNil: newJNull() else: value
  if key == FieldNameExpand:
    if val.kind == JObject:
      r.expand = val.copy()
    return
  if key == FieldNamePassword:
    setPassword(r, jsonToStringNode(val))
    return

  for f in r.collection.fields:
    if f.isNil: continue
    if f of PasswordField:
      if key == f.name:
        setPassword(r, jsonToStringNode(val))
        return
      continue
    if f of AutodateField:
      if key == f.name:
        return # noop setter
      continue
    if f of TextField:
      if key == f.name:
        let pv = f.prepareValue(r, val)
        r.data[f.name] = if pv.isNil: newJNull() else: pv
        return
      if key == f.name & ":autogenerate":
        var s = jsonToStringNode(val)
        let tf = TextField(f)
        if tf.autogeneratePattern.len > 0:
          s.add generateRandomByPattern(tf.autogeneratePattern)
        let pv = f.prepareValue(r, newJString(s))
        r.data[f.name] = if pv.isNil: newJNull() else: pv
        return
      continue
    if f of NumberField:
      if key == f.name:
        let pv = f.prepareValue(r, val)
        r.data[f.name] = if pv.isNil: newJNull() else: pv
        return
      if key == f.name & "+" or key == f.name & "-":
        let cur = nodeToFloat(get(r, f.name))
        let delta = nodeToFloat(val)
        let nv = if key[key.len - 1] == '+': cur + delta else: cur - delta
        let pv = f.prepareValue(r, newJFloat(nv))
        r.data[f.name] = if pv.isNil: newJNull() else: pv
        return
      continue
    if f of SelectField or f of RelationField or f of FileField:
      if applyMultiModifier(r, f, key, val):
        return
      continue
    if key == f.name:
      let pv = f.prepareValue(r, val)
      r.data[f.name] = if pv.isNil: newJNull() else: pv
      return
    continue

# ---------------------------------------------------------------------------
# File names / new files / removed files

const NormalizeAlphabet = "abcdefghijklmnopqrstuvwxyz0123456789"

proc isExtAllowedChar(c: char): bool =
  c in {'a'..'z', 'A'..'Z', '0'..'9', '_', '.', '*', '-', '+', '=', '#'}

proc stripInvalidExtChars(s: string): string =
  result = ""
  for c in s:
    if isExtAllowedChar(c):
      result.add c

proc extractExtension(name: string): string =
  let primaryDot = name.rfind('.')
  if primaryDot < 0: return ""
  if primaryDot > 0:
    let secondaryDot = name[0 ..< primaryDot].rfind('.')
    if secondaryDot >= 0:
      return name[secondaryDot .. ^1]
  name[primaryDot .. ^1]

proc detectExtension(content: string): string =
  let mime = detectMime(content, "")
  case mime
  of "image/png": ".png"
  of "image/jpeg": ".jpg"
  of "image/gif": ".gif"
  of "image/webp": ".webp"
  of "image/svg+xml": ".svg"
  of "image/x-icon": ".ico"
  of "image/bmp": ".bmp"
  of "image/avif": ".avif"
  of "image/heic": ".heic"
  of "application/pdf": ".pdf"
  of "application/zip": ".zip"
  of "video/mp4": ".mp4"
  of "video/webm": ".webm"
  of "video/ogg": ".ogv"
  of "audio/mpeg": ".mp3"
  of "audio/wav": ".wav"
  of "audio/ogg": ".ogg"
  of "application/ogg": ".ogg"
  of "text/plain": ".txt"
  of "application/json": ".json"
  of "text/html": ".html"
  of "text/css": ".css"
  of "application/javascript", "text/javascript": ".js"
  of "application/xml", "text/xml": ".xml"
  of "application/octet-stream": ""
  else: ""

proc normalizeStoredFileName(name, content: string): string =
  var n = name
  if n.len > 300:
    n = n[n.len - 300 .. ^1]

  let originalExt = extractExtension(n)
  let cleaned = stripInvalidExtChars(originalExt).strip(chars = {'.'})
  var cleanExt = "." & cleaned
  if cleanExt == ".":
    cleanExt = detectExtension(content)
  if cleanExt.len > 20:
    cleanExt = "." & cleanExt[cleanExt.len - 20 .. ^1].strip(chars = {'.'})

  var base = n
  if originalExt.len > 0 and base.endsWith(originalExt):
    base = base[0 ..< base.len - originalExt.len]
  base = base.strip(chars = {'.'})
  var cleanName = snakecase(base)
  if cleanName.len < 3:
    cleanName.add randomStringWithAlphabet(10, NormalizeAlphabet)
  elif cleanName.len > 100:
    cleanName = cleanName[0 ..< 100]

  cleanName & "_" & randomStringWithAlphabet(10, NormalizeAlphabet) & cleanExt

proc addNewFiles*(r: Record, fieldName: string, files: seq[UploadedFile],
                  mode = "replace") =
  ## Generates PB-style stored file names and updates the record data and
  ## pending uploads table.
  if r.isNil or r.collection.isNil: return
  let f = getField(r.collection, fieldName)
  if f.isNil or not (f of FileField):
    raise newException(ValueError, "invalid or missing file field: " & fieldName)
  ensureData(r)

  var normalizedFiles: seq[UploadedFile]
  for u in files:
    var u2 = u
    if u2.fieldName.len == 0:
      u2.fieldName = fieldName
    u2.filename = normalizeStoredFileName(u2.filename, u2.content)
    normalizedFiles.add u2

  var modeNorm = mode.toLowerAscii
  if modeNorm.len == 0: modeNorm = "replace"
  if modeNorm notin ["replace", "append", "prepend"]:
    raise newException(ValueError, "invalid file mode: " & mode)

  let existingNames = getStrings(r, fieldName)
  var existingPending: seq[UploadedFile]
  if r.newFiles.hasKey(fieldName):
    existingPending = r.newFiles[fieldName]

  type Entry = tuple[name: string, isUpload: bool, upload: UploadedFile]
  var entries: seq[Entry]
  proc containsName(es: seq[Entry], n: string): bool =
    for e in es:
      if e.name == n: return true
    false

  proc addExisting(es: var seq[Entry], name: string) =
    if name.len == 0 or containsName(es, name): return
    var found = false
    for u in existingPending:
      if u.filename == name:
        es.add (name, true, u)
        found = true
        break
    if not found:
      es.add (name, false, UploadedFile())

  proc addIncoming(es: var seq[Entry]) =
    for u in normalizedFiles:
      if u.filename.len == 0 or containsName(es, u.filename): continue
      es.add (u.filename, true, u)

  if modeNorm == "replace":
    addIncoming(entries)
  elif modeNorm == "append":
    for name in existingNames: addExisting(entries, name)
    addIncoming(entries)
  else: # prepend
    addIncoming(entries)
    for name in existingNames: addExisting(entries, name)

  let isMulti = f.isMultiple()
  var finalEntries: seq[Entry]
  if isMulti:
    finalEntries = entries
  else:
    if entries.len > 0:
      finalEntries = @[entries[^1]]
    else:
      finalEntries = @[]

  var finalNames: seq[string]
  var newPending: seq[UploadedFile]
  for e in finalEntries:
    finalNames.add e.name
    if e.isUpload:
      newPending.add e.upload

  if newPending.len == 0:
    r.newFiles.del(fieldName)
  else:
    r.newFiles[fieldName] = newPending

  var prepared: JsonNode
  if isMulti:
    prepared = f.prepareValue(r, stringArrayJson(finalNames))
  elif finalNames.len > 0:
    prepared = f.prepareValue(r, newJString(finalNames[^1]))
  else:
    prepared = f.prepareValue(r, nil)
  r.data[fieldName] = if prepared.isNil: newJNull() else: prepared

proc removeFiles*(r: Record, fieldName: string, names: seq[string]) =
  ## Removes filenames from the file field value and tracks them for deletion.
  if r.isNil or r.collection.isNil: return
  let f = getField(r.collection, fieldName)
  if f.isNil or not (f of FileField): return
  ensureData(r)

  var pendingNames: seq[string]
  if r.newFiles.hasKey(fieldName):
    for u in r.newFiles[fieldName]:
      pendingNames.add u.filename

  let existing = getStrings(r, fieldName)
  var remaining: seq[string]
  for name in existing:
    if name notin names:
      remaining.add name
    else:
      if name notin pendingNames:
        if not r.deletedFiles.hasKey(fieldName):
          r.deletedFiles[fieldName] = @[]
        if name notin r.deletedFiles[fieldName]:
          r.deletedFiles[fieldName].add name

  if r.newFiles.hasKey(fieldName):
    var kept: seq[UploadedFile]
    for u in r.newFiles[fieldName]:
      if u.filename notin names:
        kept.add u
    if kept.len == 0:
      r.newFiles.del(fieldName)
    else:
      r.newFiles[fieldName] = kept

  var prepared: JsonNode
  if f.isMultiple():
    prepared = f.prepareValue(r, stringArrayJson(remaining))
  elif remaining.len > 0:
    prepared = f.prepareValue(r, newJString(remaining[^1]))
  else:
    prepared = f.prepareValue(r, nil)
  r.data[fieldName] = if prepared.isNil: newJNull() else: prepared

# ---------------------------------------------------------------------------
# Public export / serialization

proc recordToJson*(r: Record, showHidden = false): JsonNode =
  ## PocketBase public record export.
  result = newJObject()
  if r.isNil or r.collection.isNil: return
  let c = r.collection
  ensureData(r)

  proc customVisible(name: string, defaultVisible: bool): bool =
    if r.customVisibility.hasKey(name):
      return r.customVisibility[name]
    defaultVisible

  if customVisible(FieldNameCollectionId, true):
    result[FieldNameCollectionId] = newJString(c.id)
  if customVisible(FieldNameCollectionName, true):
    result[FieldNameCollectionName] = newJString(c.name)

  for f in c.fields:
    if f.isNil: continue
    var visible: bool
    if r.customVisibility.hasKey(f.name):
      visible = r.customVisibility[f.name]
    elif showHidden:
      visible = true
    else:
      visible = not f.hidden

    if not visible: continue

    if f of PasswordField:
      # PocketBase's PublicExport uses record.Get(fieldName) which for
      # password fields returns the plain component of the value (empty
      # after a successful save or a DB load); the bcrypt hash itself is
      # never serialized.
      result[f.name] = newJString(r.plainPassword)
      continue

    result[f.name] = cloneNode(get(r, f.name))

  if r.customData != nil and r.customData.kind == JObject:
    for k, v in r.customData.fields:
      if k.startsWith("@pbInternal"): continue
      if k in [FieldNameCollectionId, FieldNameCollectionName, FieldNameExpand]:
        continue
      if r.customVisibility.hasKey(k) and not r.customVisibility[k]:
        continue
      result[k] = cloneNode(v)

  if c.isAuth():
    # always hide the password and tokenKey fields, even when explicitly
    # unhid via custom visibility (PocketBase deletes them unconditionally)
    if result.hasKey(FieldNamePassword): result.delete(FieldNamePassword)
    if result.hasKey(FieldNameTokenKey): result.delete(FieldNameTokenKey)

    if not r.ignoreEmailVisibility and not getBool(r, FieldNameEmailVisibility):
      if result.hasKey(FieldNameEmail): result.delete(FieldNameEmail)

  if r.expand != nil and r.expand.kind == JObject and r.expand.fields.len > 0:
    var expandVisible = true
    if r.customVisibility.hasKey(FieldNameExpand):
      expandVisible = r.customVisibility[FieldNameExpand]
    if expandVisible:
      result[FieldNameExpand] = r.expand.copy()

# ---------------------------------------------------------------------------
# Validation

proc validateFields(app: App, r: Record) =
  if r.isNil or r.collection.isNil: return
  ensureData(r)
  var errs = newJObject()
  for f in r.collection.fields:
    if f.isNil: continue
    let err = f.validateValue(app, r)
    if not err.isNil:
      errs[f.name] = err
  if errs.len > 0:
    raise newValidationError(errs)

proc fireHook[T: HookEvent](h: Hook[T], ev: T,
                            final: proc (e: T) {.closure.} = nil) =
  if h.isNil:
    if final != nil:
      final(ev)
  else:
    h.trigger(ev, final)

proc modelRecordEvent(app: App, r: Record,
                      requestInfo: RequestInfo): ModelEvent =
  ModelEvent(app: app, model: Model(kind: mkRecord, record: r),
             requestInfo: requestInfo)

proc modelRecordErrorEvent(app: App, r: Record, requestInfo: RequestInfo,
                           error: ref CatchableError): ModelErrorEvent =
  ModelErrorEvent(app: app, model: Model(kind: mkRecord, record: r),
                  requestInfo: requestInfo, error: error)

proc modelRecordOr(e: ModelEvent, fallback: Record): Record =
  if e.model.kind == mkRecord and not e.model.record.isNil:
    e.model.record
  else:
    fallback

proc triggerModelHook[T: HookEvent](h: Hook[T], ev: T,
                                    final: proc (e: T) {.closure.}) =
  ## Runs a model hook with the existing inner hook trigger as its final
  ## callback. With no handlers bound this calls `final` directly (same cost
  ## and behaviour as before model hooks existed).
  if h.isNil or h.len == 0:
    final(ev)
  else:
    h.trigger(ev, final)

proc validateRecordInternal(app: App, r: Record, requestInfo: RequestInfo) =
  let modelHook: Hook[ModelEvent] =
    if app.isNil: nil else: app.onModelValidate
  let modelEv = modelRecordEvent(app, r, requestInfo)
  triggerModelHook(modelHook, modelEv, proc (me: ModelEvent) =
    let a = if me.app.isNil: app else: me.app
    let rec = modelRecordOr(me, r)
    let ev = RecordEvent(app: a, record: rec, requestInfo: requestInfo)
    if a.isNil or a.onRecordValidate.isNil:
      validateFields(a, rec)
    else:
      fireHook(a.onRecordValidate, ev, proc (e: RecordEvent) =
        let a2 = if e.app.isNil: a else: e.app
        let rec2 = if not e.record.isNil: e.record else: rec
        validateFields(a2, rec2)
      )
  )

proc validateRecord*(app: App, r: Record) =
  ## Runs the onRecordValidate hook chain and per-field validation.
  validateRecordInternal(app, r, nil)

# ---------------------------------------------------------------------------
# Save / unique errors / files

proc normalizeUniqueIndexError(err: ref DbError, c: Collection): ref ValidationError =
  if err.isNil or c.isNil: return nil
  var msg = err.msg.toLowerAscii
  let marker = "unique constraint failed"
  let idx = msg.find(marker)
  if idx < 0: return nil
  var rest = msg[idx + marker.len .. ^1]
  let codeIdx = rest.find(" (code")
  if codeIdx >= 0:
    rest = rest[0 ..< codeIdx]
  rest = rest.replace(",", " ")
  rest = rest.strip()
  if rest.len == 0: return nil
  let hay = " " & rest & " "
  let tableName = c.name.toLowerAscii
  var errs = newJObject()
  for f in c.fields:
    if f.isNil: continue
    let needle = " " & tableName & "." & f.name.toLowerAscii & " "
    if needle in hay:
      errs[f.name] = fieldError("validation_not_unique", "Value must be unique.")
  if errs.len == 0: return nil
  newValidationError(errs)

proc originalId(r: Record): string =
  if r.isNil: return ""
  if not r.original.isNil and r.original.kind == JObject and
     r.original.hasKey(FieldNameId):
    return jsonToStringNode(r.original[FieldNameId])
  r.id

proc loadRecordOrNil(app: App, c: Collection, id: string): Record =
  if app.isNil or app.db.isNil or c.isNil or id.len == 0: return nil
  try:
    let rowOpt = app.db.queryOne(
      "SELECT * FROM " & quoteIdent(c.name) & " WHERE " & quoteIdent("id") &
      " = ? LIMIT 1", dbValue(id))
    if rowOpt.isNone: return nil
    recordFromRow(c, rowOpt.get)
  except CatchableError:
    nil

proc deleteStorageFile(app: App, r: Record, filename: string) =
  if app.isNil or app.filesystem.isNil or r.isNil or r.collection.isNil: return
  if filename.len == 0 or '/' in filename or '\\' in filename: return
  let key = recordFileKey(r, filename)
  try:
    app.filesystem.delete(key)
  except CatchableError:
    discard
  let thumbsPrefix = r.collection.id & "/" & r.id & "/thumbs_" & filename & "/"
  try:
    app.filesystem.deletePrefix(thumbsPrefix)
  except CatchableError:
    discard

proc performSaveExecute(app: App, rec: Record, isCreate: bool,
                        filesToDelete: var seq[string],
                        uploadedKeys: var seq[string],
                        didWrite: var bool) =
  if rec.isNil or rec.collection.isNil:
    raise newException(ValueError, "invalid record")
  let c = rec.collection
  ensureData(rec)

  # "always mark superusers as verified" - PocketBase registers this as a
  # core-level hook (registerSuperuserHooks -> pbSuperusersRecordSaveExec)
  # so it applies to every _superusers save, including CLI-created accounts.
  if c.isSuperusers() and not c.getField(FieldNameVerified).isNil:
    rec.data[FieldNameVerified] = newJBool(true)

  # Autodate (and any other onRecordSave hooks on fields)
  for f in c.fields:
    if f.isNil: continue
    f.onRecordSave(app, rec)

  var oldId = rec.id
  if not isCreate:
    oldId = originalId(rec)
    if not rec.original.isNil and rec.original.kind == JObject and
       rec.original.hasKey(FieldNameId):
      if oldId != rec.id:
        raise newException(ValueError, "primary key change is not allowed")
    elif oldId.len == 0:
      oldId = rec.id

  # Auth tokenKey refresh + cross-auth-collection id uniqueness check
  if c.isAuth():
    if not isCreate:
      let lastSaved = loadRecordOrNil(app, c, oldId)
      if not lastSaved.isNil:
        let oldPass = lastSaved.getString(FieldNamePassword)
        let newPass = rec.getString(FieldNamePassword)
        if lastSaved.tokenKey() == rec.tokenKey() and
           (oldPass != newPass or lastSaved.email() != rec.email()):
          refreshTokenKey(rec)
    if rec.id.len > 0:
      if true:
        for other in app.collectionsById.values:
          if other.isNil or other.id == c.id or not other.isAuth(): continue
          if not loadRecordOrNil(app, other, rec.id).isNil:
            raise newValidationError(FieldNameId, "validation_invalid_auth_id",
                                     "Invalid or duplicated auth record id.")

  # Capture old persisted file names (for deletion after successful save).
  var oldFileNames = initTable[string, seq[string]]()
  if not isCreate:
    let oldRec = loadRecordOrNil(app, c, oldId)
    if not oldRec.isNil:
      for f in c.fields:
        if f of FileField:
          oldFileNames[f.name] = jsonToUniqueStrings(get(oldRec, f.name))

  # If pending uploads exist but the record data has not been updated, make
  # sure the generated names are represented in the record data.
  for f in c.fields:
    if not (f of FileField): continue
    if rec.newFiles.hasKey(f.name) and rec.newFiles[f.name].len > 0:
      let cur = getStrings(rec, f.name)
      var uploadNames: seq[string]
      for u in rec.newFiles[f.name]:
        uploadNames.add u.filename
      var hasAny = false
      for n in uploadNames:
        if n in cur:
          hasAny = true
          break
      if not hasAny and cur.len == 0:
        var prepared: JsonNode
        if f.isMultiple():
          prepared = f.prepareValue(rec, stringArrayJson(uploadNames))
        else:
          prepared = f.prepareValue(rec, newJString(uploadNames[^1]))
        rec.data[f.name] = if prepared.isNil: newJNull() else: prepared

  # Determine files to delete after successful commit.
  var toDelete: seq[string]
  for f in c.fields:
    if not (f of FileField): continue
    let newNames = jsonToUniqueStrings(get(rec, f.name))
    var oldNames: seq[string]
    if oldFileNames.hasKey(f.name):
      oldNames = oldFileNames[f.name]
    for old in oldNames:
      if old.len == 0 or old in newNames: continue
      if old notin toDelete:
        toDelete.add old
  for fieldName, names in rec.deletedFiles.pairs:
    let currentNames = jsonToUniqueStrings(get(rec, fieldName))
    for n in names:
      if n.len > 0 and n notin currentNames and n notin toDelete:
        toDelete.add n
  filesToDelete = toDelete

  # `var` params cannot be captured by closures, so upload keys are gathered
  # in a local seq and merged into the `uploadedKeys` param on success.
  var uploaded: seq[string]
  try:
    app.db.transaction(proc () =
      # Upload pending new files first.
      for f in c.fields:
        if not (f of FileField): continue
        if not rec.newFiles.hasKey(f.name): continue
        let uploads = rec.newFiles[f.name]
        if uploads.len == 0: continue
        if rec.id.len == 0:
          raise newException(ValueError,
            "uploading files requires the record to have a valid nonempty id")
        if app.filesystem.isNil:
          raise newException(ValueError, "filesystem is not configured")
        for u in uploads:
          let key = recordFileKey(rec, u.filename)
          app.filesystem.upload(u.content, key)
          uploaded.add key

      if isCreate:
        var cols: seq[string]
        var placeholders: seq[string]
        var params: seq[DbValue]
        for f in c.fields:
          if f.isNil: continue
          cols.add quoteIdent(f.name)
          placeholders.add "?"
          params.add f.toDbValue(rec, get(rec, f.name))
        if cols.len == 0:
          raise newException(ValueError, "collection has no fields")
        let sql = "INSERT INTO " & quoteIdent(c.name) & " (" &
                  cols.join(", ") & ") VALUES (" & placeholders.join(", ") & ")"
        discard app.db.exec(sql, params)
      else:
        var sets: seq[string]
        var params: seq[DbValue]
        for f in c.fields:
          if f.isNil: continue
          if f of TextField and TextField(f).primaryKey: continue
          if f.name == FieldNameId: continue
          sets.add quoteIdent(f.name) & " = ?"
          params.add f.toDbValue(rec, get(rec, f.name))
        if sets.len == 0:
          # collection with only a primary key: still validate existence
          discard app.db.exec("UPDATE " & quoteIdent(c.name) & " SET " &
                              quoteIdent(FieldNameId) & " = " & quoteIdent(FieldNameId) &
                              " WHERE " & quoteIdent(FieldNameId) & " = ?",
                              dbValue(oldId))
        else:
          let sql = "UPDATE " & quoteIdent(c.name) & " SET " & sets.join(", ") &
                    " WHERE " & quoteIdent(FieldNameId) & " = ?"
          params.add dbValue(oldId)
          discard app.db.exec(sql, params)
    )
    didWrite = true
    uploadedKeys = uploaded
  except DbError as de:
    for key in uploaded:
      try: app.filesystem.delete(key)
      except CatchableError: discard
    let norm = normalizeUniqueIndexError(de, c)
    if not norm.isNil:
      raise norm
    raise de
  except CatchableError as e:
    for key in uploaded:
      try: app.filesystem.delete(key)
      except CatchableError: discard
    raise e

proc fireErrorHook[T: HookEvent](h: Hook[T], ev: T) =
  if h.isNil: return
  try:
    h.trigger(ev)
  except CatchableError:
    discard

proc triggerModelErrorHook[T: HookEvent](h: Hook[T], ev: T,
                                         final: proc (e: T) {.closure.}) =
  ## Runs a model error hook with the inner record error hook as final; handler
  ## exceptions are swallowed just like record error hooks.
  if h.isNil or h.len == 0:
    try:
      final(ev)
    except CatchableError:
      discard
  else:
    try:
      h.trigger(ev, final)
    except CatchableError:
      discard

proc preCreateAutogen(r: Record) =
  if r.isNil or r.collection.isNil or not r.isNew: return
  ensureData(r)
  let c = r.collection
  for f in c.fields:
    if f of TextField:
      let tf = TextField(f)
      if tf.autogeneratePattern.len > 0 and getString(r, tf.name).len == 0:
        try:
          r.data[tf.name] = newJString(generateRandomByPattern(tf.autogeneratePattern))
        except ValueError as e:
          raise newException(ValueError,
            "failed to autogenerate \"" & tf.name & "\" value: " & e.msg)
  if c.isAuth() and getString(r, FieldNameTokenKey).len == 0:
    refreshTokenKey(r)

proc saveRecord*(app: App, r: Record, validate = true,
                 requestInfo: RequestInfo = nil) =
  ## Creates or updates a record, firing the PocketBase record hook chain.
  if r.isNil or r.collection.isNil:
    raise newException(ValueError, "invalid record")
  if app.isNil:
    raise newException(ValueError, "invalid app")
  ensureData(r)
  let isCreate = r.isNew
  var current = r
  if isCreate:
    preCreateAutogen(current)

  var saveErr: ref CatchableError = nil
  var didWrite = false
  var filesToDelete: seq[string]
  var uploadedKeys: seq[string]

  try:
    let modelMain = if isCreate: app.onModelCreate else: app.onModelUpdate
    let modelEv = modelRecordEvent(app, current, requestInfo)
    triggerModelHook(modelMain, modelEv, proc (me: ModelEvent) =
      if me.model.kind == mkRecord and not me.model.record.isNil:
        current = me.model.record
      let a = if me.app.isNil: app else: me.app
      let recMain = if isCreate: a.onRecordCreate else: a.onRecordUpdate
      let ev = RecordEvent(app: a, record: current, requestInfo: requestInfo)
      fireHook(recMain, ev, proc (e: RecordEvent) =
        if not e.record.isNil: current = e.record
        let a2 = if e.app.isNil: a else: e.app
        if me.model.kind == mkRecord: me.model.record = current
        if validate:
          validateRecordInternal(a2, current, requestInfo)
        let rec = current
        let modelExec = if isCreate: a2.onModelCreateExecute
                        else: a2.onModelUpdateExecute
        let mev2 = modelRecordEvent(a2, rec, requestInfo)
        triggerModelHook(modelExec, mev2, proc (me2: ModelEvent) =
          if me2.model.kind == mkRecord and not me2.model.record.isNil:
            current = me2.model.record
          let a3 = if me2.app.isNil: a2 else: me2.app
          if me2.model.kind == mkRecord: me2.model.record = current
          let recExec = if isCreate: a3.onRecordCreateExecute
                        else: a3.onRecordUpdateExecute
          let exEv = RecordEvent(app: a3, record: current, requestInfo: requestInfo)
          fireHook(recExec, exEv, proc (e2: RecordEvent) =
            if not e2.record.isNil: current = e2.record
            let a4 = if e2.app.isNil: a3 else: e2.app
            if me2.model.kind == mkRecord: me2.model.record = current
            performSaveExecute(a4, current, isCreate, filesToDelete,
                               uploadedKeys, didWrite)
          )
        )
      )
    )
  except CatchableError as e:
    saveErr = e

  if not saveErr.isNil:
    if isCreate:
      current.isNew = true
    let errEv = modelRecordErrorEvent(app, current, requestInfo, saveErr)
    let modelErrHook = if isCreate: app.onModelAfterCreateError
                       else: app.onModelAfterUpdateError
    triggerModelErrorHook(modelErrHook, errEv, proc (me: ModelErrorEvent) =
      let rec = modelRecordOr(me, current)
      let a = if me.app.isNil: app else: me.app
      let err = if not me.error.isNil: me.error else: saveErr
      let recErrEv = RecordErrorEvent(app: a, record: rec,
                                      requestInfo: requestInfo,
                                      error: cast[ref Exception](err))
      if isCreate:
        fireErrorHook(a.onRecordAfterCreateError, recErrEv)
      else:
        fireErrorHook(a.onRecordAfterUpdateError, recErrEv)
    )
    raise saveErr

  if didWrite:
    current.isNew = false
    current.original = current.data.copy()
    current.plainPassword = ""
    current.passwordChanged = false
    current.newFiles.clear()
    current.deletedFiles.clear()

  # The after-success hooks (or, when the outermost transaction rolls back,
  # the after-error hooks) and the deletion of the replaced/old storage files
  # run only once the OUTERMOST transaction completes, like PocketBase's
  # TxInfo.OnComplete. Outside a transaction `onTxComplete` runs immediately.
  let recFinal = current
  let isCreateFinal = isCreate
  let toDelete = filesToDelete
  let uploads = uploadedKeys
  let reqInfo = requestInfo
  app.db.onTxComplete(proc (committed: bool) =
    if committed:
      for name in toDelete:
        deleteStorageFile(app, recFinal, name)
      let modelOkHook = if isCreateFinal: app.onModelAfterCreateSuccess
                        else: app.onModelAfterUpdateSuccess
      let mev = modelRecordEvent(app, recFinal, reqInfo)
      triggerModelHook(modelOkHook, mev, proc (me: ModelEvent) =
        let rec = modelRecordOr(me, recFinal)
        let a = if me.app.isNil: app else: me.app
        let recEv = RecordEvent(app: a, record: rec, requestInfo: reqInfo)
        if isCreateFinal:
          fireHook(a.onRecordAfterCreateSuccess, recEv)
        else:
          fireHook(a.onRecordAfterUpdateSuccess, recEv)
      )
    else:
      # The enclosing transaction was rolled back: the record changes were
      # undone, so cleanup the freshly uploaded files and fire the
      # after-error hooks instead of the success ones.
      if not app.filesystem.isNil:
        for key in uploads:
          try:
            app.filesystem.delete(key)
          except CatchableError:
            discard
      if isCreateFinal:
        recFinal.isNew = true
      let rbErr = newException(ValueError, "the transaction was rolled back")
      let errEv = modelRecordErrorEvent(app, recFinal, reqInfo, rbErr)
      let modelErrHook = if isCreateFinal: app.onModelAfterCreateError
                         else: app.onModelAfterUpdateError
      triggerModelErrorHook(modelErrHook, errEv, proc (me: ModelErrorEvent) =
        let rec = modelRecordOr(me, recFinal)
        let a = if me.app.isNil: app else: me.app
        let err = if not me.error.isNil: me.error else: rbErr
        let recErrEv = RecordErrorEvent(app: a, record: rec,
                                        requestInfo: reqInfo,
                                        error: cast[ref Exception](err))
        if isCreateFinal:
          fireErrorHook(a.onRecordAfterCreateError, recErrEv)
        else:
          fireErrorHook(a.onRecordAfterUpdateError, recErrEv)
      )
  )

# ---------------------------------------------------------------------------
# Delete + cascade

proc deleteRecord*(app: App, r: Record, requestInfo: RequestInfo = nil)

proc findCachedCollectionRefs(app: App, target: Collection):
    seq[tuple[coll: Collection, relFields: seq[Field]]] =
  result = @[]
  if app.isNil or target.isNil: return
  for c in app.collectionsById.values:
    if c.isNil: continue
    var fields: seq[Field]
    for f in c.fields:
      if f of RelationField:
        let rf = RelationField(f)
        if rf.collectionId == target.id:
          fields.add f
    if fields.len > 0:
      result.add (c, fields)
  result.sort(proc (a, b: tuple[coll: Collection, relFields: seq[Field]]): int =
    cmp(a.coll.name, b.coll.name))

proc cascadeDeleteRefs(app: App, mainRec: Record,
    refs: seq[tuple[coll: Collection, relFields: seq[Field]]]) =
  for entry in refs:
    let rc = entry.coll
    if rc.isView(): continue
    for field in entry.relFields:
      let rf = RelationField(field)
      let table = quoteIdent(rc.name)
      let col = quoteIdent(rf.name)
      while true:
        var sql = "SELECT " & quoteIdent("id") & " FROM " & table & " WHERE "
        var params: seq[DbValue]
        if rf.isMultiple():
          let je = "json_each(CASE WHEN iif(json_valid(" & col &
                   "), json_type(" & col & ")='array', 0) THEN " & col &
                   " ELSE json_array(" & col & ") END)"
          sql.add "EXISTS (SELECT 1 FROM " & je &
                  " AS __je__ WHERE __je__.value = ?)"
        else:
          sql.add col & " = ?"
        params.add dbValue(mainRec.id)
        if rc.id == mainRec.collection.id:
          sql.add " AND " & quoteIdent("id") & " != ?"
          params.add dbValue(mainRec.id)
        sql.add " LIMIT 8000"
        let rows = app.db.query(sql, params)
        if rows.len == 0: break
        var refIds: seq[string]
        for row in rows:
          let rid = row["id"].getStr
          if rid.len > 0: refIds.add rid
        for refId in refIds:
          let refRec = loadRecordOrNil(app, rc, refId)
          if refRec.isNil: continue
          var ids = getStrings(refRec, rf.name)
          for i in countdown(ids.len - 1, 0):
            if ids[i] == mainRec.id:
              ids.delete(i)
              break
          if rf.cascadeDelete and ids.len == 0:
            deleteRecord(app, refRec)
            continue
          if rf.required and ids.len == 0:
            raise newException(ValueError,
              "the record cannot be deleted because it is part of a required reference in record " &
              refRec.id & " (" & rc.name & " collection)")
          if rf.isMultiple():
            refRec.set(rf.name, stringArrayJson(ids))
          else:
            if ids.len > 0:
              refRec.set(rf.name, newJString(ids[^1]))
            else:
              refRec.set(rf.name, newJString(""))
          saveRecord(app, refRec, validate = false)
        if rows.len < 8000: break

proc deleteRecordFiles(app: App, r: Record) =
  if app.isNil or app.filesystem.isNil or r.isNil or r.collection.isNil: return
  if r.id.len == 0: return
  let prefix = r.collection.id & "/" & r.id
  try:
    app.filesystem.deletePrefix(prefix)
  except CatchableError:
    discard

proc deleteRecord*(app: App, r: Record, requestInfo: RequestInfo = nil) =
  ## Deletes a record, firing hooks, cascading relation references and
  ## removing stored files.
  if r.isNil or r.collection.isNil:
    raise newException(ValueError, "invalid record")
  if app.isNil:
    raise newException(ValueError, "invalid app")
  if r.collection.isView():
    raise newException(ValueError, "view records cannot be deleted")

  var current = r
  var delErr: ref CatchableError = nil

  try:
    let modelEv = modelRecordEvent(app, current, requestInfo)
    triggerModelHook(app.onModelDelete, modelEv, proc (me: ModelEvent) =
      if me.model.kind == mkRecord and not me.model.record.isNil:
        current = me.model.record
      let a = if me.app.isNil: app else: me.app
      let ev = RecordEvent(app: a, record: current, requestInfo: requestInfo)
      fireHook(a.onRecordDelete, ev, proc (e: RecordEvent) =
        if not e.record.isNil: current = e.record
        let a2 = if e.app.isNil: a else: e.app
        if me.model.kind == mkRecord: me.model.record = current
        let rec = current
        if rec.isNew or rec.id.len == 0:
          raise newException(ValueError,
            "the model can be deleted only if it is existing and has a non-empty primary key")
        let mev2 = modelRecordEvent(a2, rec, requestInfo)
        triggerModelHook(a2.onModelDeleteExecute, mev2, proc (me2: ModelEvent) =
          if me2.model.kind == mkRecord and not me2.model.record.isNil:
            current = me2.model.record
          let a3 = if me2.app.isNil: a2 else: me2.app
          if me2.model.kind == mkRecord: me2.model.record = current
          let exEv = RecordEvent(app: a3, record: current, requestInfo: requestInfo)
          fireHook(a3.onRecordDeleteExecute, exEv, proc (e2: RecordEvent) =
            if not e2.record.isNil: current = e2.record
            let a4 = if e2.app.isNil: a3 else: e2.app
            if me2.model.kind == mkRecord: me2.model.record = current
            let rec2 = current
            let refs = findCachedCollectionRefs(a4, rec2.collection)
            a4.db.transaction(proc () =
              discard a4.db.exec(
                "DELETE FROM " & quoteIdent(rec2.collection.name) &
                " WHERE " & quoteIdent(FieldNameId) & " = ?",
                dbValue(rec2.id))
              cascadeDeleteRefs(a4, rec2, refs)
            )
          )
        )
      )
    )
  except CatchableError as e:
    delErr = e

  if not delErr.isNil:
    let errEv = modelRecordErrorEvent(app, current, requestInfo, delErr)
    triggerModelErrorHook(app.onModelAfterDeleteError, errEv,
                          proc (me: ModelErrorEvent) =
      let rec = modelRecordOr(me, current)
      let a = if me.app.isNil: app else: me.app
      let err = if not me.error.isNil: me.error else: delErr
      fireErrorHook(a.onRecordAfterDeleteError,
        RecordErrorEvent(app: a, record: rec, requestInfo: requestInfo,
                         error: cast[ref Exception](err)))
    )
    raise delErr

  # The storage files removal and the after-success hook run only once the
  # OUTERMOST transaction completes (on rollback the after-error hook fires
  # instead and the files are kept, since the record itself is restored).
  let recFinal = current
  app.db.onTxComplete(proc (committed: bool) =
    if committed:
      deleteRecordFiles(app, recFinal)
      let mev = modelRecordEvent(app, recFinal, requestInfo)
      triggerModelHook(app.onModelAfterDeleteSuccess, mev,
                       proc (me: ModelEvent) =
        let rec = modelRecordOr(me, recFinal)
        let a = if me.app.isNil: app else: me.app
        fireHook(a.onRecordAfterDeleteSuccess,
                 RecordEvent(app: a, record: rec, requestInfo: requestInfo))
      )
    else:
      let rbErr = newException(ValueError, "the transaction was rolled back")
      let errEv = modelRecordErrorEvent(app, recFinal, requestInfo, rbErr)
      triggerModelErrorHook(app.onModelAfterDeleteError, errEv,
                            proc (me: ModelErrorEvent) =
        let rec = modelRecordOr(me, recFinal)
        let a = if me.app.isNil: app else: me.app
        let err = if not me.error.isNil: me.error else: rbErr
        fireErrorHook(a.onRecordAfterDeleteError,
          RecordErrorEvent(app: a, record: rec, requestInfo: requestInfo,
                           error: cast[ref Exception](err)))
      ))

proc truncateCollection*(app: App, c: Collection) =
  ## Deletes all records of a collection through `deleteRecord` so cascades
  ## and file cleanup run. View collections cannot be truncated.
  if c.isNil: return
  if c.isView():
    var e = newException(ValidationError,
      "view collections cannot be truncated since they don't store their own records")
    e.errors = newJObject()
    raise e
  if app.isNil or app.db.isNil: return

  app.db.transaction(proc () =
    while true:
      let rows = app.db.query(
        "SELECT * FROM " & quoteIdent(c.name) & " LIMIT 500")
      if rows.len == 0: break
      var recs: seq[Record]
      for row in rows:
        recs.add recordFromRow(c, row)
      for rec in recs:
        deleteRecord(app, rec)
  )

# ---------------------------------------------------------------------------
# Finders

proc findRecordById*(app: App, collectionNameOrId, id: string): Record =
  let c = findCollection(app, collectionNameOrId)
  if c.isNil: return nil
  loadRecordOrNil(app, c, id)

proc findRecordsByIds*(app: App, collectionNameOrId: string,
                       ids: seq[string]): seq[Record] =
  result = @[]
  let c = findCollection(app, collectionNameOrId)
  if c.isNil or ids.len == 0: return
  if app.isNil or app.db.isNil: return
  try:
    var placeholders: seq[string]
    var params: seq[DbValue]
    for id in ids:
      placeholders.add "?"
      params.add dbValue(id)
    let rows = app.db.query(
      "SELECT * FROM " & quoteIdent(c.name) & " WHERE " & quoteIdent("id") &
      " IN (" & placeholders.join(", ") & ")", params)
    var byId = initTable[string, Record]()
    for row in rows:
      let rec = recordFromRow(c, row)
      byId[rec.id] = rec
    for id in ids:
      if byId.hasKey(id):
        result.add byId[id]
  except CatchableError:
    discard

proc findFirstRecordByData*(app: App, collectionNameOrId, field: string,
                            value: JsonNode): Record =
  let c = findCollection(app, collectionNameOrId)
  if c.isNil: return nil
  let f = getField(c, field)
  if f.isNil: return nil
  if app.isNil or app.db.isNil: return nil
  try:
    let dummy = Record(collection: c, data: newJObject(), isNew: true)
    let prepared = f.prepareValue(dummy, value)
    let dbVal = f.toDbValue(dummy, prepared)
    let rowOpt = app.db.queryOne(
      "SELECT * FROM " & quoteIdent(c.name) & " WHERE " &
      quoteIdent(f.name) & " = ? LIMIT 1", dbVal)
    if rowOpt.isNone: return nil
    recordFromRow(c, rowOpt.get)
  except CatchableError:
    nil

proc findAuthRecordByEmail*(app: App, collectionNameOrId, email: string): Record =
  let c = findCollection(app, collectionNameOrId)
  if c.isNil or not c.isAuth(): return nil
  if app.isNil or app.db.isNil: return nil
  try:
    let rowOpt = app.db.queryOne(
      "SELECT * FROM " & quoteIdent(c.name) & " WHERE " &
      quoteIdent(FieldNameEmail) & " = ? COLLATE NOCASE LIMIT 1",
      dbValue(email))
    if rowOpt.isNone: return nil
    recordFromRow(c, rowOpt.get)
  except CatchableError:
    nil

proc countRecords*(app: App, c: Collection, whereSql = "",
                   params: Params = @[]): int =
  if app.isNil or app.db.isNil or c.isNil: return 0
  var sql = "SELECT COUNT(*) AS cnt FROM " & quoteIdent(c.name)
  let w = whereSql.strip
  if w.len > 0:
    if w.toLowerAscii.startsWith("where "):
      sql.add " " & w
    else:
      sql.add " WHERE (" & w & ")"
  try:
    if params.len > 0:
      int(app.db.scalar(sql, params).getInt)
    else:
      int(app.db.scalar(sql).getInt)
  except CatchableError:
    0
