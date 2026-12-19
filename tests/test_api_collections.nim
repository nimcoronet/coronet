import std/[unittest, os, json, strutils, options, tables]
import coronet/core/[types, app, collections, collections_db, records, tokens]
import coronet/apis/[server, collections as collectionsApi]

proc authMiddleware(app: App): proc (e: RequestEvent) {.closure.} =
  result = proc (e: RequestEvent) =
    let tok = e.bearerToken()
    if tok.len > 0:
      let rec = findRecordByToken(app, tok, TokenTypeAuth)
      if not rec.isNil: e.auth = rec
    e.next()

proc newTestApp(): App =
  let dir = "tmp/test_api_collections"
  removeDir(dir)
  result = newApp(AppConfig(dataDir: dir))
  result.bootstrap()
  result.router.bindMw(Middleware[RequestEvent](
    id: "testLoadAuthToken", priority: -1020, fn: authMiddleware(result)))
  let api = result.router.group("/api")
  result.bindCollectionsApi(api)

proc makeSuperuser(app: App, email = "admin@example.com"): Record =
  let c = app.findCollection(CollectionNameSuperusers)
  let r = newRecord(c)
  r.set(FieldNameEmail, newJString(email))
  r.setPassword("1234567890")
  saveRecord(app, r)
  r

proc makeRegularUser(app: App, email = "user@example.com"): Record =
  let c = app.findCollection("users")
  let r = newRecord(c)
  r.set(FieldNameEmail, newJString(email))
  r.setPassword("1234567890")
  saveRecord(app, r)
  r

proc request(app: App, httpMethod, url, token = "", body = "",
             headers: seq[(string, string)] = @[]): Response =
  var hs = headers
  if token.len > 0:
    hs.add(("Authorization", "Bearer " & token))
  testRequest(app, httpMethod, url, body, hs)

proc parseBody(res: Response): JsonNode =
  parseJson(res.body)

suite "collections API":
  var app: App
  var suToken: string
  var userToken: string
  var su: Record
  var userRec: Record

  setup:
    app = newTestApp()
    su = makeSuperuser(app)
    suToken = newAuthToken(app, su)
    userRec = makeRegularUser(app)
    userToken = newAuthToken(app, userRec)

  teardown:
    app.close()
    removeDir("tmp/test_api_collections")

  test "auth guards: guest 401, regular user 403":
    var res = request(app, "GET", "/api/collections")
    check res.status == 401
    var body = parseBody(res)
    check body["message"].str == "The request requires valid record authorization token."
    check body["data"].kind == JObject and body["data"].len == 0

    res = request(app, "GET", "/api/collections", userToken)
    check res.status == 403
    body = parseBody(res)
    check body["message"].str == "The authorized record is not allowed to perform this action."
    check body["data"].kind == JObject and body["data"].len == 0

    res = request(app, "POST", "/api/collections", "", "{}")
    check res.status == 401
    res = request(app, "DELETE", "/api/collections/users", userToken)
    check res.status == 403

  test "list collections: defaults, filter, sort, pagination, skipTotal":
    for nm in ["demo1", "demo2", "demo3"]:
      let c = newCollection(CollectionTypeBase, nm)
      saveCollection(app, c)

    var fired = 0
    var sawCollections = 0
    app.onCollectionsListRequest.bindFn(proc (e: CollectionsListRequestEvent) =
      inc fired
      sawCollections = e.collections.len
      e.next())

    var res = request(app, "GET", "/api/collections", suToken)
    check res.status == 200
    var body = parseBody(res)
    check body["page"].getInt == 1
    check body["perPage"].getInt == 30
    check body["totalItems"].getInt == body["items"].len
    check body["totalPages"].getInt == 1
    check body["items"].len >= 9
    check fired == 1
    check sawCollections == body["items"].len
    var names: seq[string] = @[]
    for item in body["items"].elems:
      names.add item["name"].str
      check item.hasKey("id") and item.hasKey("type") and item.hasKey("fields")
      check item.hasKey("created") and item.hasKey("updated")
    for nm in ["demo1", "demo2", "demo3", "users", "_superusers", "_mfas"]:
      check nm in names
    # secrets must never be exposed
    check "\"secret\"" notin res.body

    res = request(app, "GET",
      "/api/collections?filter=name~'demo'&sort=name", suToken)
    check res.status == 200
    body = parseBody(res)
    check body["totalItems"].getInt == 3
    check body["items"].len == 3
    check body["items"][0]["name"].str == "demo1"
    check body["items"][1]["name"].str == "demo2"
    check body["items"][2]["name"].str == "demo3"

    res = request(app, "GET",
      "/api/collections?filter=name~'demo'&sort=-name&page=2&perPage=2",
      suToken)
    check res.status == 200
    body = parseBody(res)
    check body["page"].getInt == 2
    check body["perPage"].getInt == 2
    check body["totalItems"].getInt == 3
    check body["totalPages"].getInt == 2
    check body["items"].len == 1
    check body["items"][0]["name"].str == "demo1"

    res = request(app, "GET",
      "/api/collections?skipTotal=true&perPage=1", suToken)
    check res.status == 200
    body = parseBody(res)
    check body["totalItems"].getInt == -1
    check body["totalPages"].getInt == -1
    check body["items"].len == 1

    res = request(app, "GET",
      "/api/collections?filter=invalidfield~'demo'", suToken)
    check res.status == 400
    body = parseBody(res)
    check body["message"].str == "Something went wrong while processing your request."
    check body["data"].kind == JObject and body["data"].len == 0

    res = request(app, "GET", "/api/collections?page=abc", suToken)
    check res.status == 400

    res = request(app, "GET", "/api/collections?perPage=5000", suToken)
    check res.status == 200
    check parseBody(res)["perPage"].getInt == 1000

  test "list hook can override result":
    app.onCollectionsListRequest.bindFn(proc (e: CollectionsListRequestEvent) =
      e.result["custom"] = newJString("ok")
      e.next())
    let res = request(app, "GET", "/api/collections", suToken)
    check res.status == 200
    check parseBody(res)["custom"].str == "ok"

  test "view collection by name and id, missing, hooks, redaction":
    var fired = 0
    app.onCollectionViewRequest.bindFn(proc (e: CollectionRequestEvent) =
      inc fired
      e.next())

    let c = newCollection(CollectionTypeBase, "posts")
    saveCollection(app, c)

    var res = request(app, "GET", "/api/collections/posts", suToken)
    check res.status == 200
    var body = parseBody(res)
    check body["name"].str == "posts"
    check body["type"].str == "base"
    check body["id"].str == c.id
    check body["fields"][0]["name"].str == "id"
    check fired == 1

    res = request(app, "GET", "/api/collections/" & c.id, suToken)
    check res.status == 200
    check parseBody(res)["name"].str == "posts"

    # auth collection secrets are redacted
    res = request(app, "GET", "/api/collections/users", suToken)
    check res.status == 200
    body = parseBody(res)
    check body["type"].str == "auth"
    check body["authRule"].kind == JString and body["authRule"].str == ""
    check not body["authToken"].hasKey("secret")
    check body["authToken"]["duration"].getInt == 432000
    check not body["oauth2"].hasKey("providers") or
          body["oauth2"]["providers"].kind == JArray
    check "\"secret\"" notin res.body

    res = request(app, "GET", "/api/collections/missing", suToken)
    check res.status == 404
    body = parseBody(res)
    check body["message"].str == "The requested resource wasn't found."
    check body["data"].kind == JObject and body["data"].len == 0

  test "create collection: validation, base, auth, view, invalid payload":
    # empty body -> required name error
    var res = request(app, "POST", "/api/collections", suToken, "{}")
    check res.status == 400
    var body = parseBody(res)
    check body["message"].str == "Failed to create collection."
    check body["data"]["name"]["code"].str == "validation_required"

    # invalid JSON
    res = request(app, "POST", "/api/collections", suToken, "{bad")
    check res.status == 400
    body = parseBody(res)
    check body["message"].str ==
      "Failed to load the collection type data due to invalid formatting."

    # unknown field type
    res = request(app, "POST", "/api/collections", suToken,
      """{"name":"badfld","type":"base","fields":[{"name":"x","type":"unknown"}]}""")
    check res.status == 400
    body = parseBody(res)
    check body["message"].str ==
      "Failed to load the submitted data due to invalid formatting."

    # invalid type
    res = request(app, "POST", "/api/collections", suToken,
      """{"name":"weird","type":"weird"}""")
    check res.status == 400
    body = parseBody(res)
    check body["message"].str == "Failed to create collection."
    check body["data"]["type"]["code"].str == "validation_in_invalid"

    # base create
    res = request(app, "POST", "/api/collections", suToken,
      """{"name":"posts","type":"base","fields":[{"name":"title","type":"text"}]}""")
    check res.status == 200
    body = parseBody(res)
    check body["name"].str == "posts"
    check body["type"].str == "base"
    check body["id"].str.startsWith("pbc_")
    check body["fields"].len == 2
    check body["fields"][0]["name"].str == "id"
    check body["fields"][0]["system"].getBool == true
    check body["fields"][1]["name"].str == "title"
    check body["indexes"].kind == JArray and body["indexes"].len == 0
    check body["listRule"].kind == JNull
    check body["system"].getBool == false
    check app.db.tableExists("posts")
    let titleId = body["fields"][1]["id"].str

    # duplicate name
    res = request(app, "POST", "/api/collections", suToken,
      """{"name":"posts","type":"base"}""")
    check res.status == 400
    body = parseBody(res)
    check body["data"]["name"]["code"].str == "validation_collection_name_exists"

    # auth create with duration override
    res = request(app, "POST", "/api/collections", suToken,
      """{"name":"members","type":"auth","emailChangeToken":{"duration":123}}""")
    check res.status == 200
    body = parseBody(res)
    check body["type"].str == "auth"
    check body["authRule"].str == ""
    check body["fields"].len == 6
    check body["indexes"].len == 2
    check "\"secret\"" notin res.body
    check not body["emailChangeToken"].hasKey("secret")
    check body["emailChangeToken"]["duration"].getInt == 123
    let members = app.findCollection("members")
    check members.tokenDuration("emailChangeToken") == 123
    check members.tokenSecret("emailChangeToken").len == 50

    # view create
    res = request(app, "POST", "/api/collections", suToken,
      """{"name":"users_view","type":"view","viewQuery":"select id, email from users"}""")
    check res.status == 200
    body = parseBody(res)
    check body["type"].str == "view"
    check body["viewQuery"].str == "select id, email from users"
    check body["fields"].len >= 1
    for f in body["fields"].elems:
      check f["name"].str in ["id", "email"]

    # blank name
    res = request(app, "POST", "/api/collections", suToken,
      """{"name":"","type":"base"}""")
    check res.status == 400
    body = parseBody(res)
    check body["data"]["name"]["code"].str == "validation_required"

  test "update collection: partial patch, hooks, type/system errors":
    let c = newCollection(CollectionTypeBase, "articles")
    c.fields.add TextField(name: "title")
    saveCollection(app, c)

    var fired = 0
    app.onCollectionUpdateRequest.bindFn(proc (e: CollectionRequestEvent) =
      inc fired
      e.next())

    # empty patch succeeds and preserves data
    var res = request(app, "PATCH", "/api/collections/articles", suToken, "{}")
    check res.status == 200
    var body = parseBody(res)
    check body["name"].str == "articles"
    check body["id"].str == c.id
    check fired == 1

    # add a field preserving the existing one
    res = request(app, "PATCH", "/api/collections/articles", suToken,
      """{"fields":[{"name":"title","type":"text"},{"name":"views","type":"number"}]}""")
    check res.status == 200
    body = parseBody(res)
    var fieldNames: seq[string] = @[]
    for f in body["fields"].elems: fieldNames.add f["name"].str
    check "title" in fieldNames and "views" in fieldNames and "id" in fieldNames
    let cols = app.db.tableColumns("articles")
    check "title" in cols and "views" in cols

    # rule referencing unknown field is rejected
    res = request(app, "PATCH", "/api/collections/articles", suToken,
      """{"listRule":"nosuchfield = 'x'"}""")
    check res.status == 400
    body = parseBody(res)
    check body["message"].str == "Failed to update collection."
    check body["data"]["listRule"]["code"].str == "validation_invalid_rule"

    # type change rejected
    res = request(app, "PATCH", "/api/collections/articles", suToken,
      """{"type":"auth"}""")
    check res.status == 400
    body = parseBody(res)
    check body["data"]["type"]["code"].str == "validation_collection_type_change"

    # system flag change rejected
    res = request(app, "PATCH", "/api/collections/articles", suToken,
      """{"system":true}""")
    check res.status == 400
    body = parseBody(res)
    check body["data"]["system"]["code"].str == "validation_collection_system_flag_change"

    # missing
    res = request(app, "PATCH", "/api/collections/missing", suToken, "{}")
    check res.status == 404

    # invalid JSON
    res = request(app, "PATCH", "/api/collections/articles", suToken, "{bad")
    check res.status == 400
    body = parseBody(res)
    check body["message"].str ==
      "Failed to load the submitted data due to invalid formatting."

  test "delete collection, system/refs errors, hooks":
    let c = newCollection(CollectionTypeBase, "notes")
    saveCollection(app, c)
    var fired = 0
    app.onCollectionDeleteRequest.bindFn(proc (e: CollectionRequestEvent) =
      inc fired
      e.next())

    var res = request(app, "DELETE", "/api/collections/notes", suToken)
    check res.status == 204
    check res.body.len == 0
    check fired == 1
    check app.findCollection("notes").isNil
    check not app.db.tableExists("notes")

    res = request(app, "DELETE", "/api/collections/notes", suToken)
    check res.status == 404

    res = request(app, "DELETE", "/api/collections/_mfas", suToken)
    check res.status == 400
    var body = parseBody(res)
    check body["message"].str == "Failed to delete collection."
    check body["data"].kind == JObject and body["data"].len == 0

    # relation reference blocks deletion with a helpful message
    let target = newCollection(CollectionTypeBase, "target_coll")
    saveCollection(app, target)
    let holder = newCollection(CollectionTypeBase, "holder_coll")
    holder.fields.add RelationField(id: "rel_1", name: "target", collectionId: target.id)
    saveCollection(app, holder)
    res = request(app, "DELETE", "/api/collections/target_coll", suToken)
    check res.status == 400
    body = parseBody(res)
    check "Failed to delete collection" in body["message"].str
    check "probably due to existing reference in holder_coll" in body["message"].str

  test "truncate collection: deletes records, view error, missing":
    let c = newCollection(CollectionTypeBase, "items")
    c.fields.add TextField(id: "text_title", name: "title")
    saveCollection(app, c)
    for i in 0 ..< 3:
      let r = newRecord(c)
      r.set("title", newJString("item" & $i))
      saveRecord(app, r)
    check app.db.scalar("SELECT COUNT(*) FROM `items`").getInt == 3

    var res = request(app, "DELETE", "/api/collections/items/truncate", suToken)
    check res.status == 204
    check res.body.len == 0
    check app.db.scalar("SELECT COUNT(*) FROM `items`").getInt == 0
    check app.db.tableExists("items")

    let v = newCollection(CollectionTypeView, "items_view")
    v.viewQuery = "select id from items"
    saveCollection(app, v)
    res = request(app, "DELETE", "/api/collections/items_view/truncate", suToken)
    check res.status == 400
    let body = parseBody(res)
    check body["message"].str ==
      "View collections cannot be truncated since they don't store their own records."

    res = request(app, "DELETE", "/api/collections/missing/truncate", suToken)
    check res.status == 404

  test "import collections: validation, success, deleteMissing, invalid":
    var res = request(app, "PUT", "/api/collections/import", suToken, "{}")
    check res.status == 400
    var body = parseBody(res)
    check body["message"].str ==
      "An error occurred while validating the submitted data."
    check body["data"]["collections"]["code"].str == "validation_required"

    res = request(app, "PUT", "/api/collections/import", suToken, "{bad")
    check res.status == 400
    body = parseBody(res)
    check body["message"].str ==
      "An error occurred while loading the submitted data."

    res = request(app, "PUT", "/api/collections/import", suToken,
      """{"collections":[{"name":"imp_one","type":"base"},{"name":"imp_auth","type":"auth"}]}""")
    check res.status == 204
    check not app.findCollection("imp_one").isNil
    check not app.findCollection("imp_auth").isNil
    check app.findCollection("imp_auth").fields.len == 6
    check app.findCollection("imp_auth").indexes.len == 2

    # validation failure rolls back / reports collections error
    res = request(app, "PUT", "/api/collections/import", suToken,
      """{"collections":[{"name":""}]}""")
    check res.status == 400
    body = parseBody(res)
    check body["message"].str == "Failed to import collections."
    check body["data"]["collections"]["code"].str ==
      "validation_collections_import_failure"

    # deleteMissing removes non-system collections not imported, keeps system
    let old = newCollection(CollectionTypeBase, "old_coll")
    saveCollection(app, old)
    res = request(app, "PUT", "/api/collections/import", suToken,
      """{"collections":[{"name":"kept_coll","type":"base"}],"deleteMissing":true}""")
    check res.status == 204
    check app.findCollection("old_coll").isNil
    check app.findCollection("imp_one").isNil
    check not app.findCollection("kept_coll").isNil
    check not app.findCollection("_superusers").isNil
    check app.findCollection("users").isNil

  test "meta scaffolds shape":
    let res = request(app, "GET", "/api/collections/meta/scaffolds", suToken)
    check res.status == 200
    let body = parseBody(res)
    check body.hasKey("base") and body.hasKey("auth") and body.hasKey("view")

    check body["base"]["id"].str == ""
    check body["base"]["name"].str == ""
    check body["base"]["type"].str == "base"
    check body["base"]["created"].str == ""
    check body["base"]["updated"].str == ""
    check body["base"]["fields"].len == 1
    check body["base"]["fields"][0]["name"].str == "id"
    check body["base"]["fields"][0]["primaryKey"].getBool == true

    check body["auth"]["id"].str == ""
    check body["auth"]["type"].str == "auth"
    check body["auth"]["fields"].len == 6
    check body["auth"]["indexes"].len == 2
    check "CREATE UNIQUE INDEX `idx_tokenKey_" in body["auth"]["indexes"][0].str
    check "ON `` (`tokenKey`)" in body["auth"]["indexes"][0].str
    check "CREATE UNIQUE INDEX `idx_email_" in body["auth"]["indexes"][1].str
    check "WHERE `email` != ''" in body["auth"]["indexes"][1].str
    check not body["auth"]["authToken"].hasKey("secret")
    check body["auth"]["passwordAuth"]["enabled"].getBool == true

    check body["view"]["id"].str == ""
    check body["view"]["type"].str == "view"
    check body["view"]["fields"].len == 0
    check body["view"]["viewQuery"].str == ""
    check "\"secret\"" notin res.body

  test "meta oauth2 providers":
    let res = request(app, "GET",
      "/api/collections/meta/oauth2-providers", suToken)
    check res.status == 200
    let body = parseBody(res)
    check body.kind == JArray
    check body.len == 32
    var foundGithub = false
    for p in body.elems:
      check p.hasKey("name") and p.hasKey("displayName") and p.hasKey("logo")
      check p["name"].str.len > 0
      check p["displayName"].str.len > 0
      check p["logo"].str.len > 0
      if p["name"].str == "github":
        foundGithub = true
        check p["displayName"].str == "GitHub"
    check foundGithub
