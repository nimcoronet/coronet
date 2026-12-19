import std/[unittest, os, json, strutils, options, tables, algorithm, sequtils]
import coronet/core/[types, app, collections, collections_db, records, tokens,
                    request, fields]
import coronet/apis/[server, middlewares, openapi]

const DataDir = "tmp/test_openapi"

proc newTestApp(): App =
  removeDir(DataDir)
  result = newApp(AppConfig(dataDir: DataDir))
  result.bootstrap()
  result.router.bindMw(loadAuthToken())
  let api = result.router.group("/api")
  bindOpenApi(result, api)

proc makeSuperuser(app: App, email = "admin@example.com"): Record =
  let c = app.findCollection(CollectionNameSuperusers)
  result = newRecord(c)
  result.set(FieldNameEmail, newJString(email))
  result.setPassword("1234567890")
  saveRecord(app, result)

proc makeUser(app: App, c: Collection, email, password: string): Record =
  result = newRecord(c)
  result.set(FieldNameEmail, newJString(email))
  result.setPassword(password)
  saveRecord(app, result)

proc request(app: App, httpMethod, url, token = ""): Response =
  var hs: seq[(string, string)]
  if token.len > 0:
    hs.add(("Authorization", "Bearer " & token))
  testRequest(app, httpMethod, url, "", hs)

proc buildSchema(app: App) =
  # auth collection with OTP + OAuth2 + custom identity field + anonymous auth
  var members = newCollection(CollectionTypeAuth, "members")
  members.fields.add TextField(id: "text_username", name: "username")
  members.fields.add TextField(id: "text_name", name: "name")
  members.indexes.add "CREATE UNIQUE INDEX `idx_members_username` ON `members` (`username`)"
  members.listRule = some("")
  members.viewRule = some("")
  members.createRule = some("")
  members.updateRule = some("id = @request.auth.id")
  members.deleteRule = some("id = @request.auth.id")
  members.authOptions["passwordAuth"]["identityFields"] = %*["email", "username"]
  members.authOptions["otp"]["enabled"] = %true
  members.authOptions["oauth2"]["enabled"] = %true
  saveCollection(app, members)

  # second auth collection with most optional methods disabled
  var gated = newCollection(CollectionTypeAuth, "gated")
  gated.authOptions["passwordAuth"]["enabled"] = %false
  gated.listRule = some("")
  gated.viewRule = some("")
  saveCollection(app, gated)

  # base collection covering every field type (with file fields)
  var articles = newCollection(CollectionTypeBase, "articles")
  articles.fields.add TextField(id: "text_title", name: "title", required: true)
  articles.fields.add TextField(id: "text_slug", name: "slug", hidden: true)
  articles.fields.add EditorField(id: "editor_body", name: "body")
  articles.fields.add EmailField(id: "email_contact", name: "contact")
  articles.fields.add UrlField(id: "url_home", name: "homepage")
  articles.fields.add SelectField(id: "select_status", name: "status",
    values: @["draft", "published"], maxSelect: 1)
  articles.fields.add SelectField(id: "select_tags", name: "tags",
    values: @["news", "tech", "other"], maxSelect: 3)
  articles.fields.add NumberField(id: "num_views", name: "views", onlyInt: true)
  articles.fields.add BoolField(id: "bool_published", name: "published")
  articles.fields.add DateField(id: "date_published", name: "publishedAt")
  articles.fields.add AutodateField(id: "auto_created", name: "created",
    system: true, onCreate: true)
  articles.fields.add AutodateField(id: "auto_updated", name: "updated",
    system: true, onCreate: true, onUpdate: true)
  articles.fields.add JsonField(id: "json_meta", name: "meta")
  articles.fields.add FileField(id: "file_cover", name: "cover", maxSelect: 1)
  articles.fields.add FileField(id: "file_gallery", name: "gallery", maxSelect: 3)
  articles.fields.add RelationField(id: "rel_author", name: "author",
    collectionId: app.findCollection("members").id, maxSelect: 1)
  articles.fields.add RelationField(id: "rel_editors", name: "editors",
    collectionId: app.findCollection("members").id, maxSelect: 3)
  articles.fields.add PasswordField(id: "password_secret", name: "secretPass")
  articles.fields.add GeoPointField(id: "geo_location", name: "location")
  articles.listRule = some("published = true")
  articles.viewRule = some("")
  articles.createRule = some("@request.auth.id != ''")
  articles.updateRule = some("author = @request.auth.id")
  articles.deleteRule = none(string)
  saveCollection(app, articles)

  # base collection with nil rules (superuser only) and no file fields
  var locked = newCollection(CollectionTypeBase, "locked")
  locked.fields.add TextField(id: "text_title", name: "title")
  saveCollection(app, locked)

  # view collection (only list/view)
  var view = newCollection(CollectionTypeView, "article_view")
  view.viewQuery = "SELECT id, title FROM articles"
  view.listRule = some("")
  view.viewRule = some("")
  saveCollection(app, view)

  app.anonymousAuth["members"] = 7

proc resolvePointer(doc: JsonNode, refStr: string): bool =
  if not refStr.startsWith("#/"): return false
  var cur = doc
  for raw in refStr[2 .. ^1].split('/'):
    let part = raw.replace("~1", "/").replace("~0", "~")
    if cur.isNil: return false
    case cur.kind
    of JObject:
      if not cur.hasKey(part): return false
      cur = cur[part]
    of JArray:
      var idx: int
      try: idx = parseInt(part)
      except ValueError: return false
      if idx < 0 or idx >= cur.elems.len: return false
      cur = cur.elems[idx]
    else:
      return false
  true

proc checkAllRefs(doc: JsonNode): tuple[count: int, missing: seq[string]] =
  var count = 0
  var missing: seq[string] = @[]
  proc walk(node: JsonNode) =
    if node.isNil: return
    case node.kind
    of JObject:
      for k, v in node.pairs:
        if k == "$ref" and v.kind == JString:
          inc count
          if not resolvePointer(doc, v.str):
            missing.add v.str
        else:
          walk(v)
    of JArray:
      for item in node.elems: walk(item)
    else: discard
  walk(doc)
  result = (count, missing)

proc paramNames(op: JsonNode): seq[string] =
  result = @[]
  if op.hasKey("parameters"):
    for p in op["parameters"].elems:
      result.add p["name"].getStr

proc mediaTypes(op: JsonNode): seq[string] =
  result = @[]
  if op.hasKey("requestBody") and op["requestBody"]["content"].kind == JObject:
    for k in op["requestBody"]["content"].keys:
      result.add k

suite "openapi":
  var app: App
  var suToken, userToken: string

  setup:
    app = newTestApp()
    let su = makeSuperuser(app)
    suToken = newAuthToken(app, su)
    buildSchema(app)
    let members = app.findCollection("members")
    let member = makeUser(app, members, "user@example.com", "12345678")
    userToken = newAuthToken(app, member)

  teardown:
    app.close()
    removeDir(DataDir)

  test "document structure, version and security scheme":
    let doc = buildOpenApi(app, "http://127.0.0.1:8090")
    check doc["openapi"].getStr == "3.1.0"
    check doc["servers"][0]["url"].getStr == "http://127.0.0.1:8090"
    check doc["components"]["securitySchemes"]["apiKey"]["type"].getStr == "apiKey"
    check doc["components"]["securitySchemes"]["apiKey"]["in"].getStr == "header"
    check doc["components"]["securitySchemes"]["apiKey"]["name"].getStr == "Authorization"
    let err = doc["components"]["schemas"]["Error"]
    check err["properties"].hasKey("status")
    check err["properties"].hasKey("message")
    check err["properties"].hasKey("data")
    check $parseJson($doc) == $doc
    # deterministic
    check $buildOpenApi(app, "http://127.0.0.1:8090") == $doc

  test "paths per collection type":
    let paths = buildOpenApi(app)["paths"]
    # base collection: full CRUD
    let basePath = "/api/collections/articles/records"
    check paths.hasKey(basePath)
    check paths[basePath].hasKey("get")
    check paths[basePath].hasKey("post")
    check paths.hasKey(basePath & "/{id}")
    check paths[basePath & "/{id}"].hasKey("get")
    check paths[basePath & "/{id}"].hasKey("patch")
    check paths[basePath & "/{id}"].hasKey("delete")
    # view collection: list/view only
    let viewPath = "/api/collections/article_view/records"
    check paths.hasKey(viewPath)
    check paths[viewPath].hasKey("get")
    check not paths[viewPath].hasKey("post")
    check paths.hasKey(viewPath & "/{id}")
    check paths[viewPath & "/{id}"].hasKey("get")
    check not paths[viewPath & "/{id}"].hasKey("patch")
    check not paths[viewPath & "/{id}"].hasKey("delete")
    # system collections: _superusers auth endpoints only, no records CRUD
    check paths.hasKey("/api/collections/_superusers/auth-with-password")
    check not paths.hasKey("/api/collections/_superusers/records")
    check not paths.hasKey("/api/collections/_mfas/records")
    check not paths.hasKey("/api/collections/_externalAuths/records")
    # shared endpoints
    for p in ["/api/health", "/api/files/token",
              "/api/files/{collection}/{recordId}/{filename}",
              "/api/realtime", "/api/batch", "/api/openapi.json"]:
      check paths.hasKey(p)
    for p in ["/api/collections", "/api/settings", "/api/logs",
              "/api/backups", "/api/crons", "/api/sql"]:
      check paths.hasKey(p)
    # superuser-only shared operations declare the security scheme
    check paths["/api/settings"]["get"].hasKey("security")
    check paths["/api/backups"]["get"].hasKey("security")

  test "list query parameters":
    let op = buildOpenApi(app)["paths"]["/api/collections/articles/records"]["get"]
    let names = paramNames(op)
    for p in ["page", "perPage", "sort", "filter", "expand", "fields", "skipTotal"]:
      check p in names
    let env = op["responses"]["200"]["content"]["application/json"]["schema"]
    check env["type"].getStr == "object"
    for k in ["page", "perPage", "totalItems", "totalPages", "items"]:
      check env["properties"].hasKey(k)
    check env["properties"]["items"]["items"]["$ref"].getStr ==
      "#/components/schemas/articlesRecord"

  test "response schemas per field type, hidden/password excluded":
    let schemas = buildOpenApi(app)["components"]["schemas"]
    let props = schemas["articlesRecord"]["properties"]
    check props["id"]["type"].getStr == "string"
    check props["collectionId"]["type"].getStr == "string"
    check props["collectionName"]["type"].getStr == "string"
    check props["created"]["type"].getStr == "string"
    check props["created"]["format"].getStr == "date-time"
    check props["updated"]["type"].getStr == "string"
    check props["title"]["type"].getStr == "string"
    check not props.hasKey("slug")          # hidden field excluded
    check not props.hasKey("secretPass")    # password excluded from responses
    check props["body"]["type"].getStr == "string"
    check props["contact"]["type"].getStr == "string"
    check props["contact"]["format"].getStr == "email"
    check props["homepage"]["type"].getStr == "string"
    check props["homepage"]["format"].getStr == "uri"
    check props["status"]["type"].getStr == "string"
    check props["status"]["enum"].elems.len == 2
    check props["tags"]["type"].getStr == "array"
    check props["tags"]["items"]["enum"].elems.len == 3
    check props["views"]["type"].getStr == "number"
    check props["published"]["type"].getStr == "boolean"
    check props["publishedAt"]["type"].getStr == "string"
    check props["publishedAt"]["format"].getStr == "date-time"
    check props["meta"].hasKey("description")
    check not props["meta"].hasKey("type")   # any JSON value
    check props["cover"]["type"].getStr == "string"
    check props["gallery"]["type"].getStr == "array"
    check props["gallery"]["items"]["type"].getStr == "string"
    check props["author"]["type"].getStr == "string"
    check props["editors"]["type"].getStr == "array"
    check props["location"]["type"].getStr == "object"
    check props["location"]["properties"].hasKey("lon")
    check props["location"]["properties"].hasKey("lat")
    check props.hasKey("expand")
    # request schemas include password as write-only and hidden custom fields
    let createProps = schemas["articlesCreateRequest"]["properties"]
    check createProps["secretPass"]["writeOnly"].getBool
    check createProps["slug"].kind == JObject
    check "title" in schemas["articlesCreateRequest"]["required"].elems.mapIt(it.getStr)
    check schemas["articlesUpdateRequest"]["required"].elems.len == 0
    # auth schema includes email fields
    let memberProps = schemas["membersRecord"]["properties"]
    check memberProps.hasKey("email")
    check memberProps.hasKey("emailVisibility")
    check memberProps.hasKey("verified")
    check memberProps["emailVisibility"]["type"].getStr == "boolean"
    check not memberProps.hasKey("tokenKey")
    check not memberProps.hasKey("password")

  test "request bodies: JSON always, multipart only with file fields":
    let paths = buildOpenApi(app)["paths"]
    let artCreate = paths["/api/collections/articles/records"]["post"]
    let artTypes = mediaTypes(artCreate)
    check "application/json" in artTypes
    check "multipart/form-data" in artTypes
    let mp = artCreate["requestBody"]["content"]["multipart/form-data"]["schema"]
    check mp["properties"]["cover"]["format"].getStr == "binary"
    check mp["properties"]["gallery"]["items"]["format"].getStr == "binary"
    let artUpdate = paths["/api/collections/articles/records/{id}"]["patch"]
    check "multipart/form-data" in mediaTypes(artUpdate)
    let lockedCreate = paths["/api/collections/locked/records"]["post"]
    let lockedTypes = mediaTypes(lockedCreate)
    check lockedTypes == @["application/json"]

  test "API rules descriptions and x-coronet-rules extension":
    let paths = buildOpenApi(app)["paths"]
    let listOp = paths["/api/collections/articles/records"]["get"]
    check listOp["x-coronet-rules"]["listRule"].getStr == "published = true"
    check "published = true" in listOp["description"].getStr
    let deleteOp = paths["/api/collections/articles/records/{id}"]["delete"]
    check deleteOp["x-coronet-rules"]["deleteRule"].kind == JNull
    check "null = superuser only" in deleteOp["description"].getStr
    let lockedList = paths["/api/collections/locked/records"]["get"]
    check lockedList["x-coronet-rules"]["listRule"].kind == JNull
    check "null = superuser only" in lockedList["description"].getStr
    let viewOp = paths["/api/collections/article_view/records/{id}"]["get"]
    check viewOp["x-coronet-rules"]["viewRule"].getStr == ""
    check "\"\" = public" in viewOp["description"].getStr

  test "auth endpoints depend on authOptions and anonymous config":
    let paths = buildOpenApi(app)["paths"]
    let m = "/api/collections/members"
    for p in [m & "/auth-methods", m & "/auth-with-password",
              m & "/auth-refresh", m & "/request-otp", m & "/auth-with-otp",
              m & "/auth-with-oauth2", m & "/request-password-reset",
              m & "/confirm-password-reset", m & "/request-verification",
              m & "/confirm-verification", m & "/request-email-change",
              m & "/confirm-email-change", m & "/auth-anonymous",
              m & "/upgrade-anonymous", m & "/impersonate/{id}"]:
      check paths.hasKey(p)
    let pwdOp = paths[m & "/auth-with-password"]["post"]
    check pwdOp["x-identity-fields"].elems.mapIt(it.getStr) == @["email", "username"]
    let reqProps = pwdOp["requestBody"]["content"]["application/json"]["schema"]["properties"]
    check "email" in reqProps["identityField"]["enum"].elems.mapIt(it.getStr)
    check "username" in reqProps["identityField"]["enum"].elems.mapIt(it.getStr)
    # disabled methods are absent for the gated collection
    let g = "/api/collections/gated"
    check paths.hasKey(g & "/auth-methods")
    check paths.hasKey(g & "/auth-refresh")
    check not paths.hasKey(g & "/auth-with-password")
    check not paths.hasKey(g & "/request-otp")
    check not paths.hasKey(g & "/auth-with-otp")
    check not paths.hasKey(g & "/auth-with-oauth2")
    check not paths.hasKey(g & "/request-password-reset")
    check not paths.hasKey(g & "/auth-anonymous")
    # superuser collection has password auth but no verification/email change
    let s = "/api/collections/_superusers"
    check paths.hasKey(s & "/auth-with-password")
    check not paths.hasKey(s & "/request-verification")
    check not paths.hasKey(s & "/request-email-change")

  test "every $ref resolves":
    let doc = buildOpenApi(app)
    let refs = checkAllRefs(doc)
    check refs.count > 20
    check refs.missing.len == 0

  test "route access control and public toggle":
    let res = request(app, "GET", "/api/openapi.json", suToken)
    check res.status == 200
    check res.headers["Content-Type"] == "application/json"
    let body = parseJson(res.body)
    check body["openapi"].getStr == "3.1.0"
    check body["paths"].hasKey("/api/collections/articles/records")

    let guest = request(app, "GET", "/api/openapi.json")
    check guest.status == 401
    check parseJson(guest.body)["message"].getStr ==
      "The request requires valid record authorization token."

    let user = request(app, "GET", "/api/openapi.json", userToken)
    check user.status == 403
    check parseJson(user.body)["message"].getStr ==
      "The authorized record is not allowed to perform this action."

    setOpenApiPublic(app, true)
    check openApiPublic(app)
    let pub = request(app, "GET", "/api/openapi.json")
    check pub.status == 200
    check parseJson(pub.body)["openapi"].getStr == "3.1.0"

    setOpenApiPublic(app, false)
    check not openApiPublic(app)
    check request(app, "GET", "/api/openapi.json").status == 401
    # store key is the documented switch
    app.store["coronet.openapi.public"] = %true
    check request(app, "GET", "/api/openapi.json").status == 200
    app.store["coronet.openapi.public"] = %false
    check request(app, "GET", "/api/openapi.json").status == 401
