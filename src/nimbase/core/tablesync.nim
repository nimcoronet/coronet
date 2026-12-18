## Record table synchronization and view collection helpers.
##
## Port of PocketBase `core/collection_record_table_sync.go`, `core/view.go`
## and the view parts of `core/collection_query.go`.

import std/[json, tables, options, strutils, algorithm]
import regex
import ../db/sqlite
import ../tools/[security, dbindex]
import types
import fields
import records

export types

# ---------------------------------------------------------------------------
# SQL helpers

proc qb(name: string): string =
  "`" & name.replace("`", "``") & "`"

proc hasTableOrView(db: DbConn, name: string): bool =
  if db.isNil or name.len == 0:
    return false
  let row = db.queryOne(
    "SELECT 1 FROM sqlite_schema WHERE type IN ('table','view') AND LOWER(name)=LOWER(?) LIMIT 1",
    dbValue(name))
  row.isSome

type TableInfoRow* = object
  cid*: int
  name*: string
  typ*: string
  notNull*: bool
  dfltValue*: string
  pk*: int

proc tableInfo*(db: DbConn, tableName: string): seq[TableInfoRow] =
  result = @[]
  let rows = db.query("PRAGMA table_info(" & qb(tableName) & ")")
  for r in rows:
    result.add TableInfoRow(
      cid: int(r["cid"].getInt),
      name: r["name"].getStr,
      typ: r["type"].getStr,
      notNull: r["notnull"].getBool,
      dfltValue: r["dflt_value"].getStr,
      pk: int(r["pk"].getInt)
    )
  if result.len == 0:
    raise newException(ValueError,
      "empty table info probably due to invalid or missing table " & tableName)

proc tableIndexes*(db: DbConn, tableName: string): Table[string, string] =
  result = initTable[string, string]()
  for r in db.query(
    "SELECT name, sql FROM sqlite_master WHERE sql IS NOT NULL AND type='index' AND tbl_name=?",
    dbValue(tableName)):
    result[r["name"].getStr] = r["sql"].getStr

# ---------------------------------------------------------------------------
# Simple quote/paren aware tokenizer (port of tools/tokenizer)

const WhitespaceChars = {'\t', '\n', '\v', '\f', '\r', ' '}

proc isSepChar(ch: char, seps: openArray[char]): bool {.inline.} =
  for s in seps:
    if ch == s: return true
  false

proc isQuoteChar(ch: char): bool {.inline.} =
  ch == '\'' or ch == '"' or ch == '`'

proc trimCutset(s: string, seps: openArray[char]): string =
  var cut = WhitespaceChars
  for sp in seps: cut.excl sp
  var a = 0
  var b = s.len - 1
  while a <= b and s[a] in cut: inc a
  while b >= a and s[b] in cut: dec b
  if a > b: "" else: s[a..b]

proc tokenizeAll(s: string, seps: openArray[char], keepSeparator = false): seq[string] =
  ## Port of the PocketBase tokenizer respecting quotes and parentheses.
  result = @[]
  var i = 0
  while i < s.len:
    var buf = ""
    var paren = 0
    var quoteCh = '\0'
    var prev = '\0'
    var produced = false
    while i < s.len:
      let ch = s[i]
      inc i
      produced = true
      if prev != '\\':
        if ch == '(' and quoteCh == '\0':
          inc paren
        elif ch == ')' and paren > 0 and quoteCh == '\0':
          dec paren
        elif isQuoteChar(ch):
          if quoteCh == ch: quoteCh = '\0'
          elif quoteCh == '\0': quoteCh = ch
      if isSepChar(ch, seps) and paren == 0 and quoteCh == '\0':
        if keepSeparator: buf.add ch
        break
      prev = ch
      buf.add ch
    if paren > 0 or quoteCh != '\0':
      raise newException(ValueError,
        "unbalanced parenthesis or quoted expression: \"" & buf & "\"")
    if not produced and i >= s.len:
      break
    let tok = trimCutset(buf, seps)
    if tok.len > 0:
      result.add tok

# ---------------------------------------------------------------------------
# Views

proc normalizeViewSelectQuery*(query: string): string =
  result = query.strip()
  while result.len > 0 and (result[0] == ';' or result[^1] == ';'):
    if result[0] == ';': result = result[1 .. ^1]
    if result.len > 0 and result[^1] == ';': result = result[0 .. ^2]
  result = result.strip()
  let parts = tokenizeAll(result, [';'], keepSeparator = false)
  if parts.len > 1:
    raise newException(ValueError, "multiple statements are not supported")

proc deleteView*(app: App, viewName: string) =
  if app.isNil or app.db.isNil: return
  discard app.db.exec("DROP VIEW IF EXISTS " & qb(viewName))

proc goSqliteError*(e: ref DbError): string =
  ## Formats a SQLite error like modernc.org/sqlite (used by the Go reference).
  var msg = e.msg
  const prefix = "sqlite error: "
  if msg.startsWith(prefix):
    msg = msg[prefix.len .. ^1]
    let idx = msg.rfind(" (code ")
    if idx >= 0:
      msg = msg[0 ..< idx]
  var label = "SQL logic error"
  let base = e.code and 0xff
  case base
  of 1: label = "SQL logic error"
  of 5: label = "database is locked (SQLITE_BUSY)"
  of 19: label = "constraint failed"
  of 20: label = "datatype mismatch"
  else: label = "SQL logic error"
  result = label & ": " & msg & " (" & $e.code & ")"

proc saveView*(app: App, viewName: string, selectQuery: string) =
  if app.isNil or app.db.isNil:
    raise newException(ValueError, "database is not initialized")
  try:
    app.db.transaction(proc () =
      discard app.db.exec("DROP VIEW IF EXISTS " & qb(viewName))
      let normalized = normalizeViewSelectQuery(selectQuery)
      discard app.db.exec("CREATE VIEW " & qb(viewName) & " AS SELECT * FROM (" & normalized & ")")
      try:
        discard tableInfo(app.db, viewName)
      except CatchableError:
        try:
          discard app.db.exec("DROP VIEW IF EXISTS " & qb(viewName))
        except CatchableError:
          discard
        raise
    )
  except DbError as e:
    raise newException(ValueError, goSqliteError(e))

proc stripSqlComments(s: string): string =
  result = ""
  var i = 0
  while i < s.len:
    if i + 1 < s.len and s[i] == '/' and s[i + 1] == '*':
      let close = s.find("*/", i + 2)
      if close < 0:
        result.add s[i .. ^1]
        break
      result.add ' '
      i = close + 2
    elif i + 1 < s.len and s[i] == '-' and s[i + 1] == '-':
      result.add ' '
      while i < s.len and s[i] != '\n' and s[i] != '\r':
        inc i
    else:
      result.add s[i]
      inc i

const
  JoinReplaceRegex = r"(?im)\s+(full\s+outer\s+join|left\s+outer\s+join|right\s+outer\s+join|full\s+join|cross\s+join|inner\s+join|outer\s+join|left\s+join|right\s+join|join)\s+?"
  DiscardReplaceRegex = r"(?im)\s+(where|group\s+by|having|order|limit|with)\s+?"

type
  Identifier = object
    original*: string
    alias*: string

  IdentifiersParser = object
    columns*: seq[Identifier]
    tables*: seq[Identifier]

proc trimRawIdentifier(raw: string, extra: set[char] = {}): string =
  var trimChars = {'`', '"', '[', ']', ';'}
  trimChars = trimChars + extra
  let parts = raw.split('.')
  var outParts: seq[string]
  for p in parts:
    var a = 0
    var b = p.len - 1
    while a <= b and p[a] in trimChars: inc a
    while b >= a and p[b] in trimChars: dec b
    outParts.add(if a > b: "" else: p[a..b])
  outParts.join(".")

proc identifierFromParts(parts: seq[string]): Identifier =
  result = Identifier()
  case parts.len
  of 3:
    if parts[1].toLowerAscii != "as":
      raise newException(ValueError,
        "invalid identifier part - expected \"as\", got " & parts[1])
    result.original = parts[0]
    result.alias = parts[2]
  of 2:
    result.original = parts[0]
    result.alias = parts[1]
  of 1:
    let subParts = parts[0].split('.')
    result.original = parts[0]
    result.alias = subParts[^1]
  else:
    raise newException(ValueError,
      "invalid identifier parts [" & parts.join(" ") & "]")
  result.original = trimRawIdentifier(result.original)
  result.alias = trimRawIdentifier(result.alias, {'\''})

proc extractIdentifiers(rawExpression: string): seq[Identifier] =
  result = @[]
  let rawIdentifiers = tokenizeAll(rawExpression, [','], keepSeparator = false)
  for rawIdentifier in rawIdentifiers:
    let parts = tokenizeAll(rawIdentifier, [' ', '\n', '\t'], keepSeparator = false)
    if parts.len == 0: continue
    result.add identifierFromParts(parts)

proc parseIdentifiers(selectQuery: string): IdentifiersParser =
  result = IdentifiersParser(columns: @[], tables: @[])
  var str = selectQuery.strip()
  while str.len > 0 and str[0] == ';': str = str[1 .. ^1]
  while str.len > 0 and str[^1] == ';': str = str[0 .. ^2]
  str = str.strip()
  str = stripSqlComments(str)
  str = str.replace(re2(JoinReplaceRegex), " __pb_join__ ")
  str = str.replace(re2(DiscardReplaceRegex), " __pb_discard__ ")

  let tokens = tokenizeAll(str, [',', ' ', '\n', '\t'], keepSeparator = true)

  type ActiveKind = enum akNone, akSelect, akFrom, akJoin
  var skip = false
  var partType = ""
  var active = akNone
  var selectParts = ""
  var fromParts = ""
  var joinParts = ""

  proc addActive(tok: string, kind: ActiveKind) =
    case kind
    of akSelect: selectParts.add " " & tok
    of akFrom: fromParts.add " " & tok
    of akJoin: joinParts.add " " & tok
    of akNone: discard

  for token in tokens:
    let trimmed = token.strip().toLowerAscii
    case trimmed
    of "select":
      skip = false
      partType = "select"
      active = akSelect
    of "distinct":
      continue
    of "from":
      skip = false
      partType = "from"
      active = akFrom
    of "__pb_join__":
      skip = false
      if partType == "join":
        joinParts.add ","
      partType = "join"
      active = akJoin
    of "__pb_discard__":
      skip = true
    else:
      let isJoin = partType == "join"
      if isJoin and trimmed == "on":
        skip = true
      if not skip and active != akNone:
        addActive(token, active)

  result.columns = extractIdentifiers(selectParts)
  result.tables = extractIdentifiers(fromParts)
  result.tables.add extractIdentifiers(joinParts)

# ---------------------------------------------------------------------------
# View field inference

proc defaultViewIdField(): Field =
  TextField(
    name: FieldNameId,
    system: true,
    required: true,
    primaryKey: true,
    pattern: "^[a-z0-9]+$"
  )

proc defaultViewField(name: string): Field =
  if name == FieldNameId:
    return defaultViewIdField()
  JsonField(name: name, maxSize: 1)

const CastRegex = r"(?is)^cast\s*\(.*\s+as\s+(\w+)\s*\)$"

type QueryField = object
  field: Field
  collection: Collection
  original: Field

proc findCollectionRaw(app: App, nameOrId: string, exactName = false): Collection =
  ## Looks up a collection from the database (fresh) or from the app cache.
  result = nil
  if app.isNil: return
  if not app.db.isNil:
    try:
      var row: Option[Row]
      if exactName:
        row = app.db.queryOne(
          "SELECT * FROM `_collections` WHERE name = ? LIMIT 1",
          dbValue(nameOrId))
      else:
        row = app.db.queryOne(
          "SELECT * FROM `_collections` WHERE id = ? OR LOWER(name) = ? LIMIT 1",
          dbValue(nameOrId), dbValue(nameOrId.toLowerAscii))
      if row.isSome:
        let r = row.get
        var c = Collection(
          id: r["id"].getStr,
          name: r["name"].getStr,
          kind: r["type"].getStr,
          system: r["system"].getBool,
          created: r["created"].getStr,
          updated: r["updated"].getStr
        )
        try:
          let fieldsNode = parseJson(r["fields"].getStr)
          c.fields = fieldsFromJson(fieldsNode)
        except CatchableError:
          c.fields = @[]
        try:
          let idxNode = parseJson(r["indexes"].getStr)
          if idxNode.kind == JArray:
            for e in idxNode.elems:
              if e.kind == JString: c.indexes.add e.str
        except CatchableError:
          discard
        return c
    except CatchableError:
      discard
  # cache fallback
  if exactName:
    let low = nameOrId.toLowerAscii
    if app.collectionsByName.hasKey(low):
      let c = app.collectionsByName[low]
      if c.name == nameOrId: return c
    for c in app.collectionsById.values:
      if c.name == nameOrId: return c
    return nil
  if app.collectionsById.hasKey(nameOrId):
    return app.collectionsById[nameOrId]
  let low = nameOrId.toLowerAscii
  if app.collectionsByName.hasKey(low):
    return app.collectionsByName[low]
  return nil

proc findCollectionsByIdentifiers(app: App, tablesSeq: seq[Identifier]): Table[string, Collection] =
  result = initTable[string, Collection]()
  var collections: seq[Collection]
  for t in tablesSeq:
    if '(' in t.alias:
      continue
    let c = findCollectionRaw(app, t.original, exactName = true)
    if not c.isNil:
      var seen = false
      for existing in collections:
        if existing.id == c.id:
          seen = true
          break
      if not seen:
        collections.add c
  for t in tablesSeq:
    for c in collections:
      if c.name == t.original:
        result[t.alias] = c

proc cloneField(f: Field): Field =
  fieldFromJson(fieldToJson(f))

proc parseQueryToFields(app: App, selectQuery: string): Table[string, QueryField] =
  result = initTable[string, QueryField]()
  let p = parseIdentifiers(selectQuery)
  let collections = findCollectionsByIdentifiers(app, p.tables)
  var mainTable = Identifier()
  if p.tables.len > 0:
    mainTable = p.tables[0]

  for col in p.columns:
    if col.alias == "*":
      raise newException(ValueError,
        "wildcard columns (*) are not supported - manually type the collection field names you want the view query to have")
    let colLower = col.original.toLowerAscii
    if col.alias == FieldNameId:
      result[col.alias] = QueryField(field: defaultViewIdField())
      continue
    if colLower.startsWith("count("):
      result[col.alias] = QueryField(field: NumberField(name: col.alias, onlyInt: true))
      continue
    if colLower.startsWith("total("):
      result[col.alias] = QueryField(field: NumberField(name: col.alias))
      continue

    var cm: RegexMatch2
    if colLower.find(re2(CastRegex), cm) and cm.groupsCount >= 1:
      let sl = cm.group(0)
      let castType = if sl.a <= sl.b: colLower[sl.a..sl.b] else: ""
      case castType
      of "real", "decimal", "numeric":
        result[col.alias] = QueryField(field: NumberField(name: col.alias))
        continue
      of "int", "integer":
        result[col.alias] = QueryField(field: NumberField(name: col.alias, onlyInt: true))
        continue
      of "text":
        result[col.alias] = QueryField(field: TextField(name: col.alias))
        continue
      of "boolean", "bool":
        result[col.alias] = QueryField(field: BoolField(name: col.alias))
        continue
      else:
        discard

    let parts = col.original.split('.')
    var fieldName = ""
    var collection: Collection = nil
    if parts.len == 2:
      fieldName = parts[1]
      if collections.hasKey(parts[0]): collection = collections[parts[0]]
    else:
      fieldName = parts[0]
      if collections.hasKey(mainTable.alias): collection = collections[mainTable.alias]

    if collection.isNil:
      result[col.alias] = QueryField(field: defaultViewField(col.alias))
      continue

    var found: Field = nil
    for f in collection.fields:
      if f.name.toLowerAscii == fieldName.toLowerAscii:
        found = f
        break
    if found.isNil:
      result[col.alias] = QueryField(field: defaultViewField(col.alias), collection: collection)
      continue

    if fieldName.toLowerAscii == FieldNameId:
      result[col.alias] = QueryField(
        field: RelationField(name: col.alias, maxSelect: 1, collectionId: collection.id),
        collection: collection
      )
      continue

    let fresh = findCollectionRaw(app, collection.id)
    var clone: Field = nil
    if not fresh.isNil:
      clone = fresh.getFieldById(found.id)
    if fresh.isNil:
      clone = cloneField(found)
    elif clone.isNil:
      raise newException(ValueError,
        "missing expected field \"" & found.name & "\" (\"" & found.id &
        "\") in collection \"" & fresh.name & "\"")
    clone = cloneField(clone)
    clone.id = "_clone_" & pseudorandomString(4)
    clone.name = col.alias
    result[col.alias] = QueryField(original: found, field: clone, collection: collection)

proc getQueryTableInfo(app: App, selectQuery: string): seq[TableInfoRow] =
  let tempView = "_temp_" & pseudorandomString(6)
  var info: seq[TableInfoRow] = @[]
  app.db.transaction(proc () =
    saveView(app, tempView, selectQuery)
    try:
      info = tableInfo(app.db, tempView)
    except CatchableError:
      try: deleteView(app, tempView)
      except CatchableError: discard
      raise
    deleteView(app, tempView)
  )
  info

proc addFieldToList(list: var seq[Field], f: Field) =
  var replaceByName = false
  if f.id.len == 0:
    replaceByName = true
    let baseId = defaultFieldId(f)
    var newId = baseId
    var suffix = 2
    while true:
      var exists = false
      for existing in list:
        if existing.id == newId:
          exists = true
          break
      if not exists: break
      newId = baseId & $suffix
      inc suffix
      if suffix >= 1000: break
    f.id = newId
  if replaceByName:
    if f.name.len > 0:
      for i, existing in list:
        if existing.name == f.name:
          f.id = existing.id
          list[i] = f
          return
  else:
    for i, existing in list:
      if existing.id == f.id:
        list[i] = f
        return
  list.add f

proc createViewFields*(app: App, selectQuery: string): seq[Field] =
  result = @[]
  let suggested = parseQueryToFields(app, selectQuery)
  var info: seq[TableInfoRow] = @[]
  app.db.transaction(proc () =
    info = getQueryTableInfo(app, selectQuery)
  )
  var hasId = false
  for row in info:
    if row.name == FieldNameId:
      hasId = true
    var field: Field
    if suggested.hasKey(row.name):
      field = suggested[row.name].field
    else:
      field = defaultViewField(row.name)
    addFieldToList(result, field)
  if not hasId:
    raise newException(ValueError,
      "missing required id column (you can use `(ROW_NUMBER() OVER()) as id` if you don't have one)")

proc inferViewFields*(app: App, viewQuery: string): seq[Field] =
  createViewFields(app, viewQuery)

proc normalizeViewQueryId*(app: App, query: string): string =
  var q = query.strip()
  # normalize whitespace/trailing semicolon, matching PocketBase's TrimSpace+Trim(';')
  while q.len > 0 and (q[0] == ';' or q[^1] == ';'):
    if q[0] == ';': q = q[1 .. ^1]
    if q.len > 0 and q[^1] == ';': q = q[0 .. ^2]
  q = q.strip()
  let info = getQueryTableInfo(app, q)
  for row in info:
    if row.name.toLowerAscii == FieldNameId and row.typ.toLowerAscii == "text":
      return q
  let parsed = parseIdentifiers(q)
  var cols: seq[string]
  for col in parsed.columns:
    if col.alias == FieldNameId:
      cols.add "CAST(`" & col.alias & "` as TEXT) `" & col.alias & "`"
    else:
      cols.add "`" & col.alias & "`"
  result = "SELECT " & cols.join(",") & " FROM (" & q & ")"

proc crc32Checksum(s: string): uint32 =
  var crc = 0xFFFFFFFF'u32
  for ch in s:
    crc = crc xor uint32(ord(ch))
    for _ in 0 ..< 8:
      if (crc and 1'u32) != 0'u32:
        crc = (crc shr 1) xor 0xEDB88320'u32
      else:
        crc = crc shr 1
  not crc

proc viewChecksumId(name: string): string =
  "pbc_" & $crc32Checksum(CollectionTypeView & name)

type DryRunViewResult* = object
  fields*: seq[Field]
  sample*: JsonNode

proc computeDryRunView(app: App, selectQuery: string, sampleSize: int): DryRunViewResult =
  let normalizedSelect = normalizeViewSelectQuery(selectQuery)
  result.fields = createViewFields(app, normalizedSelect)
  result.sample = newJArray()
  let tempName = "temp_view_" & randomString(5)
  let tempCollection = Collection(kind: CollectionTypeView, name: tempName,
    id: viewChecksumId(tempName), fields: result.fields)
  for i, f in result.fields:
    let err = f.validateSettings(app, tempCollection)
    if not err.isNil:
      raise newException(ValueError,
        "invalid field \"" & f.name & "\" (" & $i & "): " & $err)
  let normalizedQuery = normalizeViewQueryId(app, normalizedSelect)
  if sampleSize > 0:
    var ids: seq[string] = @[]
    try:
      for r in app.db.query(
        "SELECT * FROM (SELECT * FROM (" & normalizedQuery & ")) AS " &
        qb(tempName) & " LIMIT " & $sampleSize):
        let id = r["id"].getStr
        if id.len == 0:
          raise newException(ValueError,
            "the query could return records with empty or invalid ids")
        if id in ids:
          raise newException(ValueError,
            "the query could return records with non-unique ids")
        ids.add id
        let rec = recordFromRow(tempCollection, r)
        result.sample.add(recordToJson(rec))
    except CatchableError as e:
      if "the query could return" in e.msg:
        raise
      raise newException(ValueError, "failed to retrieve query records: " & e.msg)

proc dryRunView*(app: App, selectQuery: string, sampleSize: int): seq[Field] =
  computeDryRunView(app, selectQuery, sampleSize).fields

proc dryRunViewResult*(app: App, selectQuery: string, sampleSize: int): JsonNode =
  let res = computeDryRunView(app, selectQuery, sampleSize)
  result = newJObject()
  result["fields"] = fieldsToJson(res.fields)
  result["sample"] = res.sample

proc validateViewQuery*(app: App, query: string) =
  discard dryRunView(app, query, 10)

# ---------------------------------------------------------------------------
# Table synchronization

proc findFieldById(fields: seq[Field], id: string): Field =
  for f in fields:
    if f.id == id: return f
  nil

proc fieldListString(fields: seq[Field]): string =
  $fieldsToJson(fields)

proc indexesString(indexes: seq[string]): string =
  let arr = newJArray()
  for x in indexes: arr.add newJString(x)
  $arr

proc createCollectionIndexes(app: App, collection: Collection) =
  if collection.isView:
    return
  var errs = newJObject()
  for i, raw in collection.indexes:
    var parsed = parseIndex(raw)
    parsed.tableName = collection.name
    if not parsed.isValid:
      errs[$i] = fieldError("validation_invalid_index_expression",
        "Invalid CREATE INDEX expression.")
      continue
    try:
      discard app.db.exec(parsed.build)
    except CatchableError as e:
      errs[$i] = fieldError("validation_invalid_index_expression",
        "Failed to create index " & parsed.indexName & " - " & e.msg & ".")
  if errs.fields.len > 0:
    var outer = newJObject()
    outer["indexes"] = errs
    raise newValidationError(outer)

proc dropCollectionIndexes(app: App, collection: Collection) =
  if collection.isView:
    return
  for raw in collection.indexes:
    let parsed = parseIndex(raw)
    if parsed.indexName.len == 0:
      raise newException(ValueError,
        "failed to dop index - missing index name: " & raw)
    discard app.db.exec("DROP INDEX IF EXISTS " & qb(parsed.indexName))

proc createTable(app: App, collection: Collection) =
  var cols: seq[(string, string)] = @[]
  for f in collection.fields:
    cols.add (f.name, f.columnType)
  cols.sort(proc (a, b: (string, string)): int = cmp(a[0], b[0]))
  var sql = "CREATE TABLE " & qb(collection.name) & " (\n"
  for i, (name, colType) in cols:
    if i > 0: sql.add ",\n"
    sql.add "  " & qb(name) & " " & colType
  sql.add "\n)"
  try:
    discard app.db.exec(sql)
  except DbError as e:
    raise newException(ValueError, goSqliteError(e))

proc normalizeSingleVsMultipleFieldChanges(app: App, newC, oldC: Collection) =
  if newC.isView or oldC.isNil:
    return
  app.db.transaction(proc () =
    for newField in newC.fields:
      var isOldMultiple = false
      if not oldC.isNil:
        let oldField = oldC.getFieldById(newField.id)
        if not oldField.isNil:
          isOldMultiple = oldField.isMultiple
      let isNewMultiple = newField.isMultiple

      if isOldMultiple == isNewMultiple:
        continue

      # Drop all views to prevent reference errors during column renaming.
      var views: seq[(string, string)] = @[]
      for r in app.db.query(
        "SELECT name, sql FROM sqlite_master WHERE type='view' AND sql IS NOT NULL"):
        views.add (r["name"].getStr, r["sql"].getStr)
      for v in views:
        deleteView(app, v[0])

      let originalName = newField.name
      let oldTempName = "_" & newField.name & pseudorandomString(5)
      discard app.db.exec("ALTER TABLE " & qb(newC.name) & " RENAME COLUMN " &
        qb(originalName) & " TO " & qb(oldTempName))
      discard app.db.exec("ALTER TABLE " & qb(newC.name) & " ADD " &
        qb(originalName) & " " & newField.columnType)

      let tbl = qb(newC.name)
      let col = qb(originalName)
      let tmp = qb(oldTempName)
      var copySql: string
      if not isOldMultiple and isNewMultiple:
        copySql = "UPDATE " & tbl & " SET " & col & " = (" &
          "CASE WHEN COALESCE(" & tmp & ", '') = '' THEN '[]' ELSE (" &
          "CASE WHEN json_valid(" & tmp & ") AND json_type(" & tmp & ") = 'array' " &
          "THEN " & tmp & " ELSE json_array(" & tmp & ") END) END)"
      else:
        copySql = "UPDATE " & tbl & " SET " & col & " = (" &
          "CASE WHEN COALESCE(" & tmp & ", '[]') = '[]' THEN '' ELSE (" &
          "CASE WHEN json_valid(" & tmp & ") AND json_type(" & tmp & ") = 'array' " &
          "THEN COALESCE(json_extract(" & tmp & ", '$[#-1]'), '') ELSE " & tmp &
          " END) END)"
      discard app.db.exec(copySql)
      discard app.db.exec("ALTER TABLE " & tbl & " DROP COLUMN " & tmp)

      for v in views:
        discard app.db.exec(v[1])
  )

proc syncRecordTableImpl(app: App, newC, oldC: Collection) =
  if newC.isView:
    return
  if app.isNil or app.db.isNil:
    raise newException(ValueError, "database is not initialized")

  app.db.transaction(proc () =
    if oldC.isNil or not hasTableOrView(app.db, oldC.name):
      createTable(app, newC)
      createCollectionIndexes(app, newC)
      return

    let oldTableName = oldC.name
    let newTableName = newC.name
    let oldFields = oldC.fields
    let newFields = newC.fields
    let needTableRename = oldTableName.toLowerAscii != newTableName.toLowerAscii
    var needIndexesUpdate = false
    if needTableRename or fieldListString(oldFields) != fieldListString(newFields) or
       indexesString(oldC.indexes) != indexesString(newC.indexes):
      needIndexesUpdate = true

    if needIndexesUpdate:
      dropCollectionIndexes(app, oldC)

    if needTableRename:
      discard app.db.exec("ALTER TABLE " & qb(oldTableName) & " RENAME TO " & qb(newTableName))

    # deleted columns
    for oldField in oldFields:
      if not findFieldById(newFields, oldField.id).isNil:
        continue
      try:
        discard app.db.exec("ALTER TABLE " & qb(newTableName) & " DROP COLUMN " &
          qb(oldField.name))
      except CatchableError as e:
        raise newException(ValueError,
          "failed to drop column " & oldField.name & " - " & e.msg)

    # new or renamed columns
    var toRename: seq[(string, string)] = @[]
    for field in newFields:
      let oldField = findFieldById(oldFields, field.id)
      if oldField.isNil:
        let tempName = field.name & pseudorandomString(5)
        toRename.add (tempName, field.name)
        try:
          discard app.db.exec("ALTER TABLE " & qb(newTableName) & " ADD " &
            qb(tempName) & " " & field.columnType)
        except CatchableError as e:
          raise newException(ValueError,
            "failed to add column " & field.name & " - " & e.msg)
      elif oldField.name != field.name:
        let tempName = field.name & pseudorandomString(5)
        toRename.add (tempName, field.name)
        try:
          discard app.db.exec("ALTER TABLE " & qb(newTableName) & " RENAME COLUMN " &
            qb(oldField.name) & " TO " & qb(tempName))
        except CatchableError as e:
          raise newException(ValueError,
            "failed to rename column " & oldField.name & " - " & e.msg)

    for (tempName, actualName) in toRename:
      discard app.db.exec("ALTER TABLE " & qb(newTableName) & " RENAME COLUMN " &
        qb(tempName) & " TO " & qb(actualName))

    normalizeSingleVsMultipleFieldChanges(app, newC, oldC)

    if needIndexesUpdate:
      createCollectionIndexes(app, newC)
  )

  try:
    discard app.db.exec("PRAGMA optimize")
  except CatchableError:
    discard

proc createRecordTable*(app: App, c: Collection) =
  ## Creates the record table + indexes for a base/auth collection.
  if c.isView:
    return
  if app.isNil or app.db.isNil:
    raise newException(ValueError, "database is not initialized")
  app.db.transaction(proc () =
    createTable(app, c)
    createCollectionIndexes(app, c)
  )

proc syncRecordTable*(app: App, newC, oldC: Collection) =
  ## Renames the table, adds/drops/renames columns and recreates indexes.
  if newC.isView:
    return
  syncRecordTableImpl(app, newC, oldC)

proc dropRecordTable*(app: App, c: Collection) =
  if app.isNil or app.db.isNil or c.isNil: return
  if c.isView:
    discard app.db.exec("DROP VIEW IF EXISTS " & qb(c.name))
  else:
    discard app.db.exec("DROP TABLE IF EXISTS " & qb(c.name))
