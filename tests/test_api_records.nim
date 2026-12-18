import std/[unittest, os, json, strutils, options]
import nimbase/core/[types, app, collections, collections_db, records,
                    request, tokens, fields]
import nimbase/apis/[server, middlewares, records_crud]

proc newTestApp(): App =
  let dir = "tmp/test_api_records"
  removeDir(dir)
  result = newApp(AppConfig(dataDir: dir))
  result.bootstrap()
  result.router.bindMw(loadAuthToken())
  let api = result.router.group("/api")
  result.bindRecordsApi(api)

proc makeSuperuser(app: App, email = "admin@example.com"): Record =
  let c = app.findCollection(CollectionNameSuperusers)
  result = newRecord(c)
  result.set(FieldNameEmail, newJString(email))
  result.setPassword("1234567890")
  saveRecord(app, result)

proc makeMember(app: App, c: Collection, email, password, name: string,
                role = "user", verified = false): Record =
  result = newRecord(c)
  result.set(FieldNameEmail, newJString(email))
  result.setPassword(password)
  result.set("name", newJString(name))
  result.set("role", newJString(role))
  result.set(FieldNameVerified, newJBool(verified))
  saveRecord(app, result)

proc request(app: App, httpMethod, url: string, token = "", body = "",
             headers: seq[(string, string)] = @[]): Response =
  var hs = headers
  if token.len > 0:
    hs.add(("Authorization", "Bearer " & token))
  testRequest(app, httpMethod, url, body, hs)

proc bodyJson(res: Response): JsonNode =
  if res.body.len == 0: return newJNull()
  parseJson(res.body)

proc newMemberCollection(): Collection =
  result = newCollection(CollectionTypeAuth, "members")
  result.fields.add TextField(id: "text_name", name: "name")
  result.fields.add TextField(id: "text_role", name: "role")
  result.fields.add TextField(id: "text_secret", name: "secret", hidden: true)
  result.listRule = some("")
  result.viewRule = some("")
  result.createRule = some("")
  result.updateRule = some("id = @request.auth.id || @request.auth.role = 'admin'")
  result.deleteRule = some("id = @request.auth.id")
  result.manageRule = some("@request.auth.role = 'admin'")

proc newPostsCollection(membersId: string, lockedId, ctxId: string): Collection =
  result = newCollection(CollectionTypeBase, "posts")
  result.fields.add TextField(id: "text_title", name: "title", required: true)
  result.fields.add TextField(id: "text_body", name: "body", hidden: true)
  result.fields.add NumberField(id: "num_views", name: "views")
  result.fields.add NumberField(id: "num_total", name: "total")
  result.fields.add BoolField(id: "bool_published", name: "published")
  result.fields.add RelationField(id: "rel_author", name: "author",
    collectionId: membersId, maxSelect: 1)
  result.fields.add RelationField(id: "rel_secret_author", name: "secret_author",
    collectionId: membersId, maxSelect: 1, hidden: true)
  result.fields.add RelationField(id: "rel_locked_ref", name: "locked_ref",
    collectionId: lockedId, maxSelect: 1)
  result.fields.add RelationField(id: "rel_context_ref", name: "context_ref",
    collectionId: ctxId, maxSelect: 1)
  result.listRule = some("")
  result.viewRule = some("")
  result.createRule = some("")
  result.updateRule = some("")
  result.deleteRule = some("")

proc multipartBody(boundary: string,
                   fields: seq[(string, string)],
                   files: seq[tuple[name, filename, contentType, content: string]]): string =
  result = ""
  for (k, v) in fields:
    result.add "--" & boundary & "\r\n"
    result.add "Content-Disposition: form-data; name=\"" & k & "\"\r\n\r\n"
    result.add v
    result.add "\r\n"
  for f in files:
    result.add "--" & boundary & "\r\n"
    result.add "Content-Disposition: form-data; name=\"" & f.name &
      "\"; filename=\"" & f.filename & "\"\r\n"
    result.add "Content-Type: " & f.contentType & "\r\n\r\n"
    result.add f.content
    result.add "\r\n"
  result.add "--" & boundary & "--\r\n"

suite "records CRUD API":
  var app: App
  var su: Record
  var suToken: string
  var members: Collection
  var posts: Collection
  var locked: Collection
  var ctxCol: Collection
  var albums: Collection
  var alice, bob, carol: Record
  var aliceToken, bobToken, carolToken: string
  var p1, p2: Record
  var ctxRec: Record

  setup:
    app = newTestApp()
    su = makeSuperuser(app)
    suToken = newAuthToken(app, su)

    # locked collection (nil rules -> superuser only)
    locked = newCollection(CollectionTypeBase, "locked")
    locked.fields.add TextField(id: "text_title", name: "title")
    saveCollection(app, locked)
    locked = app.findCollection("locked")

    # context-aware view collection (viewRule only passes during expand)
    ctxCol = newCollection(CollectionTypeBase, "context_records")
    ctxCol.fields.add TextField(id: "text_name", name: "name")
    ctxCol.viewRule = some("@request.context = 'expand'")
    saveCollection(app, ctxCol)
    ctxCol = app.findCollection("context_records")
    ctxRec = newRecord(ctxCol)
    ctxRec.set("name", %"ctx")
    saveRecord(app, ctxRec)

    members = newMemberCollection()
    saveCollection(app, members)
    members = app.findCollection("members")

    posts = newPostsCollection(members.id, locked.id, ctxCol.id)
    saveCollection(app, posts)
    posts = app.findCollection("posts")

    # comments -> back relation to posts
    var sComments = newCollection(CollectionTypeBase, "comments")
    sComments.fields.add TextField(id: "text_text", name: "text")
    sComments.fields.add RelationField(id: "rel_post", name: "post",
      collectionId: posts.id, maxSelect: 1)
    sComments.listRule = some("")
    sComments.viewRule = some("")
    saveCollection(app, sComments)

    # required non-cascade blocker
    var sBlockers = newCollection(CollectionTypeBase, "blockers")
    sBlockers.fields.add RelationField(id: "rel_post", name: "post",
      collectionId: posts.id, maxSelect: 1, required: true,
      cascadeDelete: false)
    sBlockers.listRule = some("")
    sBlockers.viewRule = some("")
    saveCollection(app, sBlockers)

    # optional non-cascade follower
    var sFollowers = newCollection(CollectionTypeBase, "followers")
    sFollowers.fields.add RelationField(id: "rel_post", name: "post",
      collectionId: posts.id, maxSelect: 1, cascadeDelete: false)
    sFollowers.listRule = some("")
    sFollowers.viewRule = some("")
    saveCollection(app, sFollowers)

    # cascade child
    var sCascaders = newCollection(CollectionTypeBase, "cascaders")
    sCascaders.fields.add RelationField(id: "rel_post", name: "post",
      collectionId: posts.id, maxSelect: 1, cascadeDelete: true)
    sCascaders.listRule = some("")
    sCascaders.viewRule = some("")
    saveCollection(app, sCascaders)

    # albums with files
    albums = newCollection(CollectionTypeBase, "albums")
    albums.fields.add TextField(id: "text_title", name: "title")
    albums.fields.add FileField(id: "file_cover", name: "cover", maxSelect: 1)
    albums.fields.add FileField(id: "file_photos", name: "photos", maxSelect: 3)
    albums.listRule = some("")
    albums.viewRule = some("")
    albums.createRule = some("")
    albums.updateRule = some("")
    albums.deleteRule = some("")
    saveCollection(app, albums)
    albums = app.findCollection("albums")

    # view collection
    var postView = newCollection(CollectionTypeView, "post_view")
    postView.viewQuery = "SELECT id, title FROM posts WHERE published = 1"
    postView.listRule = some("")
    postView.viewRule = some("")
    saveCollection(app, postView)

    # members
    alice = makeMember(app, members, "alice@example.com", "12345678", "Alice", "user")
    bob = makeMember(app, members, "bob@example.com", "12345678", "Bob", "admin")
    carol = makeMember(app, members, "carol@example.com", "12345678", "Carol", "user")
    aliceToken = newAuthToken(app, alice)
    bobToken = newAuthToken(app, bob)
    carolToken = newAuthToken(app, carol)

    # posts
    p1 = newRecord(posts)
    p1.set("title", %"One")
    p1.set("body", %"secret body")
    p1.set("views", %5)
    p1.set("published", %true)
    p1.set("author", %alice.id)
    p1.set("secret_author", %alice.id)
    p1.set("context_ref", %ctxRec.id)
    saveRecord(app, p1)

    p2 = newRecord(posts)
    p2.set("title", %"Two")
    p2.set("views", %2)
    p2.set("published", %false)
    saveRecord(app, p2)

    let commentCol = app.findCollection("comments")
    let comment = newRecord(commentCol)
    comment.set("text", %"Nice post")
    comment.set("post", %p1.id)
    saveRecord(app, comment)

  teardown:
    app.close()
    removeDir("tmp/test_api_records")

  test "list: public defaults, filters, sort, pagination, picker, skipTotal":
    var res = request(app, "GET", "/api/collections/posts/records")
    check res.status == 200
    var body = bodyJson(res)
    check body["page"].getInt == 1
    check body["perPage"].getInt == 30
    check body["totalItems"].getInt == 2
    check body["totalPages"].getInt == 1
    check body["items"].len == 2
    let item1 = body["items"][0]
    check item1.hasKey("collectionId") and item1.hasKey("collectionName")
    check item1["collectionName"].getStr == "posts"
    check not item1.hasKey("body") # hidden for non-superuser

    res = request(app, "GET", "/api/collections/posts/records?filter=" &
      "title%3D%27One%27&sort=-views")
    check res.status == 200
    body = bodyJson(res)
    check body["totalItems"].getInt == 1
    check body["items"][0]["title"].getStr == "One"

    res = request(app, "GET", "/api/collections/posts/records?perPage=9999")
    check res.status == 200
    body = bodyJson(res)
    check body["perPage"].getInt == 1000

    res = request(app, "GET", "/api/collections/posts/records?skipTotal=true&perPage=1")
    check res.status == 200
    body = bodyJson(res)
    check body["totalItems"].getInt == -1
    check body["totalPages"].getInt == -1
    check body["items"].len == 1

    res = request(app, "GET", "/api/collections/posts/records?page=abc")
    check res.status == 400
    check bodyJson(res)["message"].getStr ==
      "Something went wrong while processing your request."

    res = request(app, "GET", "/api/collections/posts/records?filter=missing%3D1")
    check res.status == 400
    check bodyJson(res)["data"].kind == JObject and bodyJson(res)["data"].len == 0

    res = request(app, "GET", "/api/collections/posts/records?fields=id,title")
    check res.status == 200
    body = bodyJson(res)
    check body.hasKey("page") and body.hasKey("perPage")
    check body["items"][0].len == 2
    check body["items"][0].hasKey("id") and body["items"][0].hasKey("title")
    check not body["items"][0].hasKey("collectionId")

    res = request(app, "GET", "/api/collections/posts/records?fields=title:excerpt(2,true)")
    check res.status == 200
    body = bodyJson(res)
    check body["items"][0]["title"].getStr == "On..."

    res = request(app, "GET", "/api/collections/posts/records?fields=title:excerpt")
    check res.status == 400
    check bodyJson(res)["data"].kind == JObject and bodyJson(res)["data"].len == 0

    # superuser sees hidden fields
    res = request(app, "GET", "/api/collections/posts/records", suToken)
    check res.status == 200
    body = bodyJson(res)
    check body["items"][0].hasKey("body")
    check body["items"][0]["body"].getStr in ["secret body", ""]

  test "nil rule, superuser-only filter/sort and hidden filter restrictions":
    var res = request(app, "GET", "/api/collections/locked/records")
    check res.status == 403
    var body = bodyJson(res)
    check body["message"].getStr == "Only superusers can perform this action."
    check body["data"].kind == JObject and body["data"].len == 0

    res = request(app, "GET", "/api/collections/locked/records", suToken)
    check res.status == 200

    res = request(app, "GET",
      "/api/collections/posts/records?filter=%40collection.posts.title%3D%27One%27")
    check res.status == 403
    check bodyJson(res)["message"].getStr ==
      "Only superusers can filter by @collection."

    res = request(app, "GET",
      "/api/collections/posts/records?sort=%40request.auth.id")
    check res.status == 403
    check bodyJson(res)["message"].getStr ==
      "Only superusers can filter by @request."

    res = request(app, "GET",
      "/api/collections/posts/records?filter=body%3D%27secret%20body%27")
    check res.status == 400
    check bodyJson(res)["data"].len == 0

    res = request(app, "GET",
      "/api/collections/posts/records?filter=body%3D%27secret%20body%27", suToken)
    check res.status == 200
    check bodyJson(res)["totalItems"].getInt == 1

    res = request(app, "GET", "/api/collections/missing/records")
    check res.status == 404
    check bodyJson(res)["message"].getStr == "Missing collection context."

    res = request(app, "POST", "/api/collections/missing/records", "", "{}")
    check res.status == 404
    check bodyJson(res)["message"].getStr == "Missing or invalid collection context."

    res = request(app, "PATCH", "/api/collections/missing/records/x", "", "{}")
    check res.status == 404
    check bodyJson(res)["message"].getStr == "Missing or invalid collection context."

    res = request(app, "DELETE", "/api/collections/missing/records/x")
    check res.status == 404
    check bodyJson(res)["message"].getStr == "Missing collection context."

  test "view, email visibility, manage rule, context rule and view collection":
    # create member via guest API
    var res = request(app, "POST", "/api/collections/members/records", "",
      """{"email":"dave@example.com","password":"12345678","passwordConfirm":"12345678","name":"Dave"}""")
    check res.status == 200
    var body = bodyJson(res)
    let daveId = body["id"].getStr
    check body["name"].getStr == "Dave"
    check not body.hasKey("email") # emailVisibility false and not self
    check not body.hasKey("password") and not body.hasKey("tokenKey")

    res = request(app, "GET", "/api/collections/members/records/" & daveId)
    check res.status == 200
    body = bodyJson(res)
    check not body.hasKey("email")

    res = request(app, "GET", "/api/collections/members/records/" & daveId, aliceToken)
    check res.status == 200
    check not bodyJson(res).hasKey("email") # other authenticated non-manager

    res = request(app, "GET", "/api/collections/members/records/" & alice.id, aliceToken)
    check res.status == 200
    body = bodyJson(res)
    check body["email"].getStr == "alice@example.com" # owner self
    check not body.hasKey("password") and not body.hasKey("tokenKey")

    res = request(app, "GET", "/api/collections/members/records/" & carol.id, bobToken)
    check res.status == 200
    check bodyJson(res)["email"].getStr == "carol@example.com" # manager

    res = request(app, "GET", "/api/collections/members/records/" & daveId, suToken)
    check res.status == 200
    check bodyJson(res).hasKey("email")

    # hidden field visible only for superuser
    let dave = app.findRecordById("members", daveId)
    dave.set("secret", %"top secret")
    saveRecord(app, dave)
    res = request(app, "GET", "/api/collections/members/records/" & daveId, suToken)
    check bodyJson(res)["secret"].getStr == "top secret"
    res = request(app, "GET", "/api/collections/members/records/" & daveId)
    check not bodyJson(res).hasKey("secret")

    # fields picker
    res = request(app, "GET",
      "/api/collections/members/records/" & alice.id & "?fields=id,name", aliceToken)
    check res.status == 200
    body = bodyJson(res)
    check body.len == 2 and body.hasKey("id") and body.hasKey("name")

    # context-aware viewRule: normal view denied for guest, expand allowed
    res = request(app, "GET", "/api/collections/context_records/records/" & ctxRec.id)
    check res.status == 404
    res = request(app, "GET", "/api/collections/context_records/records/" & ctxRec.id, suToken)
    check res.status == 200

    # view collection list/view
    res = request(app, "GET", "/api/collections/post_view/records")
    check res.status == 200
    body = bodyJson(res)
    check body["totalItems"].getInt == 1
    check body["items"][0]["title"].getStr == "One"
    res = request(app, "GET", "/api/collections/post_view/records/" & p1.id)
    check res.status == 200
    check bodyJson(res)["title"].getStr == "One"
    res = request(app, "GET", "/api/collections/post_view/records/missing")
    check res.status == 404

  test "create: validation, modifiers, hidden fields, rules, unsupported types":
    var res = request(app, "POST", "/api/collections/posts/records", "", "{")
    check res.status == 400
    check bodyJson(res)["message"].getStr ==
      "Something went wrong while processing your request."
    check bodyJson(res)["data"].kind == JObject and bodyJson(res)["data"].len == 0

    res = request(app, "POST", "/api/collections/posts/records", "",
      "hello", @[("Content-Type", "text/plain")])
    check res.status == 400
    check bodyJson(res)["message"].getStr == "Unsupported Content-Type."

    res = request(app, "POST", "/api/collections/posts/records", "", "{}")
    check res.status == 400
    var body = bodyJson(res)
    check body["message"].getStr == "Failed to create record."
    check body["data"]["title"]["code"].getStr == "validation_required"

    res = request(app, "POST", "/api/collections/posts/records", "",
      """{"title":"Mod","total+":4,"total-":1,"body":"hidden value","views":1}""")
    check res.status == 200
    body = bodyJson(res)
    check body["total"].getInt == 3
    check not body.hasKey("body")
    let created = app.findRecordById("posts", body["id"].getStr)
    check created.getString("body") == ""

    res = request(app, "POST", "/api/collections/posts/records", suToken,
      """{"title":"Super","body":"visible"}""")
    check res.status == 200
    body = bodyJson(res)
    check body["body"].getStr == "visible"

    res = request(app, "POST", "/api/collections/posts/records", "",
      """{"id":"123","title":"BadId"}""")
    check res.status == 400
    check bodyJson(res)["data"]["id"]["code"].getStr == "validation_min_text_constraint"

    res = request(app, "POST", "/api/collections/posts/records", "",
      """{"id":"valid0000000001","title":"GoodId"}""")
    check res.status == 200
    check bodyJson(res)["id"].getStr == "valid0000000001"

    # create rule failure / success via @request.body
    posts = app.findCollection("posts")
    posts.createRule = some("@request.body.testPayload = 123")
    saveCollection(app, posts)
    res = request(app, "POST", "/api/collections/posts/records", "",
      """{"title":"RuleFail"}""")
    check res.status == 400
    body = bodyJson(res)
    check body["message"].getStr == "Failed to create record."
    check body["data"].kind == JObject and body["data"].len == 0
    res = request(app, "POST", "/api/collections/posts/records", "",
      """{"title":"RulePass","testPayload":123}""")
    check res.status == 200
    check bodyJson(res)["title"].getStr == "RulePass"

    # createRule referencing collection fields via CTE
    posts = app.findCollection("posts")
    posts.createRule = some("title = 'RuleField'")
    saveCollection(app, posts)
    res = request(app, "POST", "/api/collections/posts/records", "",
      """{"title":"NotAllowed"}""")
    check res.status == 400
    check bodyJson(res)["message"].getStr == "Failed to create record."
    res = request(app, "POST", "/api/collections/posts/records", "",
      """{"title":"RuleField"}""")
    check res.status == 200
    check bodyJson(res)["title"].getStr == "RuleField"

    res = request(app, "POST", "/api/collections/locked/records", "",
      """{"title":"nope"}""")
    check res.status == 403

    res = request(app, "POST", "/api/collections/post_view/records", "",
      """{"title":"x"}""")
    check res.status == 400
    check bodyJson(res)["message"].getStr == "Unsupported collection type."

  test "update: validation, pk change, hidden fields, empty body, rules":
    var res = request(app, "PATCH", "/api/collections/posts/records/" & p1.id, "", "{}")
    check res.status == 200
    check bodyJson(res)["title"].getStr == "One"

    res = request(app, "PATCH", "/api/collections/posts/records/" & p1.id, "",
      """{"title":""}""")
    check res.status == 400
    check bodyJson(res)["data"]["title"]["code"].getStr == "validation_required"
    check bodyJson(res)["message"].getStr == "Failed to update record."

    res = request(app, "PATCH", "/api/collections/posts/records/" & p1.id, "",
      """{"id":"123456789012345"}""")
    check res.status == 400
    check bodyJson(res)["data"]["id"]["code"].getStr == "validation_pk_change"

    res = request(app, "PATCH", "/api/collections/posts/records/" & p1.id, "",
      """{"body":"hacked","title":"One2"}""")
    check res.status == 200
    var body = bodyJson(res)
    check not body.hasKey("body")
    check app.findRecordById("posts", p1.id).getString("body") == "secret body"

    res = request(app, "PATCH", "/api/collections/posts/records/" & p1.id, suToken,
      """{"body":"new body"}""")
    check res.status == 200
    check bodyJson(res)["body"].getStr == "new body"
    check app.findRecordById("posts", p1.id).getString("body") == "new body"

    res = request(app, "PATCH", "/api/collections/posts/records/missing", "", "{}")
    check res.status == 404
    check bodyJson(res)["message"].getStr == "The requested resource wasn't found."

    res = request(app, "PATCH", "/api/collections/locked/records/x", "", "{}")
    check res.status == 403

    res = request(app, "PATCH", "/api/collections/posts/records/" & p1.id, "", "{bad")
    check res.status == 400
    check bodyJson(res)["message"].getStr ==
      "Something went wrong while processing your request."

    res = request(app, "PATCH", "/api/collections/post_view/records/" & p1.id, "", "{}")
    check res.status == 400
    check bodyJson(res)["message"].getStr == "Unsupported collection type."

  test "auth create/update validation, oldPassword, manager access and cleanup":
    # empty body create
    var res = request(app, "POST", "/api/collections/members/records", "", "{}")
    check res.status == 400
    var body = bodyJson(res)
    check body["message"].getStr == "Failed to create record."
    check body["data"]["password"]["code"].getStr == "validation_required"
    check body["data"]["passwordConfirm"]["code"].getStr == "validation_required"

    # password mismatch
    res = request(app, "POST", "/api/collections/members/records", "",
      """{"email":"x@example.com","password":"12345678","passwordConfirm":"12345670"}""")
    check res.status == 400
    body = bodyJson(res)
    check body["data"]["passwordConfirm"]["code"].getStr == "validation_values_mismatch"
    check not body["data"].hasKey("email")

    # verified true by guest
    res = request(app, "POST", "/api/collections/members/records", "",
      """{"email":"x@example.com","password":"12345678","passwordConfirm":"12345678","verified":true}""")
    check res.status == 400
    check bodyJson(res)["data"]["verified"]["code"].getStr == "validation_values_mismatch"

    # invalid email reaches field validation
    res = request(app, "POST", "/api/collections/members/records", "",
      """{"email":"bad","password":"12345678","passwordConfirm":"12345678"}""")
    check res.status == 400
    check bodyJson(res)["data"]["email"]["code"].getStr == "validation_is_email"

    # short password reaches field validation (min 8)
    res = request(app, "POST", "/api/collections/members/records", "",
      """{"email":"short@example.com","password":"1234567","passwordConfirm":"1234567"}""")
    check res.status == 400
    check bodyJson(res)["data"]["password"]["code"].getStr ==
      "validation_min_text_constraint"

    # superuser can set verified true
    res = request(app, "POST", "/api/collections/members/records", suToken,
      """{"email":"sup@example.com","password":"12345678","passwordConfirm":"12345678","verified":true}""")
    check res.status == 200
    body = bodyJson(res)
    check body["verified"].getBool == true
    check not body.hasKey("password") and not body.hasKey("tokenKey")

    # update as owner changing fields requires manage access for email/verified
    res = request(app, "PATCH", "/api/collections/members/records/" & alice.id,
      aliceToken, """{"email":"new@example.com","verified":true}""")
    check res.status == 400
    body = bodyJson(res)
    check body["data"]["email"]["code"].getStr == "validation_values_mismatch"
    check body["data"]["verified"]["code"].getStr == "validation_values_mismatch"

    # password change without oldPassword
    res = request(app, "PATCH", "/api/collections/members/records/" & alice.id,
      aliceToken, """{"password":"123456789","passwordConfirm":"123456789"}""")
    check res.status == 400
    body = bodyJson(res)
    check body["data"]["oldPassword"]["code"].getStr == "validation_required"

    # wrong oldPassword
    res = request(app, "PATCH", "/api/collections/members/records/" & alice.id,
      aliceToken,
      """{"password":"123456789","passwordConfirm":"123456789","oldPassword":"wrongpass"}""")
    check res.status == 400
    check bodyJson(res)["data"]["oldPassword"]["code"].getStr ==
      "validation_invalid_old_password"

    # valid password change with oldPassword deletes auth origins and rotates tokenKey
    let oldTokenKey = alice.getString("tokenKey")
    let aoCol = app.findCollection(CollectionNameAuthOrigins)
    for i in 0 ..< 2:
      let ao = newRecord(aoCol)
      ao.set("collectionRef", %members.id)
      ao.set("recordRef", %alice.id)
      ao.set("fingerprint", %("fp" & $i))
      saveRecord(app, ao)
    res = request(app, "PATCH", "/api/collections/members/records/" & alice.id,
      aliceToken,
      """{"password":"123456789","passwordConfirm":"123456789","oldPassword":"12345678"}""")
    check res.status == 200
    let updatedAlice = app.findRecordById("members", alice.id)
    check updatedAlice.validatePassword("123456789")
    check updatedAlice.getString("tokenKey") != oldTokenKey
    check app.db.scalar("SELECT COUNT(*) FROM `_authOrigins` WHERE recordRef = ?",
      dbValue(alice.id)).getInt == 0

    # manager (role admin) can change email/verified/password without oldPassword
    res = request(app, "PATCH", "/api/collections/members/records/" & carol.id,
      bobToken,
      """{"email":"carolnew@example.com","verified":true,"password":"abcdefgh","passwordConfirm":"abcdefgh"}""")
    check res.status == 200
    body = bodyJson(res)
    check body["email"].getStr == "carolnew@example.com"
    check body["verified"].getBool == true
    let updatedCarol = app.findRecordById("members", carol.id)
    check updatedCarol.validatePassword("abcdefgh")

    # pk change on update
    res = request(app, "PATCH", "/api/collections/members/records/" & carol.id,
      bobToken, """{"id":"123456789012345"}""")
    check res.status == 400
    check bodyJson(res)["data"]["id"]["code"].getStr == "validation_pk_change"

    # manager create without manage-rule would be rejected for verified=true
    res = request(app, "POST", "/api/collections/members/records", bobToken,
      """{"email":"managed@example.com","password":"12345678","passwordConfirm":"12345678","verified":true}""")
    check res.status == 200
    check bodyJson(res)["verified"].getBool == true

  test "delete, required relation, cascade, last superuser and proxy cleanup":
    var res = request(app, "DELETE", "/api/collections/posts/records/" & p2.id)
    check res.status == 204
    check res.body.len == 0
    check app.findRecordById("posts", p2.id).isNil

    res = request(app, "DELETE", "/api/collections/posts/records/missing")
    check res.status == 404

    res = request(app, "DELETE", "/api/collections/post_view/records/" & p1.id)
    check res.status == 400
    check bodyJson(res)["message"].getStr == "Unsupported collection type."

    # required relation blocks deletion
    let blockersCol = app.findCollection("blockers")
    let blocker = newRecord(blockersCol)
    blocker.set("post", %p1.id)
    saveRecord(app, blocker)
    res = request(app, "DELETE", "/api/collections/posts/records/" & p1.id, suToken)
    check res.status == 400
    check bodyJson(res)["message"].getStr ==
      "Failed to delete record. Make sure that the record is not part of a required relation reference."
    check bodyJson(res)["data"].kind == JObject and bodyJson(res)["data"].len == 0
    check not app.findRecordById("posts", p1.id).isNil

    # remove required blocker, add optional follower and cascader
    res = request(app, "DELETE", "/api/collections/blockers/records/" & blocker.id, suToken)
    check res.status == 204
    let followersCol = app.findCollection("followers")
    let follower = newRecord(followersCol)
    follower.set("post", %p1.id)
    saveRecord(app, follower)
    let cascadersCol = app.findCollection("cascaders")
    let cascader = newRecord(cascadersCol)
    cascader.set("post", %p1.id)
    saveRecord(app, cascader)

    res = request(app, "DELETE", "/api/collections/posts/records/" & p1.id)
    check res.status == 204
    check app.findRecordById("posts", p1.id).isNil
    check app.findRecordById("followers", follower.id).getString("post") == ""
    check app.findRecordById("cascaders", cascader.id).isNil

    # last superuser cannot be deleted
    res = request(app, "DELETE", "/api/collections/_superusers/records/" & su.id, suToken)
    check res.status == 400
    check bodyJson(res)["message"].getStr ==
      "You can't delete the only existing superuser."
    check not app.findRecordById("_superusers", su.id).isNil

    # deleting an auth record cleans linked proxy records
    let aoCol = app.findCollection(CollectionNameAuthOrigins)
    let ao = newRecord(aoCol)
    ao.set("collectionRef", %members.id)
    ao.set("recordRef", %carol.id)
    ao.set("fingerprint", %"fp-del")
    saveRecord(app, ao)
    let su2 = makeSuperuser(app, "admin2@example.com")
    let aoSu = newRecord(aoCol)
    aoSu.set("collectionRef", %su2.collection.id)
    aoSu.set("recordRef", %su2.id)
    aoSu.set("fingerprint", %"fp-su")
    saveRecord(app, aoSu)
    res = request(app, "DELETE", "/api/collections/_superusers/records/" & su2.id, suToken)
    check res.status == 204
    check app.db.scalar("SELECT COUNT(*) FROM `_authOrigins` WHERE recordRef = ?",
      dbValue(su2.id)).getInt == 0
    res = request(app, "DELETE", "/api/collections/members/records/" & carol.id, suToken)
    check res.status == 204
    check app.db.scalar("SELECT COUNT(*) FROM `_authOrigins` WHERE recordRef = ?",
      dbValue(carol.id)).getInt == 0

  test "multipart uploads and file modifiers":
    let boundary = "----nimbaseTestBoundary"
    let mpct = "multipart/form-data; boundary=" & boundary
    var body = multipartBody(boundary,
      @[("title", "My Album")],
      @[("cover", "hello.txt", "text/plain", "hello world")])
    var res = request(app, "POST", "/api/collections/albums/records", "", body,
      @[("Content-Type", mpct)])
    check res.status == 200
    var j = bodyJson(res)
    let albumId = j["id"].getStr
    let coverName = j["cover"].getStr
    check coverName.startsWith("hello_")
    check coverName.endsWith(".txt")
    check fileExists(app.dataPath("storage", albums.id, albumId, coverName))

    # upload another file with append modifier
    body = multipartBody(boundary, @[],
      @[("photos+", "one.png", "image/png", "PNGDATA")])
    res = request(app, "PATCH", "/api/collections/albums/records/" & albumId, "",
      body, @[("Content-Type", mpct)])
    check res.status == 200
    j = bodyJson(res)
    check j["photos"].kind == JArray and j["photos"].len == 1
    let photos1 = j["photos"][0].getStr
    check photos1.startsWith("one_")

    # separate photos create then prepend
    let boundary2 = "----nimbaseTestBoundary2"
    let mpct2 = "multipart/form-data; boundary=" & boundary2
    body = multipartBody(boundary2, @[("title", "Second")],
      @[("photos", "second.jpg", "image/jpeg", "JPGDATA")])
    res = request(app, "POST", "/api/collections/albums/records", "", body,
      @[("Content-Type", mpct2)])
    check res.status == 200
    let album2Id = bodyJson(res)["id"].getStr
    let firstPhoto = bodyJson(res)["photos"][0].getStr
    check firstPhoto.startsWith("second_")
    # replace via JSON text name preserves existing
    let boundary3 = "----nimbaseTestBoundary3"
    let mpct3 = "multipart/form-data; boundary=" & boundary3
    body = multipartBody(boundary3,
      @[("title", "Second"), ("photos", firstPhoto)],
      @[("photos", "third.png", "image/png", "PNG3")])
    res = request(app, "PATCH", "/api/collections/albums/records/" & album2Id, "",
      body, @[("Content-Type", mpct3)])
    check res.status == 200
    let photosArr = bodyJson(res)["photos"]
    check photosArr.kind == JArray and photosArr.len == 2
    var names: seq[string] = @[]
    for item in photosArr.elems: names.add item.getStr
    check firstPhoto in names
    check names[^1].startsWith("third_")

    # @jsonPayload with multipart
    posts = app.findCollection("posts")
    posts.createRule = some("@request.body.testPayload = 123")
    saveCollection(app, posts)
    let boundary4 = "----nimbaseTestBoundary4"
    body = multipartBody(boundary4,
      @[("@jsonPayload", """{"title":"MpRule","testPayload":123}""")], @[])
    res = request(app, "POST", "/api/collections/posts/records", "", body,
      @[("Content-Type", "multipart/form-data; boundary=" & boundary4)])
    check res.status == 200
    check bodyJson(res)["title"].getStr == "MpRule"

  test "API expand rules, email visibility and back relations":
    var res = request(app, "GET", "/api/collections/posts/records/" & p1.id &
      "?expand=author,comments_via_post,missing")
    check res.status == 200
    var body = bodyJson(res)
    check body.hasKey("expand")
    check body["expand"].hasKey("author")
    check body["expand"]["author"]["id"].getStr == alice.id
    check not body["expand"]["author"].hasKey("email") # guest, emailVisibility false
    check body["expand"].hasKey("comments_via_post")
    check body["expand"]["comments_via_post"].kind == JArray

    res = request(app, "GET", "/api/collections/posts/records/" & p1.id &
      "?expand=author", aliceToken)
    check res.status == 200
    body = bodyJson(res)
    check body["expand"]["author"]["email"].getStr == "alice@example.com"

    res = request(app, "GET", "/api/collections/posts/records/" & p1.id &
      "?expand=author", bobToken)
    check res.status == 200
    body = bodyJson(res)
    check body["expand"]["author"]["email"].getStr == "alice@example.com"

    res = request(app, "GET", "/api/collections/posts/records/" & p1.id &
      "?expand=author", suToken)
    check res.status == 200
    body = bodyJson(res)
    check body["expand"]["author"]["email"].getStr == "alice@example.com"

    # hidden relation field: non-super cannot expand, superuser can
    res = request(app, "GET", "/api/collections/posts/records/" & p1.id &
      "?expand=secret_author")
    check res.status == 200
    body = bodyJson(res)
    check not body.hasKey("expand") or not body["expand"].hasKey("secret_author")

    res = request(app, "GET", "/api/collections/posts/records/" & p1.id &
      "?expand=secret_author", suToken)
    check res.status == 200
    body = bodyJson(res)
    check body["expand"].hasKey("secret_author")
    check body["expand"]["secret_author"]["id"].getStr == alice.id

    # viewRule with @request.context = 'expand'
    res = request(app, "GET", "/api/collections/posts/records/" & p1.id &
      "?expand=context_ref")
    check res.status == 200
    body = bodyJson(res)
    check body["expand"].hasKey("context_ref")
    check body["expand"]["context_ref"]["id"].getStr == ctxRec.id

    # expand on list
    res = request(app, "GET", "/api/collections/posts/records?expand=author")
    check res.status == 200
    body = bodyJson(res)
    var foundExpand = false
    for item in body["items"].elems:
      if item["id"].getStr == p1.id:
        check item["expand"]["author"]["id"].getStr == alice.id
        foundExpand = true
    check foundExpand

  test "hooks: enrich, request hooks, next semantics and custom results":
    var enrichCount = 0
    app.onRecordEnrich.bindFn(proc (e: RecordEnrichEvent) =
      inc enrichCount
      e.record.customData = %*{"customKey": "enriched"}
      e.next())

    var res = request(app, "GET", "/api/collections/posts/records/" & p1.id)
    check res.status == 200
    check bodyJson(res)["customKey"].getStr == "enriched"
    check enrichCount == 1

    var listHookCount = 0
    app.onRecordsListRequest.bindFn(proc (e: RecordsListRequestEvent) =
      inc listHookCount
      e.result["custom"] = %"ok"
      e.next())
    res = request(app, "GET", "/api/collections/posts/records")
    check res.status == 200
    check bodyJson(res)["custom"].getStr == "ok"
    check listHookCount == 1

    var viewHookCount = 0
    var createHookCount = 0
    app.onRecordViewRequest.bindFn(proc (e: RecordRequestEvent) =
      inc viewHookCount
      e.next())
    app.onRecordCreateRequest.bindFn(proc (e: RecordRequestEvent) =
      inc createHookCount
      e.record.set("title", %"HookedTitle")
      e.next())
    res = request(app, "GET", "/api/collections/posts/records/" & p1.id)
    check res.status == 200 and viewHookCount == 1
    res = request(app, "POST", "/api/collections/posts/records", "",
      """{"title":"Original"}""")
    check res.status == 200
    check bodyJson(res)["title"].getStr == "HookedTitle"
    check createHookCount == 1

    # hook that doesn't call next prevents finalizer and writes custom response
    app.onRecordViewRequest.bind(HookHandler[RecordRequestEvent](
      id: "customViewStop", priority: 0,
      fn: proc (e: RecordRequestEvent) =
        e.json(200, %*{"stopped": true})))
    res = request(app, "GET", "/api/collections/posts/records/" & p1.id)
    check res.status == 200
    check bodyJson(res)["stopped"].getBool == true
    app.onRecordViewRequest.unbind("customViewStop")

    # hook raising after next overrides success response
    app.onRecordsListRequest.bind(HookHandler[RecordsListRequestEvent](
      id: "listTxError", priority: 0,
      fn: proc (e: RecordsListRequestEvent) =
        e.next()
        raise badRequestError("TX_ERROR")))
    res = request(app, "GET", "/api/collections/posts/records")
    check res.status == 400
    check bodyJson(res)["message"].getStr == "TX_ERROR."
    app.onRecordsListRequest.unbind("listTxError")

  test "rate limit collection action":
    var cfg = app.settings["rateLimits"]
    cfg["enabled"] = %true
    var rules = cfg["rules"]
    rules.add %*{"label": "posts:list", "audience": "", "duration": 10,
                 "maxRequests": 0}
    cfg["rules"] = rules
    app.settings["rateLimits"] = cfg
    var res = request(app, "GET", "/api/collections/posts/records")
    check res.status == 429
    check bodyJson(res)["message"].getStr == "Too Many Requests."
    check bodyJson(res)["data"].kind == JObject and bodyJson(res)["data"].len == 0
    res = request(app, "GET", "/api/collections/posts/records", suToken)
    check res.status == 200
