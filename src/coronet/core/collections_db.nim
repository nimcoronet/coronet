## Collection persistence, caching, hooks and import.
##
## Port of PocketBase `core/collection_model.go` save/delete hooks,
## `core/collection_query.go` caching helpers and `core/collection_import.go`.

import std/[json, options, tables, strutils, algorithm, sets]
import ../db/sqlite
import types
import fields
import ../tools/[security, dbindex, datetime, fexpr]
import collections
import tablesync

export types

const CollectionsTableDDL* = """
CREATE TABLE `_collections` (
  `id`         TEXT PRIMARY KEY DEFAULT ('r'||lower(hex(randomblob(7)))) NOT NULL,
  `system`     BOOLEAN DEFAULT FALSE NOT NULL,
  `type`       TEXT DEFAULT "base" NOT NULL,
  `name`       TEXT UNIQUE NOT NULL,
  `fields`     JSON DEFAULT "[]" NOT NULL,
  `indexes`    JSON DEFAULT "[]" NOT NULL,
  `listRule`   TEXT DEFAULT NULL,
  `viewRule`   TEXT DEFAULT NULL,
  `createRule` TEXT DEFAULT NULL,
  `updateRule` TEXT DEFAULT NULL,
  `deleteRule` TEXT DEFAULT NULL,
  `options`    JSON DEFAULT "{}" NOT NULL,
  `created`    TEXT DEFAULT (strftime('%Y-%m-%d %H:%M:%fZ')) NOT NULL,
  `updated`    TEXT DEFAULT (strftime('%Y-%m-%d %H:%M:%fZ')) NOT NULL
);
CREATE INDEX IF NOT EXISTS idx__collections_type on `_collections` (`type`);
"""

proc createCollectionsTable*(db: DbConn) =
  ## Creates the `_collections` table using the exact PocketBase DDL.
  db.execScript(CollectionsTableDDL)

proc reloadCollections*(app: App) =
  if app.isNil: return
  app.collectionsById.clear()
  app.collectionsByName.clear()
  if app.db.isNil: return
  var exists = false
  try:
    exists = app.db.queryOne(
      "SELECT 1 FROM sqlite_master WHERE type='table' AND name='_collections' LIMIT 1").isSome
  except CatchableError:
    exists = false
  if not exists: return
  for r in app.db.query("SELECT * FROM `_collections` ORDER BY rowid ASC"):
    let c = collectionFromRow(r)
    app.collectionsById[c.id] = c
    app.collectionsByName[c.name.toLowerAscii] = c

proc findCollection*(app: App, nameOrId: string): Collection =
  if app.isNil or nameOrId.len == 0: return nil
  if app.collectionsById.hasKey(nameOrId):
    return app.collectionsById[nameOrId]
  let low = nameOrId.toLowerAscii
  if app.collectionsByName.hasKey(low):
    return app.collectionsByName[low]
  nil

proc allCollections*(app: App): seq[Collection] =
  if app.isNil: return @[]
  var seen = initHashSet[string]()
  for c in app.collectionsById.values:
    if not seen.contains(c.id):
      seen.incl c.id
      result.add c
  result.sort(proc (a, b: Collection): int =
    result = cmp(a.created, b.created)
    if result == 0:
      result = cmp(a.name, b.name)
  )

# ---------------------------------------------------------------------------
# Hooks helpers

proc triggerCollectionHook(h: Hook[CollectionEvent], ev: CollectionEvent,
                           final: proc (e: CollectionEvent) = nil) =
  if not h.isNil:
    h.trigger(ev, final)
  elif not final.isNil:
    final(ev)

proc collectionModelEvent(app: App, c: Collection): ModelEvent =
  ModelEvent(app: app, model: Model(kind: mkCollection, collection: c))

proc collectionModelErrorEvent(app: App, c: Collection,
                               error: ref CatchableError): ModelErrorEvent =
  ModelErrorEvent(app: app, model: Model(kind: mkCollection, collection: c),
                  error: error)

proc collectionFromModel(e: ModelEvent, fallback: Collection): Collection =
  if e.model.kind == mkCollection and not e.model.collection.isNil:
    e.model.collection
  else:
    fallback

proc triggerModelHook[T: HookEvent](h: Hook[T], ev: T,
                                    final: proc (e: T) {.closure.}) =
  if h.isNil or h.len == 0:
    final(ev)
  else:
    h.trigger(ev, final)

proc triggerModelErrorHook[T: HookEvent](h: Hook[T], ev: T,
                                         final: proc (e: T) {.closure.}) =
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

proc castRuleString(opt: Option[string]): string =
  if opt.isSome: opt.get else: ""

# ---------------------------------------------------------------------------
# Row persistence

proc collectionRowExists(app: App, id: string): bool =
  if app.isNil or app.db.isNil or id.len == 0: return false
  try:
    result = app.db.queryOne(
      "SELECT 1 FROM `_collections` WHERE `id` = ? LIMIT 1", dbValue(id)).isSome
  except CatchableError:
    result = false

proc insertCollectionRow(app: App, c: Collection) =
  let params = collectionToDbParams(c)
  discard app.db.exec(
    "INSERT INTO `_collections` (`id`,`system`,`type`,`name`,`fields`,`indexes`," &
    "`listRule`,`viewRule`,`createRule`,`updateRule`,`deleteRule`,`options`," &
    "`created`,`updated`) VALUES (:id,:system,:type,:name,:fields,:indexes," &
    ":listRule,:viewRule,:createRule,:updateRule,:deleteRule,:options," &
    ":created,:updated)",
    params)

proc updateCollectionRow(app: App, c: Collection) =
  let params = collectionToDbParams(c)
  discard app.db.exec(
    "UPDATE `_collections` SET `system`=:system, `type`=:type, `name`=:name, " &
    "`fields`=:fields, `indexes`=:indexes, `listRule`=:listRule, " &
    "`viewRule`=:viewRule, `createRule`=:createRule, `updateRule`=:updateRule, " &
    "`deleteRule`=:deleteRule, `options`=:options, `updated`=:updated " &
    "WHERE `id`=:id",
    params)

# ---------------------------------------------------------------------------
# References

proc findReferenceNames(app: App, c: Collection, excludeId: string): seq[string] =
  result = @[]
  if app.isNil: return
  var collections: seq[Collection] = @[]
  if not app.db.isNil:
    try:
      for r in app.db.query("SELECT * FROM `_collections` ORDER BY rowid ASC"):
        collections.add collectionFromRow(r)
    except CatchableError:
      collections = @[]
  if collections.len == 0:
    collections = allCollections(app)
  for other in collections:
    if other.id == excludeId: continue
    var references = false
    for f in other.fields:
      if f of RelationField and RelationField(f).collectionId == c.id:
        references = true
        break
    if references:
      result.add other.name
  result.sort()

# ---------------------------------------------------------------------------
# Save

proc isPbcAutoId(id: string): bool =
  if not id.startsWith("pbc_"): return false
  let rest = id[4 .. ^1]
  if rest.len == 0: return false
  for ch in rest:
    if ch notin {'0'..'9'}: return false
  true

proc replaceIndexIdSubstring(c: Collection, oldId, newId: string) =
  if oldId.len == 0: return
  for i in 0 ..< c.indexes.len:
    var parsed = parseIndex(c.indexes[i])
    let original = parsed.indexName
    parsed.indexName = parsed.indexName.replace(oldId, newId)
    if parsed.indexName != original:
      let built = parsed.build
      if built.len > 0:
        c.indexes[i] = built

proc fieldsJsonNoIds(fields: seq[Field]): JsonNode =
  result = fieldsToJson(fields)
  if result.kind == JArray:
    for item in result.elems:
      if item.kind == JObject and item.hasKey("id"):
        item.delete("id")

proc resaveViewsWithChangedFields(app: App, excludeIds: seq[string])

proc saveCollectionImpl(app: App, c: Collection, validate = true,
                        resaveDependents = true) =
  if c.isNil:
    raise newException(ValueError, "collection cannot be nil")
  if app.isNil or app.db.isNil:
    raise newException(ValueError, "database is not initialized")

  # load existing state (a new model has no Created timestamp)
  var orig: Collection = nil
  if c.created.len > 0:
    if c.id.len > 0:
      try:
        let row = app.db.queryOne(
          "SELECT * FROM `_collections` WHERE `id` = ? LIMIT 1", dbValue(c.id))
        if row.isSome:
          orig = collectionFromRow(row.get)
      except CatchableError:
        discard
    if orig.isNil and c.name.len > 0:
      try:
        let row = app.db.queryOne(
          "SELECT * FROM `_collections` WHERE LOWER(`name`) = LOWER(?) LIMIT 1",
          dbValue(c.name))
        if row.isSome:
          orig = collectionFromRow(row.get)
      except CatchableError:
        discard

  let wasNew = c.created.len == 0

  # normalize (PocketBase onCollectionSave)
  if c.kind.len == 0:
    c.kind = CollectionTypeBase

  if wasNew:
    if c.id.len == 0:
      c.id = collectionChecksumId(c.kind, c.name)
      setGeneratedCollectionId(c, c.id)
    updateGeneratedIdIfExists(app, c)
    let stamp = $nowPb()
    c.created = stamp
    c.updated = stamp
  else:
    if c.created.len == 0:
      c.created = orig.created
    c.updated = $nowPb()
  normalizeCollection(c)
  # ensure auth options are populated after normalization
  if c.isAuth and (c.authOptions.isNil or c.authOptions.kind != JObject):
    c.authOptions = defaultAuthOptions()

  var saved = false
  proc executeSave() =
    app.db.transaction(proc () =
      if c.isView:
        let viewFields = inferViewFields(app, c.viewQuery)
        if not orig.isNil:
          deleteView(app, orig.name)
        let normalizedQuery = normalizeViewQueryId(app, c.viewQuery)
        saveView(app, c.name, normalizedQuery)
        c.fields = viewFields
      if wasNew:
        insertCollectionRow(app, c)
      else:
        updateCollectionRow(app, c)
      if not c.isView:
        syncRecordTable(app, c, orig)
    )
    reloadCollections(app)
    saved = true

  try:
    if validate:
      let modelHook: Hook[ModelEvent] =
        if app.isNil: nil else: app.onModelValidate
      let modelEv = collectionModelEvent(app, c)
      triggerModelHook(modelHook, modelEv, proc (me: ModelEvent) =
        let a = if me.app.isNil: app else: me.app
        let col = collectionFromModel(me, c)
        let ev = CollectionEvent(app: a, collection: col)
        triggerCollectionHook(a.onCollectionValidate, ev, proc (e: CollectionEvent) =
          let a2 = if e.app.isNil: a else: e.app
          let col2 = if not e.collection.isNil: e.collection else: col
          if me.model.kind == mkCollection: me.model.collection = col2
          validateCollection(a2, col2, orig)
        )
      )

    # auth token secret rotation on authRule change
    if not wasNew and c.isAuth and not orig.isNil:
      if castRuleString(orig.authRule) != castRuleString(c.authRule):
        if c.authOptions.isNil or c.authOptions.kind != JObject:
          c.authOptions = newJObject()
        if not c.authOptions.hasKey("authToken") or
           c.authOptions["authToken"].kind != JObject:
          c.authOptions["authToken"] = newJObject()
        c.authOptions["authToken"]["secret"] = newJString(randomString(50))

    if wasNew:
      let modelHook: Hook[ModelEvent] =
        if app.isNil: nil else: app.onModelCreate
      let modelEv = collectionModelEvent(app, c)
      triggerModelHook(modelHook, modelEv, proc (me: ModelEvent) =
        let col = collectionFromModel(me, c)
        let a = if me.app.isNil: app else: me.app
        let ev = CollectionEvent(app: a, collection: col)
        triggerCollectionHook(a.onCollectionCreate, ev, proc (e: CollectionEvent) =
          let a2 = if e.app.isNil: a else: e.app
          let col2 = if not e.collection.isNil: e.collection else: col
          if me.model.kind == mkCollection: me.model.collection = col2
          let execHook: Hook[ModelEvent] =
            if a2.isNil: nil else: a2.onModelCreateExecute
          let mev2 = collectionModelEvent(a2, col2)
          triggerModelHook(execHook, mev2, proc (me2: ModelEvent) =
            let col3 = collectionFromModel(me2, col2)
            if me.model.kind == mkCollection: me.model.collection = col3
            executeSave()
          )
        )
      )
    else:
      let modelHook: Hook[ModelEvent] =
        if app.isNil: nil else: app.onModelUpdate
      let modelEv = collectionModelEvent(app, c)
      triggerModelHook(modelHook, modelEv, proc (me: ModelEvent) =
        let col = collectionFromModel(me, c)
        let a = if me.app.isNil: app else: me.app
        let ev = CollectionEvent(app: a, collection: col)
        triggerCollectionHook(a.onCollectionUpdate, ev, proc (e: CollectionEvent) =
          let a2 = if e.app.isNil: a else: e.app
          let col2 = if not e.collection.isNil: e.collection else: col
          if me.model.kind == mkCollection: me.model.collection = col2
          let execHook: Hook[ModelEvent] =
            if a2.isNil: nil else: a2.onModelUpdateExecute
          let mev2 = collectionModelEvent(a2, col2)
          triggerModelHook(execHook, mev2, proc (me2: ModelEvent) =
            let col3 = collectionFromModel(me2, col2)
            if me.model.kind == mkCollection: me.model.collection = col3
            executeSave()
          )
        )
      )
  except CatchableError as ex:
    let errEv = collectionModelErrorEvent(app, c, ex)
    let errHook: Hook[ModelErrorEvent] =
      if wasNew:
        (if app.isNil: nil else: app.onModelAfterCreateError)
      else:
        (if app.isNil: nil else: app.onModelAfterUpdateError)
    triggerModelErrorHook(errHook, errEv, proc (me: ModelErrorEvent) = discard)
    try: reloadCollections(app)
    except CatchableError: discard
    raise

  if not saved:
    return

  if wasNew:
    let okHook: Hook[ModelEvent] =
      if app.isNil: nil else: app.onModelAfterCreateSuccess
    let mev = collectionModelEvent(app, c)
    triggerModelHook(okHook, mev, proc (me: ModelEvent) =
      let col = collectionFromModel(me, c)
      let a = if me.app.isNil: app else: me.app
      triggerCollectionHook(a.onCollectionAfterCreateSuccess,
                            CollectionEvent(app: a, collection: col))
    )
  else:
    let okHook: Hook[ModelEvent] =
      if app.isNil: nil else: app.onModelAfterUpdateSuccess
    let mev = collectionModelEvent(app, c)
    triggerModelHook(okHook, mev, proc (me: ModelEvent) =
      let col = collectionFromModel(me, c)
      let a = if me.app.isNil: app else: me.app
      triggerCollectionHook(a.onCollectionAfterUpdateSuccess,
                            CollectionEvent(app: a, collection: col))
    )

  if resaveDependents:
    try:
      resaveViewsWithChangedFields(app, @[c.id])
    except CatchableError:
      discard

proc saveCollection*(app: App, c: Collection) =
  saveCollectionImpl(app, c, validate = true, resaveDependents = true)

# ---------------------------------------------------------------------------
# Delete

proc deleteCollectionImpl(app: App, c: Collection, checkRefs: bool,
                          useHooks: bool) =
  if c.isNil:
    raise newException(ValueError, "collection cannot be nil")
  if app.isNil or app.db.isNil:
    raise newException(ValueError, "database is not initialized")
  if c.system:
    raise newException(ValueError,
      "[" & c.name & "] system collections cannot be deleted")
  if not collectionRowExists(app, c.id):
    raise newException(ValueError,
      "the model can be deleted only if it is existing and has a non-empty primary key")

  if checkRefs:
    let refs = findReferenceNames(app, c, c.id)
    if refs.len > 0:
      raise newException(ValueError,
        "[" & c.name & "] failed to delete due to existing relation references: " &
        refs.join(", "))

  var deleted = false
  proc doDelete() =
    app.db.transaction(proc () =
      dropRecordTable(app, c)
      if checkRefs:
        let rows = app.db.query(
          "SELECT * FROM `_collections` WHERE `type` = 'view' AND `id` != ?",
          dbValue(c.id))
        for r in rows:
          let v = collectionFromRow(r)
          try:
            discard inferViewFields(app, v.viewQuery)
          except CatchableError as e:
            raise newException(ValueError,
              "[" & c.name & "] failed to delete due to existing view dependency: " &
              e.msg)
      discard app.db.exec("DELETE FROM `_collections` WHERE `id` = ?", dbValue(c.id))
    )
    reloadCollections(app)
    deleted = true

  try:
    let modelHook: Hook[ModelEvent] =
      if app.isNil: nil else: app.onModelDelete
    let modelEv = collectionModelEvent(app, c)
    triggerModelHook(modelHook, modelEv, proc (me: ModelEvent) =
      let col = collectionFromModel(me, c)
      let a = if me.app.isNil: app else: me.app
      if useHooks:
        let cev = CollectionEvent(app: a, collection: col)
        triggerCollectionHook(a.onCollectionDelete, cev,
          proc (e: CollectionEvent) =
            let a2 = if e.app.isNil: a else: e.app
            let col2 = if not e.collection.isNil: e.collection else: col
            if me.model.kind == mkCollection: me.model.collection = col2
            let execHook: Hook[ModelEvent] =
              if a2.isNil: nil else: a2.onModelDeleteExecute
            let mev2 = collectionModelEvent(a2, col2)
            triggerModelHook(execHook, mev2, proc (me2: ModelEvent) =
              let col3 = collectionFromModel(me2, col2)
              if me.model.kind == mkCollection: me.model.collection = col3
              doDelete()
            )
        )
      else:
        let execHook: Hook[ModelEvent] =
          if a.isNil: nil else: a.onModelDeleteExecute
        let mev2 = collectionModelEvent(a, col)
        triggerModelHook(execHook, mev2, proc (me2: ModelEvent) =
          let col3 = collectionFromModel(me2, col)
          if me.model.kind == mkCollection: me.model.collection = col3
          doDelete()
        )
    )
  except CatchableError as ex:
    let errEv = collectionModelErrorEvent(app, c, ex)
    let errHook: Hook[ModelErrorEvent] =
      if app.isNil: nil else: app.onModelAfterDeleteError
    triggerModelErrorHook(errHook, errEv, proc (me: ModelErrorEvent) = discard)
    try: reloadCollections(app)
    except CatchableError: discard
    raise

  if deleted:
    let okHook: Hook[ModelEvent] =
      if app.isNil: nil else: app.onModelAfterDeleteSuccess
    let mev = collectionModelEvent(app, c)
    triggerModelHook(okHook, mev, proc (me: ModelEvent) =
      let col = collectionFromModel(me, c)
      let a = if me.app.isNil: app else: me.app
      if useHooks:
        triggerCollectionHook(a.onCollectionAfterDeleteSuccess,
                              CollectionEvent(app: a, collection: col))
    )

proc deleteCollection*(app: App, c: Collection) =
  deleteCollectionImpl(app, c, checkRefs = true, useHooks = true)

# ---------------------------------------------------------------------------
# Dependent views resave

proc resaveViewsWithChangedFields(app: App, excludeIds: seq[string]) =
  if app.isNil or app.db.isNil: return
  var views: seq[Collection] = @[]
  try:
    for r in app.db.query(
      "SELECT * FROM `_collections` WHERE `type` = 'view' ORDER BY rowid ASC"):
      views.add collectionFromRow(r)
  except CatchableError:
    return
  for view in views:
    if view.id in excludeIds: continue
    try:
      let newFields = inferViewFields(app, view.viewQuery)
      let oldJson = $fieldsJsonNoIds(view.fields)
      let newJson = $fieldsJsonNoIds(newFields)
      if oldJson.toLowerAscii == newJson.toLowerAscii:
        continue
      saveCollectionImpl(app, view, validate = true, resaveDependents = false)
    except CatchableError:
      discard

# ---------------------------------------------------------------------------
# Import

proc jsonToStringField(node: JsonNode, key: string): string =
  if node.isNil or node.kind != JObject or not node.hasKey(key): return ""
  let v = node[key]
  if v.kind == JString: v.str
  elif v.kind in {JInt, JFloat, JBool}: $v
  else: ""

proc stableSortImported(cols: var seq[Collection]) =
  proc less(a, b: Collection): bool =
    let aView = a.isView
    let bView = b.isView
    if aView != bView:
      return (not aView) and bView
    if a.created != b.created:
      return a.created < b.created
    if a.updated != b.updated:
      return a.updated < b.updated
    false
  for i in 1 ..< cols.len:
    let cur = cols[i]
    var j = i - 1
    while j >= 0 and less(cur, cols[j]):
      cols[j + 1] = cols[j]
      dec j
    cols[j + 1] = cur

proc stripTrailingDot(s: string): string =
  if s.len > 0 and s[^1] == '.':
    s[0 .. ^2]
  else:
    s

proc lowerFirstAscii(s: string): string =
  if s.len == 0: return s
  let c = s[0]
  if c in {'A'..'Z'}:
    result = $char(ord(c) + 32) & s[1 .. ^1]
  else:
    result = s

const BuiltinLowerValidationCodes = [
  "validation_required", "validation_nil_or_not_empty_required",
  "validation_nil", "validation_empty", "validation_date_invalid",
  "validation_date_out_of_range", "validation_in_invalid",
  "validation_length_too_long", "validation_length_too_short",
  "validation_length_invalid", "validation_length_out_of_range",
  "validation_length_empty_required", "validation_key_wrong_type",
  "validation_key_missing", "validation_key_unexpected",
  "validation_match_invalid", "validation_min_greater_equal_than_required",
  "validation_max_less_equal_than_required", "validation_min_greater_than_required",
  "validation_max_less_than_required", "validation_multiple_of_invalid",
  "validation_not_in_invalid", "validation_not_nil_required",
  "validation_invlaid_ip_or_subnet"
]

const NoTrailingDotValidationCodes = [
  "validation_min_number_constraint", "validation_max_number_constraint",
  "validation_only_int_constraint", "validation_not_a_number",
  "validation_invalid_json", "validation_too_many_files",
  "validation_too_many_values", "validation_not_enough_values",
  "validation_missing_rel_collection", "validation_missing_rel_records",
  "validation_missing_field", "validation_duplicated_field_name",
  "validation_duplicated_field_id", "validation_invalid_url",
  "validation_email_domain_not_allowed", "validation_url_domain_not_allowed",
  "validation_not_unique", "validation_invalid_autogenerate_pattern_value",
  "validation_invalid_autogenerate_pattern", "validation_invalid_rule",
  "validation_invalid_view_query"
]

proc rawValidationMessage(code, message: string): string =
  if code == "validation_in_invalid":
    return "must be a valid value"
  if code in BuiltinLowerValidationCodes:
    return lowerFirstAscii(stripTrailingDot(message))
  if code in NoTrailingDotValidationCodes:
    return stripTrailingDot(message)
  message

proc validationErrorsToRawJson(node: JsonNode): JsonNode =
  if node.isNil: return newJNull()
  if node.kind == JObject:
    if node.hasKey("code") and node.hasKey("message") and
       node["code"].kind == JString and node["message"].kind == JString:
      return newJString(rawValidationMessage(node["code"].str, node["message"].str))
    result = newJObject()
    for k, v in node.pairs:
      result[k] = validationErrorsToRawJson(v)
  elif node.kind == JArray:
    result = newJArray()
    for item in node.elems:
      result.add validationErrorsToRawJson(item)
  else:
    result = node.copy()

proc sortJsonKeysDeep(node: JsonNode): JsonNode =
  if node.isNil: return newJNull()
  if node.kind == JObject:
    var keys: seq[string] = @[]
    for k, _ in node.pairs: keys.add k
    keys.sort()
    result = newJObject()
    for k in keys:
      result[k] = sortJsonKeysDeep(node[k])
  elif node.kind == JArray:
    result = newJArray()
    for item in node.elems:
      result.add sortJsonKeysDeep(item)
  else:
    result = node.copy()

proc importCollections*(app: App, data: JsonNode, deleteMissing: bool) =
  if app.isNil or app.db.isNil:
    raise newException(ValueError, "database is not initialized")
  var items: seq[JsonNode]
  if data.isNil:
    items = @[]
  elif data.kind == JArray:
    items = data.elems
  elif data.kind == JObject and data.hasKey("collections") and
       data["collections"].kind == JArray:
    items = data["collections"].elems
  else:
    raise newException(ValueError, "invalid collections data")
  if items.len == 0:
    raise newException(ValueError, "no collections to import")

  var importedCollections: seq[Collection] = @[]
  var mappedImported = initTable[string, Collection]()

  for rawItem in items:
    if rawItem.kind != JObject:
      raise newException(ValueError, "invalid collection import item")
    let node = rawItem.copy()
    var identifier = jsonToStringField(node, "id")
    if identifier.len == 0:
      identifier = jsonToStringField(node, "name")
    var existing = findCollection(app, identifier)
    if existing.isNil and identifier.len > 0:
      # cache may not be loaded yet: fall back to DB lookup
      try:
        let row = app.db.queryOne(
          "SELECT * FROM `_collections` WHERE `id` = ? OR LOWER(`name`) = LOWER(?) LIMIT 1",
          dbValue(identifier), dbValue(identifier.toLowerAscii))
        if row.isSome:
          existing = collectionFromRow(row.get)
      except CatchableError:
        discard

    var imported: Collection
    if not existing.isNil:
      # reload deep copy of existing state
      var fresh = existing
      try:
        let row = app.db.queryOne(
          "SELECT * FROM `_collections` WHERE `id` = ? LIMIT 1", dbValue(existing.id))
        if row.isSome:
          fresh = collectionFromRow(row.get)
      except CatchableError:
        discard
      if not node.hasKey("fields") and deleteMissing:
        node["fields"] = newJArray()
      imported = collectionFromJson(node, base = fresh)
      for f in fresh.fields:
        if not f.system and deleteMissing:
          continue
        if imported.getFieldById(f.id).isNil:
          let found = imported.getField(f.name)
          if not found.isNil and found.typeName == f.typeName:
            found.id = f.id
          imported.addField(fieldFromJson(fieldToJson(f)))
    else:
      imported = collectionFromJson(node)

    importedCollections.add imported
    mappedImported[imported.id] = imported

  stableSortImported(importedCollections)

  try:
    app.db.transaction(proc () =
      var mappedExisting = initTable[string, Collection]()
      for r in app.db.query("SELECT * FROM `_collections` ORDER BY updated ASC"):
        let existing = collectionFromRow(r)
        mappedExisting[existing.id] = existing

      if deleteMissing:
        for existing in mappedExisting.values:
          if mappedImported.hasKey(existing.id) or existing.system:
            continue
          deleteCollectionImpl(app, existing, checkRefs = false, useHooks = false)

      for imported in importedCollections:
        try:
          saveCollectionImpl(app, imported, validate = false, resaveDependents = false)
        except CatchableError as e:
          raise newException(ValueError,
            "failed to save collection " & goQuote(imported.name) & ": " & e.msg)

      for imported in importedCollections:
        var original = imported
        if mappedExisting.hasKey(imported.id):
          original = mappedExisting[imported.id]
        try:
          validateCollection(app, imported, original)
        except ValidationError as ve:
          let rawErrs = sortJsonKeysDeep(validationErrorsToRawJson(ve.errors))
          let serialized = pretty(rawErrs, 2)
          var msg = "Data validations failed for collection " & goQuote(imported.name) &
            " (" & imported.id & "):\n" & serialized
          if msg.len > 0 and msg[^1] notin {'.', '?', '!'}:
            msg.add '.'
          var wrapper = newJObject()
          wrapper["collections"] = fieldError("validation_collections_import_failure", msg)
          raise newValidationError(wrapper)
    )
  except CatchableError:
    try: reloadCollections(app)
    except CatchableError: discard
    raise
