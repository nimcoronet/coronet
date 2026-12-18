## Records CRUD REST API (port of PocketBase `apis/record_crud.go`,
## `apis/record_helpers.go` and the API-facing part of
## `core/record_query_expand.go`).

import std/[json, strutils, options, tables, math, os, times]
import ../core/[types, request, collections_db, records, resolver, fields,
                 expand, logs as coreLogs]
import ../core/fields as coreFields
import ../tools/[search, picker, security, inflector, bcrypt]
import ../db/[sqlite, query]
import ./helpers

export types

const
  PasswordConfirmField = "passwordConfirm"
  OldPasswordField = "oldPassword"
  DefaultMaxBodySize = 32'i64 * 1024 * 1024
  DefaultFileMaxSize = 5'i64 * 1024 * 1024
  DefaultJsonMaxSize = 1'i64 * 1024 * 1024
  DefaultEditorMaxSize = 5'i64 * 1024 * 1024
  RateLimitersStoreKey = "__pbRateLimiters__"

# ---------------------------------------------------------------------------
# Small JSON / value helpers

proc cloneNode(v: JsonNode): JsonNode =
  if v.isNil: newJNull() else: v.copy()

proc delKey(node: JsonNode, key: string) =
  if not node.isNil and node.kind == JObject and node.hasKey(key):
    node.delete(key)

proc castString(v: JsonNode): string =
  if v.isNil: return ""
  case v.kind
  of JString: v.str
  of JInt: $v.getBiggestInt()
  of JFloat:
    let f = v.fnum
    if f == trunc(f) and abs(f) < 1.0e15: $int64(f) else: $f
  of JBool: (if v.bval: "true" else: "false")
  of JNull: ""
  of JArray, JObject: ""

proc castBool(v: JsonNode, default = false): bool =
  if v.isNil: return default
  case v.kind
  of JBool: v.bval
  of JInt: v.getBiggestInt() != 0
  of JFloat: v.fnum != 0.0
  of JString: v.str in ["1", "t", "T", "TRUE", "true", "True"]
  else: default

proc jsonUniqueStrings(raw: JsonNode): seq[string] =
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
              if e.kind == JString:
                tmp.add e.str
              else:
                allStrings = false
                break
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
      if e.kind == JString:
        vals.add e.str
      elif e.kind in {JInt, JFloat, JBool}:
        vals.add castString(e)
  elif raw.kind in {JInt, JFloat, JBool}:
    vals.add castString(raw)
  for v in vals:
    if v.len > 0 and v notin result:
      result.add v

proc stringArrayJson(values: seq[string]): JsonNode =
  result = newJArray()
  for v in values:
    result.add newJString(v)

proc hasSuperuserAuth(info: RequestInfo): bool =
  info != nil and info.auth != nil and info.auth.isSuperuser

proc ensureData(r: Record) =
  if not r.isNil and (r.data.isNil or r.data.kind != JObject):
    r.data = newJObject()

proc originalNode(r: Record, name: string): JsonNode =
  if r.isNil or r.original.isNil or r.original.kind != JObject or
     not r.original.hasKey(name):
    return nil
  r.original[name]

proc originalStr(r: Record, name: string): string =
  castString(originalNode(r, name))

proc originalBool(r: Record, name: string): bool =
  castBool(originalNode(r, name), false)

proc splitExpandsParam(info: RequestInfo): seq[string] =
  result = @[]
  if info.isNil or info.query.isNil or info.query.kind != JObject:
    return
  let n = info.query.getOrDefault("expand")
  if n.isNil or n.kind != JString or n.str.len == 0:
    return
  for part in n.str.split(','):
    result.add part

# ---------------------------------------------------------------------------
# Request body binding

proc buildRequestInfo(e: RequestEvent): RequestInfo =
  ## Builds a RequestInfo compatible with PB's cached RequestInfo (without
  ## mutating the raw body with synthetic multipart filename entries).
  result = RequestInfo(
    httpMethod: e.request.httpMethod,
    context: RequestContextDefault,
    query: newJObject(),
    headers: newJObject(),
    body: newJObject(),
    auth: e.auth,
  )
  for (k, v) in e.request.query:
    if not result.query.hasKey(k):
      result.query[k] = newJString(v)
  if not e.request.headers.isNil:
    for k, v in e.request.headers:
      let nk = k.toLowerAscii.replace("-", "_")
      if not result.headers.hasKey(nk):
        result.headers[nk] = newJString($v)
  let rawBody = e.body
  if not rawBody.isNil and rawBody.kind == JObject:
    result.body = rawBody.copy()
  for key in ["__pbInfoContext", "infoContext"]:
    if e.store.hasKey(key):
      let n = e.store[key]
      if not n.isNil and n.kind == JString:
        result.context = n.str

proc prepareRequestInfo(e: RequestEvent): RequestInfo =
  ## Mirrors `RequestInfo()` / `BindBody()` error handling for the record API.
  if e.request.body.len > 0:
    let ct = e.header("Content-Type").toLowerAscii
    let accepted = ct.startsWith("application/json") or
      ct.startsWith("multipart/form-data") or
      ct.startsWith("application/x-www-form-urlencoded") or
      ct.startsWith("text/xml") or
      ct.startsWith("application/xml")
    # An empty Content-Type header with a body is treated as unsupported by Go,
    # except when our in-process test helper defaults it to application/json.
    if not accepted:
      raise badRequestError("Unsupported Content-Type.")
  try:
    discard e.body
  except CatchableError:
    raise badRequestError()
  buildRequestInfo(e)

# ---------------------------------------------------------------------------
# Field modifier resolution

proc fieldForKey(c: Collection, key: string): Field =
  if c.isNil: return nil
  for f in c.fields:
    if f.isNil: continue
    if f of TextField:
      if key == f.name or key == f.name & ":autogenerate": return f
    elif f of NumberField:
      if key == f.name or key == f.name & "+" or key == f.name & "-": return f
    elif f of SelectField or f of RelationField or f of FileField:
      if key == f.name or key == "+" & f.name or key == f.name & "+" or
         key == f.name & "-":
        return f
    elif f of PasswordField:
      if key == f.name: return f
    elif f of AutodateField:
      if key == f.name: return f
    else:
      if key == f.name: return f
  nil

proc setIfFieldExists(record: Record, key: string, value: JsonNode): Field =
  if record.isNil or record.collection.isNil: return nil
  let f = fieldForKey(record.collection, key)
  if f.isNil: return nil
  record.set(key, value)
  f

proc freshRecordCopy(r: Record): Record =
  result = newRecord(r.collection)
  result.isNew = r.isNew
  ensureData(result)
  for f in r.collection.fields:
    if f.isNil: continue
    let v = get(r, f.name)
    result.data[f.name] = if v.isNil: newJNull() else: v.copy()

proc sortedKeysByLen(keys: seq[string]): seq[string] =
  result = keys
  for i in 1 ..< result.len:
    let cur = result[i]
    var j = i - 1
    while j >= 0 and result[j].len > cur.len:
      result[j + 1] = result[j]
      dec j
    result[j + 1] = cur

proc replaceModifiers(record: Record, data: JsonNode): JsonNode =
  if data.isNil or data.kind != JObject:
    return newJObject()
  result = data.copy()
  if data.fields.len == 0:
    return
  let recCopy = freshRecordCopy(record)
  var keys: seq[string] = @[]
  for k, _ in data.fields:
    keys.add k
  keys = sortedKeysByLen(keys)
  for k in keys:
    let f = fieldForKey(record.collection, k)
    if f.isNil: continue
    recCopy.set(k, data[k])
    delKey(result, k)
    if f of PasswordField:
      result[f.name] = newJString(recCopy.plainPassword)
    else:
      let nv = get(recCopy, f.name)
      result[f.name] = if nv.isNil: newJNull() else: nv.copy()

# ---------------------------------------------------------------------------
# Record data from request (files + modifiers + hidden strip)

proc recordDataFromRequest(e: RequestEvent, info: RequestInfo,
                           record: Record): JsonNode =
  # Use the raw parsed form/json map (without the synthetic multipart file
  # filename entries that RequestInfo adds) so file modifiers behave like PB.
  let originalBody =
    if not e.bodyData.isNil and e.bodyData.kind == JObject: e.bodyData.copy()
    elif info.body.isNil: newJObject()
    elif info.body.kind == JObject: info.body.copy()
    else: newJObject()
  var outData = replaceModifiers(record, originalBody)
  let superuser = hasSuperuserAuth(info)
  let isAuth = record.collection.isAuth

  let ct = e.header("Content-Type").toLowerAscii
  if ct.startsWith("multipart/form-data"):
    var uploadByKey = initTable[string, seq[UploadedFile]]()
    var uploadFieldByKey = initTable[string, string]()
    var uploadKeyOrder: seq[string] = @[]
    for f in record.collection.fields:
      if f.isNil or not (f of FileField): continue
      let base = f.name
      for key in [base, "+" & base, base & "+"]:
        let files = e.filesFor(key)
        if files.len > 0:
          if not uploadByKey.hasKey(key):
            uploadKeyOrder.add key
          uploadByKey[key] = files
          uploadFieldByKey[key] = base

    if uploadByKey.len > 0:
      let recCopy = freshRecordCopy(record)
      var allKeys: seq[string] = @[]
      for k, _ in outData.fields:
        if k notin allKeys: allKeys.add k
      for k in uploadKeyOrder:
        if k notin allKeys: allKeys.add k
      allKeys = sortedKeysByLen(allKeys)
      var second = outData.copy()

      for k in allKeys:
        if uploadByKey.hasKey(k):
          let base = uploadFieldByKey[k]
          let field = record.collection.getField(base)
          if field.isNil or not (field of FileField): continue
          let files = uploadByKey[k]
          if k == base:
            var existingText: seq[string] = @[]
            if originalBody.hasKey(base):
              let ev = originalBody[base]
              if not ev.isNil and ev.kind != JNull:
                existingText = jsonUniqueStrings(ev)
            addNewFiles(recCopy, base, files, "replace")
            if existingText.len > 0:
              let uploadNames = recCopy.getStrings(base)
              var combined: seq[string] = @[]
              for n in existingText:
                if n.len > 0 and n notin combined: combined.add n
              for n in uploadNames:
                if n.len > 0 and n notin combined: combined.add n
              ensureData(recCopy)
              var prepared: JsonNode
              if field.isMultiple():
                prepared = field.prepareValue(recCopy, stringArrayJson(combined))
              elif combined.len > 0:
                prepared = field.prepareValue(recCopy, newJString(combined[^1]))
              else:
                prepared = field.prepareValue(recCopy, nil)
              recCopy.data[base] = if prepared.isNil: newJNull() else: prepared
          elif k.startsWith("+"):
            addNewFiles(recCopy, base, files, "prepend")
          else: # base & "+"
            addNewFiles(recCopy, base, files, "append")
          delKey(second, k)
          let nv = get(recCopy, base)
          second[base] = if nv.isNil: newJNull() else: nv.copy()
        else:
          let field = fieldForKey(record.collection, k)
          if field.isNil: continue
          recCopy.set(k, second[k])
          delKey(second, k)
          if field of PasswordField:
            second[field.name] = newJString(recCopy.plainPassword)
          else:
            let nv = get(recCopy, field.name)
            second[field.name] = if nv.isNil: newJNull() else: nv.copy()
      outData = second

      # Strip hidden fields for non-superusers and only keep pending uploads
      # for fields that survive the hidden field check.
      if not superuser:
        for f in record.collection.fields:
          if f.isNil or not f.hidden: continue
          if isAuth and f.name == FieldNamePassword: continue
          delKey(outData, f.name)
      for base, files in recCopy.newFiles.pairs:
        if files.len == 0: continue
        var skip = false
        if not superuser:
          let fld = record.collection.getField(base)
          if not fld.isNil and fld.hidden and
             not (isAuth and fld.name == FieldNamePassword):
            skip = true
        if not skip:
          record.newFiles[base] = files
      return outData

  if not superuser:
    for f in record.collection.fields:
      if f.isNil or not f.hidden: continue
      if isAuth and f.name == FieldNamePassword: continue
      delKey(outData, f.name)
  outData

# ---------------------------------------------------------------------------
# Auth form validation (port of forms/record_upsert.go)

type
  FormAccessLevel = enum
    faDefault, faManager, faSuperuser

  RecordForm = ref object
    app: App
    record: Record
    accessLevel: FormAccessLevel
    password, passwordConfirm, oldPassword: string
    disablePasswordValidations: bool
    requestInfo: RequestInfo

proc newRecordForm(app: App, record: Record): RecordForm =
  RecordForm(app: app, record: record, accessLevel: faDefault)

proc grantManagerAccess(form: RecordForm) =
  form.accessLevel = faManager

proc grantSuperuserAccess(form: RecordForm) =
  form.accessLevel = faSuperuser

proc hasManageAccess(form: RecordForm): bool =
  form.accessLevel in {faManager, faSuperuser}

proc setApp(form: RecordForm, app: App) =
  if not app.isNil: form.app = app

proc setRecord(form: RecordForm, record: Record) =
  if not record.isNil: form.record = record

proc load(form: RecordForm, data: JsonNode) =
  let c = form.record.collection
  let isAuth = not c.isNil and c.isAuth
  form.password = ""
  form.passwordConfirm = ""
  form.oldPassword = ""
  if isAuth:
    if data.hasKey(FieldNamePassword):
      form.password = castString(data[FieldNamePassword])
    if data.hasKey(PasswordConfirmField):
      form.passwordConfirm = castString(data[PasswordConfirmField])
    if data.hasKey(OldPasswordField):
      form.oldPassword = castString(data[OldPasswordField])

  for k, v in data.fields:
    if k == FieldNameExpand: continue
    if isAuth and (k == PasswordConfirmField or k == OldPasswordField):
      continue
    let f = setIfFieldExists(form.record, k, v)
    if f.isNil: continue
    # extra hidden-field guard for non-superusers
    if form.accessLevel != faSuperuser and f.hidden and
       (not isAuth or f.name != FieldNamePassword):
      var orig: JsonNode = originalNode(form.record, f.name)
      if not orig.isNil: orig = orig.copy()
      else: orig = f.prepareValue(form.record, nil)
      ensureData(form.record)
      form.record.data[f.name] = if orig.isNil: newJNull() else: orig

proc validateFormFields(form: RecordForm) =
  let c = form.record.collection
  if c.isNil or not c.isAuth: return
  let isNew = form.record.isNew
  let original = form.record.original
  let manage = form.hasManageAccess()
  var errs = newJObject()

  # email: direct changes require manage access on updates
  if not isNew and not manage:
    let origEmail =
      if original != nil and original.kind == JObject and
         original.hasKey(FieldNameEmail):
        castString(original[FieldNameEmail])
      else: ""
    if form.record.getString(FieldNameEmail) != origEmail:
      errs[FieldNameEmail] = fieldError("validation_values_mismatch",
        "Values don't match.")

  # verified: direct changes require manage access
  if not manage:
    let origVerified = originalBool(form.record, FieldNameVerified)
    if form.record.getBool(FieldNameVerified) != origVerified:
      errs[FieldNameVerified] = fieldError("validation_values_mismatch",
        "Values don't match.")

  let disable = form.disablePasswordValidations
  if not disable and (isNew or form.passwordConfirm != "" or
     form.oldPassword != ""):
    if form.password.len == 0:
      errs[FieldNamePassword] = fieldError("validation_required",
        "Cannot be blank.")
  if not disable and (isNew or form.password != "" or form.oldPassword != ""):
    if form.passwordConfirm.len == 0:
      errs[PasswordConfirmField] = fieldError("validation_required",
        "Cannot be blank.")
  if not disable:
    if not errs.hasKey(PasswordConfirmField) and
       form.passwordConfirm != form.password:
      errs[PasswordConfirmField] = fieldError("validation_values_mismatch",
        "Values don't match.")

  if not disable and not isNew and not manage and
     (form.password != "" or form.passwordConfirm != ""):
    var oldErr: JsonNode = nil
    if form.oldPassword.len == 0:
      oldErr = fieldError("validation_required", "Cannot be blank.")
    else:
      var ok = false
      if original != nil and original.kind == JObject and
         original.hasKey(FieldNamePassword):
        let hash = castString(original[FieldNamePassword])
        if hash.len > 0:
          try:
            ok = bcryptVerify(form.oldPassword, hash)
          except CatchableError:
            ok = false
      if not ok:
        oldErr = fieldError("validation_invalid_old_password",
          "Missing or invalid old password.")
    if not oldErr.isNil:
      errs[OldPasswordField] = oldErr

  if errs.fields.len > 0:
    raise newValidationError(errs)

proc submit(form: RecordForm) =
  form.validateFormFields()
  saveRecord(form.app, form.record, validate = true,
             requestInfo = form.requestInfo)

# ---------------------------------------------------------------------------
# Enrichment / expansion fetch

proc cloneRequestInfoContext(info: RequestInfo, context: string): RequestInfo =
  if info.isNil:
    return RequestInfo(context: context)
  RequestInfo(
    httpMethod: info.httpMethod,
    context: context,
    query: info.query,
    headers: info.headers,
    body: info.body,
    auth: info.auth,
  )

proc triggerRecordEnrichHooks(app: App, info: RequestInfo,
                              records: seq[Record],
                              finalizer: proc () {.closure.}) =
  if app.isNil or app.onRecordEnrich.isNil:
    if not finalizer.isNil: finalizer()
    return
  var idx = 0
  proc iterate(a: App) =
    while idx < records.len and records[idx].isNil:
      inc idx
    if idx >= records.len:
      if not finalizer.isNil: finalizer()
      return
    let rec = records[idx]
    inc idx
    let ev = RecordEnrichEvent(app: a, record: rec, requestInfo: info)
    a.onRecordEnrich.trigger(ev, proc (ee: RecordEnrichEvent) =
      iterate(if ee.app.isNil: a else: ee.app)
    )
  iterate(app)

proc autoResolveRecordsFlags(app: App, records: seq[Record],
                             info: RequestInfo) =
  if records.len == 0 or records[0].isNil or records[0].collection.isNil:
    return
  let c = records[0].collection
  if hasSuperuserAuth(info):
    for rec in records:
      if rec.isNil: continue
      for f in c.fields:
        if f.isNil: continue
        if c.isAuth and f.name in [FieldNamePassword, FieldNameTokenKey]:
          continue
        rec.customVisibility[f.name] = true
      rec.ignoreEmailVisibility = true
  if not c.isAuth:
    return
  var mapped = initTable[string, Record]()
  for rec in records:
    if not rec.isNil:
      mapped[rec.id] = rec
  if info != nil and not info.auth.isNil and mapped.hasKey(info.auth.id):
    mapped[info.auth.id].ignoreEmailVisibility = true
  if c.manageRule.isNone or c.manageRule.get.len == 0:
    return
  let manageRule = c.manageRule.get
  for rec in records:
    if rec.isNil or rec.id.len == 0: continue
    var ok = false
    try:
      ok = recordMatchesRule(app, c, rec.id, manageRule, info)
    except CatchableError:
      ok = false
    if ok:
      rec.ignoreEmailVisibility = true

proc expandFetchApi(app: App, originalInfo: RequestInfo): ExpandFetchFunc =
  let infoClone = cloneRequestInfoContext(originalInfo, "expand")
  result = proc (relField: RelationField, relIds: seq[string]): seq[Record] =
    if app.isNil:
      raise newException(ValueError, "missing app")
    let relCollection = findCollection(app, relField.collectionId)
    if relCollection.isNil:
      raise newException(ValueError, "missing related collection")
    if relIds.len == 0:
      return @[]
    var q = newSelect(quoteIdent(relCollection.name))
    q.selects = @[columnify(relCollection.name) & ".*"]
    if not hasSuperuserAuth(infoClone):
      if relField.hidden:
        raise newException(ValueError,
          "only superusers can expand hidden field \"" & relField.name & "\"")
      if relCollection.viewRule.isNone:
        raise newException(ValueError,
          "only superusers can view collection \"" & relCollection.name &
          "\" records")
      let vr = relCollection.viewRule.get
      if vr.len > 0:
        let resolver = newRecordFieldResolver(app, relCollection, infoClone, true)
        let (expr, params) = buildFilterExpr(vr, resolver)
        if expr.len > 0:
          q.andWhere(expr, params)
        resolver.updateQuery(q)

    var placeholders: seq[string] = @[]
    var idParams: Params = @[]
    for id in relIds:
      let p = nextParamName("p")
      placeholders.add ":" & p
      idParams.add (p, dbValue(id))
    q.andWhere(quoteColumnName(columnify(relCollection.name) & ".id") &
      " IN (" & placeholders.join(",") & ")", idParams)
    let rows = app.db.query(q.build(), q.params)
    var records: seq[Record] = @[]
    for row in rows:
      records.add recordFromRow(relCollection, row)

    triggerRecordEnrichHooks(app, infoClone, records, proc () =
      try:
        autoResolveRecordsFlags(app, records, infoClone)
      except CatchableError as err:
        coreLogs.logWarn(app,
          "Failed to apply autoResolveRecordsFlags for the expanded records",
          %*{"error": err.msg})
    )
    records

proc defaultEnrichRecords(app: App, info: RequestInfo,
                          records: seq[Record], expands: seq[string]) =
  try:
    autoResolveRecordsFlags(app, records, info)
  except CatchableError as err:
    coreLogs.logWarn(app, "failed to resolve records flags",
      %*{"error": err.msg})
  if expands.len > 0:
    try:
      let failed = expandRecords(app, records, expands, expandFetchApi(app, info))
      if failed.len > 0:
        var errs = newJObject()
        for k, v in failed.pairs:
          errs[k] = newJString(v)
        coreLogs.logWarn(app, "failed to expand records",
          %*{"errors": errs})
    except CatchableError as err:
      coreLogs.logWarn(app, "failed to expand records",
        %*{"error": err.msg})

proc enrichRecordsWithInfo*(app: App, info: RequestInfo,
                            records: seq[Record],
                            defaultExpands: seq[string] = @[]) =
  if app.isNil or records.len == 0:
    return
  var expands = defaultExpands
  for p in splitExpandsParam(info):
    expands.add p
  triggerRecordEnrichHooks(app, info, records, proc () =
    defaultEnrichRecords(app, info, records, expands)
  )

proc enrichRecordWithInfo*(app: App, info: RequestInfo, record: Record,
                           defaultExpands: seq[string] = @[]) =
  if record.isNil: return
  enrichRecordsWithInfo(app, info, @[record], defaultExpands)

proc enrichRecords*(e: RequestEvent, records: seq[Record],
                    defaultExpands: seq[string] = @[]) =
  let info = buildRequestInfo(e)
  enrichRecordsWithInfo(e.app, info, records, defaultExpands)

proc enrichRecord*(e: RequestEvent, record: Record,
                   defaultExpands: seq[string] = @[]) =
  let info = buildRequestInfo(e)
  enrichRecordWithInfo(e.app, info, record, defaultExpands)

# ---------------------------------------------------------------------------
# Response writer + fields picker

proc applyFieldsPicker(data: JsonNode, fields: string): JsonNode =
  if fields.len == 0: return data
  try:
    result = pickFields(data, fields)
  except CatchableError:
    raise badRequestError()

proc jsonResponse(e: RequestEvent, status: int, data: JsonNode) =
  var outNode = data
  let fieldsParam = e.queryParam("fields")
  if status >= 200 and status <= 299 and fieldsParam.len > 0:
    outNode = applyFieldsPicker(data, fieldsParam)
  e.json(status, outNode)

# ---------------------------------------------------------------------------
# Rate limits (inline collection-action checks)

proc jsonStr(n: JsonNode, key: string, default = ""): string =
  if n.isNil or n.kind != JObject: return default
  let v = n.getOrDefault(key)
  if not v.isNil and v.kind == JString: v.str else: default

proc jsonBool(n: JsonNode, key: string, default = false): bool =
  if n.isNil or n.kind != JObject: return default
  let v = n.getOrDefault(key)
  if not v.isNil and v.kind == JBool: v.bval else: default

proc jsonInt(n: JsonNode, key: string, default = 0'i64): int64 =
  if n.isNil or n.kind != JObject: return default
  let v = n.getOrDefault(key)
  if v.isNil: return default
  case v.kind
  of JInt: v.getBiggestInt().int64
  of JFloat: int64(v.getFloat())
  else: default

proc rateLimitsConfig(app: App): JsonNode =
  if app.isNil or app.settings.isNil or app.settings.kind != JObject:
    return newJObject()
  let cfg = app.settings.getOrDefault("rateLimits")
  if cfg.isNil or cfg.kind != JObject: newJObject() else: cfg

proc stringList(n: JsonNode, key: string): seq[string] =
  result = @[]
  if n.isNil or n.kind != JObject: return
  let arr = n.getOrDefault(key)
  if arr.isNil or arr.kind != JArray: return
  for item in arr:
    if not item.isNil and item.kind == JString:
      result.add item.str

proc skipRateLimit(e: RequestEvent): bool =
  if e.isNil or e.app.isNil: return true
  let cfg = rateLimitsConfig(e.app)
  if not jsonBool(cfg, "enabled"): return true
  if e.isSuperuserAuth(): return true
  let ip = realIp(e)
  if isIPInList(stringList(cfg, "excludedIPs"), ip): return true
  false

proc findRateLimitRule(cfg: JsonNode, searchLabels: seq[string],
                       audiences: seq[string]): tuple[rule: JsonNode, ok: bool] =
  var rules: seq[JsonNode] = @[]
  let rulesNode = cfg.getOrDefault("rules")
  if not rulesNode.isNil and rulesNode.kind == JArray:
    for item in rulesNode:
      if not item.isNil and item.kind == JObject:
        rules.add item
  var prefixRules: seq[int] = @[]
  for i, label in searchLabels:
    for j in 0 ..< rules.len:
      let r = rules[j]
      let rLabel = jsonStr(r, "label")
      let rAudience = jsonStr(r, "audience")
      if label == rLabel and (audiences.len == 0 or rAudience in audiences):
        return (r, true)
      if i == 0 and rLabel.endsWith("/"):
        prefixRules.add j
    if prefixRules.len > 0:
      for j in prefixRules:
        let r = rules[j]
        let rLabel = jsonStr(r, "label")
        let rAudience = jsonStr(r, "audience")
        if (label & "/").startsWith(rLabel) and
           (audiences.len == 0 or rAudience in audiences):
          return (r, true)
  (nil, false)

proc getRateLimitersRoot(e: RequestEvent): JsonNode =
  if e.app.store.hasKey(RateLimitersStoreKey):
    let v = e.app.store[RateLimitersStoreKey]
    if not v.isNil and v.kind == JObject:
      return v
  result = newJObject()
  e.app.store[RateLimitersStoreKey] = result

proc rateLimitAllowed(e: RequestEvent, rtId: string, maxAllowed: int,
                      durationSecs: int64, audience: string): bool =
  if audience == "@guest" and not e.auth.isNil:
    return true
  if audience == "@auth" and e.auth.isNil:
    return true
  let clientKey = realIp(e)
  if clientKey.len == 0:
    return true
  let root = getRateLimitersRoot(e)
  var limiter = root.getOrDefault(rtId)
  if limiter.isNil or limiter.kind != JObject:
    limiter = newJObject()
    limiter["maxAllowed"] = newJInt(BiggestInt(maxAllowed))
    limiter["interval"] = newJInt(BiggestInt(durationSecs))
    limiter["clients"] = newJObject()
    root[rtId] = limiter
  var clients = limiter.getOrDefault("clients")
  if clients.isNil or clients.kind != JObject:
    clients = newJObject()
    limiter["clients"] = clients
  let maxVal = int(jsonInt(limiter, "maxAllowed", maxAllowed.int64))
  let interval = jsonInt(limiter, "interval", durationSecs)
  let nowUnix = getTime().toUnix()
  var client = clients.getOrDefault(clientKey)
  if client.isNil or client.kind != JObject:
    client = newJObject()
    client["available"] = newJInt(BiggestInt(maxVal))
    client["start"] = newJInt(BiggestInt(nowUnix))
    clients[clientKey] = client
  var available = int(jsonInt(client, "available", maxVal.int64))
  let start = jsonInt(client, "start", nowUnix)
  if nowUnix - start >= interval:
    available = maxVal
    client["start"] = newJInt(BiggestInt(nowUnix))
  var allowed = false
  if available > 0:
    dec available
    allowed = true
  client["available"] = newJInt(BiggestInt(available))
  allowed

proc checkCollectionRateLimit(e: RequestEvent, collection: Collection,
                              baseTags: seq[string]) =
  if skipRateLimit(e) or collection.isNil: return
  let cfg = rateLimitsConfig(e.app)
  var labels: seq[string] = @[]
  var rtId = collection.id & e.request.path
  for tag in baseTags:
    rtId.add tag
    labels.add collection.name & ":" & tag
  for tag in baseTags:
    labels.add "*:" & tag
  labels.add e.request.httpMethod.toUpperAscii & " " & e.request.path
  labels.add e.request.path
  let audiences =
    if e.auth.isNil: @["", "@guest"] else: @["", "@auth"]
  let found = findRateLimitRule(cfg, labels, audiences)
  if found.ok:
    let rmax = int(jsonInt(found.rule, "maxRequests"))
    let rdur = jsonInt(found.rule, "duration")
    let aud = jsonStr(found.rule, "audience")
    if not rateLimitAllowed(e, rtId & aud, rmax, rdur, aud):
      raise tooManyRequestsError()

proc timingRateExceeded(e: RequestEvent, collectionId: string): bool =
  let cfg = rateLimitsConfig(e.app)
  if not jsonBool(cfg, "enabled"): return false
  if e.isSuperuserAuth(): return false
  let ip = realIp(e)
  if isIPInList(stringList(cfg, "excludedIPs"), ip): return false
  not rateLimitAllowed(e, "@pb_list_timing_check_" & collectionId, 3, 3, "")

proc timingDelayMs(softMax = 500): int =
  let s = randomString(8)
  var h = 0
  for ch in s:
    h = (h * 31 + ord(ch)) mod softMax
  h

proc checkForSuperuserOnlyRuleFields(info: RequestInfo) =
  if info.isNil or info.query.isNil or info.query.kind != JObject:
    return
  if hasSuperuserAuth(info):
    return # superusers can filter by any rule field
  for param in ["filter", "sort"]:
    if not info.query.hasKey(param): continue
    let v = castString(info.query[param])
    if v.len == 0: continue
    for field in ["@collection.", "@request."]:
      if field in v:
        raise forbiddenError("Only superusers can filter by " & field)

# ---------------------------------------------------------------------------
# Record fetch helpers

proc findRecordByIdWithRule(app: App, c: Collection, id, rule: string,
                            info: RequestInfo): Record =
  if app.isNil or c.isNil or id.len == 0: return nil
  var q = newSelect(quoteIdent(c.name))
  q.selects = @[columnify(c.name) & ".*"]
  let p = nextParamName("p")
  q.andWhere(quoteIdent(c.name) & "." & quoteIdent(FieldNameId) & " = :" & p,
    @[(p, dbValue(id))])
  if rule.len > 0:
    let resolver = newRecordFieldResolver(app, c, info, true)
    let (expr, params) = buildFilterExpr(rule, resolver)
    if expr.len > 0:
      q.andWhere(expr, params)
    resolver.updateQuery(q)
  q.limit = 1
  let rows = app.db.query(q.build(), q.params)
  if rows.len == 0: return nil
  recordFromRow(c, rows[0])

proc cloneCollectionForRule(c: Collection, suffix: string): Collection =
  Collection(
    id: c.id & suffix,
    name: c.name & columnify(suffix),
    kind: c.kind,
    system: c.system,
    fields: c.fields,
    indexes: c.indexes,
    listRule: c.listRule,
    viewRule: c.viewRule,
    createRule: c.createRule,
    updateRule: c.updateRule,
    deleteRule: c.deleteRule,
    created: c.created,
    updated: c.updated,
    viewQuery: c.viewQuery,
    authRule: c.authRule,
    manageRule: c.manageRule,
    authOptions: c.authOptions,
  )

proc buildDummyCte(dummyCollection: Collection, dummyRecord: Record):
    tuple[cteSql: string, dummyParams: Params] =
  var selects: seq[string] = @[]
  var params: Params = @[]
  for f in dummyCollection.fields:
    if f.isNil: continue
    let pname = "__pb_create__" & columnify(f.name)
    let val = f.toDbValue(dummyRecord, get(dummyRecord, f.name))
    params.add (pname, val)
    selects.add ":" & pname & " AS " & quoteIdent(f.name)
  let cteSql = "WITH " & quoteIdent(dummyCollection.name) &
    " AS (SELECT " & selects.join(", ") & ")"
  (cteSql, params)

proc execCteQuery(app: App, cteSql: string, q: SelectQuery): bool =
  let sql = cteSql & " " & q.build()
  let rows = app.db.query(sql, q.params)
  rows.len > 0

proc applyManageRule(app: App, info: RequestInfo, c: Collection,
                     q: var SelectQuery): bool =
  if c.isNil or not c.isAuth: return false
  if c.manageRule.isNone or c.manageRule.get.len == 0: return false
  if info.isNil or info.auth.isNil: return false
  try:
    let resolver = newRecordFieldResolver(app, c, info, true)
    let (expr, params) = buildFilterExpr(c.manageRule.get, resolver)
    if expr.len > 0:
      q.andWhere(expr, params)
    resolver.updateQuery(q)
    true
  except CatchableError:
    false

proc checkCreateRules(app: App, c: Collection, info: RequestInfo,
                      record: Record): bool =
  ## Evaluates createRule and (optional) manageRule against a dummy CTE row.
  ## Returns true when manage access is granted by manageRule.
  if c.createRule.isNone: return false
  let dummyRandomPart = "__pb_create__" & pseudorandomString(6)
  let dummyCollection = cloneCollectionForRule(c, dummyRandomPart)
  ensureData(record)
  var dummyRecord = Record(
    collection: dummyCollection,
    data: if record.data.isNil: newJObject() else: record.data.copy(),
    isNew: true,
  )
  ensureData(dummyRecord)
  if dummyRecord.id.len == 0:
    dummyRecord.data[FieldNameId] = newJString("__temp_id__" & dummyRandomPart)
  if not dummyCollection.getField(FieldNameVerified).isNil:
    dummyRecord.data[FieldNameVerified] = newJBool(false)
  let (cteSql, dummyParams) = buildDummyCte(dummyCollection, dummyRecord)

  let rule = c.createRule.get
  if rule.len > 0:
    var q = newSelect(dummyCollection.name)
    q.selects = @["(1)"]
    q.params.mergeParamsInto(dummyParams)
    try:
      let resolver = newRecordFieldResolver(app, dummyCollection, info, true)
      let (expr, params) = buildFilterExpr(rule, resolver)
      if expr.len > 0:
        q.andWhere(expr, params)
      resolver.updateQuery(q)
      q.limit = 1
      if not execCteQuery(app, cteSql, q):
        raise badRequestError("Failed to create record.")
    except ApiError:
      raise
    except CatchableError:
      raise badRequestError("Failed to create record.")

  var granted = false
  if dummyCollection.isAuth and info != nil and not info.auth.isNil and
     dummyCollection.manageRule.isSome and dummyCollection.manageRule.get.len > 0:
    var q2 = newSelect(dummyCollection.name)
    q2.selects = @["(1)"]
    q2.params.mergeParamsInto(dummyParams)
    if applyManageRule(app, info, dummyCollection, q2):
      q2.limit = 1
      try:
        if execCteQuery(app, cteSql, q2):
          granted = true
      except CatchableError:
        granted = false
  granted

# ---------------------------------------------------------------------------
# Core compatibility hooks (superuser guards/side effects, proxy cleanup)

proc proxyCollectionRows(app: App, name, collectionId, recordId: string): seq[Record] =
  result = @[]
  if app.isNil or app.db.isNil: return
  let pc = findCollection(app, name)
  if pc.isNil: return
  try:
    let rows = app.db.query(
      "SELECT * FROM " & quoteIdent(pc.name) &
      " WHERE `collectionRef` = ? AND `recordRef` = ?",
      dbValue(collectionId), dbValue(recordId))
    for row in rows:
      result.add recordFromRow(pc, row)
  except CatchableError:
    result = @[]

proc deleteProxyRecords(app: App, name, collectionId, recordId: string,
                        requestInfo: RequestInfo = nil) =
  for rec in proxyCollectionRows(app, name, collectionId, recordId):
    try:
      deleteRecord(app, rec, requestInfo)
    except CatchableError:
      discard

proc registerRecordCompatHooks(app: App) =
  if app.isNil: return

  # superuser cannot be deleted if it is the only existing one
  discard app.onRecordDelete.tagged(CollectionNameSuperusers).bind(
    HookHandler[RecordEvent](
      id: "nimbaseRecordsCrudSuperuserDeleteGuard", priority: -100,
      fn: proc (e: RecordEvent) =
        var total = 0
        try:
          let c = findCollection(e.app, CollectionNameSuperusers)
          if not c.isNil:
            total = countRecords(e.app, c)
        except CatchableError:
          total = 0
        if total <= 1:
          raise badRequestError("You can't delete the only existing superuser.")
        e.next()
    ))

  # superusers are always verified (+ installer cleanup on create)
  let superuserSave = HookHandler[RecordEvent](
    id: "nimbaseRecordsCrudSuperuserSaveExec", priority: -99,
    fn: proc (e: RecordEvent) =
      if not e.record.isNil and not e.record.collection.isNil and
         e.record.collection.isSuperusers():
        if not e.record.collection.getField(FieldNameVerified).isNil:
          ensureData(e.record)
          e.record.data[FieldNameVerified] = newJBool(true)
      let wasNew = not e.record.isNil and e.record.isNew
      e.next()
      if wasNew and not e.record.isNil and
         e.record.email() != "__pbinstaller@example.com":
        let installer = findAuthRecordByEmail(e.app, CollectionNameSuperusers,
          "__pbinstaller@example.com")
        if not installer.isNil:
          try:
            deleteRecord(e.app, installer, e.requestInfo)
          except CatchableError:
            discard
  )
  discard app.onRecordCreateExecute.tagged(CollectionNameSuperusers).bind(superuserSave)
  discard app.onRecordUpdateExecute.tagged(CollectionNameSuperusers).bind(superuserSave)

  # verified upgrade -> remove external auths + refresh tokenKey
  discard app.onRecordUpdateExecute.bind(HookHandler[RecordEvent](
    id: "pbExternalAuthVerifiedUpgrade", priority: 99,
    fn: proc (e: RecordEvent) =
      if not e.record.isNil and not e.record.collection.isNil and
         e.record.collection.isAuth and not e.record.isNew:
        let wasVerified = originalBool(e.record, FieldNameVerified)
        if not wasVerified and e.record.getBool(FieldNameVerified):
          let rows = proxyCollectionRows(e.app, CollectionNameExternalAuths,
            e.record.collection.id, e.record.id)
          if rows.len > 0:
            for rec in rows:
              try:
                deleteRecord(e.app, rec, e.requestInfo)
              except CatchableError:
                discard
            refreshTokenKey(e.record)
      e.next()
  ))

  # OTPs are reset on tokenKey change (runs after the update execute)
  discard app.onRecordUpdateExecute.bind(HookHandler[RecordEvent](
    id: "pbOTPsResetOnTokenKeyChange", priority: 99,
    fn: proc (e: RecordEvent) =
      let oldTok = if e.record.isNil: "" else: originalStr(e.record, FieldNameTokenKey)
      e.next()
      if not e.record.isNil and not e.record.collection.isNil and
         e.record.collection.isAuth and not e.record.isNew:
        if originalNode(e.record, FieldNameTokenKey) != nil and
           oldTok != e.record.getString(FieldNameTokenKey):
          deleteProxyRecords(e.app, CollectionNameOTPs,
            e.record.collection.id, e.record.id, e.requestInfo)
  ))

  # password change -> remove authOrigins and mfas (after successful update)
  discard app.onRecordUpdate.bind(HookHandler[RecordEvent](
    id: "pbAuthOriginsMfaResetOnPasswordChange", priority: 99,
    fn: proc (e: RecordEvent) =
      e.next()
      if not e.record.isNil and not e.record.collection.isNil and
         e.record.collection.isAuth and not e.record.isNew:
        let oldHash = originalStr(e.record, FieldNamePassword)
        let newHash = e.record.getString(FieldNamePassword)
        if oldHash != newHash:
          deleteProxyRecords(e.app, CollectionNameAuthOrigins,
            e.record.collection.id, e.record.id, e.requestInfo)
          deleteProxyRecords(e.app, CollectionNameMFAs,
            e.record.collection.id, e.record.id, e.requestInfo)
  ))

  # deleting an auth record removes its linked proxy records
  discard app.onRecordDeleteExecute.bind(HookHandler[RecordEvent](
    id: "pbRecordRefDeleteCleanup", priority: 99,
    fn: proc (e: RecordEvent) =
      e.next()
      if e.record.isNil or e.record.collection.isNil or
         not e.record.collection.isAuth:
        return
      let cid = e.record.collection.id
      let rid = e.record.id
      deleteProxyRecords(e.app, CollectionNameAuthOrigins, cid, rid, e.requestInfo)
      deleteProxyRecords(e.app, CollectionNameMFAs, cid, rid, e.requestInfo)
      deleteProxyRecords(e.app, CollectionNameExternalAuths, cid, rid, e.requestInfo)
      deleteProxyRecords(e.app, CollectionNameOTPs, cid, rid, e.requestInfo)
  ))

# ---------------------------------------------------------------------------
# Handlers

proc recordsList*(e: RequestEvent) =
  let collection = findCollection(e.app, e.pathParam("collection"))
  if collection.isNil:
    raise notFoundError("Missing collection context.")

  checkCollectionRateLimit(e, collection, @["list"])
  let info = prepareRequestInfo(e)
  let superuser = hasSuperuserAuth(info)

  if collection.listRule.isNone and not superuser:
    raise forbiddenError("Only superusers can perform this action.")

  checkForSuperuserOnlyRuleFields(info)

  var baseQuery = newSelect(quoteIdent(collection.name))
  baseQuery.selects = @[columnify(collection.name) & ".*"]
  let resolver = newRecordFieldResolver(e.app, collection, info, true)

  if not superuser and collection.listRule.isSome and
     collection.listRule.get.len > 0:
    try:
      let (expr, params) = buildFilterExpr(collection.listRule.get, resolver)
      if expr.len > 0:
        baseQuery.andWhere(expr, params)
    except CatchableError:
      raise badRequestError()

  resolver.setAllowHiddenFields(superuser)

  var searchRes: SearchResult
  try:
    var provider = newProvider(resolver)
    provider = provider.withQuery(baseQuery)
    provider = provider.withCountCol(if collection.isView: "id" else: "_rowid_")
    searchRes = provider.parseAndExec(e.app.db, e.request.rawQuery)
  except CatchableError:
    raise badRequestError()

  var records: seq[Record] = @[]
  for row in searchRes.rows:
    records.add recordFromRow(collection, row)

  var items = newJArray()
  for rec in records:
    items.add recordJson(rec)
  var resultJson = newJObject()
  resultJson["items"] = items
  resultJson["page"] = newJInt(BiggestInt(searchRes.page))
  resultJson["perPage"] = newJInt(BiggestInt(searchRes.perPage))
  resultJson["totalItems"] = newJInt(BiggestInt(searchRes.totalItems))
  resultJson["totalPages"] = newJInt(BiggestInt(searchRes.totalPages))

  let ev = inherit(e, RecordsListRequestEvent(
    collection: collection, records: records, result: resultJson))
  e.app.onRecordsListRequest.trigger(ev, proc (ev: RecordsListRequestEvent) =
    let evApp = if ev.app.isNil: e.app else: ev.app
    try:
      enrichRecordsWithInfo(evApp, info, ev.records)
    except ApiError as ae:
      raise ae
    except CatchableError:
      raise internalError("Failed to enrich records.")

    # randomized timing throttle for failed empty searches
    if not superuser and collection.listRule.isSome and
       collection.listRule.get.len > 0 and ev.records.len == 0 and
       info.query != nil and info.query.kind == JObject and
       info.query.hasKey("filter") and castString(info.query["filter"]).len > 0:
      if timingRateExceeded(e, collection.id):
        let delay = timingDelayMs(500)
        if delay > 0:
          sleep(delay)

    var outResult = ev.result
    if outResult.isNil:
      outResult = newJObject()
    if cast[pointer](outResult) == cast[pointer](resultJson):
      var newItems = newJArray()
      for rec in ev.records:
        newItems.add recordJson(rec)
      outResult["items"] = newItems

    let fieldsParam = e.queryParam("fields")
    if fieldsParam.len > 0:
      var picked = outResult.copy()
      if picked.hasKey("items"):
        try:
          picked["items"] = pickFields(picked["items"], fieldsParam)
        except CatchableError:
          raise badRequestError()
      e.json(200, picked)
    else:
      e.json(200, outResult)
  )

proc recordView*(e: RequestEvent) =
  let collection = findCollection(e.app, e.pathParam("collection"))
  if collection.isNil:
    raise notFoundError("Missing collection context.")

  checkCollectionRateLimit(e, collection, @["view"])
  let recordId = e.pathParam("id")
  if recordId.len == 0:
    raise notFoundError()

  let info = prepareRequestInfo(e)
  let superuser = hasSuperuserAuth(info)

  if collection.viewRule.isNone and not superuser:
    raise forbiddenError("Only superusers can perform this action.")

  var record: Record = nil
  try:
    if not superuser and collection.viewRule.isSome and
       collection.viewRule.get.len > 0:
      record = findRecordByIdWithRule(e.app, collection, recordId,
        collection.viewRule.get, info)
    else:
      record = findRecordById(e.app, collection.id, recordId)
  except CatchableError:
    record = nil
  if record.isNil:
    raise notFoundError()

  let ev = inherit(e, RecordRequestEvent(collection: collection, record: record))
  e.app.onRecordViewRequest.trigger(ev, proc (ev: RecordRequestEvent) =
    let evApp = if ev.app.isNil: e.app else: ev.app
    try:
      enrichRecordWithInfo(evApp, info, ev.record)
    except ApiError as ae:
      raise ae
    except CatchableError:
      raise internalError("Failed to enrich record.")
    jsonResponse(e, 200, recordJson(ev.record))
  )

proc recordCreate*(e: RequestEvent) =
  let collection = findCollection(e.app, e.pathParam("collection"))
  if collection.isNil:
    raise notFoundError("Missing collection context.")
  if collection.isView:
    raise badRequestError("Unsupported collection type.")

  checkCollectionRateLimit(e, collection, @["create"])
  let info = prepareRequestInfo(e)
  let superuser = hasSuperuserAuth(info)
  if not superuser and collection.createRule.isNone:
    raise forbiddenError("Only superusers can perform this action.")

  let record = newRecord(collection)
  var data: JsonNode
  try:
    data = recordDataFromRequest(e, info, record)
  except ApiError as ae:
    raise ae
  except CatchableError:
    raise badRequestError("Failed to read the submitted data.")

  var skipPlainPasswordValidators = false
  if info.context == RequestContextOAuth2 and not data.hasKey(FieldNamePassword):
    let pwd = randomString(30)
    data[FieldNamePassword] = newJString(pwd)
    data[PasswordConfirmField] = newJString(pwd)
    skipPlainPasswordValidators = true

  info.body = data.copy()
  e.bodyData = data.copy()
  e.parsedBodyFlag = true

  let form = newRecordForm(e.app, record)
  form.requestInfo = info
  if superuser:
    form.grantSuperuserAccess()
  form.load(data)
  if skipPlainPasswordValidators:
    form.disablePasswordValidations = true
    record.plainPassword = ""

  if not superuser and collection.createRule.isSome:
    try:
      let granted = checkCreateRules(e.app, collection, info, record)
      if granted and not form.hasManageAccess():
        form.grantManagerAccess()
    except ApiError as ae:
      raise ae
    except CatchableError:
      raise badRequestError("Failed to create record.")

  let ev = inherit(e, RecordRequestEvent(collection: collection, record: record))
  e.app.onRecordCreateRequest.trigger(ev, proc (ev: RecordRequestEvent) =
    form.setApp(if ev.app.isNil: e.app else: ev.app)
    form.setRecord(if ev.record.isNil: record else: ev.record)
    try:
      form.submit()
    except ValidationError as ve:
      raise badRequestError("Failed to create record.", ve.errors)
    except ApiError as ae:
      raise ae
    except CatchableError:
      raise badRequestError("Failed to create record.")
    let rec = form.record
    try:
      enrichRecordWithInfo(form.app, info, rec)
    except ApiError as ae:
      raise ae
    except CatchableError:
      raise internalError("Failed to enrich record.")
    jsonResponse(e, 200, recordJson(rec))
  )

proc recordUpdate*(e: RequestEvent) =
  let collection = findCollection(e.app, e.pathParam("collection"))
  if collection.isNil:
    raise notFoundError("Missing collection context.")
  if collection.isView:
    raise badRequestError("Unsupported collection type.")

  checkCollectionRateLimit(e, collection, @["update"])
  let recordId = e.pathParam("id")
  if recordId.len == 0:
    raise notFoundError()

  let info = prepareRequestInfo(e)
  let superuser = hasSuperuserAuth(info)
  if not superuser and collection.updateRule.isNone:
    raise forbiddenError("Only superusers can perform this action.")

  var record = findRecordById(e.app, collection.id, recordId)
  if record.isNil:
    raise notFoundError()

  var data: JsonNode
  try:
    data = recordDataFromRequest(e, info, record)
  except ApiError as ae:
    raise ae
  except CatchableError:
    raise badRequestError("Failed to read the submitted data.")

  info.body = data.copy()
  e.bodyData = data.copy()
  e.parsedBodyFlag = true

  if not superuser and collection.updateRule.isSome and
     collection.updateRule.get.len > 0:
    var ruleRecord: Record = nil
    try:
      ruleRecord = findRecordByIdWithRule(e.app, collection, recordId,
        collection.updateRule.get, info)
    except CatchableError:
      ruleRecord = nil
    if ruleRecord.isNil:
      raise notFoundError()
    record = ruleRecord

  let form = newRecordForm(e.app, record)
  form.requestInfo = info
  if superuser:
    form.grantSuperuserAccess()
  form.load(data)

  if not form.hasManageAccess() and collection.isAuth and
     collection.manageRule.isSome and collection.manageRule.get.len > 0 and
     info.auth != nil:
    var ok = false
    try:
      ok = recordMatchesRule(e.app, collection, record.id,
        collection.manageRule.get, info)
    except CatchableError:
      ok = false
    if ok:
      form.grantManagerAccess()

  let ev = inherit(e, RecordRequestEvent(collection: collection, record: record))
  e.app.onRecordUpdateRequest.trigger(ev, proc (ev: RecordRequestEvent) =
    form.setApp(if ev.app.isNil: e.app else: ev.app)
    form.setRecord(if ev.record.isNil: record else: ev.record)
    try:
      form.submit()
    except ValidationError as ve:
      raise badRequestError("Failed to update record.", ve.errors)
    except ApiError as ae:
      raise ae
    except CatchableError:
      raise badRequestError("Failed to update record.")
    let rec = form.record
    try:
      enrichRecordWithInfo(form.app, info, rec)
    except ApiError as ae:
      raise ae
    except CatchableError:
      raise internalError("Failed to enrich record.")
    jsonResponse(e, 200, recordJson(rec))
  )

proc recordDelete*(e: RequestEvent) =
  let collection = findCollection(e.app, e.pathParam("collection"))
  if collection.isNil:
    raise notFoundError("Missing collection context.")
  if collection.isView:
    raise badRequestError("Unsupported collection type.")

  checkCollectionRateLimit(e, collection, @["delete"])
  let recordId = e.pathParam("id")
  if recordId.len == 0:
    raise notFoundError()

  let info = prepareRequestInfo(e)
  let superuser = hasSuperuserAuth(info)
  if not superuser and collection.deleteRule.isNone:
    raise forbiddenError("Only superusers can perform this action.")

  var record: Record = nil
  try:
    if not superuser and collection.deleteRule.isSome and
       collection.deleteRule.get.len > 0:
      record = findRecordByIdWithRule(e.app, collection, recordId,
        collection.deleteRule.get, info)
    else:
      record = findRecordById(e.app, collection.id, recordId)
  except CatchableError:
    record = nil
  if record.isNil:
    raise notFoundError()

  let ev = inherit(e, RecordRequestEvent(collection: collection, record: record))
  e.app.onRecordDeleteRequest.trigger(ev, proc (ev: RecordRequestEvent) =
    let evApp = if ev.app.isNil: e.app else: ev.app
    try:
      deleteRecord(evApp, ev.record, info)
    except ApiError as ae:
      raise ae
    except CatchableError:
      raise badRequestError(
        "Failed to delete record. Make sure that the record is not part of a required relation reference.")
    e.noContent(204)
  )

# ---------------------------------------------------------------------------
# Body limit middleware + route registration

proc calculateCollectionBodyLimit(collection: Collection): int64 =
  result = DefaultMaxBodySize
  if collection.isNil or collection.isView:
    return
  for f in collection.fields:
    if f.isNil: continue
    if f of FileField:
      let ff = FileField(f)
      let maxSize = if ff.maxSize > 0: int64(ff.maxSize) else: DefaultFileMaxSize
      let maxSelect = if ff.maxSelect > 0: int64(ff.maxSelect) else: 1'i64
      result += maxSize * maxSelect
    elif f of JsonField:
      let jf = JsonField(f)
      result += (if jf.maxSize > 0: int64(jf.maxSize) else: DefaultJsonMaxSize)
    elif f of EditorField:
      let ef = EditorField(f)
      result += (if ef.maxSize > 0: int64(ef.maxSize) else: DefaultEditorMaxSize)

proc dynamicCollectionBodyLimit(e: RequestEvent) =
  let collection = findCollection(e.app, e.pathParam("collection"))
  if collection.isNil:
    if e.store.hasKey("infoContext") and e.store["infoContext"].getStr == "batch":
      # PocketBase's batch calls the record handlers directly (no route
      # middlewares), so the handler's own "Missing collection context." wins.
      e.next()
      return
    raise notFoundError("Missing or invalid collection context.")
  let limit = calculateCollectionBodyLimit(collection)
  if int64(e.request.body.len) > limit:
    raise newApiError(413, "Request entity too large.")
  e.next()

proc bindRecordCrudApi*(app: App, api: RouterGroup[RequestEvent]) =
  ## Registers the record CRUD routes under `/api/collections/{collection}/records`.
  registerRecordCompatHooks(app)
  let group = api.group("/collections/{collection}/records")
  discard group.unbindMw("pbRateLimit")

  let bodyLimitMw = Middleware[RequestEvent](
    id: "pbBodyLimit",
    priority: -990,
    fn: dynamicCollectionBodyLimit,
  )

  group.get("", recordsList)
  group.get("/{id}", recordView)
  let postRoute = group.post("", recordCreate)
  discard postRoute.bindMw(bodyLimitMw)
  let patchRoute = group.patch("/{id}", recordUpdate)
  discard patchRoute.bindMw(bodyLimitMw)
  group.delete("/{id}", recordDelete)

proc bindRecordsApi*(app: App, api: RouterGroup[RequestEvent]) =
  bindRecordCrudApi(app, api)
