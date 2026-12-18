## Relation expansion (port of PocketBase `core/record_query_expand.go` and
## the API-facing `expandFetch` fetch helper lives in `apis/records_crud.nim`).

import std/[json, strutils, tables]
import types
import records
import fields
import collections_db
import ../db/sqlite
import ../tools/dbindex

export types

type
  ExpandFetchFunc* = proc (relField: RelationField,
                           relIds: seq[string]): seq[Record] {.closure.}

const MaxExpandDepth* = 6

# ---------------------------------------------------------------------------
# JSON helpers

proc cloneNode(n: JsonNode): JsonNode =
  if n.isNil: newJNull() else: n.copy()

proc stringArrayJson(values: seq[string]): JsonNode =
  result = newJArray()
  for v in values:
    result.add newJString(v)

proc recordJson*(r: Record): JsonNode =
  ## Serializes a record for API responses. Unlike `recordToJson`, it keeps an
  ## initialized (even empty) `expand` map and never leaks auth password/tokenKey.
  if r.isNil: return newJNull()
  result = recordToJson(r)
  if not r.collection.isNil and r.collection.isAuth:
    if result.hasKey(FieldNamePassword): result.delete(FieldNamePassword)
    if result.hasKey(FieldNameTokenKey): result.delete(FieldNameTokenKey)
  if r.expand != nil and r.expand.kind == JObject:
    var visible = true
    if r.customVisibility.hasKey(FieldNameExpand) and
       not r.customVisibility[FieldNameExpand]:
      visible = false
    if visible:
      result[FieldNameExpand] = r.expand.copy()
    elif result.hasKey(FieldNameExpand):
      result.delete(FieldNameExpand)
  elif result.kind == JObject and result.hasKey(FieldNameExpand):
    # keep expand only when represented by the record's expand map
    discard

# ---------------------------------------------------------------------------
# Expand normalization

proc normalizeExpands*(paths: seq[string]): seq[string] =
  ## Removes spaces, trims leading/trailing dots, drops empty entries and
  ## removes paths that are strict prefixes of another path, preserving order.
  var normalized: seq[string] = @[]
  for raw in paths:
    var p = raw.replace(" ", "")
    p = p.strip(chars = {'.'})
    if p.len > 0:
      normalized.add p

  for i, p1 in normalized:
    var skip = false
    for j, p2 in normalized:
      if i == j: continue
      if p2.startsWith(p1 & "."):
        skip = true
        break
    if not skip and p1 notin result:
      result.add p1

# ---------------------------------------------------------------------------
# Merge helpers

proc mergeRecordJson(oldRec: JsonNode, newRec: JsonNode) =
  ## Merges `expand` of `newRec` into `oldRec` (same id) in place.
  if oldRec.isNil or newRec.isNil: return
  let srcExp = newRec.getOrDefault("expand")
  if srcExp.isNil or srcExp.kind != JObject or srcExp.fields.len == 0:
    return
  var dstExp = oldRec.getOrDefault("expand")
  if dstExp.isNil or dstExp.kind != JObject:
    oldRec["expand"] = srcExp.copy()
    return
  for k, v in srcExp.fields:
    if not dstExp.hasKey(k):
      dstExp[k] = v.copy()
    else:
      # Prefer existing value and merge nested record expands by id.
      let oldV = dstExp[k]
      if oldV.kind == JArray and v.kind == JArray:
        for nv in v.elems:
          if nv.kind != JObject: continue
          let nid = if nv.hasKey("id"): nv["id"].getStr() else: ""
          var found = false
          for ov in oldV.elems:
            if ov.kind == JObject and ov.hasKey("id") and ov["id"].getStr() == nid:
              mergeRecordJson(ov, nv)
              found = true
              break
          if not found:
            oldV.add nv.copy()
      elif oldV.kind == JObject and v.kind == JObject:
        if oldV.hasKey("id") and v.hasKey("id") and
           oldV["id"].getStr() == v["id"].getStr():
          mergeRecordJson(oldV, v)

proc mergeExpandMap(dest: var JsonNode, src: JsonNode) =
  if src.isNil or src.kind != JObject or src.fields.len == 0: return
  if dest.isNil or dest.kind != JObject:
    dest = src.copy()
    return
  for key, oldVal in src.fields:
    if not dest.hasKey(key):
      dest[key] = oldVal.copy()
      continue
    let cur = dest[key]
    if cur.kind == JObject and oldVal.kind == JObject:
      mergeRecordJson(cur, oldVal)
    elif cur.kind == JArray and oldVal.kind == JArray:
      for nv in oldVal.elems:
        if nv.kind != JObject: continue
        let nid = if nv.hasKey("id"): nv["id"].getStr() else: ""
        var found = false
        for ov in cur.elems:
          if ov.kind == JObject and ov.hasKey("id") and ov["id"].getStr() == nid:
            mergeRecordJson(ov, nv)
            found = true
            break
        if not found:
          cur.add nv.copy()
    elif cur.kind == JObject and oldVal.kind == JArray:
      for nv in oldVal.elems:
        if nv.kind == JObject and nv.hasKey("id") and cur.hasKey("id") and
           cur["id"].getStr() == nv["id"].getStr():
          mergeRecordJson(cur, nv)
    elif cur.kind == JArray and oldVal.kind == JObject:
      for ov in cur.elems:
        if ov.kind == JObject and oldVal.hasKey("id") and ov.hasKey("id") and
           ov["id"].getStr() == oldVal["id"].getStr():
          mergeRecordJson(ov, oldVal)
          break

# ---------------------------------------------------------------------------
# Back-relation parsing

proc isWordChar(c: char): bool {.inline.} =
  c in {'a'..'z', 'A'..'Z', '0'..'9', '_'}

proc allWord(s: string): bool =
  if s.len == 0: return false
  for c in s:
    if not isWordChar(c): return false
  true

proc parseBackRelation(name: string): tuple[ok: bool, collection, field: string,
                                             deprecated: bool] =
  let idx = name.rfind("_via_")
  if idx > 0:
    let col = name[0 ..< idx]
    let fld = name[idx + 5 .. ^1]
    if allWord(col) and allWord(fld):
      return (true, col, fld, false)

  # deprecated syntax: `collection(field)`
  let lp = name.find('(')
  if lp > 0 and name.endsWith(")"):
    let col = name[0 ..< lp]
    let fld = name[lp + 1 ..< name.len - 1]
    if allWord(col) and allWord(fld):
      return (true, col, fld, true)
  (false, "", "", false)

proc jsonEachSql(column: string): string =
  let c = quoteIdent(column)
  "json_each(CASE WHEN iif(json_valid(" & c & "), json_type(" & c &
    ")='array', FALSE) THEN " & c & " ELSE json_array(" & c & ") END)"

# ---------------------------------------------------------------------------
# Core expansion

proc expandPath(app: App, records: seq[Record], expandPath: string,
                fetchFunc: ExpandFetchFunc, recursionLevel: int) =
  if expandPath.len == 0 or recursionLevel > MaxExpandDepth or records.len == 0:
    return
  if app.isNil or records[0].isNil or records[0].collection.isNil:
    return

  var parts: seq[string] = @[expandPath]
  let dotIdx = expandPath.find('.')
  if dotIdx >= 0:
    parts = @[expandPath[0 ..< dotIdx], expandPath[dotIdx + 1 .. ^1]]

  let mainCollection = records[0].collection
  var relField: RelationField = nil

  let back = parseBackRelation(parts[0])
  if back.ok:
    let indirectRel = findCollection(app, back.collection)
    if indirectRel.isNil:
      raise newException(ValueError,
        "couldn't find back-related collection \"" & back.collection & "\"")
    let rawField = indirectRel.getField(back.field)
    if rawField.isNil or not (rawField of RelationField):
      raise newException(ValueError,
        "couldn't find back-relation field \"" & back.field &
        "\" in collection \"" & indirectRel.name & "\"")
    let indirectRelField = RelationField(rawField)
    if indirectRelField.collectionId != mainCollection.id:
      raise newException(ValueError,
        "couldn't find back-relation field \"" & back.field &
        "\" in collection \"" & indirectRel.name & "\"")

    # Find the related ids for every main record and store them temporarily
    # under the expand key so the relation fetch below works uniformly.
    for record in records:
      if record.isNil or record.id.len == 0: continue
      var sql = "SELECT `id` FROM " & quoteIdent(indirectRel.name) & " WHERE "
      if indirectRelField.isMultiple():
        sql.add "EXISTS (SELECT 1 FROM " &
          jsonEachSql(indirectRelField.name) &
          " je WHERE je.value = ?)"
      else:
        sql.add quoteIdent(indirectRelField.name) & " = ?"
      sql.add " LIMIT 1000"
      let rows = app.db.query(sql, dbValue(record.id))
      var relIds: seq[string] = @[]
      for row in rows:
        let rid = row["id"].getStr
        if rid.len > 0: relIds.add rid
      if relIds.len > 0:
        if record.data.isNil or record.data.kind != JObject:
          record.data = newJObject()
        record.data[parts[0]] = stringArrayJson(relIds)

    relField = RelationField(
      name: parts[0],
      maxSelect: 2147483647,
      collectionId: indirectRel.id,
      hidden: indirectRelField.hidden,
    )
    let idx = findSingleColumnUniqueIndex(indirectRel.indexes,
                                          indirectRelField.name)
    if idx.found:
      relField.maxSelect = 1
  else:
    let f = mainCollection.getField(parts[0])
    if f.isNil or not (f of RelationField):
      raise newException(ValueError,
        "couldn't find relation field \"" & parts[0] &
        "\" in collection \"" & mainCollection.name & "\"")
    relField = RelationField(f)

  # Collect unique relation ids across all records.
  var relIds: seq[string] = @[]
  for record in records:
    if record.isNil: continue
    for rid in record.getStrings(relField.name):
      if rid notin relIds:
        relIds.add rid

  var rels: seq[Record] = @[]
  if not fetchFunc.isNil:
    let fetched = fetchFunc(relField, relIds)
    if fetched.len > 0: rels = fetched
  else:
    let relC = findCollection(app, relField.collectionId)
    if relC.isNil:
      raise newException(ValueError, "missing related collection")
    rels = findRecordsByIds(app, relC.id, relIds)

  # Expand nested fields first.
  if parts.len > 1:
    expandPath(app, rels, parts[1], fetchFunc, recursionLevel + 1)

  var indexed = initTable[string, Record]()
  for rel in rels:
    if not rel.isNil:
      indexed[rel.id] = rel

  for model in records:
    if model.isNil: continue
    # initialize expand map even when no valid relations are found
    if model.expand.isNil or model.expand.kind != JObject:
      model.expand = newJObject()

    let modelRelIds = model.getStrings(relField.name)
    var validRels: seq[Record] = @[]
    for rid in modelRelIds:
      if indexed.hasKey(rid):
        validRels.add indexed[rid]

    if validRels.len == 0:
      continue

    # Merge previously expanded records (sharing id) before serializing.
    if model.expand.hasKey(relField.name):
      let oldNode = model.expand[relField.name]
      var oldNodes: seq[JsonNode] = @[]
      if oldNode.kind == JArray:
        oldNodes = oldNode.elems
      elif oldNode.kind == JObject:
        oldNodes = @[oldNode]
      if oldNodes.len > 0:
        for rel in validRels:
          for oldRec in oldNodes:
            if oldRec.kind == JObject and oldRec.hasKey("id") and
               oldRec["id"].getStr() == rel.id:
              let oldExp = oldRec.getOrDefault("expand")
              mergeExpandMap(rel.expand, oldExp)

    if relField.isMultiple():
      var arr = newJArray()
      for rel in validRels:
        arr.add recordJson(rel)
      model.expand[relField.name] = arr
    else:
      model.expand[relField.name] = recordJson(validRels[0])

proc expandRecords*(app: App, records: seq[Record], expands: seq[string],
                    fetchFunc: ExpandFetchFunc = nil):
                    Table[string, string] {.discardable.} =
  ## Expands the requested relation paths on the records in place. Returns a
  ## table of failed expand paths mapped to their error message.
  result = initTable[string, string]()
  if app.isNil or records.len == 0:
    return
  let normalized = normalizeExpands(expands)
  for path in normalized:
    try:
      expandPath(app, records, path, fetchFunc, 1)
    except CatchableError as e:
      result[path] = e.msg

proc expandRecord*(app: App, record: Record, expands: seq[string],
                   fetchFunc: ExpandFetchFunc = nil):
                   Table[string, string] {.discardable.} =
  if record.isNil: return initTable[string, string]()
  result = expandRecords(app, @[record], expands, fetchFunc)
