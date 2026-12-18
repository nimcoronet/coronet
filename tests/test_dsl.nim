import std/[unittest, os, json, options, strutils, osproc]
import nimbase, nimbase/dsl
import nimbase/apis/base

## A collection created by a normal user migration registered before the DSL
## declarations. Its name sorts before `0000000000_dsl_...`, so it exists when
## the DSL collections that reference it as a string target are created.
registerMigration("0000000000_aaa_teams", proc (app: App) =
  let c = newCollection(CollectionTypeBase, "teams")
  c.addField(TextField(name: "name", required: true))
  app.saveCollection(c)
)

# First DSL declaration (order 001) so the migration-name probe can compare
# its exact migration file name against a separately compiled variant.
collection migration_probe, base:
  title: text
  views: number(min = 0)

collection authors, base:
  name: text(required = true, max = 100)

collection posts, base:
  title: text(required = true, max = 200, min = 2, help = "Post title")
  subtitle: text(hidden = true, presentable = true)
  contactEmail: email(required = true, exceptDomains = ["blocked.example"])
  homepage: url(onlyDomains = ["example.com"])
  body: editor(maxSize = 5000, convertURLs = true)
  views: number(min = 0, max = 1000000, onlyInt = true)
  score: number(min = -5.5, max = 10.25)
  published: bool
  due: date(min = "2024-01-01 00:00:00.000Z", max = "2030-01-01 00:00:00.000Z")
  stamped: autodate(onCreate = true, onUpdate = true)
  status: select(["draft", "published", "archived"], maxSelect = 1, required = true)
  tags: select(["news", "tech", "life"], maxSelect = 2)
  owner: relation(users, maxSelect = 1)
  author: relation(authors, maxSelect = 1)
  reviewers: relation(users, maxSelect = 3)
  parent: relation(posts, maxSelect = 1)
  team: relation("teams", maxSelect = 1)
  cover: file(maxSelect = 1, maxSize = 1024,
              mimeTypes = ["text/plain", "image/png"], thumbs = ["100x100"],
              protected = true)
  attachments: file(maxSelect = 3, mimeTypes = ["text/plain"])
  meta: json(maxSize = 2048)
  secret: password(min = 4, max = 71, cost = 4, pattern = "^[a-z0-9]+$")
  location: geoPoint
  listRule = "@request.auth.id != '' || status = 'published'"
  viewRule = ""
  createRule = nil
  updateRule = nil
  deleteRule = nil
  indexes = ["CREATE INDEX `idx_posts_status` ON `posts` (`status`)"]

collection members, auth:
  displayName: text(max = 100)

collection validation_things, base:
  title: text(required = true, max = 5)
  category: select(["alpha", "beta"], maxSelect = 1, required = true)

collection extendable, base:
  title: text(required = true, max = 50)
  count: number(min = 0)

collection ui_catalog, base:
  title: text(required = true, max = 120, min = 2, pattern = "^[a-z]+$",
              help = "Name", presentable = true)
  emailAddr: email(onlyDomains = ["example.com"])
  link: url(exceptDomains = ["bad.com"], hidden = true)
  rich: editor(maxSize = 4096, convertURLs = true)
  amount: number(min = 1.5, max = 99.5, onlyInt = false, required = true)
  active: bool
  whenAt: date(min = "2024-01-01 00:00:00.000Z", max = "")
  status: select(["draft", "live"], maxSelect = 1)
  tags: select(["news", "tech", "life"], maxSelect = 2)
  owner: relation(users, maxSelect = 1)
  author: relation(authors, maxSelect = 1, cascadeDelete = true)
  reviewers: relation(users, maxSelect = 3, minSelect = 1)
  cover: file(maxSelect = 1, maxSize = 2048, mimeTypes = ["text/plain"],
              thumbs = ["50x50"])
  gallery: file(maxSelect = 2, protected = true)
  payload: json(maxSize = 1024)
  pin: password(min = 4, max = 32, cost = 4, pattern = "^[0-9]+$")
  spot: geoPoint(required = false)
  listRule = "status = 'live'"
  viewRule = ""
  createRule = nil
  updateRule = "id != ''"
  deleteRule = nil

# ---------------------------------------------------------------------------
# Helpers

proc makeUser(app: App, email: string, password = "secret123"): Record =
  let c = app.findCollection("users")
  let r = newRecord(c)
  r.set("email", %email)
  r.setPassword(password)
  saveRecord(app, r)
  r

proc makeTeam(app: App, name: string): Record =
  let c = app.findCollection("teams")
  let r = newRecord(c)
  r.set("name", %name)
  saveRecord(app, r)
  r

proc storedPath(c: Collection, recId, filename: string): string =
  c.id & "/" & recId & "/" & filename

proc migrationNameFor(coll: string): string =
  for m in registeredMigrations():
    if ("_" & coll & "_") in m.file and m.file.startsWith("0000000000_dsl_"):
      return m.file

proc withoutLifecycle(n: JsonNode): JsonNode =
  result = n.copy
  for key in ["id", "name", "created", "updated"]:
    result.delete(key)

proc uiFieldDraft(kind, name: string, overrides: JsonNode = nil): JsonNode =
  ## Mirrors ui/src/pages/collections/editor/utils.js createFieldDraft +
  ## FIELD_DEFAULTS (before the __key UI-only key is stripped on save).
  result = newJObject()
  result["id"] = %""
  result["name"] = %name
  result["type"] = %kind
  result["system"] = %false
  result["hidden"] = %false
  result["presentable"] = %false
  if kind != "autodate":
    result["required"] = %false
    result["help"] = %""
  case kind
  of "text":
    result["min"] = %0
    result["max"] = %0
    result["pattern"] = %""
    result["autogeneratePattern"] = %""
    result["primaryKey"] = %false
  of "editor":
    result["maxSize"] = %0
    result["convertURLs"] = %false
  of "number":
    result["min"] = newJNull()
    result["max"] = newJNull()
    result["onlyInt"] = %false
  of "bool":
    discard
  of "email", "url":
    result["exceptDomains"] = newJArray()
    result["onlyDomains"] = newJArray()
  of "date":
    result["min"] = %""
    result["max"] = %""
  of "autodate":
    result["onCreate"] = %true
    result["onUpdate"] = %false
  of "file":
    result["maxSelect"] = %1
    result["maxSize"] = %0
    result["mimeTypes"] = newJArray()
    result["thumbs"] = newJArray()
    result["protected"] = %false
  of "relation":
    result["collectionId"] = %""
    result["cascadeDelete"] = %false
    result["minSelect"] = %0
    result["maxSelect"] = %1
  of "select":
    result["values"] = newJArray()
    result["maxSelect"] = %1
  of "json":
    result["maxSize"] = %0
  of "geoPoint":
    discard
  of "password":
    result["min"] = %0
    result["max"] = %0
    result["cost"] = %0
    result["pattern"] = %""
  else:
    discard
  if not overrides.isNil:
    for k, v in overrides.pairs:
      result[k] = v.copy

proc uiAutodateDraft(name: string, onUpdate: bool): JsonNode =
  ## Mirrors createdField() / updatedField() in editor/utils.js.
  %*{"hidden": false, "id": "", "name": name, "onCreate": true,
     "onUpdate": onUpdate, "presentable": false, "system": false,
     "type": "autodate"}

# ---------------------------------------------------------------------------
# Round trips, field semantics and generated API

suite "dsl round trips":
  const dir = "tmp/test_dsl_roundtrip"
  var app: App

  setup:
    removeDir(dir)
    app = newApp(AppConfig(dataDir: dir))
    app.bootstrap()

  teardown:
    app.close()
    removeDir(dir)

  test "round-trips every field kind and options":
    let user = makeUser(app, "owner@example.com")
    let team = makeTeam(app, "Core")
    var author = Author(name: "Ada")
    app.save(author)
    check author.id.len > 0

    let due = parsePbDate("2025-06-01 12:30:00.000Z")
    var p = Post(
      title: "Hello",
      subtitle: "secret subtitle",
      contactEmail: "alice@example.com",
      homepage: "https://example.com/about",
      body: "<p>Body</p>",
      views: 42,
      score: 3.5,
      published: true,
      due: due,
      stamped: parsePbDate("2000-01-01 00:00:00.000Z"),
      status: "draft",
      tags: @["news", "tech"],
      owner: user.id,
      author: author.id,
      reviewers: @[user.id],
      team: team.id,
      meta: %*{"nested": [1, "two"]},
      secret: "first1234",
      location: GeoPoint(lon: 12.5, lat: -45.25)
    )
    app.save(p)
    check p.id.len > 0
    check p.created.isSet
    check p.updated.isSet
    check p.stamped.isSet
    # autodate is read-only: the value set above is ignored
    check $p.stamped != "2000-01-01 00:00:00.000Z"

    let opt = app.findPost(p.id)
    check opt.isSome
    let got = opt.get()
    check got.id == p.id
    check got.title == "Hello"
    check got.subtitle == "secret subtitle"
    check got.contactEmail == "alice@example.com"
    check got.homepage == "https://example.com/about"
    check got.body == "<p>Body</p>"
    check got.views == 42.0
    check got.score == 3.5
    check got.published == true
    check $got.due == $due
    check got.status == "draft"
    check got.tags == @["news", "tech"]
    check got.owner == user.id
    check got.author == author.id
    check got.reviewers == @[user.id]
    check got.team == team.id
    check got.meta == %*{"nested": [1, "two"]}
    check got.location.lon == 12.5
    check got.location.lat == -45.25
    check got.created.isSet and got.updated.isSet
    let raw = app.findRecordById("posts", p.id)
    check raw.validatePassword("first1234")
    check not raw.validatePassword("wrong1234")

    # self-relation
    var child = Post(title: "Child", contactEmail: "child@example.com",
                     status: "draft", parent: p.id, tags: @[], reviewers: @[],
                     attachments: @[])
    app.save(child)
    check child.parent == p.id
    check app.findPost(child.id).get().parent == p.id

  test "password is write-only and empty means unchanged":
    var p = Post(title: "Secret", contactEmail: "s@example.com",
                 status: "draft", tags: @[], reviewers: @[], attachments: @[],
                 secret: "first1234")
    app.save(p)
    let rec1 = app.findRecordById("posts", p.id)
    check rec1.validatePassword("first1234")
    check not rec1.validatePassword("wrong")
    let hash1 = rec1.getString("secret")
    # write-only: never read back (neither the plain value nor the hash)
    check p.secret == ""
    check app.findPost(p.id).get().secret == ""

    var loaded = app.findPost(p.id).get()
    loaded.secret = ""            # empty = unchanged
    loaded.title = "Secret updated"
    app.save(loaded)
    let rec2 = app.findRecordById("posts", p.id)
    check rec2.getString("secret") == hash1
    check rec2.validatePassword("first1234")
    check rec2.getString("title") == "Secret updated"

    loaded.secret = "second1234"
    app.save(loaded)
    let rec3 = app.findRecordById("posts", p.id)
    check not rec3.validatePassword("first1234")
    check rec3.validatePassword("second1234")

  test "single and multi file uploads and removals":
    var p = Post(title: "Files", contactEmail: "files@example.com",
                 status: "draft", tags: @[], reviewers: @[], attachments: @[])
    app.save(p, uploads = {
      "cover": @[UploadedFile(fieldName: "cover", filename: "cover.txt",
                              contentType: "text/plain", content: "cover bytes")],
      "attachments": @[
        UploadedFile(fieldName: "attachments", filename: "one.txt",
                     contentType: "text/plain", content: "one"),
        UploadedFile(fieldName: "attachments", filename: "two.txt",
                     contentType: "text/plain", content: "two")
      ]
    })
    check p.cover.len > 0
    check p.attachments.len == 2
    let c = app.findCollection("posts")
    check app.filesystem.exists(storedPath(c, p.id, p.cover))
    check app.filesystem.read(storedPath(c, p.id, p.cover)) == "cover bytes"

    let gone = p.attachments[0]
    let kept = p.attachments[1]
    check app.filesystem.exists(storedPath(c, p.id, gone))
    check app.filesystem.exists(storedPath(c, p.id, kept))

    var loaded = app.findPost(p.id).get()
    check loaded.cover == p.cover
    check loaded.attachments == p.attachments

    loaded.attachments = @[kept]
    app.save(loaded)
    check not app.filesystem.exists(storedPath(c, p.id, gone))
    check app.filesystem.exists(storedPath(c, p.id, kept))

    let oldCover = loaded.cover
    loaded.cover = ""
    app.save(loaded)
    check not app.filesystem.exists(storedPath(c, p.id, oldCover))
    let after = app.findPost(p.id).get()
    check after.cover == ""
    check after.attachments == @[kept]

  test "auth collection typed system fields and password":
    var m = Member(email: "member@example.com", emailVisibility: true,
                   verified: true, password: "secret123", displayName: "Mem")
    app.save(m)
    check m.id.len > 0
    check m.email == "member@example.com"
    check m.emailVisibility == true
    check m.verified == true

    let rec = app.findRecordById("members", m.id)
    check not rec.isNil
    check rec.validatePassword("secret123")
    check not rec.validatePassword("nope")

    var loaded = app.findMember(m.id).get()
    check loaded.email == "member@example.com"
    check loaded.emailVisibility
    check loaded.verified
    loaded.password = ""          # unchanged
    loaded.verified = false
    app.save(loaded)
    let rec2 = app.findRecordById("members", m.id)
    check rec2.validatePassword("secret123")
    check rec2.getBool("verified") == false

    loaded.password = "another123"
    app.save(loaded)
    let rec3 = app.findRecordById("members", m.id)
    check rec3.validatePassword("another123")
    check not rec3.validatePassword("secret123")

# ---------------------------------------------------------------------------
# Validation errors

suite "dsl validation errors":
  const dir = "tmp/test_dsl_validation"
  var app: App

  setup:
    removeDir(dir)
    app = newApp(AppConfig(dataDir: dir))
    app.bootstrap()

  teardown:
    app.close()
    removeDir(dir)

  test "missing required field, too long text and invalid select raise ValidationError":
    var missing = ValidationThing(title: "", category: "alpha")
    var gotErr = false
    try:
      app.save(missing)
    except ValidationError as e:
      gotErr = true
      check e.errors.hasKey("title")
      check e.errors["title"]["code"].str == "validation_required"
    check gotErr

    var tooLong = ValidationThing(title: "123456", category: "alpha")
    gotErr = false
    try:
      app.save(tooLong)
    except ValidationError as e:
      gotErr = true
      check e.errors.hasKey("title")
      check e.errors["title"]["code"].str == "validation_max_text_constraint"
    check gotErr

    var badSelect = ValidationThing(title: "ok", category: "gamma")
    gotErr = false
    try:
      app.save(badSelect)
    except ValidationError as e:
      gotErr = true
      check e.errors.hasKey("category")
      check e.errors["category"]["code"].str == "validation_invalid_value"
    check gotErr

    check app.findValidationThings().len == 0

# ---------------------------------------------------------------------------
# Typed helpers

suite "dsl typed helpers":
  const dir = "tmp/test_dsl_helpers"
  var app: App

  setup:
    removeDir(dir)
    app = newApp(AppConfig(dataDir: dir))
    app.bootstrap()

  teardown:
    app.close()
    removeDir(dir)

  test "find, findMany, save updates, delete, conversions and untyped access":
    check app.findAuthor("missing-id").isNone()

    var created: seq[Author]
    for name in ["Alpha", "Beta", "Delta", "Epsilon", "Gamma"]:
      var a = Author(name: name)
      app.save(a)
      created.add a

    let many = app.findAuthors(filter = "name != ''", sort = "name",
                               limit = 2, offset = 1)
    check many.len == 2
    check many[0].name == "Beta"
    check many[1].name == "Delta"

    let found = app.findAuthor(created[0].id)
    check found.isSome
    check found.get().name == "Alpha"

    # save twice updates the same record
    var a = Author(name: "Original")
    app.save(a)
    let id = a.id
    a.name = "Changed"
    app.save(a)
    check a.id == id
    check app.findAuthor(id).get().name == "Changed"
    check app.findAuthors().len == 6

    # delete removes it
    app.delete(a)
    check app.findAuthor(id).isNone()
    check app.findRecordById("authors", id).isNil

    # toX on another collection's record raises ValueError
    let team = makeTeam(app, "Other")
    let teamRec = app.findRecordById("teams", team.id)
    expect ValueError:
      discard toAuthor(teamRec)

    # untyped Record access on a DSL collection still works
    let raw = app.findRecordById("authors", created[0].id)
    check not raw.isNil
    check raw.getString("name") == "Alpha"

    # apply also checks the collection
    expect ValueError:
      apply(teamRec, Author(name: "No"))

# ---------------------------------------------------------------------------
# Migrations / syncDslCollection

suite "dsl migrations":
  const dir = "tmp/test_dsl_migrations"
  var app: App

  setup:
    removeDir(dir)
    app = newApp(AppConfig(dataDir: dir))
    app.bootstrap()

  teardown:
    app.close()
    removeDir(dir)

  test "registered migrations are ordered and prefixed correctly":
    var names: seq[string]
    for m in registeredMigrations():
      names.add m.file
    check names.len > 0
    check names[0] == "0000000000_aaa_teams"
    check names.len >= 2
    check names[1].startsWith("0000000000_dsl_001_migration_probe_")
    for nm in names:
      if nm != "0000000000_aaa_teams":
        check nm.startsWith("0000000000_dsl_")

  test "syncDslCollection run again is a no-op":
    let before = collectionToJson(app.findCollection("posts"))
    syncDslCollection(app, postsCollection)
    syncDslCollection(app, postsCollection)
    let after = collectionToJson(app.findCollection("posts"))
    check before == after

  test "pre-existing collection gets missing fields added and existing ones untouched":
    let existing = app.findCollection("extendable")
    check not existing.isNil
    deleteCollection(app, existing)

    let c = newCollection(CollectionTypeBase, "extendable")
    c.addField(TextField(name: "title", max: 999, required: true))
    c.addField(TextField(name: "legacy", max: 50, hidden: true, help: "keep me"))
    c.listRule = some("title != ''")
    c.viewRule = none(string)
    c.createRule = some("")
    c.updateRule = none(string)
    c.deleteRule = some("@request.auth.id != ''")
    c.indexes = @["CREATE INDEX `idx_extendable_legacy` ON `extendable` (`legacy`)"]
    app.saveCollection(c)

    let before = app.findCollection("extendable")
    let beforeJson = collectionToJson(before)
    syncDslCollection(app, extendableCollection)
    let after = app.findCollection("extendable")

    # missing declared field was added with its declared options
    let countField = after.getField("count")
    check countField != nil
    check countField.typeName == "number"
    check NumberField(countField).min.isSome
    check NumberField(countField).min.get == 0.0

    # existing fields and their options are untouched
    check after.getField("legacy") != nil
    check after.getField("legacy").hidden == true
    check after.getField("legacy").help == "keep me"
    check TextField(after.getField("title")).max == 999
    check after.getField("title").required == true

    # collection rules, options and indexes are untouched
    check after.listRule == before.listRule
    check after.viewRule == before.viewRule
    check after.createRule == before.createRule
    check after.updateRule == before.updateRule
    check after.deleteRule == before.deleteRule
    check after.indexes == before.indexes
    check beforeJson["listRule"] == collectionToJson(after)["listRule"]

    # syncing again is a no-op
    let afterJson = collectionToJson(after)
    syncDslCollection(app, extendableCollection)
    check collectionToJson(app.findCollection("extendable")) == afterJson

  test "pre-existing field with a different type raises ValueError":
    let spec = DslCollection(
      name: "mismatch_col",
      kind: "base",
      optionsJson: "{}",
      timestamps: true,
      fields: @[DslField(name: "code", kind: "text", optionsJson: "{}",
                         target: "", maxSelect: 0)]
    )
    let c = newCollection(CollectionTypeBase, "mismatch_col")
    c.addField(NumberField(name: "code"))
    app.saveCollection(c)

    var msg = ""
    try:
      syncDslCollection(app, spec)
    except ValueError as e:
      msg = e.msg
    check msg.contains("mismatch_col")
    check msg.contains("\"code\"")
    check msg.contains("number")
    check msg.contains("text")

  test "a changed declaration gives a different migration name":
    let currentName = migrationNameFor("migration_probe")
    check currentName.startsWith("0000000000_dsl_001_migration_probe_")

    createDir("tmp/testbin")
    let cmd = "nim c -r --hints:off --warnings:off --path:src " &
              "-d:dsl_probe_changed -o:tmp/testbin/dsl_migration_probe " &
              "tests/dsl_migration_probe.nim"
    let (output, exitCode) = execCmdEx(cmd)
    check exitCode == 0
    var changedName = ""
    for line in output.splitLines():
      if "0000000000_dsl_001_migration_probe_" in line:
        changedName = line.strip
    check changedName.len > 0
    check changedName.startsWith("0000000000_dsl_001_migration_probe_")
    check changedName != currentName
    check changedName.split('_')[^1] != currentName.split('_')[^1]

# ---------------------------------------------------------------------------
# UI equivalence

suite "dsl ui equivalence":
  const dir = "tmp/test_dsl_ui"
  var app: App
  var token: string

  setup:
    removeDir(dir)
    app = newApp(AppConfig(dataDir: dir))
    app.bootstrap()
    app.registerApiRoutes()
    let su = newRecord(app.findCollection("_superusers"))
    su.set("email", %"admin@example.com")
    su.setPassword("1234567890")
    saveRecord(app, su)
    token = newAuthToken(app, su)

  teardown:
    app.close()
    removeDir(dir)

  test "collectionToJson matches a collection POSTed by the admin UI payload":
    let scaffoldRes = testRequest(app, "GET", "/api/collections/meta/scaffolds",
      "", @[("Authorization", "Bearer " & token)])
    check scaffoldRes.status == 200
    let scaffolds = parseJson(scaffoldRes.body)
    let baseScaffold = scaffolds["base"]

    # getNewCollectionDraft('base', scaffolds): id is removed by
    # serializeForSave(isNew=true), created/updated are empty strings,
    # indexes is an array, and created/updated autodate fields are appended.
    var payload = newJObject()
    for k, v in baseScaffold.pairs:
      if k == "id":
        continue
      payload[k] = v.copy
    payload["name"] = %"ui_catalog_ui"
    payload["system"] = %false
    payload["created"] = %""
    payload["updated"] = %""
    payload["indexes"] = newJArray()

    let usersId = app.findCollection("users").id
    let authorsId = app.findCollection("authors").id
    var fields = newJArray()
    for f in baseScaffold["fields"].elems:
      fields.add f.copy
    fields.add uiFieldDraft("text", "title", %*{
      "required": true, "max": 120, "min": 2, "pattern": "^[a-z]+$",
      "help": "Name", "presentable": true})
    fields.add uiFieldDraft("email", "emailAddr", %*{
      "onlyDomains": ["example.com"], "exceptDomains": []})
    fields.add uiFieldDraft("url", "link", %*{
      "exceptDomains": ["bad.com"], "onlyDomains": [], "hidden": true})
    fields.add uiFieldDraft("editor", "rich", %*{
      "maxSize": 4096, "convertURLs": true})
    fields.add uiFieldDraft("number", "amount", %*{
      "min": 1.5, "max": 99.5, "onlyInt": false, "required": true})
    fields.add uiFieldDraft("bool", "active")
    fields.add uiFieldDraft("date", "whenAt", %*{
      "min": "2024-01-01 00:00:00.000Z", "max": ""})
    fields.add uiFieldDraft("select", "status", %*{
      "values": ["draft", "live"], "maxSelect": 1})
    fields.add uiFieldDraft("select", "tags", %*{
      "values": ["news", "tech", "life"], "maxSelect": 2})
    fields.add uiFieldDraft("relation", "owner", %*{
      "collectionId": usersId, "maxSelect": 1})
    fields.add uiFieldDraft("relation", "author", %*{
      "collectionId": authorsId, "cascadeDelete": true, "maxSelect": 1})
    fields.add uiFieldDraft("relation", "reviewers", %*{
      "collectionId": usersId, "minSelect": 1, "maxSelect": 3})
    fields.add uiFieldDraft("file", "cover", %*{
      "maxSelect": 1, "maxSize": 2048, "mimeTypes": ["text/plain"],
      "thumbs": ["50x50"]})
    fields.add uiFieldDraft("file", "gallery", %*{
      "maxSelect": 2, "protected": true})
    fields.add uiFieldDraft("json", "payload", %*{"maxSize": 1024})
    fields.add uiFieldDraft("password", "pin", %*{
      "min": 4, "max": 32, "cost": 4, "pattern": "^[0-9]+$"})
    fields.add uiFieldDraft("geoPoint", "spot", %*{"required": false})
    fields.add uiAutodateDraft("created", false)
    fields.add uiAutodateDraft("updated", true)
    payload["fields"] = fields
    payload["listRule"] = %"status = 'live'"
    payload["viewRule"] = %""
    payload["createRule"] = newJNull()
    payload["updateRule"] = %"id != ''"
    payload["deleteRule"] = newJNull()

    let postRes = testRequest(app, "POST", "/api/collections", $payload,
      @[("Authorization", "Bearer " & token)])
    check postRes.status == 200

    let dslCollection = app.findCollection("ui_catalog")
    check not dslCollection.isNil
    let uiCollection = app.findCollection("ui_catalog_ui")
    check not uiCollection.isNil
    let dslJson = collectionToJson(dslCollection)
    let uiJson = collectionToJson(uiCollection)
    check withoutLifecycle(dslJson) == withoutLifecycle(uiJson)

# ---------------------------------------------------------------------------
# Compile-time errors

suite "dsl compile-time errors":
  test "nim check rejects bad declarations with the expected message and line":
    let cases = [
      (file: "unknown_kind.nim", line: 4,
       fragment: "unknown field kind \"wat\""),
      (file: "unknown_option.nim", line: 4,
       fragment: "unknown option \"nope\" for a text field"),
      (file: "wrong_literal_type.nim", line: 4,
       fragment: "option \"max\" must be an int literal, got: \"fifty\""),
      (file: "relation_undeclared.nim", line: 4,
       fragment: "relation target \"missing_target\" is not a collection declared earlier"),
      (file: "view_collection.nim", line: 3,
       fragment: "view collections are not supported by the DSL"),
      (file: "duplicate_nim_ident.nim", line: 5,
       fragment: "fields \"my_field\" and \"myField\" are the same Nim identifier"),
      (file: "auth_system_field.nim", line: 4,
       fragment: "\"email\" is a system field of auth collections"),
      (file: "id_declared.nim", line: 4,
       fragment: "`id` is always present and cannot be declared"),
      (file: "select_no_values.nim", line: 4,
       fragment: "select needs exactly one positional argument"),
      (file: "non_string_rule.nim", line: 5,
       fragment: "\"bad_non_string_rule\", listRule must be a string literal"),
      (file: "unknown_collection_option.nim", line: 5,
       fragment: "unknown collection option \"unknownOption\"")
    ]
    for c in cases:
      let path = "tests/dsl_errors/" & c.file
      let cmd = "nim check --hints:off --warnings:off --path:src " & path
      let (output, exitCode) = execCmdEx(cmd)
      check exitCode != 0
      check c.fragment in output
      let loc = "dsl_errors/" & c.file & "(" & $c.line & ","
      check loc in output

# --- regressions for the lead's fixes (password read-back, self-relation
# --- position, UI field defaults) -------------------------------------------

collection treenodes, base:
  title: text
  parent: relation(treenodes)
  owner: relation(users)
  kind: select(["a", "b"])
  stamp: autodate

suite "dsl: UI defaults and self-relation order":
  let dir = "tmp/test_dsl_defaults"
  removeDir(dir)
  let app = newApp(AppConfig(dataDir: dir))
  app.bootstrap()
  let c = app.findCollection("treenodes")

  test "self-relation keeps its declared position":
    var names: seq[string]
    for f in c.fields: names.add f.name
    check names == @["id", "title", "parent", "owner", "kind", "stamp", "created", "updated"]

  test "omitted options get the admin UI defaults":
    check RelationField(c.getField("parent")).maxSelect == 1
    check RelationField(c.getField("owner")).maxSelect == 1
    check SelectField(c.getField("kind")).maxSelect == 1
    check AutodateField(c.getField("stamp")).onCreate
    check not AutodateField(c.getField("stamp")).onUpdate
    var n = Treenode(title: "root", kind: "a")
    app.save(n)
    check n.stamp.isSet
    var child = Treenode(title: "leaf", parent: n.id, kind: "b")
    app.save(child)
    check app.findTreenode(child.id).get.parent == n.id

  app.close()
  removeDir(dir)
