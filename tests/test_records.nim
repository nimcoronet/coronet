import std/[unittest, json, tables, options, strutils, os]
import nimbase/core/[types, fields, records, filesystem]

const StorageRoot = "tmp/test_records_storage"

proc makeApp(): App =
  if dirExists(StorageRoot):
    removeDir(StorageRoot)
  result = App()
  result.config = AppConfig(dataDir: "tmp/test_records_data")
  result.db = openDb(":memory:")
  result.collectionsById = initTable[string, Collection]()
  result.collectionsByName = initTable[string, Collection]()
  result.filesystem = newLocalFileSystem(StorageRoot)
  result.onRecordEnrich = newHook[RecordEnrichEvent]()
  result.onRecordValidate = newHook[RecordEvent]()
  result.onRecordCreate = newHook[RecordEvent]()
  result.onRecordCreateExecute = newHook[RecordEvent]()
  result.onRecordAfterCreateSuccess = newHook[RecordEvent]()
  result.onRecordAfterCreateError = newHook[RecordErrorEvent]()
  result.onRecordUpdate = newHook[RecordEvent]()
  result.onRecordUpdateExecute = newHook[RecordEvent]()
  result.onRecordAfterUpdateSuccess = newHook[RecordEvent]()
  result.onRecordAfterUpdateError = newHook[RecordErrorEvent]()
  result.onRecordDelete = newHook[RecordEvent]()
  result.onRecordDeleteExecute = newHook[RecordEvent]()
  result.onRecordAfterDeleteSuccess = newHook[RecordEvent]()
  result.onRecordAfterDeleteError = newHook[RecordErrorEvent]()

proc registerCollection(app: App, c: Collection, sql = "") =
  app.collectionsById[c.id] = c
  app.collectionsByName[c.name.toLowerAscii] = c
  if sql.len > 0:
    app.db.execScript(sql)

proc textField(name: string, required = false): TextField =
  TextField(id: "text_" & name, name: name, required: required)

proc makePostsCollection(id = "posts_col_id", name = "posts"): Collection =
  result = Collection(id: id, name: name, kind: CollectionTypeBase)
  result.fields.add newTextFieldId()
  result.fields.add textField("title", required = true)
  result.fields.add TextField(id: "text_body", name: "body")
  result.fields.add NumberField(id: "number_views", name: "views")
  result.fields.add BoolField(id: "bool_published", name: "published")
  result.fields.add SelectField(id: "select_tags", name: "tags", values: @["a", "b", "c"], maxSelect: 3)
  result.fields.add SelectField(id: "select_status", name: "status", values: @["draft", "published"], maxSelect: 1)
  result.fields.add JsonField(id: "json_meta", name: "meta")
  result.fields.add DateField(id: "date_when", name: "when")
  result.fields.add AutodateField(id: "autodate_created", name: "created", system: true, onCreate: true, onUpdate: false)
  result.fields.add AutodateField(id: "autodate_updated", name: "updated", system: true, onCreate: true, onUpdate: true)

const PostsSql = """
  CREATE TABLE "posts" (
    "id" TEXT PRIMARY KEY DEFAULT ('r'||lower(hex(randomblob(7)))) NOT NULL,
    "title" TEXT DEFAULT '' NOT NULL,
    "body" TEXT DEFAULT '' NOT NULL,
    "views" NUMERIC DEFAULT 0 NOT NULL,
    "published" BOOLEAN DEFAULT FALSE NOT NULL,
    "tags" JSON DEFAULT '[]' NOT NULL,
    "status" TEXT DEFAULT '' NOT NULL,
    "meta" JSON DEFAULT NULL,
    "when" TEXT DEFAULT '' NOT NULL,
    "created" TEXT DEFAULT '' NOT NULL,
    "updated" TEXT DEFAULT '' NOT NULL
  );
"""

proc makeSimpleCollection(id: string, name = ""): Collection =
  let nm = if name.len > 0: name else: id
  result = Collection(id: id, name: nm, kind: CollectionTypeBase)
  result.fields.add newTextFieldId()
  result.fields.add textField("title")

proc setupPosts(app: App) =
  registerCollection(app, makePostsCollection(), PostsSql)

proc makeAuthCollection(id = "users_col_id", name = "users"): Collection =
  result = Collection(id: id, name: name, kind: CollectionTypeAuth)
  result.fields.add newTextFieldId()
  result.fields.add PasswordField(id: "password", name: "password", system: true, hidden: true,
                  required: true, min: 8, max: 71, cost: 4)
  result.fields.add TextField(id: "text_tokenKey", name: "tokenKey", system: true, hidden: true,
              required: true, min: 30, max: 60,
              autogeneratePattern: "[a-zA-Z0-9]{50}")
  result.fields.add EmailField(id: "email", name: "email", system: true, required: true)
  result.fields.add BoolField(id: "bool_emailVisibility", name: "emailVisibility")
  result.fields.add BoolField(id: "bool_verified", name: "verified")
  result.fields.add textField("name")
  result.fields.add AutodateField(id: "autodate_created", name: "created", system: true, onCreate: true, onUpdate: false)
  result.fields.add AutodateField(id: "autodate_updated", name: "updated", system: true, onCreate: true, onUpdate: true)

proc authSql(name: string): string =
  "CREATE TABLE " & quoteIdent(name) & """ (
    "id" TEXT PRIMARY KEY DEFAULT ('r'||lower(hex(randomblob(7)))) NOT NULL,
    "password" TEXT DEFAULT '' NOT NULL,
    "tokenKey" TEXT DEFAULT '' NOT NULL,
    "email" TEXT DEFAULT '' NOT NULL,
    "emailVisibility" BOOLEAN DEFAULT FALSE NOT NULL,
    "verified" BOOLEAN DEFAULT FALSE NOT NULL,
    "name" TEXT DEFAULT '' NOT NULL,
    "created" TEXT DEFAULT '' NOT NULL,
    "updated" TEXT DEFAULT '' NOT NULL
  );
  CREATE UNIQUE INDEX """ & quoteIdent("idx_" & name & "_email") & " ON " &
    quoteIdent(name) & """ ("email") WHERE "email" != '';
  CREATE UNIQUE INDEX """ & quoteIdent("idx_" & name & "_tokenKey") & " ON " &
    quoteIdent(name) & """ ("tokenKey");
  """

proc setupAuth(app: App) =
  registerCollection(app, makeAuthCollection(), authSql("users"))

proc captureValidationError(app: App, r: Record): tuple[ok: bool, errors: JsonNode, msg: string] =
  try:
    saveRecord(app, r)
  except ValidationError as e:
    return (true, e.errors, e.msg)
  (false, nil, "")

suite "records: construction and accessors":
  test "newRecord initializes zero values for all fields":
    let app = makeApp()
    defer: close(app.db)
    let c = makePostsCollection()
    let r = newRecord(c)
    check r.isNew
    check r.collection == c
    check r.original.isNil
    check r.getString("id") == ""
    check r.getString("title") == ""
    check r.getInt("views") == 0
    check r.getBool("published") == false
    check r.get("tags").kind == JArray and r.get("tags").len == 0
    check r.getString("status") == ""
    check r.get("meta").kind == JNull
    check not r.get("created").isNil

  test "get/getString/getInt/getFloat/getBool/getStrings conversions":
    let app = makeApp()
    defer: close(app.db)
    let c = makePostsCollection()
    let r = newRecord(c)
    r.set("title", %"hello")
    r.set("views", %12)
    r.set("published", %true)
    r.set("tags", %*["a", "b", "a"])
    r.set("status", %"draft")
    r.set("meta", %*{"x": 1})
    check r.getString("title") == "hello"
    check r.getInt("views") == 12
    check r.getFloat("views") == 12.0
    check r.getBool("published") == true
    check r.getStrings("tags") == @["a", "b"]
    check r.get("views").kind == JInt
    check r.getString("missing") == ""
    check r.getInt("missing") == 0
    check r.getBool("missing") == false
    check r.getStrings("missing").len == 0
    check r.get("missing").kind == JNull

  test "recordFromRow loads values via fromDbValue and sets original":
    let app = makeApp()
    defer: close(app.db)
    setupPosts(app)
    discard app.db.exec(
      "INSERT INTO posts (id, title, views, published, tags, status, meta, `when`) " &
      "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
      dbValue("post00000000001"), dbValue("T1"), dbValue(5), dbValue(true),
      dbValue("""["a","c"]"""), dbValue("draft"), dbValue("""{"k":2}"""),
      dbValue("2024-01-02 03:04:05.678Z"))
    let c = app.collectionsById["posts_col_id"]
    let row = app.db.queryOne("SELECT * FROM posts WHERE id = ?", dbValue("post00000000001")).get
    let r = recordFromRow(c, row)
    check not r.isNew
    check r.id == "post00000000001"
    check r.getString("title") == "T1"
    check r.getInt("views") == 5
    check r.getBool("published") == true
    check r.getStrings("tags") == @["a", "c"]
    check r.getString("status") == "draft"
    check r.get("meta")["k"].getInt == 2
    check r.getString("when") == "2024-01-02 03:04:05.678Z"
    check r.original != nil
    check r.original["title"].getStr == "T1"
    check not r.isFieldChanged("title")
    r.set("title", %"T2")
    check r.isFieldChanged("title")
    check not r.isFieldChanged("body")
    check not r.isFieldChanged("missing")

suite "records: field setters / modifiers":
  test "number and select modifiers":
    let c = makePostsCollection()
    let r = newRecord(c)
    r.set("views", %5)
    r.set("views+", %3)
    check r.getInt("views") == 8
    r.set("views-", %"2")
    check r.getInt("views") == 6
    r.set("views+", %2.5)
    check r.getFloat("views") == 8.5

    r.set("tags", %*["a", "b"])
    r.set("tags+", %*["b", "c"])
    check r.getStrings("tags") == @["a", "b", "c"]
    r.set("+tags", %"c")
    check r.getStrings("tags") == @["c", "a", "b"]
    r.set("tags-", %*["a", "zzz"])
    check r.getStrings("tags") == @["c", "b"]

    r.set("status", %"draft")
    r.set("status+", %"published")
    check r.getString("status") == "published"

  test "text autogenerate modifier and autodate/unknown keys":
    let c = makePostsCollection()
    let r = newRecord(c)
    let slugField = TextField(id: "text_slug", name: "slug", autogeneratePattern: "[a-z0-9]{8}")
    c.fields.add slugField
    r.set("slug:autogenerate", %"pre-")
    check r.getString("slug").startsWith("pre-")
    check r.getString("slug").len == 12

    # autodate setter is a noop
    r.set("created", %"2020-01-01 00:00:00.000Z")
    check r.getString("created") == ""
    # unknown keys are ignored
    r.set("unknown_key", %"x")
    check not r.data.hasKey("unknown_key")
    check r.get("unknown_key").kind == JNull

  test "password set, validate and refreshTokenKey":
    let app = makeApp()
    defer: close(app.db)
    setupAuth(app)
    let c = app.collectionsById["users_col_id"]
    let r = newRecord(c)
    r.setPassword("12345678")
    check r.passwordChanged
    check r.plainPassword == "12345678"
    check r.getString("password") != "12345678"
    check r.getString("password").startsWith("$2")
    check r.validatePassword("12345678")
    check not r.validatePassword("wrongpass")
    r.refreshTokenKey()
    check r.tokenKey().len == 50
    let old = r.tokenKey()
    r.refreshTokenKey()
    check r.tokenKey() != old
    check r.tokenKey().len == 50

suite "records: serialization":
  test "recordToJson respects order, hidden, visibility, custom data, expand":
    let app = makeApp()
    defer: close(app.db)
    setupAuth(app)
    let c = app.collectionsById["users_col_id"]
    let hiddenField = TextField(id: "text_secret", name: "secret", hidden: true)
    c.fields.add hiddenField
    let r = newRecord(c)
    r.set("id", %"user00000000001")
    r.set("email", %"alice@example.com")
    r.set("verified", %true)
    r.set("emailVisibility", %false)
    r.set("name", %"Alice")
    r.set("secret", %"top")
    r.set("password", %"12345678")
    r.set("tokenKey", %"tok")
    r.customData = %*{"extra": 1, "@pbInternalX": 2}

    let j = recordToJson(r)
    # collectionId, collectionName first, then schema order
    var keys: seq[string]
    for k in j.keys: keys.add k
    check keys[0] == "collectionId"
    check keys[1] == "collectionName"
    check j["collectionName"].getStr == "users"
    check not j.hasKey("secret")
    check not j.hasKey("password")
    check not j.hasKey("tokenKey")
    check not j.hasKey("email") # emailVisibility false
    check j.hasKey("emailVisibility")
    check j["name"].getStr == "Alice"
    check j["extra"].getInt == 1
    check not j.hasKey("@pbInternalX")
    check not j.hasKey("expand")

    let jShow = recordToJson(r, showHidden = true)
    check jShow.hasKey("secret")
    check not jShow.hasKey("password")
    check not jShow.hasKey("tokenKey")
    check not jShow.hasKey("email")

    r.ignoreEmailVisibility = true
    check recordToJson(r).hasKey("email")

    r.customVisibility["secret"] = true
    r.customVisibility["password"] = true
    r.customVisibility["tokenKey"] = true
    let jCustom = recordToJson(r)
    check jCustom["secret"].getStr == "top"
    # PocketBase always hides the auth password/tokenKey fields from the
    # public export, even when explicitly unhid via custom visibility.
    check not jCustom.hasKey("password")
    check not jCustom.hasKey("tokenKey")

    r.expand = newJObject()
    check not recordToJson(r).hasKey("expand")
    r.expand["rel"] = %*{"id": "x"}
    let jExp = recordToJson(r)
    check jExp.hasKey("expand")
    check jExp["expand"]["rel"]["id"].getStr == "x"

    r.customVisibility["expand"] = false
    check not recordToJson(r).hasKey("expand")

    r.ignoreEmailVisibility = true
    r.set("emailVisibility", %true)
    r.customVisibility["email"] = true
    r.customVisibility["collectionName"] = false
    let j2 = recordToJson(r)
    check j2.hasKey("email")
    check not j2.hasKey("collectionName")

  test "recordToJson for base collection includes hidden when showHidden":
    let app = makeApp()
    defer: close(app.db)
    let c = makeSimpleCollection("simple_col_id", "simple")
    let hid = TextField(id: "text_hidden", name: "hidden", hidden: true)
    c.fields.add hid
    let r = newRecord(c)
    r.set("id", %"simple000000001")
    r.set("title", %"Hi")
    r.set("hidden", %"Secret")
    let j = recordToJson(r)
    check j["collectionId"].getStr == "simple_col_id"
    check j["collectionName"].getStr == "simple"
    check j["title"].getStr == "Hi"
    check not j.hasKey("hidden")
    check recordToJson(r, showHidden = true).hasKey("hidden")
    r.customVisibility["hidden"] = true
    check recordToJson(r).hasKey("hidden")
    r.customVisibility["hidden"] = false
    check not recordToJson(r, showHidden = true).hasKey("hidden")

suite "records: files":
  test "addNewFiles normalizes names and updates data/pending":
    let app = makeApp()
    defer: close(app.db)
    registerCollection(app, makePostsCollection(), PostsSql)
    let c = app.collectionsById["posts_col_id"]
    let f = FileField(id: "file_upload", name: "upload", maxSelect: 1)
    c.fields.add f
    let r = newRecord(c)
    r.addNewFiles("upload", @[UploadedFile(fieldName: "upload",
      filename: "My Special File!.TXT", content: "hello")])
    let stored = r.getString("upload")
    check stored.startsWith("my_special_file_")
    check stored.endsWith(".TXT")
    check stored.len == "my_special_file_".len + 10 + ".TXT".len
    check r.newFiles["upload"].len == 1
    check r.newFiles["upload"][0].filename == stored

    # no extension + text content -> .txt
    let r2 = newRecord(c)
    r2.addNewFiles("upload", @[UploadedFile(fieldName: "upload", filename: "abcdef", content: "abc")])
    check r2.getString("upload").startsWith("abcdef_")
    check r2.getString("upload").endsWith(".txt")

    # empty/short base gets random part before suffix; .tar.gz extension preserved
    let r3 = newRecord(c)
    r3.addNewFiles("upload", @[UploadedFile(fieldName: "upload", filename: ".tar.gz", content: "abc")])
    let n3 = r3.getString("upload")
    check n3.endsWith(".tar.gz")
    let base = n3[0 ..< n3.len - ".tar.gz".len]
    check base.len == 10 + 1 + 10
    check base[10] == '_'

    # long names trimmed
    let r4 = newRecord(c)
    r4.addNewFiles("upload", @[UploadedFile(fieldName: "upload",
      filename: "a".repeat(101) & "." & "b".repeat(21), content: "abc")])
    let n4 = r4.getString("upload")
    check n4.startsWith("a".repeat(100) & "_")
    check n4.endsWith("." & "b".repeat(20))

  test "addNewFiles modifiers and single vs multiple":
    let c = makePostsCollection()
    let multi = FileField(id: "file_files", name: "files", maxSelect: 3)
    let single = FileField(id: "file_avatar", name: "avatar", maxSelect: 1)
    c.fields.add multi
    c.fields.add single
    let r = newRecord(c)
    r.addNewFiles("files", @[
      UploadedFile(fieldName: "files", filename: "one.txt", content: "1"),
      UploadedFile(fieldName: "files", filename: "two.txt", content: "2")])
    var names = r.getStrings("files")
    check names.len == 2
    check names[0].startsWith("one_")
    check names[1].startsWith("two_")
    let first = names[0]
    let second = names[1]

    r.addNewFiles("files", @[UploadedFile(fieldName: "files", filename: "three.txt", content: "3")], "prepend")
    names = r.getStrings("files")
    check names.len == 3
    check names[0].startsWith("three_")
    check names[1] == first
    check names[2] == second

    r.addNewFiles("files", @[UploadedFile(fieldName: "files", filename: "four.txt", content: "4")], "append")
    names = r.getStrings("files")
    check names.len == 4
    check names[3].startsWith("four_")
    check r.newFiles["files"].len == 4

    r.addNewFiles("files", @[UploadedFile(fieldName: "files", filename: "five.txt", content: "5")], "replace")
    names = r.getStrings("files")
    check names.len == 1
    check names[0].startsWith("five_")
    check r.newFiles["files"].len == 1

    r.addNewFiles("avatar", @[UploadedFile(fieldName: "avatar", filename: "aaa.txt", content: "a")])
    let a1 = r.getString("avatar")
    check a1.startsWith("aaa_")
    r.addNewFiles("avatar", @[UploadedFile(fieldName: "avatar", filename: "bbb.txt", content: "b")], "append")
    let a2 = r.getString("avatar")
    check a2.startsWith("bbb_")
    check a2 != a1
    check r.newFiles["avatar"].len == 1
    check r.newFiles["avatar"][0].filename == a2

  test "removeFiles removes names and tracks deleted files":
    let app = makeApp()
    defer: close(app.db)
    registerCollection(app, makePostsCollection(), PostsSql)
    let c = app.collectionsById["posts_col_id"]
    let multi = FileField(id: "file_files", name: "files", maxSelect: 3)
    c.fields.add multi
    let r = newRecord(c)
    r.set("id", %"post00000000001")
    r.set("files", %*["x.txt", "y.txt"])
    r.removeFiles("files", @["x.txt"])
    check r.getStrings("files") == @["y.txt"]
    check r.deletedFiles["files"] == @["x.txt"]

    # pending uploads removed don't get added to deletedFiles
    let r2 = newRecord(c)
    r2.set("id", %"post00000000002")
    r2.addNewFiles("files", @[UploadedFile(fieldName: "files", filename: "p.txt", content: "p")])
    let pending = r2.getStrings("files")[0]
    r2.removeFiles("files", @[pending])
    check r2.getStrings("files").len == 0
    check not r2.newFiles.hasKey("files")
    check not r2.deletedFiles.hasKey("files")

  test "save writes files, replaces and deletes old files, delete removes dir":
    let app = makeApp()
    defer: close(app.db)
    registerCollection(app, makePostsCollection(), PostsSql)
    let c = app.collectionsById["posts_col_id"]
    let f = FileField(id: "file_upload", name: "upload", maxSelect: 2)
    c.fields.add f
    discard app.db.exec("ALTER TABLE posts ADD COLUMN upload TEXT DEFAULT '' NOT NULL")
    let r = newRecord(c)
    r.set("title", %"With file")
    r.addNewFiles("upload", @[UploadedFile(fieldName: "upload", filename: "my Photo.png", content: "PNGDATA")])
    saveRecord(app, r)
    check not r.isNew
    let stored1 = r.getStrings("upload")[0]
    check stored1.endsWith(".png")
    let key1 = recordFileKey(r, stored1)
    check app.filesystem.exists(key1)
    check app.filesystem.read(key1) == "PNGDATA"
    check not r.newFiles.hasKey("upload")
    let recId = r.id
    let colId = c.id

    # update with replace: old file removed after success
    sleep(2)
    r.addNewFiles("upload", @[UploadedFile(fieldName: "upload", filename: "new.png", content: "NEW")], "replace")
    let stored2 = r.getStrings("upload")[0]
    check stored2 != stored1
    saveRecord(app, r)
    check app.filesystem.exists(recordFileKey(r, stored2))
    check not app.filesystem.exists(recordFileKey(r, stored1))

    # reloaded record preserves file value
    let loaded = findRecordById(app, "posts", recId)
    check loaded != nil
    check loaded.getStrings("upload") == @[stored2]

    # delete removes the record directory (including files)
    let key2 = recordFileKey(loaded, stored2)
    check app.filesystem.exists(key2)
    deleteRecord(app, loaded)
    check not app.filesystem.exists(key2)
    check not app.filesystem.exists(colId & "/" & recId & "/" & stored2)
    check findRecordById(app, "posts", recId).isNil

  test "failed save cleans up newly uploaded files":
    let app = makeApp()
    defer: close(app.db)
    setupAuth(app)
    let c = app.collectionsById["users_col_id"]
    let f = FileField(id: "file_avatar", name: "avatar", maxSelect: 1)
    c.fields.add f
    discard app.db.exec("ALTER TABLE users ADD COLUMN avatar TEXT DEFAULT '' NOT NULL")

    let r1 = newRecord(c)
    r1.set("email", %"a@example.com")
    r1.set("name", %"A")
    r1.setPassword("password1")
    saveRecord(app, r1)

    let r2 = newRecord(c)
    r2.set("email", %"a@example.com") # duplicate unique email
    r2.set("name", %"B")
    r2.setPassword("password1")
    r2.addNewFiles("avatar", @[UploadedFile(fieldName: "avatar", filename: "pic.png", content: "IMG")])
    let stored = r2.getString("avatar")
    try:
      saveRecord(app, r2)
      check false
    except ValidationError as e:
      check e.errors["email"]["code"].getStr == "validation_not_unique"
    check not app.filesystem.exists(recordFileKey(r2, stored))
    check r2.isNew

suite "records: validateRecord and hooks":
  test "validateRecord collects all field errors":
    let app = makeApp()
    defer: close(app.db)
    setupPosts(app)
    let c = app.collectionsById["posts_col_id"]
    let r = newRecord(c)
    r.set("title", %"")
    r.set("tags", %*["zzz"])
    try:
      validateRecord(app, r)
      check false
    except ValidationError as e:
      check e.errors.hasKey("title")
      check e.errors["title"]["code"].getStr == "validation_required"
      check e.errors["tags"]["code"].getStr == "validation_invalid_value"

  test "validateRecord triggers onRecordValidate chain":
    let app = makeApp()
    defer: close(app.db)
    setupPosts(app)
    let c = app.collectionsById["posts_col_id"]
    var order: seq[string]
    discard app.onRecordValidate.bindFn(proc (e: RecordEvent) =
      order.add "hook"
      e.next())
    let r = newRecord(c)
    r.set("id", %"post00000000001")
    r.set("title", %"ok")
    validateRecord(app, r)
    check order == @["hook"]
    discard app.onRecordValidate.bindFn(proc (e: RecordEvent) =
      order.add "replace"
      e.record.set("title", %"changed"))
    validateRecord(app, r) # second hook stops the chain -> no validation runs
    check r.getString("title") == "changed"
    check order == @["hook", "hook", "replace"]

  test "create/update/delete hook firing order":
    let app = makeApp()
    defer: close(app.db)
    setupPosts(app)
    let c = app.collectionsById["posts_col_id"]
    var order: seq[string]
    discard app.onRecordCreate.bindFn(proc (e: RecordEvent) =
      order.add "create"
      e.next())
    discard app.onRecordValidate.bindFn(proc (e: RecordEvent) =
      order.add "validate"
      e.next())
    discard app.onRecordCreateExecute.bindFn(proc (e: RecordEvent) =
      order.add "createExecute"
      e.next())
    discard app.onRecordAfterCreateSuccess.bindFn(proc (e: RecordEvent) =
      order.add "afterCreateSuccess"
      e.next())
    discard app.onRecordUpdate.bindFn(proc (e: RecordEvent) =
      order.add "update"
      e.next())
    discard app.onRecordUpdateExecute.bindFn(proc (e: RecordEvent) =
      order.add "updateExecute"
      e.next())
    discard app.onRecordAfterUpdateSuccess.bindFn(proc (e: RecordEvent) =
      order.add "afterUpdateSuccess"
      e.next())
    discard app.onRecordDelete.bindFn(proc (e: RecordEvent) =
      order.add "delete"
      e.next())
    discard app.onRecordDeleteExecute.bindFn(proc (e: RecordEvent) =
      order.add "deleteExecute"
      e.next())
    discard app.onRecordAfterDeleteSuccess.bindFn(proc (e: RecordEvent) =
      order.add "afterDeleteSuccess"
      e.next())

    let r = newRecord(c)
    r.set("title", %"One")
    saveRecord(app, r)
    check order == @["create", "validate", "createExecute", "afterCreateSuccess"]
    check not r.isNew
    order.setLen(0)

    r.set("title", %"Two")
    saveRecord(app, r)
    check order == @["update", "validate", "updateExecute", "afterUpdateSuccess"]
    order.setLen(0)

    deleteRecord(app, r)
    check order == @["delete", "deleteExecute", "afterDeleteSuccess"]

  test "SaveNoValidate skips validation hooks":
    let app = makeApp()
    defer: close(app.db)
    setupPosts(app)
    let c = app.collectionsById["posts_col_id"]
    var validated = false
    discard app.onRecordValidate.bindFn(proc (e: RecordEvent) =
      validated = true
      e.next())
    let r = newRecord(c)
    r.set("title", %"") # would fail required
    saveRecord(app, r, validate = false)
    check not validated
    check findRecordById(app, "posts", r.id) != nil

  test "hook error triggers after*Error with error and create resets isNew":
    let app = makeApp()
    defer: close(app.db)
    setupPosts(app)
    let c = app.collectionsById["posts_col_id"]
    var gotError = false
    var toolError = false
    discard app.onRecordCreateExecute.bindFn(proc (e: RecordEvent) =
      if e.record.getString("title") == "boom":
        raise newException(ValueError, "boom error")
      e.next())
    discard app.onRecordAfterCreateError.bindFn(proc (e: RecordErrorEvent) =
      gotError = true
      check e.error != nil
      check e.error.msg == "boom error")
    discard app.onRecordUpdateExecute.bindFn(proc (e: RecordEvent) =
      raise newException(ValueError, "update boom"))
    discard app.onRecordAfterUpdateError.bindFn(proc (e: RecordErrorEvent) =
      toolError = true
      check e.error.msg == "update boom")

    let r = newRecord(c)
    r.set("title", %"boom")
    expect ValueError:
      saveRecord(app, r)
    check gotError
    check r.isNew
    check findRecordById(app, "posts", r.id).isNil

    let r2 = newRecord(c)
    r2.set("title", %"ok")
    saveRecord(app, r2)
    let loaded = findRecordById(app, "posts", r2.id)
    loaded.set("title", %"changed")
    expect ValueError:
      saveRecord(app, loaded)
    check toolError

  test "requestInfo is passed to hooks":
    let app = makeApp()
    defer: close(app.db)
    setupPosts(app)
    let c = app.collectionsById["posts_col_id"]
    var seen: RequestInfo
    discard app.onRecordCreate.bindFn(proc (e: RecordEvent) =
      seen = e.requestInfo
      e.next())
    let info = RequestInfo(httpMethod: "POST")
    let r = newRecord(c)
    r.set("title", %"x")
    saveRecord(app, r, requestInfo = info)
    check seen == info

suite "records: saveRecord CRUD / auth":
  test "create inserts row, generates id, timestamps and original snapshot":
    let app = makeApp()
    defer: close(app.db)
    setupPosts(app)
    let c = app.collectionsById["posts_col_id"]
    let r = newRecord(c)
    r.set("title", %"Hello")
    r.set("tags", %*["a", "b"])
    r.set("meta", %*{"x": [1, 2]})
    r.set("when", %"2024-01-02T03:04:05Z")
    saveRecord(app, r)
    check not r.isNew
    check r.id.len == 15
    check r.getString("created").len == 24
    check r.getString("updated").len == 24
    check r.original != nil
    check r.original["id"].getStr == r.id
    let loaded = findRecordById(app, "posts", r.id)
    check loaded != nil
    check loaded.getString("title") == "Hello"
    check loaded.getStrings("tags") == @["a", "b"]
    check loaded.get("meta")["x"][1].getInt == 2
    check loaded.getString("when") == "2024-01-02 03:04:05.000Z"

  test "update preserves created, refreshes updated and persists changes":
    let app = makeApp()
    defer: close(app.db)
    setupPosts(app)
    let c = app.collectionsById["posts_col_id"]
    let r = newRecord(c)
    r.set("title", %"One")
    saveRecord(app, r)
    let created = r.getString("created")
    let updated1 = r.getString("updated")
    sleep(5)
    r.set("title", %"Two")
    r.set("views+", %4)
    saveRecord(app, r)
    check r.getString("created") == created
    check r.getString("updated") >= updated1
    let loaded = findRecordById(app, "posts", r.id)
    check loaded.getString("title") == "Two"
    check loaded.getInt("views") == 4
    check loaded.getString("created") == created

  test "unique email violation on create and update becomes ValidationError":
    let app = makeApp()
    defer: close(app.db)
    setupAuth(app)
    let c = app.collectionsById["users_col_id"]
    let r1 = newRecord(c)
    r1.set("email", %"one@example.com")
    r1.set("name", %"One")
    r1.setPassword("password1")
    saveRecord(app, r1)

    let r2 = newRecord(c)
    r2.set("email", %"one@example.com")
    r2.set("name", %"Two")
    r2.setPassword("password1")
    let res = captureValidationError(app, r2)
    check res.ok
    check res.errors["email"]["code"].getStr == "validation_not_unique"
    check res.errors["email"]["message"].getStr == "Value must be unique."

    let r3 = newRecord(c)
    r3.set("email", %"three@example.com")
    r3.set("name", %"Three")
    r3.setPassword("password1")
    saveRecord(app, r3)
    let loaded = findRecordById(app, "users", r3.id)
    loaded.set("email", %"one@example.com")
    let res2 = captureValidationError(app, loaded)
    check res2.ok
    check res2.errors["email"]["code"].getStr == "validation_not_unique"

  test "auth create/update tokenKey and password behavior":
    let app = makeApp()
    defer: close(app.db)
    setupAuth(app)
    let c = app.collectionsById["users_col_id"]
    let r = newRecord(c)
    r.set("email", %"Alice@Example.com")
    r.set("name", %"Alice")
    r.setPassword("secret123")
    saveRecord(app, r)
    check r.tokenKey().len == 50
    check not r.passwordChanged
    check r.plainPassword == ""
    check r.validatePassword("secret123")
    check r.getString("password") != "secret123"
    check r.email() == "Alice@Example.com"
    let token1 = r.tokenKey()

    # other field update keeps tokenKey
    r.set("name", %"Alice2")
    saveRecord(app, r)
    check r.tokenKey() == token1

    # password change refreshes tokenKey
    r.set("password", %"newsecret1")
    check r.passwordChanged
    saveRecord(app, r)
    check r.tokenKey() != token1
    check r.validatePassword("newsecret1")
    let token2 = r.tokenKey()

    # email change refreshes tokenKey
    r.set("email", %"bob@example.com")
    saveRecord(app, r)
    check r.tokenKey() != token2
    check r.tokenKey().len == 50
    check r.email() == "bob@example.com"

    # explicit tokenKey change is preserved (not auto refreshed)
    r.set("tokenKey", %"myexplicit012345678901234567890123456789012345")
    r.set("email", %"bob2@example.com")
    saveRecord(app, r)
    check r.tokenKey() == "myexplicit012345678901234567890123456789012345"

  test "auth password validation and cross-collection id uniqueness":
    let app = makeApp()
    defer: close(app.db)
    setupAuth(app)
    let c2 = makeAuthCollection("admins_col_id", "admins")
    registerCollection(app, c2, authSql("admins"))

    let c = app.collectionsById["users_col_id"]
    let r = newRecord(c)
    r.set("email", %"u@example.com")
    r.set("id", %"dupid0000000001")
    r.setPassword("short")
    try:
      saveRecord(app, r)
      check false
    except ValidationError as e:
      check e.errors["password"]["code"].getStr == "validation_min_text_constraint"

    r.setPassword("longenough1")
    saveRecord(app, r)
    check findRecordById(app, "users", "dupid0000000001") != nil

    let a = newRecord(c2)
    a.set("email", %"a@example.com")
    a.set("id", %"dupid0000000001")
    a.setPassword("longenough1")
    try:
      saveRecord(app, a)
      check false
    except ValidationError as e:
      check e.errors["id"]["code"].getStr == "validation_invalid_auth_id"
      check e.errors["id"]["message"].getStr == "Invalid or duplicated auth record id."

  test "primary key change rejected on update":
    let app = makeApp()
    defer: close(app.db)
    setupPosts(app)
    let c = app.collectionsById["posts_col_id"]
    let r = newRecord(c)
    r.set("id", %"post00000000001")
    r.set("title", %"x")
    saveRecord(app, r)
    let loaded = findRecordById(app, "posts", "post00000000001")
    loaded.set("id", %"post00000000002")
    try:
      saveRecord(app, loaded)
      check false
    except ValidationError as e:
      check e.errors["id"]["code"].getStr == "validation_pk_change"

    let loaded2 = findRecordById(app, "posts", "post00000000001")
    loaded2.set("id", %"post00000000002")
    expect ValueError:
      saveRecord(app, loaded2, validate = false)

suite "records: delete, cascade and truncate":
  test "delete hook counts and not found":
    let app = makeApp()
    defer: close(app.db)
    setupPosts(app)
    let c = app.collectionsById["posts_col_id"]
    var counts = {"del": 0, "exec": 0, "after": 0}.toTable
    discard app.onRecordDelete.bindFn(proc (e: RecordEvent) =
      counts["del"] += 1
      e.next())
    discard app.onRecordDeleteExecute.bindFn(proc (e: RecordEvent) =
      counts["exec"] += 1
      e.next())
    discard app.onRecordAfterDeleteSuccess.bindFn(proc (e: RecordEvent) =
      counts["after"] += 1
      e.next())
    let r = newRecord(c)
    r.set("title", %"x")
    saveRecord(app, r)
    check findRecordById(app, "posts", r.id) != nil
    deleteRecord(app, r)
    check counts["del"] == 1 and counts["exec"] == 1 and counts["after"] == 1
    check findRecordById(app, "posts", r.id).isNil

    # deleting a new record is an error and fires afterDeleteError
    var errored = false
    discard app.onRecordAfterDeleteError.bindFn(proc (e: RecordErrorEvent) =
      errored = true)
    let rNew = newRecord(c)
    expect ValueError:
      deleteRecord(app, rNew)
    check errored

  test "view records cannot be deleted":
    let app = makeApp()
    defer: close(app.db)
    let c = Collection(id: "view_col_id", name: "v", kind: CollectionTypeView, fields: @[Field(newTextFieldId())])
    registerCollection(app, c, "CREATE VIEW v AS SELECT 'x' AS id")
    let r = Record(collection: c, data: %*{"id": "x"}, isNew: false)
    try:
      deleteRecord(app, r)
      check false
    except ValueError as e:
      check e.msg == "view records cannot be deleted"

  test "non-cascade single relation removes reference and updates record":
    let app = makeApp()
    defer: close(app.db)
    setupPosts(app)
    let target = makeSimpleCollection("target_col_id", "targets")
    registerCollection(app, target, """CREATE TABLE "targets" ("id" TEXT PRIMARY KEY, "title" TEXT DEFAULT '' NOT NULL);""")
    let rc = makeSimpleCollection("refs_col_id", "refs")
    rc.fields.add RelationField(id: "rel_target", name: "target", collectionId: "target_col_id",
                                cascadeDelete: false, maxSelect: 1)
    registerCollection(app, rc, """CREATE TABLE "refs" ("id" TEXT PRIMARY KEY, "title" TEXT DEFAULT '' NOT NULL, "target" TEXT DEFAULT '' NOT NULL);""")

    let t = newRecord(target)
    t.set("title", %"T")
    saveRecord(app, t)
    let refRec = newRecord(rc)
    refRec.set("title", %"R")
    refRec.set("target", %t.id)
    saveRecord(app, refRec)
    var updateHooks = 0
    discard app.onRecordUpdate.bindFn(proc (e: RecordEvent) =
      updateHooks += 1
      e.next())
    deleteRecord(app, t)
    check findRecordById(app, "targets", t.id).isNil
    let loadedRef = findRecordById(app, "refs", refRec.id)
    check loadedRef != nil
    check loadedRef.getString("target") == ""
    check updateHooks == 1

  test "non-cascade multiple relation removes only deleted id":
    let app = makeApp()
    defer: close(app.db)
    let target = makeSimpleCollection("target_col_id", "targets")
    registerCollection(app, target, """CREATE TABLE "targets" ("id" TEXT PRIMARY KEY, "title" TEXT DEFAULT '' NOT NULL);""")
    let rc = makeSimpleCollection("refs_col_id", "refs")
    rc.fields.add RelationField(id: "rel_targets", name: "targets", collectionId: "target_col_id",
                                cascadeDelete: false, maxSelect: 3)
    registerCollection(app, rc, """CREATE TABLE "refs" ("id" TEXT PRIMARY KEY, "title" TEXT DEFAULT '' NOT NULL, "targets" JSON DEFAULT '[]' NOT NULL);""")

    let t1 = newRecord(target); t1.set("title", %"T1"); saveRecord(app, t1)
    let t2 = newRecord(target); t2.set("title", %"T2"); saveRecord(app, t2)
    let refRec = newRecord(rc)
    refRec.set("targets", %*[t1.id, t2.id])
    saveRecord(app, refRec)
    deleteRecord(app, t1)
    let loadedRef = findRecordById(app, "refs", refRec.id)
    check loadedRef.getStrings("targets") == @[t2.id]

  test "cascadeDelete deletes referencing records recursively":
    let app = makeApp()
    defer: close(app.db)
    let target = makeSimpleCollection("target_col_id", "targets")
    registerCollection(app, target, """CREATE TABLE "targets" ("id" TEXT PRIMARY KEY, "title" TEXT DEFAULT '' NOT NULL);""")
    let mid = makeSimpleCollection("mids_col_id", "mids")
    mid.fields.add RelationField(id: "rel_target", name: "target", collectionId: "target_col_id",
                                 cascadeDelete: true, maxSelect: 1)
    registerCollection(app, mid, """CREATE TABLE "mids" ("id" TEXT PRIMARY KEY, "title" TEXT DEFAULT '' NOT NULL, "target" TEXT DEFAULT '' NOT NULL);""")
    let leaf = makeSimpleCollection("leaves_col_id", "leaves")
    leaf.fields.add RelationField(id: "rel_mid", name: "mid", collectionId: "mids_col_id",
                                  cascadeDelete: true, maxSelect: 1)
    registerCollection(app, leaf, """CREATE TABLE "leaves" ("id" TEXT PRIMARY KEY, "title" TEXT DEFAULT '' NOT NULL, "mid" TEXT DEFAULT '' NOT NULL);""")

    let t = newRecord(target); t.set("title", %"T"); saveRecord(app, t)
    let m = newRecord(mid); m.set("title", %"M"); m.set("target", %t.id); saveRecord(app, m)
    let l = newRecord(leaf); l.set("title", %"L"); l.set("mid", %m.id); saveRecord(app, l)
    var deleted: seq[string]
    discard app.onRecordAfterDeleteSuccess.bindFn(proc (e: RecordEvent) =
      deleted.add e.record.collection.name & ":" & e.record.id
      e.next())
    deleteRecord(app, t)
    check findRecordById(app, "targets", t.id).isNil
    check findRecordById(app, "mids", m.id).isNil
    check findRecordById(app, "leaves", l.id).isNil
    check deleted.len == 3
    check deleted[0].startsWith("leaves:") # sorted cascade order: leaves before mids
    check deleted[2].startsWith("targets:")

  test "cascadeDelete multiple deletes only when no other references remain":
    let app = makeApp()
    defer: close(app.db)
    let target = makeSimpleCollection("target_col_id", "targets")
    registerCollection(app, target, """CREATE TABLE "targets" ("id" TEXT PRIMARY KEY, "title" TEXT DEFAULT '' NOT NULL);""")
    let rc = makeSimpleCollection("refs_col_id", "refs")
    rc.fields.add RelationField(id: "rel_targets", name: "targets", collectionId: "target_col_id",
                                cascadeDelete: true, maxSelect: 3)
    registerCollection(app, rc, """CREATE TABLE "refs" ("id" TEXT PRIMARY KEY, "title" TEXT DEFAULT '' NOT NULL, "targets" JSON DEFAULT '[]' NOT NULL);""")
    let t1 = newRecord(target); t1.set("title", %"T1"); saveRecord(app, t1)
    let t2 = newRecord(target); t2.set("title", %"T2"); saveRecord(app, t2)
    let refRec = newRecord(rc)
    refRec.set("targets", %*[t1.id, t2.id])
    saveRecord(app, refRec)
    deleteRecord(app, t1)
    let loadedRef = findRecordById(app, "refs", refRec.id)
    check loadedRef != nil
    check loadedRef.getStrings("targets") == @[t2.id]
    deleteRecord(app, t2)
    check findRecordById(app, "refs", refRec.id).isNil

  test "required non-cascade relation blocks delete and rolls back":
    let app = makeApp()
    defer: close(app.db)
    let target = makeSimpleCollection("target_col_id", "targets")
    registerCollection(app, target, """CREATE TABLE "targets" ("id" TEXT PRIMARY KEY, "title" TEXT DEFAULT '' NOT NULL);""")
    let rc = makeSimpleCollection("refs_col_id", "refs")
    rc.fields.add RelationField(id: "rel_target", name: "target", collectionId: "target_col_id",
                                cascadeDelete: false, required: true, maxSelect: 1)
    registerCollection(app, rc, """CREATE TABLE "refs" ("id" TEXT PRIMARY KEY, "title" TEXT DEFAULT '' NOT NULL, "target" TEXT DEFAULT '' NOT NULL);""")
    let t = newRecord(target); t.set("title", %"T"); saveRecord(app, t)
    let refRec = newRecord(rc); refRec.set("target", %t.id); saveRecord(app, refRec)
    try:
      deleteRecord(app, t)
      check false
    except ValueError as e:
      check e.msg == "the record cannot be deleted because it is part of a required reference in record " &
                      refRec.id & " (refs collection)"
    check findRecordById(app, "targets", t.id) != nil
    let loadedRef = findRecordById(app, "refs", refRec.id)
    check loadedRef.getString("target") == t.id

  test "truncateCollection deletes via deleteRecord and rejects views":
    let app = makeApp()
    defer: close(app.db)
    setupPosts(app)
    let c = app.collectionsById["posts_col_id"]
    for i in 0..2:
      let r = newRecord(c)
      r.set("title", %("Post " & $i))
      saveRecord(app, r)
    var deleteHooks = 0
    discard app.onRecordDelete.bindFn(proc (e: RecordEvent) =
      deleteHooks += 1
      e.next())
    check countRecords(app, c) == 3
    truncateCollection(app, c)
    check countRecords(app, c) == 0
    check deleteHooks == 3

    let vc = Collection(id: "view_col_id", name: "v", kind: CollectionTypeView, fields: @[Field(newTextFieldId())])
    registerCollection(app, vc, "CREATE VIEW v AS SELECT 'x' AS id")
    try:
      truncateCollection(app, vc)
      check false
    except ValidationError:
      discard

suite "records: finders and count":
  test "findRecordById, findRecordsByIds ordering, missing returns nil":
    let app = makeApp()
    defer: close(app.db)
    setupPosts(app)
    let c = app.collectionsById["posts_col_id"]
    let ids = @["post00000000001", "post00000000002", "post00000000003"]
    for i, id in ids:
      let r = newRecord(c)
      r.set("id", %id)
      r.set("title", %("T" & $i))
      saveRecord(app, r)
    check findRecordById(app, "posts", ids[1]).getString("title") == "T1"
    check findRecordById(app, "posts_col_id", ids[2]).getString("title") == "T2"
    check findRecordById(app, "posts", "missing").isNil
    check findRecordById(app, "nope", ids[0]).isNil

    let found = findRecordsByIds(app, "posts", @["post00000000003", "nope", "post00000000001"])
    check found.len == 2
    check found[0].id == "post00000000003"
    check found[1].id == "post00000000001"
    check findRecordsByIds(app, "posts", @[]).len == 0
    check findRecordsByIds(app, "nope", ids).len == 0

  test "findFirstRecordByData and findAuthRecordByEmail":
    let app = makeApp()
    defer: close(app.db)
    setupPosts(app)
    setupAuth(app)
    let c = app.collectionsById["posts_col_id"]
    let r = newRecord(c)
    r.set("title", %"FindMe")
    r.set("views", %42)
    r.set("published", %true)
    saveRecord(app, r)
    check findFirstRecordByData(app, "posts", "title", %"FindMe").id == r.id
    check findFirstRecordByData(app, "posts", "views", %42).id == r.id
    check findFirstRecordByData(app, "posts", "published", %true).id == r.id
    check findFirstRecordByData(app, "posts", "title", %"No").isNil
    check findFirstRecordByData(app, "posts", "unknown", %"x").isNil

    let ac = app.collectionsById["users_col_id"]
    let u = newRecord(ac)
    u.set("email", %"MixedCase@Example.com")
    u.set("name", %"U")
    u.setPassword("password1")
    saveRecord(app, u)
    check findAuthRecordByEmail(app, "users", "mixedcase@example.com").id == u.id
    check findAuthRecordByEmail(app, "users_col_id", "MIXEDCASE@EXAMPLE.COM").id == u.id
    check findAuthRecordByEmail(app, "users", "none@example.com").isNil
    check findAuthRecordByEmail(app, "posts", "mixedcase@example.com").isNil

  test "countRecords with whereSql and params":
    let app = makeApp()
    defer: close(app.db)
    setupPosts(app)
    let c = app.collectionsById["posts_col_id"]
    for i in 0..4:
      let r = newRecord(c)
      r.set("title", %("T" & $i))
      r.set("views", %i)
      saveRecord(app, r)
    check countRecords(app, c) == 5
    check countRecords(app, c, "\"views\" >= 2") == 3
    check countRecords(app, c, "\"title\" = :t", @[("t", dbValue("T3"))]) == 1
    check countRecords(app, c, "WHERE \"views\" < 2") == 2

suite "records: deferred hooks in transactions":
  # PocketBase defers OnRecordAfterCreate/Update/DeleteSuccess (and fires the
  # After*Error variants instead on rollback) until the OUTERMOST transaction
  # completes (see core/db_tx.go TxInfo.OnComplete).
  type LogSeq = ref seq[string]

  proc hookLog(app: App, log: LogSeq) =
    discard app.onRecordAfterCreateSuccess.bindFn(proc (e: RecordEvent) =
      log[].add "createSuccess:" & e.record.getString("title")
      e.next())
    discard app.onRecordAfterCreateError.bindFn(proc (e: RecordErrorEvent) =
      log[].add "createError:" & e.record.getString("title")
      e.next())
    discard app.onRecordAfterUpdateSuccess.bindFn(proc (e: RecordEvent) =
      log[].add "updateSuccess:" & e.record.getString("title")
      e.next())
    discard app.onRecordAfterUpdateError.bindFn(proc (e: RecordErrorEvent) =
      log[].add "updateError:" & e.record.getString("title")
      e.next())
    discard app.onRecordAfterDeleteSuccess.bindFn(proc (e: RecordEvent) =
      log[].add "deleteSuccess:" & e.record.getString("title")
      e.next())
    discard app.onRecordAfterDeleteError.bindFn(proc (e: RecordErrorEvent) =
      log[].add "deleteError:" & e.record.getString("title")
      e.next())

  test "save outside a transaction fires after-success immediately":
    let app = makeApp()
    defer: close(app.db)
    setupPosts(app)
    let c = app.collectionsById["posts_col_id"]
    let log = new(seq[string])
    hookLog(app, log)
    let r = newRecord(c)
    r.set("title", %"solo")
    saveRecord(app, r)
    check log[] == @["createSuccess:solo"]
    check not app.db.inTransaction

  test "saves inside a transaction defer after-success hooks until commit":
    let app = makeApp()
    defer: close(app.db)
    setupPosts(app)
    let c = app.collectionsById["posts_col_id"]
    let log = new(seq[string])
    hookLog(app, log)
    var ids: seq[string]
    app.db.transaction(proc () =
      for i in 1..3:
        let r = newRecord(c)
        r.set("title", %("tx" & $i))
        saveRecord(app, r)
        ids.add r.id
      # nothing fired yet
      check log[].len == 0
      # records are visible inside the tx
      check countRecords(app, c) == 3
    )
    # hooks fired after the COMMIT, in save order
    check log[] == @["createSuccess:tx1", "createSuccess:tx2", "createSuccess:tx3"]
    check not app.db.inTransaction
    check findRecordById(app, "posts", ids[0]) != nil

  test "outer rollback fires after-error hooks instead and skips file deletion":
    let app = makeApp()
    defer: close(app.db)
    registerCollection(app, makePostsCollection(), PostsSql)
    let c = app.collectionsById["posts_col_id"]
    c.fields.add FileField(id: "file_upload", name: "upload", maxSelect: 1)
    discard app.db.exec("ALTER TABLE posts ADD COLUMN upload TEXT DEFAULT '' NOT NULL")
    let log = new(seq[string])
    hookLog(app, log)

    proc fileKey(colId, recId, name: string): string =
      colId & "/" & recId & "/" & name

    # a committed record with an old file, updated (replacing the file)
    # inside a transaction that rolls back: the old file must survive
    let kept = newRecord(c)
    kept.set("title", %"kept")
    kept.addNewFiles("upload", @[UploadedFile(fieldName: "upload",
      filename: "old.png", content: "OLD")])
    saveRecord(app, kept)
    let keptId = kept.id
    let oldFile = kept.getStrings("upload")[0]
    let oldKey = fileKey(c.id, keptId, oldFile)
    check app.filesystem.exists(oldKey)
    log[].setLen(0)

    var newFileKey = ""
    var doomedId = ""
    var doomedFileKey = ""
    try:
      app.db.transaction(proc () =
        # replace the committed file (old file deletion is deferred)
        kept.addNewFiles("upload", @[UploadedFile(fieldName: "upload",
          filename: "new.png", content: "NEW")], "replace")
        saveRecord(app, kept)
        let newFile = kept.getStrings("upload")[0]
        newFileKey = fileKey(c.id, keptId, newFile)
        check app.filesystem.exists(newFileKey)
        check app.filesystem.exists(oldKey)

        # a record created inside the doomed transaction with an upload
        let doomed = newRecord(c)
        doomed.set("title", %"doomed")
        doomed.addNewFiles("upload", @[UploadedFile(fieldName: "upload",
          filename: "doomed.png", content: "DOOMED")])
        saveRecord(app, doomed)
        doomedId = doomed.id
        doomedFileKey = fileKey(c.id, doomedId, doomed.getStrings("upload")[0])
        check app.filesystem.exists(doomedFileKey)

        # nothing fired yet
        check log[].len == 0
        raise newException(ValueError, "rollback please")
      )
    except ValueError:
      discard

    # after-success hooks turned into after-error ones (in save order)
    check log[] == @["updateError:kept", "createError:doomed"]
    # the update was rolled back: the old file is untouched, the new
    # upload was cleaned up
    check findRecordById(app, "posts", keptId).getStrings("upload") == @[oldFile]
    check app.filesystem.exists(oldKey)
    check not app.filesystem.exists(newFileKey)
    # the rolled back create lost both its row and its upload
    check findRecordById(app, "posts", doomedId).isNil
    check not app.filesystem.exists(doomedFileKey)


  test "delete inside a transaction defers file cleanup and hooks until commit":
    let app = makeApp()
    defer: close(app.db)
    registerCollection(app, makePostsCollection(), PostsSql)
    let c = app.collectionsById["posts_col_id"]
    c.fields.add FileField(id: "file_upload", name: "upload", maxSelect: 1)
    discard app.db.exec("ALTER TABLE posts ADD COLUMN upload TEXT DEFAULT '' NOT NULL")
    let log = new(seq[string])
    hookLog(app, log)

    let r = newRecord(c)
    r.set("title", %"todelete")
    r.addNewFiles("upload", @[UploadedFile(fieldName: "upload",
      filename: "f.png", content: "F")])
    saveRecord(app, r)
    let key = recordFileKey(r, r.getStrings("upload")[0])
    let rid = r.id
    log[].setLen(0)

    var sawDeletedInsideTx = false
    app.db.transaction(proc () =
      deleteRecord(app, r)
      sawDeletedInsideTx = true
      # record gone from the db, but files + hooks are still pending
      check findRecordById(app, "posts", rid).isNil
      check log[].len == 0
      check app.filesystem.exists(key)
    )
    check sawDeletedInsideTx
    check log[] == @["deleteSuccess:todelete"]
    check not app.filesystem.exists(key)

    # rollback keeps the record and its files
    let r2 = newRecord(c)
    r2.set("title", %"rollbackme")
    r2.addNewFiles("upload", @[UploadedFile(fieldName: "upload",
      filename: "g.png", content: "G")])
    saveRecord(app, r2)
    let key2 = recordFileKey(r2, r2.getStrings("upload")[0])
    let rid2 = r2.id
    log[].setLen(0)
    try:
      app.db.transaction(proc () =
        deleteRecord(app, r2)
        raise newException(ValueError, "nope")
      )
    except ValueError:
      discard
    check log[] == @["deleteError:rollbackme"]
    check findRecordById(app, "posts", rid2) != nil
    check app.filesystem.exists(key2)

  test "nested savepoint rollback fails only the inner save's hooks":
    let app = makeApp()
    defer: close(app.db)
    setupPosts(app)
    let c = app.collectionsById["posts_col_id"]
    let log = new(seq[string])
    hookLog(app, log)

    var outerId = ""
    app.db.transaction(proc () =
      # outer save: should succeed when the outer tx commits
      let outer = newRecord(c)
      outer.set("title", %"outer")
      saveRecord(app, outer)
      outerId = outer.id

      # inner save inside a savepoint that gets rolled back
      var innerDropped = false
      try:
        app.db.transaction(proc () =
          let inner = newRecord(c)
          inner.set("title", %"inner")
          saveRecord(app, inner)
          raise newException(ValueError, "inner boom")
        )
      except ValueError:
        innerDropped = true
      check innerDropped
      # the inner save rolled back -> its error hook fired, the outer's
      # success hook is still pending
      check log[] == @["createError:inner"]
      check findRecordById(app, "posts", outerId) != nil
    )
    check log[] == @["createError:inner", "createSuccess:outer"]
    check findRecordById(app, "posts", outerId) != nil
