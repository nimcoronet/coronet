import std/[unittest, json, options, tables, strutils]
import nimbase/core/[types, fields, collections, tablesync, collections_db]
import nimbase/db/sqlite

proc newTestApp(): App =
  let db = openDb(":memory:")
  result = App(
    db: db,
    collectionsById: initTable[string, Collection](),
    collectionsByName: initTable[string, Collection](),
    store: initTable[string, JsonNode](),
    onCollectionValidate: newHook[CollectionEvent](),
    onCollectionCreate: newHook[CollectionEvent](),
    onCollectionAfterCreateSuccess: newHook[CollectionEvent](),
    onCollectionUpdate: newHook[CollectionEvent](),
    onCollectionAfterUpdateSuccess: newHook[CollectionEvent](),
    onCollectionDelete: newHook[CollectionEvent](),
    onCollectionAfterDeleteSuccess: newHook[CollectionEvent]()
  )
  createCollectionsTable(db)
  reloadCollections(result)

proc hasSqliteObject(app: App, kind, name: string): bool =
  app.db.queryOne(
    "SELECT 1 FROM sqlite_schema WHERE type=? AND LOWER(name)=LOWER(?) LIMIT 1",
    dbValue(kind), dbValue(name)).isSome

suite "collections_db":
  test "create base collection, cache, hooks and timestamps":
    let app = newTestApp()
    var events: seq[string] = @[]
    app.onCollectionValidate.bindFn(proc (e: CollectionEvent) =
      events.add "validate"
      e.next()
    )
    app.onCollectionCreate.bindFn(proc (e: CollectionEvent) =
      events.add "create"
      e.next()
    )
    app.onCollectionAfterCreateSuccess.bindFn(proc (e: CollectionEvent) =
      events.add "afterCreate"
      e.next()
    )
    let c = newCollection("base", "posts")
    c.fields.add TextField(name: "title", id: "f_title")
    app.saveCollection(c)
    check events == @["validate", "create", "afterCreate"]
    check c.id.len > 0
    check c.created.len > 0
    check c.updated.len > 0
    check app.db.tableExists("posts")
    check app.db.tableColumns("posts") == @["id", "title"]
    let row = app.db.queryOne("SELECT * FROM `_collections` WHERE `id` = ?", dbValue(c.id))
    check row.isSome
    check row.get["name"].getStr == "posts"
    check app.findCollection("posts").id == c.id
    check app.findCollection("posts").name == "posts"
    check app.findCollection("posts").fields.len == 2
    check app.findCollection("POSTS").id == c.id
    check app.findCollection(c.id).name == "posts"
    check app.findCollection("missing").isNil
    var all = app.allCollections()
    check all.len == 1
    check all[0].id == c.id

  test "update collection, rename and field changes":
    let app = newTestApp()
    var events: seq[string] = @[]
    app.onCollectionValidate.bindFn(proc (e: CollectionEvent) =
      events.add "validate"; e.next())
    app.onCollectionUpdate.bindFn(proc (e: CollectionEvent) =
      events.add "update"; e.next())
    app.onCollectionAfterUpdateSuccess.bindFn(proc (e: CollectionEvent) =
      events.add "afterUpdate"; e.next())
    let c = newCollection("base", "demo")
    c.fields.add TextField(name: "title", id: "f_title")
    c.indexes.add "create index idx_title on wrong_table (title)"
    app.saveCollection(c)
    events.setLen(0)
    let created = c.created
    let oldId = c.id

    c.name = "demo_new"
    for i in 0 ..< c.fields.len:
      if c.fields[i].id == "f_title":
        c.fields[i].name = "title2"
    c.fields.add BoolField(name: "active", id: "f_active")
    c.indexes = @["create index idx_title on wrong_table (title2)"]
    app.saveCollection(c)
    check events == @["validate", "update", "afterUpdate"]
    check c.id == oldId
    check c.created == created
    check not app.db.tableExists("demo")
    check app.db.tableExists("demo_new")
    let cols = app.db.tableColumns("demo_new")
    check cols.len == 3
    check "title2" in cols
    check "active" in cols
    check "title" notin cols
    # index table name normalized on save
    check c.indexes.len == 1
    check "ON `demo_new`" in c.indexes[0]
    let idxs = app.db.tableIndexes("demo_new")
    check "idx_title" in idxs

  test "create auth collection, reload secrets, auth rule rotation":
    let app = newTestApp()
    let c = newCollection("auth", "members")
    app.saveCollection(c)
    check app.db.tableExists("members")
    let cols = app.db.tableColumns("members")
    for name in ["id", "password", "tokenKey", "email", "emailVisibility", "verified"]:
      check name in cols
    let idxs = app.db.tableIndexes("members")
    check idxs.len == 2
    let authSecret = c.tokenSecret("authToken")
    check authSecret.len == 50
    check c.tokenDuration("authToken") == 432000
    check c.tokenDuration("passwordResetToken") == 1800
    check c.tokenDuration("emailChangeToken") == 1800
    check c.tokenDuration("verificationToken") == 86400
    check c.tokenDuration("fileToken") == 180
    check c.passwordAuthEnabled
    check c.identityFields() == @["email"]
    check not c.otpEnabled
    check not c.mfaEnabled
    check not c.oauth2Enabled

    reloadCollections(app)
    let loaded = app.findCollection("members")
    check not loaded.isNil
    check loaded.tokenSecret("authToken") == authSecret
    check loaded.tokenSecret("verificationToken").len == 50

    # change authRule rotates authToken secret only
    loaded.authRule = some("verified = true")
    app.saveCollection(loaded)
    reloadCollections(app)
    let loaded2 = app.findCollection("members")
    check loaded2.tokenSecret("authToken") != authSecret
    check loaded2.tokenSecret("authToken").len == 50
    check loaded2.tokenSecret("fileToken") == loaded.tokenSecret("fileToken")

    let rotated = loaded2.tokenSecret("authToken")
    loaded2.authRule = some("verified = true")
    app.saveCollection(loaded2)
    check loaded2.tokenSecret("authToken") == rotated

  test "create and update view collection":
    let app = newTestApp()
    let base = newCollection("base", "posts")
    base.fields.add TextField(name: "title", id: "f_title")
    base.fields.add BoolField(name: "published", id: "f_pub")
    app.saveCollection(base)

    let v = newCollection("view", "post_view")
    v.viewQuery = "select id, title from posts"
    app.saveCollection(v)
    check hasSqliteObject(app, "view", "post_view")
    check v.fields.len == 2
    check v.fields[0].name == "id"
    check v.fields[1].name == "title"
    check v.fields[1] of TextField
    check v.indexes.len == 0
    let j = collectionToJson(v)
    check j["type"].str == "view"
    check j["viewQuery"].str == "select id, title from posts"
    check not j.hasKey("authRule")
    check not j.hasKey("manageRule")
    let sql = app.db.queryOne(
      "SELECT sql FROM sqlite_master WHERE type='view' AND name='post_view'").get["sql"].getStr
    check sql == "CREATE VIEW `post_view` AS SELECT * FROM (select id, title from posts)"

    v.viewQuery = "select id, published from posts"
    app.saveCollection(v)
    check v.fields.len == 2
    check v.fields[1] of BoolField

    # rename view
    v.name = "post_view2"
    app.saveCollection(v)
    check not hasSqliteObject(app, "view", "post_view")
    check hasSqliteObject(app, "view", "post_view2")

  test "dependent views resave after source field changes":
    let app = newTestApp()
    let target = newCollection("base", "target")
    app.saveCollection(target)
    let source = newCollection("base", "source")
    source.fields.add RelationField(name: "rel", id: "f_rel",
      collectionId: target.id, maxSelect: 1)
    app.saveCollection(source)
    let dep = newCollection("view", "dep_view")
    dep.viewQuery = "select id, rel from source"
    app.saveCollection(dep)
    check dep.getField("rel") of RelationField
    check RelationField(dep.getField("rel")).maxSelect == 1

    let src = copyCollection(app.findCollection("source"))
    RelationField(src.getField("rel")).maxSelect = 2
    app.saveCollection(src)
    reloadCollections(app)
    let dep2 = app.findCollection("dep_view")
    check not dep2.isNil
    check dep2.getField("rel") of RelationField
    check RelationField(dep2.getField("rel")).maxSelect == 2

  test "new collection generated id updates on name change and collisions":
    let app = newTestApp()
    let c1 = newCollection("base", "same")
    check c1.id == collectionChecksumId("base", "same")
    c1.name = "renamed_before_save"
    app.saveCollection(c1)
    check c1.id == collectionChecksumId("base", "renamed_before_save")

    # force an id collision: keep the checksum id of "collide" under another name
    let c2 = newCollection("base", "collide")
    check c2.id == collectionChecksumId("base", "collide")
    app.saveCollection(c2)
    c2.name = "renamed_collide"
    app.saveCollection(c2)
    check c2.id == collectionChecksumId("base", "collide")
    let c3 = newCollection("base", "collide")
    check c3.id == collectionChecksumId("base", "collide")
    app.saveCollection(c3)
    check c3.id == collectionChecksumId("base", "collide") & "2"

  test "delete collection checks, transaction and cache":
    let app = newTestApp()
    let target = newCollection("base", "target")
    app.saveCollection(target)
    let referrer = newCollection("base", "referrer")
    referrer.fields.add RelationField(name: "rel", id: "f_rel",
      collectionId: target.id, maxSelect: 1)
    app.saveCollection(referrer)

    var caught = false
    try:
      app.deleteCollection(target)
    except CatchableError as e:
      caught = true
      check "existing relation references" in e.msg
      check "referrer" in e.msg
    check caught
    check app.db.tableExists("target")
    check not app.findCollection("target").isNil

    # system collection refused
    let sys = newCollection("base", "_system_test")
    sys.system = true
    app.saveCollection(sys)
    caught = false
    try:
      app.deleteCollection(sys)
    except CatchableError as e:
      caught = true
      check "system collections cannot be deleted" in e.msg
    check caught
    check app.db.tableExists("_system_test")

    # unsaved collection refused
    caught = false
    try:
      app.deleteCollection(newCollection("base", "unsaved"))
    except CatchableError as e:
      caught = true
      check "can be deleted only if it is existing" in e.msg
    check caught

    # view dependency prevents deleting source table (rolls back)
    let base = newCollection("base", "source")
    base.fields.add TextField(name: "title", id: "f_title")
    app.saveCollection(base)
    let view = newCollection("view", "source_view")
    view.viewQuery = "select id, title from source"
    app.saveCollection(view)
    caught = false
    try:
      app.deleteCollection(base)
    except CatchableError as e:
      caught = true
      check "view dependency" in e.msg
    check caught
    check app.db.tableExists("source")
    check hasSqliteObject(app, "view", "source_view")

    # delete view then delete referrer/target
    app.deleteCollection(view)
    check not hasSqliteObject(app, "view", "source_view")
    check app.findCollection("source_view").isNil
    app.deleteCollection(referrer)
    check not app.db.tableExists("referrer")
    app.deleteCollection(target)
    check not app.db.tableExists("target")
    check app.findCollection("target").isNil

  test "importCollections semantics":
    let app = newTestApp()
    expect ValueError:
      app.importCollections(newJArray(), false)

    app.importCollections(%*[
      {"name": "import_auth", "type": "auth"},
      {"name": "import_base", "fields": [{"name": "test", "type": "text"}]}
    ], false)
    check app.collectionsById.len == 2
    let auth = app.findCollection("import_auth")
    check not auth.isNil
    check auth.isAuth
    check auth.fields.len == 6
    check auth.indexes.len == 2
    let base = app.findCollection("import_base")
    check not base.isNil
    check base.isBase
    var hasTest = false
    for f in base.fields:
      if f.name == "test": hasTest = true
    check hasTest
    check app.db.tableExists("import_auth")
    check app.db.tableExists("import_base")

    # invalid import rolls back everything
    let beforeCount = app.collectionsById.len
    expect CatchableError:
      app.importCollections(%*[
        {"name": "should_rollback", "type": "base"},
        {"name": "invalid_field", "fields": [{"name": "test", "type": "text", "min": -1}]}
      ], false)
    check app.collectionsById.len == beforeCount
    check app.findCollection("should_rollback").isNil
    check not app.db.tableExists("should_rollback")

    # minimal auth collection with duration override + fields
    app.importCollections(%*[
      {"name": "new_test", "type": "auth", "authToken": {"duration": 123},
       "fields": [{"name": "test", "type": "text"}]}
    ], false)
    let nt = app.findCollection("new_test")
    check not nt.isNil
    check nt.tokenDuration("authToken") == 123
    check nt.tokenSecret("authToken").len == 50
    check not nt.getField("test").isNil
    check not nt.getField("tokenKey").isNil

    # existing update preserves secrets/id and extends fields
    let oldSecret = nt.tokenSecret("authToken")
    let oldId = nt.id
    app.importCollections(%*[
      {"name": "new_test", "authToken": {"duration": 456},
       "fields": [{"name": "extra", "type": "text"}]}
    ], false)
    let nt2 = app.findCollection("new_test")
    check nt2.id == oldId
    check nt2.tokenSecret("authToken") == oldSecret
    check nt2.tokenDuration("authToken") == 456
    check not nt2.getField("test").isNil
    check not nt2.getField("extra").isNil
    check nt2.fields.len == nt.fields.len + 1

    # deleteMissing removes non-system collections not imported, keeps system
    let sys = newCollection("base", "_keep_system")
    sys.system = true
    app.saveCollection(sys)
    let other = newCollection("base", "to_delete")
    app.saveCollection(other)
    app.importCollections(%*[
      {"name": "import_base", "fields": [{"name": "test", "type": "text"}]}
    ], true)
    check not app.findCollection("_keep_system").isNil
    check app.findCollection("to_delete").isNil
    check app.findCollection("import_auth").isNil
    check app.findCollection("new_test").isNil
    check not app.findCollection("import_base").isNil

  test "import with deleteMissing replaces non-system fields but keeps system fields":
    let app = newTestApp()
    let auth = newCollection("auth", "clients")
    auth.fields.add TextField(name: "old_field", id: "f_old")
    app.saveCollection(auth)
    let before = app.findCollection("clients")
    let beforeSecret = before.tokenSecret("authToken")
    app.importCollections(%*[
      {"id": before.id, "authToken": {"duration": 100},
       "fields": [{"name": "test", "type": "text"}],
       "passwordAuth": {"identityFields": ["email"]},
       "indexes": [
         "CREATE UNIQUE INDEX `_x_email_idx` ON `clients` (email) WHERE email != ''",
         "CREATE UNIQUE INDEX `_x_tokenKey_idx` ON `clients` (tokenKey)"
       ]}
    ], true)
    let after = app.findCollection("clients")
    check after.id == before.id
    check after.tokenSecret("authToken") == beforeSecret
    check after.tokenDuration("authToken") == 100
    check after.getField("old_field").isNil
    check not after.getField("test").isNil
    for f in before.fields:
      if f.system:
        check not after.getField(f.name).isNil
