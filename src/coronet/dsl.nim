## Typed collections DSL (optional). See docs/DSL-SPEC.md.
##
## .. code-block:: nim
##   import coronet, coronet/dsl
##
##   collection posts, base:
##     title:  text(required = true, max = 200)
##     tags:   select(["news", "tech", "life"], maxSelect = 2)
##     author: relation(users, maxSelect = 1)
##     listRule = ""
##
##   var p = Post(title: "Hello", tags: @["news"])
##   app.save(p)                      # validated + hooks, like any record save
##   for post in app.findPosts("title ~ 'Hel'"): echo post.title
##
## The `collection` macro only parses and validates the declaration and emits
## calls to the plain procs below; nothing in core/ or apis/ depends on this
## module. Compile with `-d:coronetDslDebug` (or the deprecated `-d:nimbaseDslDebug`)
## to print the generated code.

import std/[macros, macrocache, json, options, strutils, hashes, tables, sets]
import core/[types, records, collections, collections_db, fields, resolver, migrations]
import tools/[datetime, inflector, multipart, hook]

export options, json, datetime, multipart, types, records, migrations, hook

type
  GeoPoint* = object
    ## Value of a `geoPoint` field.
    lon*, lat*: float

  DslField* = object
    name*, kind*: string
    optionsJson*: string   ## field options as declared (JSON object text)
    target*: string        ## relation target collection name ("" otherwise)
    maxSelect*: int

  DslCollection* = object
    ## A `collection` declaration as data (used by `syncDslCollection`).
    name*, kind*: string
    optionsJson*: string   ## collection options (rules, indexes) as JSON object text
    timestamps*: bool
    fields*: seq[DslField]

# ===========================================================================
# Runtime: value conversion (used by the generated toX / apply procs)
# ===========================================================================

proc dslCheckCollection*(r: Record, name: string) =
  if r.isNil or r.collection.isNil:
    raise newException(ValueError, "nil record (expected a \"" & name & "\" record)")
  if r.collection.name != name:
    raise newException(ValueError, "record of collection \"" & r.collection.name &
                       "\" used where a \"" & name & "\" record is expected")

proc dslGet*(r: Record, name: string, T: typedesc[string]): string = r.getString(name)
proc dslGet*(r: Record, name: string, T: typedesc[float]): float = r.getFloat(name)
proc dslGet*(r: Record, name: string, T: typedesc[bool]): bool = r.getBool(name)
proc dslGet*(r: Record, name: string, T: typedesc[seq[string]]): seq[string] = r.getStrings(name)
proc dslGet*(r: Record, name: string, T: typedesc[JsonNode]): JsonNode =
  let v = r.get(name)
  if v.isNil: newJNull() else: v.copy
proc dslGet*(r: Record, name: string, T: typedesc[PbDateTime]): PbDateTime =
  let s = r.getString(name)
  if s.len == 0: PbDateTime() else: parsePbDate(s)
proc dslGet*(r: Record, name: string, T: typedesc[GeoPoint]): GeoPoint =
  let v = r.get(name)
  if not v.isNil and v.kind == JObject:
    result.lon = v{"lon"}.getFloat
    result.lat = v{"lat"}.getFloat

proc dslSet*(r: Record, name: string, v: string) = r.set(name, %v)
proc dslSet*(r: Record, name: string, v: float) = r.set(name, %v)
proc dslSet*(r: Record, name: string, v: bool) = r.set(name, %v)
proc dslSet*(r: Record, name: string, v: seq[string]) = r.set(name, %v)
proc dslSet*(r: Record, name: string, v: JsonNode) =
  r.set(name, if v.isNil: newJNull() else: v)
proc dslSet*(r: Record, name: string, v: PbDateTime) =
  r.set(name, %(if v.isSet: $v else: ""))
proc dslSet*(r: Record, name: string, v: GeoPoint) =
  r.set(name, %*{"lon": v.lon, "lat": v.lat})

proc dslSetPassword*(r: Record, name, plain: string) =
  ## Empty = unchanged; otherwise the new plain password (hashed on set).
  if plain.len > 0: r.set(name, %plain)

# ===========================================================================
# Runtime: records (used by the generated find/save/delete procs)
# ===========================================================================

proc dslCollection(app: App, name: string): Collection =
  result = app.findCollection(name)
  if result.isNil:
    raise newException(ValueError, "collection \"" & name &
      "\" does not exist (its DSL migration has not run: was the app bootstrapped?)")

proc dslBaseRecord*(app: App, name, id: string): Record =
  ## The stored record with `id`, or a new record (with `id` if non-empty).
  let c = dslCollection(app, name)
  if id.len > 0:
    result = app.findRecordById(c.id, id)
    if not result.isNil: return
  result = newRecord(c)
  if id.len > 0: result.set("id", %id)

proc dslFindRecord*(app: App, name, id: string): Record =
  if id.len == 0: return nil
  app.findRecordById(dslCollection(app, name).id, id)

proc dslFindRecords*(app: App, name, filter, sort: string, limit, offset: int,
                     params: JsonNode): seq[Record] =
  app.findRecordsByFilter(dslCollection(app, name), filter, sort, limit, offset, params)

proc dslSaveRecord*(app: App, r: Record,
                    uploads: openArray[(string, seq[UploadedFile])]) =
  for (field, files) in uploads:
    let f = r.collection.getField(field)
    if f.isNil or not (f of FileField):
      raise newException(ValueError, "\"" & field & "\" is not a file field of \"" &
                         r.collection.name & "\"")
    r.addNewFiles(field, files, if FileField(f).maxSelect > 1: "append" else: "replace")
  app.saveRecord(r)

proc dslDeleteRecord*(app: App, name, id: string) =
  let r = dslFindRecord(app, name, id)
  if r.isNil:
    raise newException(KeyError, "no \"" & name & "\" record with id \"" & id & "\"")
  app.deleteRecord(r)

# ===========================================================================
# Runtime: typed hooks
# ===========================================================================

type
  DslEvent*[T, E] = ref object
    ## Typed view over a record hook event `E` (RecordEvent, RecordErrorEvent,
    ## RecordEnrichEvent, RecordRequestEvent or RecordAuthRequestEvent) for the
    ## DSL type `T`. The generated accessor (`e.post` for `Post`) reads and
    ## writes the typed value; `e.next()` writes changes back to the record
    ## before the rest of the chain runs, then re-reads it.
    base*: E                       ## the untyped event
    value: T
    snapshot: T
    readOnly: bool
    convFn: proc (r: Record): T {.nimcall.}
    applyFn: proc (r: Record, v: T) {.nimcall.}

proc dslValue*[T, E](e: DslEvent[T, E]): var T {.inline.} = e.value

proc next*[T, E](e: DslEvent[T, E]) =
  ## Writes the typed value back (if it changed), continues the hook chain,
  ## then re-reads the record so later changes (ids, autodates, other
  ## handlers) are visible in the typed value.
  if e.value != e.snapshot:
    if e.readOnly:
      raise newException(ValueError, "typed after-hooks are read-only: the record was " &
        "already saved, so changing the typed value would have no effect")
    else:
      e.applyFn(e.base.record, e.value)
  e.base.next()
  if not e.base.record.isNil:
    e.value = e.convFn(e.base.record)
    e.snapshot = e.value

proc app*[T, E](e: DslEvent[T, E]): App {.inline.} = e.base.app
proc record*[T, E](e: DslEvent[T, E]): Record {.inline.} = e.base.record
proc error*[T](e: DslEvent[T, RecordErrorEvent]): ref Exception {.inline.} = e.base.error
proc requestInfo*[T, E](e: DslEvent[T, E]): RequestInfo {.inline.} =
  when compiles(e.base.requestInfo): e.base.requestInfo
  else: nil
proc auth*[T, E](e: DslEvent[T, E]): Record {.inline.} =
  ## The authenticated record of request hooks (nil = guest or not a request hook).
  when E is RequestEvent: e.base.auth
  else: nil

proc dslBind*[T, E](h: Hook[E], coll: string, fn: proc (e: DslEvent[T, E]),
                    convFn: proc (r: Record): T {.nimcall.},
                    applyFn: proc (r: Record, v: T) {.nimcall.},
                    readOnly: bool, priority: int, id: string): string {.discardable.} =
  ## Binds `fn` on `h`, tagged with the collection name, wrapping each event in
  ## a typed `DslEvent`.
  let handler = proc (e: E) =
    if e.record.isNil:            # e.g. a create request before the record exists
      e.next()
      return
    let v = convFn(e.record)
    fn(DslEvent[T, E](base: e, value: v, snapshot: v, readOnly: readOnly,
                      convFn: convFn, applyFn: applyFn))
  h.tagged(coll).`bind`(HookHandler[E](id: id, priority: priority, fn: handler))

# ===========================================================================
# Runtime: collection sync (the migration body)
# ===========================================================================

proc uiAutodateField(name: string, onUpdate: bool): JsonNode =
  ## What the admin UI adds to a new collection (ui/.../editor/utils.js).
  %*{"hidden": false, "id": "", "name": name, "onCreate": true, "onUpdate": onUpdate,
     "presentable": false, "system": false, "type": "autodate"}

proc dslFieldJson(app: App, spec: DslCollection, f: DslField, selfId: string): JsonNode =
  result = parseJson(f.optionsJson)
  result["name"] = %f.name
  result["type"] = %f.kind
  if f.kind == FieldTypeRelation:
    var targetId = ""
    if f.target == spec.name:
      targetId = selfId
    else:
      let t = app.findCollection(f.target)
      if t.isNil:
        raise newException(ValueError, "collection \"" & spec.name & "\": relation field \"" &
          f.name & "\" targets \"" & f.target & "\", which does not exist")
      targetId = t.id
    result["collectionId"] = %targetId

proc dslSaveCollection(app: App, spec: DslCollection, c: Collection) =
  try:
    app.saveCollection(c)
  except ValidationError as e:
    # field errors are keyed by position; report them by field name instead
    var errs = e.errors.copy
    if errs.kind == JObject and errs.hasKey("fields") and errs["fields"].kind == JObject:
      var byName = newJObject()
      for k, v in errs["fields"]:
        var name = k
        try:
          let i = parseInt(k)
          if i >= 0 and i < c.fields.len: name = c.fields[i].name
        except ValueError: discard
        byName[name] = v
      errs["fields"] = byName
    raise newException(ValueError, "collection \"" & spec.name &
      "\" (DSL declaration) failed validation: " & $errs)

proc syncDslCollection*(app: App, spec: DslCollection) =
  ## Creates the collection as the admin UI would, or adds the declared fields
  ## it lacks. Never changes or removes existing fields, rules or indexes.
  let existing = app.findCollection(spec.name)
  if existing.isNil:
    var body = parseJson(spec.optionsJson)
    body["name"] = %spec.name
    body["type"] = %spec.kind
    var fieldsJson = newJArray()
    var selfRelations: seq[DslField]
    var declared: HashSet[string]
    for f in spec.fields:
      declared.incl f.name
      if f.kind == FieldTypeRelation and f.target == spec.name:
        selfRelations.add f    # needs the collection id: added after the first save
      else:
        fieldsJson.add dslFieldJson(app, spec, f, "")
    if spec.timestamps:
      if "created" notin declared: fieldsJson.add uiAutodateField("created", false)
      if "updated" notin declared: fieldsJson.add uiAutodateField("updated", true)
    body["fields"] = fieldsJson
    let c = collectionFromJson(body)
    dslSaveCollection(app, spec, c)
    if selfRelations.len > 0:
      let saved = copyCollection(app.findCollection(spec.name))
      for f in selfRelations:
        saved.addField(fieldFromJson(dslFieldJson(app, spec, f, saved.id)))
      # move each self-relation to its declared position: right after the
      # declared field that precedes it (or after `id` when it comes first)
      for f in selfRelations:
        var prev = "id"
        for d in spec.fields:
          if d.name == f.name: break
          prev = d.name
        var moved: Field
        var rest: seq[Field]
        for x in saved.fields:
          if x.name == f.name: moved = x else: rest.add x
        var reordered: seq[Field]
        for x in rest:
          reordered.add x
          if x.name == prev: reordered.add moved
        saved.fields = reordered
      dslSaveCollection(app, spec, saved)
    return

  if existing.kind != spec.kind:
    raise newException(ValueError, "collection \"" & spec.name & "\" exists with type \"" &
      existing.kind & "\" but is declared as \"" & spec.kind & "\"")
  let c = copyCollection(existing)
  var changed = false
  for f in spec.fields:
    let cur = c.getField(f.name)
    if cur.isNil:
      c.addField(fieldFromJson(dslFieldJson(app, spec, f, c.id)))
      changed = true
    elif cur.typeName != f.kind:
      raise newException(ValueError, "collection \"" & spec.name & "\": field \"" & f.name &
        "\" exists with type \"" & cur.typeName & "\" but is declared as \"" & f.kind & "\"")
  if changed:
    dslSaveCollection(app, spec, c)

# ===========================================================================
# Compile time: the `collection` macro
# ===========================================================================

const
  dslDeclared = CacheTable"coronet.dsl.declared"   # collection name -> kind
  dslCounter = CacheCounter"coronet.dsl.counter"
  SystemCollections = ["users", "_superusers"]
  AuthSystemFields = ["email", "emailVisibility", "verified", "password", "tokenKey"]
  CommonOptions = {"required": "bool", "hidden": "bool", "presentable": "bool",
                   "help": "string"}
  KindOptions = {
    "text": @[("min", "int"), ("max", "int"), ("pattern", "string"),
              ("autogeneratePattern", "string")],
    "email": @[("onlyDomains", "strings"), ("exceptDomains", "strings")],
    "url": @[("onlyDomains", "strings"), ("exceptDomains", "strings")],
    "editor": @[("maxSize", "int"), ("convertURLs", "bool")],
    "number": @[("min", "float"), ("max", "float"), ("onlyInt", "bool")],
    "bool": @[],
    "date": @[("min", "string"), ("max", "string")],
    "autodate": @[("onCreate", "bool"), ("onUpdate", "bool")],
    "select": @[("maxSelect", "int")],
    "relation": @[("maxSelect", "int"), ("minSelect", "int"), ("cascadeDelete", "bool")],
    "file": @[("maxSelect", "int"), ("maxSize", "int"), ("mimeTypes", "strings"),
              ("thumbs", "strings"), ("protected", "bool")],
    "json": @[("maxSize", "int")],
    "password": @[("min", "int"), ("max", "int"), ("cost", "int"), ("pattern", "string")],
    "geoPoint": @[]}
  UiFieldDefaults = {
    # FIELD_DEFAULTS in ui/src/pages/collections/editor/utils.js (what a field
    # added in the admin UI starts with); declared options are applied on top
    "text": """{"min":0,"max":0,"pattern":"","autogeneratePattern":"","primaryKey":false}""",
    "editor": """{"maxSize":0,"convertURLs":false}""",
    "number": """{"min":null,"max":null,"onlyInt":false}""",
    "email": """{"exceptDomains":[],"onlyDomains":[]}""",
    "url": """{"exceptDomains":[],"onlyDomains":[]}""",
    "date": """{"min":"","max":""}""",
    "autodate": """{"onCreate":true,"onUpdate":false}""",
    "file": """{"maxSelect":1,"maxSize":0,"mimeTypes":[],"thumbs":[],"protected":false}""",
    "relation": """{"cascadeDelete":false,"minSelect":0,"maxSelect":1}""",
    "select": """{"values":[],"maxSelect":1}""",
    "json": """{"maxSize":0}""",
    "password": """{"min":0,"max":0,"cost":0,"pattern":""}"""}
  RuleOptions = ["listRule", "viewRule", "createRule", "updateRule", "deleteRule"]
  AuthRuleOptions = ["authRule", "manageRule"]

type FieldDecl = object
  name: string
  ident: NimNode        # as written (may be accent-quoted)
  kind: string
  opts: JsonNode
  target: string
  maxSelect: int

proc nameOf(n: NimNode): string =
  case n.kind
  of nnkIdent, nnkSym: n.strVal
  of nnkAccQuoted:
    var s = ""
    for c in n: s.add c.strVal
    s
  else:
    error("expected a name, got: " & n.repr, n)
    ""

proc literal(n: NimNode, want, what: string): JsonNode =
  ## Converts a literal option value; `want` is int | float | bool | string | strings.
  proc bad(): JsonNode =
    let article = if want == "int": "an " else: "a "
    error(what & " must be " & article & (if want == "strings": "[\"string\", ...] array"
          else: want & " literal") & ", got: " & n.repr, n)
    newJNull()
  case want
  of "int":
    if n.kind in {nnkIntLit .. nnkInt64Lit}: return %n.intVal
    if n.kind == nnkPrefix and n[0].eqIdent("-") and n[1].kind in {nnkIntLit .. nnkInt64Lit}:
      return %(-n[1].intVal)
    bad()
  of "float":
    if n.kind in {nnkIntLit .. nnkInt64Lit}: return %float(n.intVal)
    if n.kind in {nnkFloatLit .. nnkFloat64Lit}: return %n.floatVal
    if n.kind == nnkPrefix and n[0].eqIdent("-"):
      let v = literal(n[1], "float", what)
      return %(-v.getFloat)
    bad()
  of "bool":
    if n.kind == nnkIdent and (n.eqIdent("true") or n.eqIdent("false")):
      return %n.eqIdent("true")
    bad()
  of "string":
    if n.kind in {nnkStrLit, nnkRStrLit, nnkTripleStrLit}: return %n.strVal
    bad()
  of "strings":
    if n.kind == nnkBracket:
      var arr = newJArray()
      for it in n:
        if it.kind notin {nnkStrLit, nnkRStrLit, nnkTripleStrLit}:
          return bad()
        arr.add %it.strVal
      return arr
    bad()
  else:
    bad()

proc optionType(kind, opt: string): string =
  for (k, t) in CommonOptions:
    if k == opt: return t
  for (k, opts) in KindOptions:
    if k == kind:
      for (o, t) in opts:
        if o == opt: return t
  ""

proc parseField(coll: string, line: NimNode): FieldDecl =
  # `name: kind` / `name: kind(args)` parses as Call(name, StmtList(kindExpr))
  result.ident = line[0]
  result.name = nameOf(line[0])
  result.opts = newJObject()
  if line.len != 2 or line[1].kind != nnkStmtList or line[1].len != 1:
    error("collection \"" & coll & "\": expected `" & result.name &
          ": <kind>` or `" & result.name & ": <kind>(options)`", line)
  let k = line[1][0]
  var args: seq[NimNode]
  case k.kind
  of nnkIdent, nnkSym:
    result.kind = k.strVal
  of nnkCall, nnkCommand:
    result.kind = nameOf(k[0])
    for i in 1 ..< k.len: args.add k[i]
  else:
    error("collection \"" & coll & "\", field \"" & result.name &
          "\": expected a field kind like text, number(min = 0), ...", k)
  var known = false
  for (kk, _) in KindOptions:
    if kk == result.kind: known = true
  if not known:
    var kinds: seq[string]
    for (kk, _) in KindOptions: kinds.add kk
    error("collection \"" & coll & "\", field \"" & result.name & "\": unknown field kind \"" &
          result.kind & "\" (expected one of: " & kinds.join(", ") & ")", k)
  let where = "collection \"" & coll & "\", field \"" & result.name & "\""
  var positional: seq[NimNode]
  for a in args:
    if a.kind == nnkExprEqExpr:
      let opt = nameOf(a[0])
      let t = optionType(result.kind, opt)
      if t.len == 0:
        error(where & ": unknown option \"" & opt & "\" for a " & result.kind & " field", a[0])
      if result.opts.hasKey(opt):
        error(where & ": option \"" & opt & "\" given twice", a[0])
      result.opts[opt] = literal(a[1], t, where & ", option \"" & opt & "\"")
    else:
      positional.add a
  case result.kind
  of "select":
    if positional.len != 1:
      error(where & ": select needs exactly one positional argument, the values array: " &
            "select([\"a\", \"b\"], ...)", k)
    result.opts["values"] = literal(positional[0], "strings", where & ", select values")
  of "relation":
    if positional.len != 1:
      error(where & ": relation needs exactly one positional argument, the target " &
            "collection: relation(users) or relation(\"teams\")", k)
    let t = positional[0]
    case t.kind
    of nnkStrLit, nnkRStrLit, nnkTripleStrLit:
      result.target = t.strVal            # checked at migration time
    of nnkIdent, nnkAccQuoted:
      result.target = nameOf(t)
      if result.target != coll and result.target notin SystemCollections and
         result.target notin dslDeclared:
        error(where & ": relation target \"" & result.target & "\" is not a collection " &
              "declared earlier with `collection` nor a system collection; declare it " &
              "first, or use a string (relation(\"" & result.target & "\")) for a " &
              "collection created elsewhere", t)
    else:
      error(where & ": relation target must be a collection name or a string", t)
  else:
    if positional.len > 0:
      error(where & ": unexpected positional argument for a " & result.kind & " field", positional[0])
  var withDefaults = newJObject()
  for (k, d) in UiFieldDefaults:
    if k == result.kind: withDefaults = parseJson(d)
  if result.kind != "autodate":
    withDefaults["required"] = %false      # createFieldDraft adds these two
    withDefaults["help"] = %""
  for k, v in result.opts: withDefaults[k] = v
  result.opts = withDefaults
  result.maxSelect = int(result.opts{"maxSelect"}.getInt(0))

proc nimTypeOf(f: FieldDecl): NimNode =
  case f.kind
  of "text", "email", "url", "editor", "password": ident"string"
  of "number": ident"float"
  of "bool": ident"bool"
  of "date", "autodate": ident"PbDateTime"
  of "json": ident"JsonNode"
  of "geoPoint": ident"GeoPoint"
  of "select", "relation", "file":
    if f.maxSelect > 1: nnkBracketExpr.newTree(ident"seq", ident"string") else: ident"string"
  else: ident"string"

const
  HookBinders = [
    # (App hook field, binder suffix, untyped event type, read-only)
    ("onRecordValidate", "Validate", "RecordEvent", false),
    ("onRecordCreate", "Create", "RecordEvent", false),
    ("onRecordCreateExecute", "CreateExecute", "RecordEvent", false),
    ("onRecordAfterCreateSuccess", "AfterCreateSuccess", "RecordEvent", true),
    ("onRecordAfterCreateError", "AfterCreateError", "RecordErrorEvent", true),
    ("onRecordUpdate", "Update", "RecordEvent", false),
    ("onRecordUpdateExecute", "UpdateExecute", "RecordEvent", false),
    ("onRecordAfterUpdateSuccess", "AfterUpdateSuccess", "RecordEvent", true),
    ("onRecordAfterUpdateError", "AfterUpdateError", "RecordErrorEvent", true),
    ("onRecordDelete", "Delete", "RecordEvent", false),
    ("onRecordDeleteExecute", "DeleteExecute", "RecordEvent", false),
    ("onRecordAfterDeleteSuccess", "AfterDeleteSuccess", "RecordEvent", true),
    ("onRecordAfterDeleteError", "AfterDeleteError", "RecordErrorEvent", true),
    ("onRecordEnrich", "Enrich", "RecordEnrichEvent", false),
    ("onRecordViewRequest", "ViewRequest", "RecordRequestEvent", false),
    ("onRecordCreateRequest", "CreateRequest", "RecordRequestEvent", false),
    ("onRecordUpdateRequest", "UpdateRequest", "RecordRequestEvent", false),
    ("onRecordDeleteRequest", "DeleteRequest", "RecordRequestEvent", false)]
  EventAliases = [("RecordEvent", "Event"), ("RecordErrorEvent", "ErrorEvent"),
                  ("RecordEnrichEvent", "EnrichEvent"), ("RecordRequestEvent", "RequestEvent"),
                  ("RecordAuthRequestEvent", "AuthRequestEvent")]
  ReservedAccessors = ["base", "app", "record", "error", "auth", "requestInfo", "next"]

proc genHooks(coll, kind, typeName: string, T, toX, typeNode: NimNode): NimNode =
  ## Typed event aliases (`PostEvent` ...), the value accessor (`e.post`) and
  ## one binder per record hook (`app.onPostCreate(proc (e: PostEvent) = ...)`).
  result = newStmtList()
  let accessorName = toLowerAscii(typeName[0]) & typeName[1 .. ^1]
  if accessorName in ReservedAccessors:
    error("collection \"" & coll & "\": the typed hook accessor would be `e." & accessorName &
          "`, which clashes with an event field; pick another type name (third argument) " &
          "or set `hooks = false`", if typeNode.isNil: T else: typeNode)
  for (untypedName, suffix) in EventAliases:
    if untypedName == "RecordAuthRequestEvent" and kind != "auth": continue
    let alias = ident(typeName & suffix)
    let E = ident(untypedName)
    result.add quote do:
      type `alias`* = DslEvent[`T`, `E`]
  let accessor = ident(accessorName)
  let e = ident"e"
  let Ev = ident"E"
  result.add quote do:
    proc `accessor`*[`Ev`](`e`: DslEvent[`T`, `Ev`]): var `T` {.inline.} = dslValue(`e`)
  var binders = @HookBinders
  if kind == "auth":
    binders.add ("onRecordAuthRequest", "AuthRequest", "RecordAuthRequestEvent", false)
  let (app, fn, priority, id) = (ident"app", ident"fn", ident"priority", ident"id")
  for (field, suffix, evName, readOnly) in binders:
    let binder = ident("on" & typeName & suffix)
    let hookField = ident(field)
    let E = ident(evName)
    let ro = ident($readOnly)        # quote would turn a bool into an int literal
    result.add quote do:
      proc `binder`*(`app`: App, `fn`: proc (e: DslEvent[`T`, `E`]), `priority` = 0,
                     `id` = ""): string {.discardable.} =
        dslBind[`T`, `E`](`app`.`hookField`, `coll`, `fn`, `toX`, apply, `ro`,
                          `priority`, `id`)

proc genCollection(nameNode, kindNode, typeNode, body: NimNode): NimNode =
  let coll = nameOf(nameNode)
  let kind = nameOf(kindNode)
  if kind == "view":
    error("collection \"" & coll & "\": view collections are not supported by the DSL " &
          "(use untyped Record access)", kindNode)
  if kind notin ["base", "auth"]:
    error("collection \"" & coll & "\": unknown collection type \"" & kind &
          "\" (expected base or auth)", kindNode)
  if coll in dslDeclared:
    error("collection \"" & coll & "\" is declared twice", nameNode)

  let typeName = if typeNode.isNil: ucFirst(camelize(singularize(coll))) else: nameOf(typeNode)
  let T = ident(typeName)

  var fieldsDecl: seq[FieldDecl]
  var collOpts = newJObject()
  var timestamps = true
  var hooks = true
  var seenNorm = initTable[string, string]()
  for line in body:
    case line.kind
    of nnkCall:
      let f = parseField(coll, line)
      if f.name == "id":
        error("collection \"" & coll & "\": `id` is always present and cannot be declared", line[0])
      if kind == "auth" and f.name in AuthSystemFields:
        error("collection \"" & coll & "\": \"" & f.name & "\" is a system field of auth " &
              "collections and is added automatically", line[0])
      let norm = nimIdentNormalize(f.name)
      if norm in seenNorm:
        if seenNorm[norm] == f.name:
          error("collection \"" & coll & "\": field \"" & f.name & "\" declared twice", line[0])
        else:
          error("collection \"" & coll & "\": fields \"" & seenNorm[norm] & "\" and \"" &
                f.name & "\" are the same Nim identifier (Nim ignores case after the first " &
                "letter and underscores); rename one", line[0])
      seenNorm[norm] = f.name
      fieldsDecl.add f
    of nnkAsgn:
      let opt = nameOf(line[0])
      let v = line[1]
      if opt in RuleOptions or (kind == "auth" and opt in AuthRuleOptions):
        collOpts[opt] = (if v.kind == nnkNilLit: newJNull()
                         else: literal(v, "string", "collection \"" & coll & "\", " & opt))
      elif opt == "indexes":
        collOpts[opt] = literal(v, "strings", "collection \"" & coll & "\", indexes")
      elif opt == "timestamps":
        timestamps = literal(v, "bool", "collection \"" & coll & "\", timestamps").getBool
      elif opt == "hooks":
        hooks = literal(v, "bool", "collection \"" & coll & "\", hooks").getBool
      else:
        error("collection \"" & coll & "\": unknown collection option \"" & opt &
              "\" (expected " & RuleOptions.join(", ") &
              (if kind == "auth": ", " & AuthRuleOptions.join(", ") else: "") &
              ", indexes, timestamps or hooks)", line[0])
    of nnkCommentStmt, nnkDiscardStmt: discard
    else:
      error("collection \"" & coll & "\": expected `field: kind(...)` or `option = value`", line)

  dslDeclared[coll] = newLit(kind)
  dslCounter.inc
  let order = dslCounter.value

  # --- the declaration as data -------------------------------------------
  var specFields = nnkBracket.newTree()
  var hashInput = coll & "|" & kind & "|" & $collOpts & "|" & $timestamps
  for f in fieldsDecl:
    hashInput.add "|" & f.name & ":" & f.kind & ":" & $f.opts & ":" & f.target
    let (fName, fKind, fOpts, fTarget, fMax) = (f.name, f.kind, $f.opts, f.target, f.maxSelect)
    specFields.add quote do:
      DslField(name: `fName`, kind: `fKind`, optionsJson: `fOpts`, target: `fTarget`,
               maxSelect: `fMax`)
  let specIdent = ident(coll & "Collection")
  let collOptsText = $collOpts
  let specConst = quote do:
    const `specIdent`* = DslCollection(name: `coll`, kind: `kind`, optionsJson: `collOptsText`,
                                       timestamps: `timestamps`, fields: @`specFields`)

  # --- the object type ---------------------------------------------------
  var recList = nnkRecList.newTree(
    nnkIdentDefs.newTree(postfix(ident"id", "*"), ident"string", newEmptyNode()))
  var allFields: seq[(NimNode, string, NimNode, string)]   # ident, pb name, type, kind
  if kind == "auth":
    allFields.add (ident"email", "email", ident"string", "email")
    allFields.add (ident"emailVisibility", "emailVisibility", ident"bool", "bool")
    allFields.add (ident"verified", "verified", ident"bool", "bool")
    allFields.add (ident"password", "password", ident"string", "password")
  for f in fieldsDecl:
    allFields.add (f.ident, f.name, nimTypeOf(f), f.kind)
  if timestamps:
    var names: seq[string]
    for f in fieldsDecl: names.add f.name
    for ts in ["created", "updated"]:
      if ts notin names: allFields.add (ident(ts), ts, ident"PbDateTime", "autodate")
  for (fi, _, ft, _) in allFields:
    recList.add nnkIdentDefs.newTree(postfix(fi.copyNimTree, "*"), ft, newEmptyNode())
  let typeDef = nnkTypeSection.newTree(nnkTypeDef.newTree(postfix(T, "*"), newEmptyNode(),
    nnkObjectTy.newTree(newEmptyNode(), newEmptyNode(), recList)))

  # --- conversions -------------------------------------------------------
  let r = ident"r"
  let p = ident"p"
  let checkStmt = quote do:
    dslCheckCollection(`r`, `coll`)
  let idStmt = quote do:
    result.id = `r`.id
  var getBody = newStmtList(checkStmt, idStmt)
  var setBody = newStmtList(checkStmt.copyNimTree)
  for (fi, pbName, ft, fkind) in allFields:
    let dst = newDotExpr(ident"result", fi.copyNimTree)
    let src = newDotExpr(p, fi.copyNimTree)
    let name = pbName
    let getStmt = quote do:
      `dst` = dslGet(`r`, `name`, `ft`)
    if fkind != "password":        # write-only: reads always give ""
      getBody.add getStmt
    case fkind
    of "autodate":
      discard                                     # managed by the record layer
    of "password":
      let st = quote do:
        dslSetPassword(`r`, `name`, `src`)
      setBody.add st
    else:
      let st = quote do:
        dslSet(`r`, `name`, `src`)
      setBody.add st

  let toX = ident("to" & typeName)
  let findOne = ident("find" & typeName)
  var manyName = "find" & ucFirst(camelize(coll))
  if manyName == "find" & typeName: manyName = "find" & typeName & "List"
  let findMany = ident(manyName)

  # parameter names are explicit identifiers (quote would gensym them, which
  # breaks named arguments such as `findPosts(filter = ...)`)
  let (app, id, filter, sort, limit, offset, params, uploads, rec) =
    (ident"app", ident"id", ident"filter", ident"sort", ident"limit", ident"offset",
     ident"params", ident"uploads", ident"rec")
  result = newStmtList(typeDef, specConst)
  result.add quote do:
    proc `toX`*(`r`: Record): `T` =
      `getBody`

    proc apply*(`r`: Record, `p`: `T`) =
      `setBody`

    proc toRecord*(`p`: `T`, `app`: App): Record =
      result = dslBaseRecord(`app`, `coll`, `p`.id)
      apply(result, `p`)

    proc `findOne`*(`app`: App, `id`: string): Option[`T`] =
      let `rec` = dslFindRecord(`app`, `coll`, `id`)
      if `rec`.isNil: none(`T`) else: some(`toX`(`rec`))

    proc `findMany`*(`app`: App, `filter` = "", `sort` = "", `limit` = 0, `offset` = 0,
                     `params`: JsonNode = nil): seq[`T`] =
      for `rec` in dslFindRecords(`app`, `coll`, `filter`, `sort`, `limit`, `offset`, `params`):
        result.add `toX`(`rec`)

    proc save*(`app`: App, `p`: var `T`,
               `uploads`: openArray[(string, seq[UploadedFile])] = []) =
      let `rec` = toRecord(`p`, `app`)
      dslSaveRecord(`app`, `rec`, `uploads`)
      `p` = `toX`(`rec`)

    proc delete*(`app`: App, `p`: `T`) =
      dslDeleteRecord(`app`, `coll`, `p`.id)

  if hooks:
    result.add genHooks(coll, kind, typeName, T, toX, typeNode)

  let migName = "0000000000_dsl_" & align($order, 3, '0') & "_" & coll & "_" &
                toHex(uint32(hash(hashInput) and 0xffffffff), 8).toLowerAscii
  result.add quote do:
    registerMigration(`migName`, proc (app: App) = syncDslCollection(app, `specIdent`))

  when defined(coronetDslDebug) or defined(nimbaseDslDebug):
    echo "---- coronet/dsl: collection ", coll, " ----\n", result.repr

macro collection*(name, kind, body: untyped): untyped =
  ## Declares a typed collection. See docs/DSL-SPEC.md.
  genCollection(name, kind, nil, body)

macro collection*(name, kind, typeName, body: untyped): untyped =
  ## Same, with an explicit type name: `collection people, base, Person:`.
  genCollection(name, kind, typeName, body)
