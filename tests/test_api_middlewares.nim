import std/[unittest, json, os, tables, httpcore]
import coronet/core/[app, types, request, records, tokens, collections_db, logs]
import coronet/apis/[server, helpers, middlewares]

const DataDir = "tmp/test_api_middlewares"

proc freshApp(): App =
  removeDir(DataDir)
  result = newApp(AppConfig(dataDir: DataDir))
  result.bootstrap()

proc makeSuperuser(app: App, email = "admin@example.com"): Record =
  let c = app.findCollection(CollectionNameSuperusers)
  result = newRecord(c)
  result.set(FieldNameEmail, %email)
  result.setPassword("1234567890")
  saveRecord(app, result)

proc makeUser(app: App, email = "user@example.com"): Record =
  let c = app.findCollection("users")
  result = newRecord(c)
  result.set(FieldNameEmail, %email)
  result.setPassword("12345678")
  saveRecord(app, result)

proc headerValues(res: Response, key: string): seq[string] =
  if res.headers.isNil or not res.headers.hasKey(key):
    return @[]
  seq[string](res.headers[key])

proc bodyJson(res: Response): JsonNode =
  parseJson(res.body)

proc okHandler(e: RequestEvent) =
  e.str(200, "ok")

proc authString(e: RequestEvent): string =
  if e.auth.isNil:
    return ""
  (if e.auth.collection.isNil: "" else: e.auth.collection.name) & ":" & e.auth.id

suite "api helpers":
  test "inherit copies base request event fields":
    let app = freshApp()
    defer: app.close()

    let req = newRequest("POST", "/test?q=1", "{\"a\":1}")
    let res = Response(headers: newHttpHeaders())
    let base = newRequestEventBase(app, req, res)
    base.auth = makeUser(app)
    base.bodyData = %*{"a": 1}
    base.bodyFiles = @[UploadedFile(fieldName: "f", filename: "a.txt",
                                    contentType: "text/plain", content: "hi")]
    base.store["k"] = %*{"v": 2}
    base.parsedBodyFlag = true

    let derived = RecordRequestEvent(collection: app.findCollection("users"))
    let inherited = inherit(base, derived)
    check inherited.app == app
    check inherited.request == req
    check inherited.response == res
    check inherited.auth == base.auth
    check inherited.bodyData == base.bodyData
    check inherited.bodyFiles.len == 1 and inherited.bodyFiles[0].filename == "a.txt"
    check inherited.store["k"]["v"].getInt == 2
    check inherited.parsedBodyFlag == true
    check inherited.collection.name == "users"

  test "requireCollection resolves by name/id and raises PB 404":
    let app = freshApp()
    defer: app.close()
    let req = Request(pathParams: @[("collection", "users")])
    let e = RequestEvent(app: app, request: req)
    check requireCollection(e).name == "users"

    let req2 = Request(pathParams: @[("collection", "_pb_users_auth_")])
    let e2 = RequestEvent(app: app, request: req2)
    check requireCollection(e2).name == "users"

    let req3 = Request(pathParams: @[("collection", "missing")])
    let e3 = RequestEvent(app: app, request: req3)
    var caught = false
    try:
      discard requireCollection(e3)
    except ApiError as err:
      caught = true
      check err.status == 404
      check err.msg == "Missing collection context."
    check caught

    let req4 = Request(pathParams: @[("cid", "users")])
    let e4 = RequestEvent(app: app, request: req4)
    check requireCollection(e4, "cid").name == "users"

  test "realIp trusts configured proxy headers with left/right selection":
    let app = freshApp()
    defer: app.close()

    proc mkEvent(headers: HttpHeaders): RequestEvent =
      let req = Request(headers: headers, remoteIp: "127.0.0.1",
                        realIp: "127.0.0.1")
      RequestEvent(app: app, request: req)

    var h = newHttpHeaders()
    h.add("CF-Connecting-IP", "1.2.3.4")
    h.add("CF-Connecting-IP", "1.1.1.1")
    h.add("Fly-Client-IP", "1.2.3.4")
    h.add("Fly-Client-IP", "1.1.1.2")
    h.add("X-Real-IP", "1.2.3.4")
    h.add("X-Real-IP", "1.1.1.3,1.1.1.4")
    h.add("X-Forwarded-For", "1.2.3.4")
    h.add("X-Forwarded-For", "invalid,1.1.1.5,1.1.1.6,invalid")

    check realIp(mkEvent(h)) == "127.0.0.1"
    app.settings["trustedProxy"]["headers"] = %*["header1", "header2"]
    check realIp(mkEvent(h)) == "127.0.0.1"

    app.settings["trustedProxy"]["headers"] =
      %*["header1", "x-real-ip", "x-forwarded-for"]
    app.settings["trustedProxy"]["useLeftmostIP"] = %false
    check realIp(mkEvent(h)) == "1.1.1.4"
    app.settings["trustedProxy"]["useLeftmostIP"] = %true
    check realIp(mkEvent(h)) == "1.1.1.3"

    app.settings["trustedProxy"]["headers"] = %*["header1", "x-forwarded-for"]
    app.settings["trustedProxy"]["useLeftmostIP"] = %false
    check realIp(mkEvent(h)) == "1.1.1.6"
    app.settings["trustedProxy"]["useLeftmostIP"] = %true
    check realIp(mkEvent(h)) == "1.1.1.5"

    # IPv6 is returned in expanded form
    var h6 = newHttpHeaders()
    h6["X-Forwarded-For"] = "::2"
    app.settings["trustedProxy"]["headers"] = %*["x-forwarded-for"]
    app.settings["trustedProxy"]["useLeftmostIP"] = %false
    check realIp(mkEvent(h6)) ==
      "0000:0000:0000:0000:0000:0000:0000:0002"

  test "isIPInList matches ips and CIDR subnets":
    check isIPInList(["127.0.0.1"], "127.0.0.1")
    check not isIPInList(["127.0.0.1"], "127.0.0.2")
    check isIPInList(["10.0.0.0/8"], "10.1.2.3")
    check not isIPInList(["10.0.0.0/8"], "11.0.0.1")
    check isIPInList(["2001:db8::/32"], "2001:db8::1")
    check not isIPInList(["2001:db8::/32"], "2001:db9::1")
    check not isIPInList([], "127.0.0.1")
    check not isIPInList(["invalid"], "127.0.0.1")

suite "api cors middleware":
  test "default wildcard cors behavior":
    let app = freshApp()
    defer: app.close()
    app.router.bindMw(cors())
    app.router.get("/cors", okHandler)

    # simple request without Origin
    let r1 = app.testRequest("GET", "/cors")
    check r1.status == 200
    check headerValues(r1, "Vary").len >= 1
    check "Origin" in headerValues(r1, "Vary")
    check not r1.headers.hasKey("Access-Control-Allow-Origin")

    # simple request with Origin
    let r2 = app.testRequest("GET", "/cors",
      headers = [("Origin", "http://example.com")])
    check r2.status == 200
    check r2.headers["Access-Control-Allow-Origin"] == "*"
    check "Origin" in headerValues(r2, "Vary")

    # preflight with Origin
    let r3 = app.testRequest("OPTIONS", "/cors", headers = [
      ("Origin", "http://example.com"),
      ("Access-Control-Request-Method", "GET"),
      ("Access-Control-Request-Headers", "Authorization,Content-Type")
    ])
    check r3.status == 204
    check r3.body == ""
    check r3.headers["Access-Control-Allow-Origin"] == "*"
    check r3.headers["Access-Control-Allow-Methods"] ==
      "GET,HEAD,PUT,PATCH,POST,DELETE"
    check r3.headers["Access-Control-Allow-Headers"] ==
      "Authorization, Content-Type"
    let vary3 = headerValues(r3, "Vary")
    check "Origin" in vary3
    check "Access-Control-Request-Method" in vary3
    check "Access-Control-Request-Headers" in vary3
    check not r3.headers.hasKey("Access-Control-Allow-Credentials")
    check not r3.headers.hasKey("Access-Control-Max-Age")

    # preflight without Origin still returns 204
    let r4 = app.testRequest("OPTIONS", "/cors")
    check r4.status == 204
    check not r4.headers.hasKey("Access-Control-Allow-Origin")
    check "Origin" in headerValues(r4, "Vary")

  test "custom origins, exact wildcard and glob matching":
    let app = freshApp()
    defer: app.close()
    app.router.bindMw(cors(@[
      "https://allowed.com", "https://*.example.com",
      "https://a.*.example.com"]))
    app.router.get("/cors", okHandler)

    let ok = app.testRequest("GET", "/cors",
      headers = [("Origin", "https://allowed.com")])
    check ok.status == 200
    check ok.headers["Access-Control-Allow-Origin"] == "https://allowed.com"

    let bad = app.testRequest("GET", "/cors",
      headers = [("Origin", "https://denied.com")])
    check bad.status == 200
    check not bad.headers.hasKey("Access-Control-Allow-Origin")

    let preBad = app.testRequest("OPTIONS", "/cors",
      headers = [("Origin", "https://denied.com")])
    check preBad.status == 204
    check not preBad.headers.hasKey("Access-Control-Allow-Origin")

    for origin in ["https://a.example.com", "https://a.b.example.com"]:
      let r = app.testRequest("GET", "/cors", headers = [("Origin", origin)])
      check r.status == 200
      check r.headers["Access-Control-Allow-Origin"] == origin

    let noMatch = app.testRequest("GET", "/cors",
      headers = [("Origin", "https://example.com")])
    check not noMatch.headers.hasKey("Access-Control-Allow-Origin")

    let wildcardMid = app.testRequest("GET", "/cors",
      headers = [("Origin", "https://a.b.example.com")])
    check wildcardMid.status == 200
    check wildcardMid.headers["Access-Control-Allow-Origin"] ==
      "https://a.b.example.com"

    # direct helper checks (ported from middlewares_cors_test.go)
    check exactWildcardMatch("http://example.com", "https://example.com") == false
    check exactWildcardMatch("abc://example.com", "abc://example.com") == true
    check exactWildcardMatch("https://a.example.com",
                             "https://*.example.com") == true
    check exactWildcardMatch("https://example.com",
                             "https://*.example.com") == false
    check exactWildcardMatch("https://a.b.example.com",
                             "https://a.*.example.com") == true
    check exactWildcardMatch("https://a.b", "https://a.*") == true
    check exactWildcardMatch("https://a.b.example", "https://a.*") == false

suite "api body limit middleware":
  test "enforces eager body size limit with PB 413 error":
    let app = freshApp()
    defer: app.close()
    app.router.bindMw(bodyLimit(10))
    app.router.post("/limited", proc (e: RequestEvent) =
      e.json(200, %*{"len": e.request.body.len}))

    let ok = app.testRequest("POST", "/limited", "12345678")
    check ok.status == 200
    check bodyJson(ok)["len"].getInt == 8

    let exact = app.testRequest("POST", "/limited", "1234567890")
    check exact.status == 200

    let tooBig = app.testRequest("POST", "/limited", "12345678901")
    check tooBig.status == 413
    let errBody = bodyJson(tooBig)
    check errBody["status"].getInt == 413
    check errBody["message"].getStr == "Request entity too large."
    check errBody["data"].kind == JObject
    check errBody["data"].len == 0

  test "limit <= 0 disables the check and route middleware applies":
    let app = freshApp()
    defer: app.close()
    app.router.bindMw(bodyLimit(0))
    app.router.post("/unlimited", proc (e: RequestEvent) =
      e.str(200, $e.request.body.len))
    let ok = app.testRequest("POST", "/unlimited", "123456789012345")
    check ok.status == 200
    check ok.body == "15"

    let route = app.router.post("/route-limited", proc (e: RequestEvent) =
      e.str(200, "ok"))
    route.bindMw(bodyLimit(5))
    check app.testRequest("POST", "/route-limited", "12345").status == 200
    check app.testRequest("POST", "/route-limited", "123456").status == 413

  test "route middleware with same id replaces inherited body limit":
    let app = freshApp()
    defer: app.close()
    app.router.bindMw(bodyLimit(10))
    let route = app.router.post("/override", proc (e: RequestEvent) =
      e.str(200, $e.request.body.len))
    route.bindMw(bodyLimit(20))
    let ok = app.testRequest("POST", "/override", "123456789012345")
    check ok.status == 200
    check ok.body == "15"
    let tooBig = app.testRequest("POST", "/override",
      "123456789012345678901")
    check tooBig.status == 413
    check bodyJson(tooBig)["message"].getStr == "Request entity too large."

suite "api auth middlewares":
  test "loadAuthToken and rejectUnknownToken":
    let app = freshApp()
    defer: app.close()
    app.router.bindMw(loadAuthToken())
    app.router.bindMw(rejectUnknownToken())
    app.router.get("/whoami", proc (e: RequestEvent) =
      let s = authString(e)
      e.str(200, if s.len == 0: "guest" else: s))

    let su = makeSuperuser(app)
    let user = makeUser(app)
    let suToken = newAuthToken(app, su)
    let userToken = newAuthToken(app, user)

    let guest = app.testRequest("GET", "/whoami")
    check guest.status == 200 and guest.body == "guest"

    let rSu = app.testRequest("GET", "/whoami",
      headers = [("Authorization", suToken)])
    check rSu.status == 200 and rSu.body == "_superusers:" & su.id

    let rUser = app.testRequest("GET", "/whoami",
      headers = [("Authorization", "BeArEr " & userToken)])
    check rUser.status == 200 and rUser.body == "users:" & user.id

    let invalid = app.testRequest("GET", "/whoami",
      headers = [("Authorization", "Bearer abc")])
    check invalid.status == 401
    check bodyJson(invalid)["message"].getStr ==
      "Missing or invalid authentication."
    check bodyJson(invalid)["data"].len == 0

  test "loadAuthToken alone ignores invalid tokens":
    let app = freshApp()
    defer: app.close()
    app.router.bindMw(loadAuthToken())
    app.router.get("/whoami", proc (e: RequestEvent) =
      let s = authString(e)
      e.str(200, if s.len == 0: "guest" else: s))

    let invalid = app.testRequest("GET", "/whoami",
      headers = [("Authorization", "Bearer invalid.token.value")])
    check invalid.status == 200
    check invalid.body == "guest"

  test "requireGuestOnly, requireAuth, requireSuperuserAuth":
    let app = freshApp()
    defer: app.close()
    app.router.bindMw(loadAuthToken())
    app.router.get("/guest-only", okHandler).bindMw(requireGuestOnly())
    app.router.get("/auth", okHandler).bindMw(requireAuth())
    app.router.get("/auth-users", okHandler).bindMw(requireAuth("users"))
    app.router.get("/auth-users-su", okHandler)
      .bindMw(requireAuth("users", "_superusers"))
    app.router.get("/su", okHandler).bindMw(requireSuperuserAuth())

    let su = makeSuperuser(app)
    let user = makeUser(app)
    let suToken = newAuthToken(app, su)
    let userToken = newAuthToken(app, user)

    check app.testRequest("GET", "/guest-only").status == 200
    let guestOnlyUser = app.testRequest("GET", "/guest-only",
      headers = [("Authorization", userToken)])
    check guestOnlyUser.status == 400
    check bodyJson(guestOnlyUser)["message"].getStr ==
      "The request can be accessed only by guests."
    let guestOnlySu = app.testRequest("GET", "/guest-only",
      headers = [("Authorization", suToken)])
    check guestOnlySu.status == 400

    let authGuest = app.testRequest("GET", "/auth")
    check authGuest.status == 401
    check bodyJson(authGuest)["message"].getStr ==
      "The request requires valid record authorization token."
    check app.testRequest("GET", "/auth",
      headers = [("Authorization", userToken)]).status == 200
    check app.testRequest("GET", "/auth",
      headers = [("Authorization", suToken)]).status == 200

    check app.testRequest("GET", "/auth-users",
      headers = [("Authorization", userToken)]).status == 200
    let authUsersSu = app.testRequest("GET", "/auth-users",
      headers = [("Authorization", suToken)])
    check authUsersSu.status == 403
    check bodyJson(authUsersSu)["message"].getStr ==
      "The authorized record is not allowed to perform this action."
    check app.testRequest("GET", "/auth-users-su",
      headers = [("Authorization", suToken)]).status == 200

    let suGuest = app.testRequest("GET", "/su")
    check suGuest.status == 401
    let suUser = app.testRequest("GET", "/su",
      headers = [("Authorization", userToken)])
    check suUser.status == 403
    check bodyJson(suUser)["message"].getStr ==
      "The authorized record is not allowed to perform this action."
    check app.testRequest("GET", "/su",
      headers = [("Authorization", suToken)]).status == 200

  test "requireSuperuserOrOwnerAuth":
    let app = freshApp()
    defer: app.close()
    app.router.bindMw(loadAuthToken())
    app.router.get("/owner/{id}", okHandler)
      .bindMw(requireSuperuserOrOwnerAuth())
    app.router.get("/owner-empty/{id}", okHandler)
      .bindMw(requireSuperuserOrOwnerAuth(""))
    app.router.get("/owner-custom/{test}", okHandler)
      .bindMw(requireSuperuserOrOwnerAuth("test"))

    let su = makeSuperuser(app)
    let user = makeUser(app)
    let suToken = newAuthToken(app, su)
    let userToken = newAuthToken(app, user)

    let guest = app.testRequest("GET", "/owner/" & user.id)
    check guest.status == 401
    check bodyJson(guest)["message"].getStr ==
      "The request requires superuser or record authorization token."

    let wrong = app.testRequest("GET", "/owner/otherid",
      headers = [("Authorization", userToken)])
    check wrong.status == 403
    check bodyJson(wrong)["message"].getStr ==
      "You are not allowed to perform this request."

    check app.testRequest("GET", "/owner/" & user.id,
      headers = [("Authorization", userToken)]).status == 200
    check app.testRequest("GET", "/owner-empty/" & user.id,
      headers = [("Authorization", userToken)]).status == 200
    check app.testRequest("GET", "/owner/whatever",
      headers = [("Authorization", suToken)]).status == 200

    let customWrong = app.testRequest("GET", "/owner-custom/otherid",
      headers = [("Authorization", userToken)])
    check customWrong.status == 403
    check app.testRequest("GET", "/owner-custom/" & user.id,
      headers = [("Authorization", userToken)]).status == 200

  test "requireSameCollectionContextAuth":
    let app = freshApp()
    defer: app.close()
    app.router.bindMw(loadAuthToken())
    app.router.get("/same/{collection}", okHandler)
      .bindMw(requireSameCollectionContextAuth())
    app.router.get("/same-custom/{test}", okHandler)
      .bindMw(requireSameCollectionContextAuth("test"))

    let su = makeSuperuser(app)
    let user = makeUser(app)
    let suToken = newAuthToken(app, su)
    let userToken = newAuthToken(app, user)

    let guest = app.testRequest("GET", "/same/users")
    check guest.status == 401
    check bodyJson(guest)["message"].getStr ==
      "The request requires valid record authorization token."

    check app.testRequest("GET", "/same/users",
      headers = [("Authorization", userToken)]).status == 200
    check app.testRequest("GET", "/same/_pb_users_auth_",
      headers = [("Authorization", userToken)]).status == 200

    let diff = app.testRequest("GET", "/same/_superusers",
      headers = [("Authorization", userToken)])
    check diff.status == 403
    check bodyJson(diff)["message"].getStr ==
      "The request requires auth record from users collection."

    let missing = app.testRequest("GET", "/same/missing",
      headers = [("Authorization", userToken)])
    check missing.status == 403
    check bodyJson(missing)["message"].getStr ==
      "The request requires auth record from users collection."

    check app.testRequest("GET", "/same/_superusers",
      headers = [("Authorization", suToken)]).status == 200
    let suWrong = app.testRequest("GET", "/same/users",
      headers = [("Authorization", suToken)])
    check suWrong.status == 403
    check bodyJson(suWrong)["message"].getStr ==
      "The request requires auth record from _superusers collection."

    check app.testRequest("GET", "/same-custom/users",
      headers = [("Authorization", userToken)]).status == 200
    check app.testRequest("GET", "/same-custom/_superusers",
      headers = [("Authorization", userToken)]).status == 403

  test "securityHeaders and superuserIPsWhitelist":
    let app = freshApp()
    defer: app.close()
    app.router.bindMw(loadAuthToken())
    app.router.bindMw(superuserIPsWhitelist())
    app.router.bindMw(securityHeaders())
    app.router.get("/secure", okHandler)

    let guest = app.testRequest("GET", "/secure")
    check guest.status == 200
    check guest.headers["X-XSS-Protection"] == "1; mode=block"
    check guest.headers["X-Content-Type-Options"] == "nosniff"
    check guest.headers["X-Frame-Options"] == "SAMEORIGIN"
    check guest.headers["Cross-Origin-Opener-Policy"] == "same-origin"

    let su = makeSuperuser(app)
    let suToken = newAuthToken(app, su)
    app.settings["trustedProxy"]["headers"] = %*["x-test-ip"]

    app.settings["superuserIPs"] = %*["0.0.0.0"]
    let blocked = app.testRequest("GET", "/secure",
      headers = [("Authorization", suToken), ("x-test-ip", "127.0.0.1")])
    check blocked.status == 403
    check bodyJson(blocked)["message"].getStr ==
      "You are not allowed to perform this request."
    check bodyJson(blocked)["data"].len == 0

    app.settings["superuserIPs"] = %*["0.0.0.0", "127.0.0.1"]
    check app.testRequest("GET", "/secure",
      headers = [("Authorization", suToken), ("x-test-ip", "127.0.0.1")]).status == 200

    app.settings["superuserIPs"] = %*[]
    check app.testRequest("GET", "/secure",
      headers = [("Authorization", suToken), ("x-test-ip", "127.0.0.1")]).status == 200

proc setupRateApp(rules: JsonNode, enabled = true): App =
  result = freshApp()
  result.router.bindMw(loadAuthToken())
  result.router.bindMw(rateLimit())
  result.settings["rateLimits"]["enabled"] = %enabled
  result.settings["rateLimits"]["rules"] = rules
  result.router.get("/norate", okHandler)
  result.router.get("/rate/a", okHandler)
  result.router.get("/rate/b", okHandler)
  result.router.post("/rate/b", okHandler)
  result.router.get("/rate/guest", okHandler)
  result.router.get("/rate/auth", okHandler)

suite "api rate limit middleware":

  test "fixed window rules and 429 response":
    let app = setupRateApp(%*[
      {"label": "/rate/", "audience": "", "duration": 1, "maxRequests": 2},
      {"label": "/rate/b", "audience": "", "duration": 1, "maxRequests": 3},
      {"label": "POST /rate/b", "audience": "", "duration": 1, "maxRequests": 1}
    ])
    defer: app.close()

    for i in 0 ..< 5:
      check app.testRequest("GET", "/norate").status == 200

    check app.testRequest("GET", "/rate/a").status == 200
    check app.testRequest("GET", "/rate/a").status == 200
    let limited = app.testRequest("GET", "/rate/a")
    check limited.status == 429
    let err = bodyJson(limited)
    check err["message"].getStr == "Too Many Requests."
    check err["data"].kind == JObject and err["data"].len == 0
    check app.testRequest("GET", "/rate/a").status == 429

    sleep(1100)
    check app.testRequest("GET", "/rate/a").status == 200
    check app.testRequest("GET", "/rate/a").status == 200
    check app.testRequest("GET", "/rate/a").status == 429

    # /rate/b has a direct rule with max 3
    check app.testRequest("GET", "/rate/b").status == 200
    check app.testRequest("GET", "/rate/b").status == 200
    check app.testRequest("GET", "/rate/b").status == 200
    check app.testRequest("GET", "/rate/b").status == 429

    # POST /rate/b has its own direct rule max 1
    check app.testRequest("POST", "/rate/b").status == 200
    check app.testRequest("POST", "/rate/b").status == 429

  test "audience rules for guest and authenticated requests":
    let app = setupRateApp(%*[
      {"label": "/rate/", "audience": "", "duration": 5, "maxRequests": 2},
      {"label": "/rate/auth", "audience": "@auth", "duration": 5, "maxRequests": 1},
      {"label": "/rate/guest", "audience": "@guest", "duration": 5, "maxRequests": 1}
    ])
    defer: app.close()
    let user = makeUser(app)
    let userToken = newAuthToken(app, user)

    # guest on "/rate/auth" falls back to the "/rate/" rule (max 2)
    check app.testRequest("GET", "/rate/auth").status == 200
    check app.testRequest("GET", "/rate/auth").status == 200
    check app.testRequest("GET", "/rate/auth").status == 429

    app.store.del("__pbRateLimiters__")
    # authenticated on "/rate/auth" matches the @auth rule (max 1)
    check app.testRequest("GET", "/rate/auth",
      headers = [("Authorization", userToken)]).status == 200
    check app.testRequest("GET", "/rate/auth",
      headers = [("Authorization", userToken)]).status == 429

    app.store.del("__pbRateLimiters__")
    # guest on "/rate/guest" matches the @guest rule (max 1)
    check app.testRequest("GET", "/rate/guest").status == 200
    check app.testRequest("GET", "/rate/guest").status == 429

    app.store.del("__pbRateLimiters__")
    # authenticated on "/rate/guest" falls back to "/rate/" (max 2)
    check app.testRequest("GET", "/rate/guest",
      headers = [("Authorization", userToken)]).status == 200
    check app.testRequest("GET", "/rate/guest",
      headers = [("Authorization", userToken)]).status == 200
    check app.testRequest("GET", "/rate/guest",
      headers = [("Authorization", userToken)]).status == 429

  test "disabled, superuser and excluded IPs skip checks":
    let app = setupRateApp(%*[
      {"label": "/rate", "audience": "", "duration": 5, "maxRequests": 1}
    ])
    defer: app.close()
    app.router.get("/rate", okHandler)
    let su = makeSuperuser(app)
    let suToken = newAuthToken(app, su)

    check app.testRequest("GET", "/rate").status == 200
    check app.testRequest("GET", "/rate").status == 429
    check app.testRequest("GET", "/rate").status == 429

    app.settings["rateLimits"]["enabled"] = %false
    for i in 0 ..< 3:
      check app.testRequest("GET", "/rate").status == 200

    app.settings["rateLimits"]["enabled"] = %true
    for i in 0 ..< 3:
      check app.testRequest("GET", "/rate",
        headers = [("Authorization", suToken)]).status == 200

    app.store.del("__pbRateLimiters__")
    app.settings["rateLimits"]["excludedIPs"] = %*["10.0.0.0", "10.0.0.1/32"]
    app.settings["trustedProxy"]["headers"] = %*["x-test-ip"]

    # non-matching IP is still limited
    check app.testRequest("GET", "/rate",
      headers = [("x-test-ip", "127.0.0.1")]).status == 200
    check app.testRequest("GET", "/rate",
      headers = [("x-test-ip", "127.0.0.1")]).status == 429

    app.store.del("__pbRateLimiters__")
    # exact and subnet excluded IPs are skipped
    for ip in ["10.0.0.0", "10.0.0.1"]:
      app.store.del("__pbRateLimiters__")
      for i in 0 ..< 3:
        check app.testRequest("GET", "/rate",
          headers = [("x-test-ip", ip)]).status == 200

proc clearLogs(app: App) =
  app.flushLogs()
  discard app.auxDb.exec("DELETE FROM `_logs`")
  app.pendingLogs.setLen(0)

proc logsOf(app: App): seq[tuple[level: int, message: string, data: JsonNode]] =
  app.flushLogs()
  result = @[]
  for row in app.auxDb.query(
      "SELECT level, message, data FROM `_logs` ORDER BY rowid ASC"):
    result.add((row["level"].getInt.int,
                row["message"].getStr,
                parseJson(row["data"].getStr)))

proc setupLogApp(): App =
  result = freshApp()
  result.router.bindMw(activityLogger())
  result.router.bindMw(loadAuthToken())
  result.router.get("/log-ok", okHandler)
  result.router.get("/log-error", proc (e: RequestEvent) =
    raise badRequestError("Boom."))
  result.router.get("/log-meta", proc (e: RequestEvent) =
    e.store[RequestEventKeyLogMeta] = %*{"x": 1}
    e.json(201, %*{"ok": true}))
  result.router.get("/log-skip", okHandler)
    .bindMw(skipSuccessActivityLog())
  result.router.get("/log-skip-error", proc (e: RequestEvent) =
    raise badRequestError("Skipped error."))
    .bindMw(skipSuccessActivityLog())

suite "api activity logger middleware":

  test "logs successful and failed requests with PB data keys":
    let app = setupLogApp()
    defer: app.close()

    let ok = app.testRequest("GET", "/log-ok?a=1&b=2",
      headers = [("Referer", "http://ref.test/x"), ("User-Agent", "TestAgent")])
    check ok.status == 200
    var rows = logsOf(app)
    check rows.len == 1
    check rows[0].level == LogLevelInfo
    check rows[0].message == "GET /log-ok?a=1&b=2"
    let d = rows[0].data
    check d["type"].getStr == "request"
    check d["url"].getStr == "/log-ok?a=1&b=2"
    check d["method"].getStr == "GET"
    check d["status"].getInt == 200
    check d["referer"].getStr == "http://ref.test/x"
    check d["userAgent"].getStr == "TestAgent"
    check d["auth"].getStr == ""
    check not d.hasKey("authId")
    check d["userIP"].getStr == "127.0.0.1"
    check d["remoteIP"].getStr == "127.0.0.1"
    check d.hasKey("execTime")
    check not d.hasKey("error")

    clearLogs(app)
    let bad = app.testRequest("GET", "/log-error")
    check bad.status == 400
    rows = logsOf(app)
    check rows.len == 1
    check rows[0].level == LogLevelError
    check rows[0].message == "GET /log-error"
    let ed = rows[0].data
    check ed["type"].getStr == "request"
    check ed["status"].getInt == 400
    check ed["error"].getStr == "Boom."
    check ed.hasKey("details")
    check ed["details"].kind == JNull

    clearLogs(app)
    let metaRes = app.testRequest("GET", "/log-meta")
    check metaRes.status == 201
    rows = logsOf(app)
    check rows.len == 1
    check rows[0].level == LogLevelInfo
    check rows[0].data["status"].getInt == 201
    check rows[0].data["meta"]["x"].getInt == 1

  test "respects logIP, logAuthId, skipSuccessActivityLog and maxDays":
    let app = setupLogApp()
    defer: app.close()
    let user = makeUser(app)
    let userToken = newAuthToken(app, user)

    let authRes = app.testRequest("GET", "/log-ok",
      headers = [("Authorization", userToken)])
    check authRes.status == 200
    var rows = logsOf(app)
    check rows.len == 1
    check rows[0].data["auth"].getStr == "users"
    check not rows[0].data.hasKey("authId")

    clearLogs(app)
    app.settings["logs"]["logAuthId"] = %true
    app.settings["logs"]["logIP"] = %false
    check app.testRequest("GET", "/log-ok",
      headers = [("Authorization", userToken)]).status == 200
    rows = logsOf(app)
    check rows.len == 1
    check rows[0].data["authId"].getStr == user.id
    check rows[0].data["auth"].getStr == "users"
    check not rows[0].data.hasKey("userIP")
    check not rows[0].data.hasKey("remoteIP")

    clearLogs(app)
    check app.testRequest("GET", "/log-skip").status == 200
    rows = logsOf(app)
    check rows.len == 0

    let skipErr = app.testRequest("GET", "/log-skip-error")
    check skipErr.status == 400
    rows = logsOf(app)
    check rows.len == 1
    check rows[0].level == LogLevelError
    check rows[0].data["error"].getStr == "Skipped error."

    clearLogs(app)
    app.settings["logs"]["maxDays"] = %0
    check app.testRequest("GET", "/log-ok").status == 200
    rows = logsOf(app)
    check rows.len == 0
