import std/[unittest, json, options, tables]
import coronet/core/[types, fields, collections, tablesync, collections_db]
import coronet/db/sqlite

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

proc seedBasics(app: App) =
  let c2 = newCollection("base", "other")
  c2.fields.add TextField(name: "title", id: "title_field")
  app.saveCollection(c2)
  let c = newCollection("base", "demo")
  c.fields.add TextField(name: "text", id: "text_field")
  c.fields.add BoolField(name: "bool", id: "bool_field")
  c.fields.add NumberField(name: "number", id: "number_field")
  c.fields.add SelectField(name: "select_one", id: "sel_one", values: @["a", "b"], maxSelect: 1)
  c.fields.add SelectField(name: "select_many", id: "sel_many", values: @["a", "b", "c"], maxSelect: 3)
  c.fields.add EmailField(name: "email", id: "email_field")
  c.fields.add JsonField(name: "json", id: "json_field")
  c.fields.add RelationField(name: "rel_one", id: "rel_one", collectionId: c2.id,
    maxSelect: 1)
  c.fields.add FileField(name: "file_one", id: "file_one", maxSelect: 1)
  c.fields.add FileField(name: "file_many", id: "file_many", maxSelect: 3)
  app.saveCollection(c)

suite "tablesync":
  test "create base and auth record tables + indexes":
    let app = newTestApp()
    let base = newCollection("base", "posts")
    base.fields.add TextField(name: "title", id: "f_title")
    app.createRecordTable(base)
    check app.db.tableExists("posts")
    let cols = app.db.tableColumns("posts")
    check cols == @["id", "title"] # sorted alphabetically

    let auth = newCollection("auth", "members")
    auth.fields.add TextField(name: "nick", id: "f_nick")
    auth.indexes.add "CREATE INDEX `idx_nick` ON `members` (`nick`)"
    app.createRecordTable(auth)
    check app.db.tableExists("members")
    let acols = app.db.tableColumns("members")
    check acols.len == 7
    check "email" in acols
    check "tokenKey" in acols
    check "password" in acols
    let idxs = app.db.tableIndexes("members")
    check idxs.len == 3
    check "idx_nick" in idxs
    check "idx_tokenKey_" & auth.id in idxs
    check "idx_email_" & auth.id in idxs

  test "createRecordTable invalid index raises ValidationError":
    let app = newTestApp()
    let c = newCollection("base", "badidx")
    c.indexes.add "CREATE INDEX `idx_missing_col` ON `badidx` (`missing`)"
    var caught = false
    try:
      app.createRecordTable(c)
    except ValidationError as e:
      caught = true
      check e.errors.hasKey("indexes")
      check e.errors["indexes"].hasKey("0")
      check e.errors["indexes"]["0"]["code"].str == "validation_invalid_index_expression"
    check caught
    check not app.db.tableExists("badidx")

  test "syncRecordTable rename/add/drop/rename columns and indexes":
    let app = newTestApp()
    let oldC = newCollection("base", "demo2")
    oldC.fields.add TextField(name: "title", id: "f_title")
    oldC.fields.add TextField(name: "active", id: "f_active")
    oldC.fields.add AutodateField(name: "created", id: "f_created", onCreate: true)
    oldC.indexes.add "CREATE INDEX `idx_demo2_active` ON `demo2` (`active`)"
    app.createRecordTable(oldC)
    discard app.db.exec("INSERT INTO `demo2` (`id`,`title`,`active`) VALUES (?,?,?)",
      dbValue("rec1"), dbValue("hello"), dbValue("x"))
    check app.db.tableColumns("demo2").len == 4

    let newC = copyCollection(oldC)
    newC.name = "demo_renamed"
    # drop active, rename title, add new_field
    newC.fields = @[]
    newC.fields.add TextField(name: "id", id: "text3208210256", system: true,
      primaryKey: true, required: true, min: 15, max: 15,
      pattern: "^[a-z0-9]+$", autogeneratePattern: "[a-z0-9]{15}")
    newC.fields.add TextField(name: "created", id: "f_created") # autodate-ish id kept
    newC.fields.add TextField(name: "title_renamed", id: "f_title")
    newC.fields.add EmailField(name: "new_field", id: "f_new")
    newC.indexes = @["create index idx_title_renamed on anything (title_renamed)"]
    app.syncRecordTable(newC, oldC)
    check not app.db.tableExists("demo2")
    check app.db.tableExists("demo_renamed")
    let cols = app.db.tableColumns("demo_renamed")
    check cols.len == 4
    check "title_renamed" in cols
    check "new_field" in cols
    check "active" notin cols
    # data preserved under renamed column
    let row = app.db.queryOne("SELECT `title_renamed` FROM `demo_renamed` WHERE `id` = ?",
      dbValue("rec1"))
    check row.isSome
    check row.get["title_renamed"].getStr == "hello"
    let idxs = app.db.tableIndexes("demo_renamed")
    check idxs.len == 1
    check "idx_title_renamed" in idxs

  test "single vs multiple normalization and view recreation":
    let app = newTestApp()
    let c = newCollection("base", "multi")
    c.fields.add SelectField(name: "sel", id: "f_sel", values: @["a", "b", "c"], maxSelect: 1)
    c.fields.add SelectField(name: "selm", id: "f_selm", values: @["a", "b", "c"], maxSelect: 3)
    c.fields.add FileField(name: "file1", id: "f_file1", maxSelect: 1)
    c.fields.add RelationField(name: "rel1", id: "f_rel1", collectionId: "x", maxSelect: 1)
    app.createRecordTable(c)
    # create a view referencing the table
    app.saveView("multi_view", "select id, sel from multi")
    discard app.db.exec("INSERT INTO `multi` (`id`,`sel`,`selm`,`file1`,`rel1`) VALUES (?,?,?,?,?)",
      dbValue("r1"), dbValue(""), dbValue("[]"), dbValue(""), dbValue(""))
    discard app.db.exec("INSERT INTO `multi` (`id`,`sel`,`selm`,`file1`,`rel1`) VALUES (?,?,?,?,?)",
      dbValue("r2"), dbValue("b"), dbValue("""["a","c"]"""), dbValue("f.txt"), dbValue("""["relA","relB"]"""))

    let newC = copyCollection(c)
    for f in newC.fields:
      case f.id
      of "f_sel": SelectField(f).maxSelect = 3
      of "f_selm": SelectField(f).maxSelect = 1
      of "f_file1": FileField(f).maxSelect = 3
      of "f_rel1": RelationField(f).maxSelect = 3
      else: discard
    # add new multiple field
    newC.fields.add SelectField(name: "new_multiple", id: "f_newm", values: @["a"], maxSelect: 5)
    app.syncRecordTable(newC, c)
    check app.db.queryOne(
      "SELECT 1 FROM sqlite_schema WHERE type='view' AND name='multi_view'").isSome
    let row1 = app.db.queryOne("SELECT * FROM `multi` WHERE `id` = ?", dbValue("r1")).get
    check row1["sel"].getStr == "[]"
    check row1["selm"].getStr == ""
    check row1["file1"].getStr == "[]"
    check row1["rel1"].getStr == "[]"
    check row1["new_multiple"].getStr == "[]"
    let row2 = app.db.queryOne("SELECT * FROM `multi` WHERE `id` = ?", dbValue("r2")).get
    check row2["sel"].getStr == """["b"]"""
    check row2["selm"].getStr == "c"
    check row2["file1"].getStr == """["f.txt"]"""
    check row2["rel1"].getStr == """["relA","relB"]"""

    # column defaults should now be arrays for switched fields
    for r in app.db.query("PRAGMA table_info(`multi`)"):
      let name = r["name"].getStr
      let dflt = r["dflt_value"].getStr
      if name == "sel": check dflt == "'[]'"
      elif name == "selm": check dflt == "''"

  test "dropRecordTable table and view":
    let app = newTestApp()
    let c = newCollection("base", "dropme")
    app.createRecordTable(c)
    check app.db.tableExists("dropme")
    app.dropRecordTable(c)
    check not app.db.tableExists("dropme")
    app.saveView("dropview", "select 1 as id")
    let v = newCollection("view", "dropview")
    v.viewQuery = "select 1 as id"
    app.dropRecordTable(v)
    check app.db.queryOne(
      "SELECT 1 FROM sqlite_master WHERE type='view' AND name='dropview'").isNone

  test "inferViewFields basic, casts, relations and errors":
    let app = newTestApp()
    seedBasics(app)
    let f = app.inferViewFields("select id, text, bool, number, count(id) as cnt, total(number) as tot, cast(number as int) as cint, cast(number as real) as creal, cast(text as text) as ctext, cast(bool as bool) as cbool from demo")
    var byName = initTable[string, string]()
    for x in f: byName[x.name] = x.typeName
    check byName["id"] == "text"
    check byName["text"] == "text"
    check byName["bool"] == "bool"
    check byName["number"] == "number"
    check byName["cnt"] == "number"
    check byName["tot"] == "number"
    check byName["cint"] == "number"
    check byName["creal"] == "number"
    check byName["ctext"] == "text"
    check byName["cbool"] == "bool"

    # onlyInt flags
    var onlyInt = initTable[string, bool]()
    for x in f:
      if x of NumberField: onlyInt[x.name] = NumberField(x).onlyInt
    check onlyInt["cnt"] == true
    check onlyInt["cint"] == true
    check onlyInt["tot"] == false
    check onlyInt["creal"] == false

    # id reference alias becomes relation
    let f2 = app.inferViewFields("select demo.id as id, other.id as oid from demo left join other on other.id = demo.id")
    for x in f2:
      if x.name == "oid":
        check x of RelationField
        check RelationField(x).maxSelect == 1
        let other = app.findCollection("other")
        check RelationField(x).collectionId == other.id
      if x.name == "id":
        check x of TextField
        check TextField(x).primaryKey

    # comments and quoted identifiers
    let f3 = app.inferViewFields("""
      select
        -- comment
        "id", "text" as "txt", /* block */ `bool`
      from/*inline*/ demo
    """)
    check f3.len == 3
    var names: seq[string]
    for x in f3: names.add x.name
    check names == @["id", "txt", "bool"]

    expect ValueError:
      discard app.inferViewFields("select * from demo")
    expect ValueError:
      discard app.inferViewFields("select text from demo")
    expect ValueError:
      discard app.inferViewFields("select id from missing_table")

    # no temp views left behind
    let temps = app.db.query(
      "SELECT name FROM sqlite_master WHERE type='view' AND name LIKE '\\_temp\\_%' ESCAPE '\\'")
    check temps.len == 0

  test "normalizeViewQueryId wraps non-text ids":
    let app = newTestApp()
    seedBasics(app)
    check app.normalizeViewQueryId("select id, text from demo") ==
      "select id, text from demo"
    check app.normalizeViewQueryId("select bool as id, text as txt from demo limit 0") ==
      "SELECT CAST(`id` as TEXT) `id`,`txt` FROM (select bool as id, text as txt from demo limit 0)"
    check app.normalizeViewQueryId("select 1 as id") ==
      "SELECT CAST(`id` as TEXT) `id` FROM (select 1 as id)"

  test "saveView validation and multiple statements":
    let app = newTestApp()
    seedBasics(app)
    expect ValueError:
      app.saveView("vbad", "select 1 as id; select 2 as id;")
    expect ValueError:
      app.saveView("vbad2", "select id from missing")
    app.saveView("vok", "select 1 as id;")
    check app.db.queryOne(
      "SELECT 1 FROM sqlite_schema WHERE type='view' AND name='vok'").isSome

  test "dryRunView cases":
    let app = newTestApp()
    seedBasics(app)
    let fields = app.dryRunView("select 1 as id, 'a' as txt", 10)
    check fields.len == 2
    expect ValueError:
      discard app.dryRunView("select 1 as id union all select 1 as id", 10)
    expect ValueError:
      discard app.dryRunView("select '' as id", 10)
    expect ValueError:
      discard app.dryRunView("create table t1(x int)", 10)
