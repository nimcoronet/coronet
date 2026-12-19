import std/[unittest, os, json, strutils, options, tables, times, uri, sequtils]
import coronet/core/[types, app, collections, collections_db, records, tokens,
                    mails]
import coronet/tools/[security, datetime]
import coronet/apis/[server, records_auth]

var captured: seq[MailMessage]

proc authMiddleware(app: App): proc (e: RequestEvent) {.closure.} =
  result = proc (e: RequestEvent) =
    let tok = e.bearerToken()
    if tok.len > 0:
      let rec = findRecordByToken(app, tok, TokenTypeAuth)
      if not rec.isNil: e.auth = rec
    e.next()

proc newTestApp(): App =
  let dir = "tmp/test_api_auth"
  removeDir(dir)
  result = newApp(AppConfig(dataDir: dir))
  result.bootstrap()
  result.router.bindMw(Middleware[RequestEvent](
    id: "testLoadAuthToken", priority: -1020, fn: authMiddleware(result)))
  let api = result.router.group("/api")
  result.bindRecordAuthApi(api)
  captured = @[]
  mailTransport = proc (a: App, m: MailMessage) = captured.add(m)

proc makeSuperuser(app: App, email = "admin@example.com"): Record =
  let c = app.findCollection(CollectionNameSuperusers)
  let r = newRecord(c)
  r.set(FieldNameEmail, newJString(email))
  r.setPassword("1234567890")
  saveRecord(app, r)
  r

proc makeUser(app: App, collectionName = "users", email = "user@example.com",
              password = "1234567890", verified = false,
              username = "", name = "Test User"): Record =
  let c = app.findCollection(collectionName)
  let r = newRecord(c)
  r.set(FieldNameEmail, newJString(email))
  if not c.getField("name").isNil:
    r.set("name", newJString(name))
  if username.len > 0 and not c.getField("username").isNil:
    r.set("username", newJString(username))
  r.setPassword(password)
  if verified:
    r.set(FieldNameVerified, newJBool(true))
  saveRecord(app, r)
  r

proc newAuthCollection(app: App, name: string, withUsername = false): Collection =
  let c = newCollection(CollectionTypeAuth, name)
  if withUsername:
    c.addField(TextField(name: "username", max: 255))
    c.addIndex("idx_username_" & c.id, true, "`username`")
    c.authOptions["passwordAuth"]["identityFields"] = %*["email", "username"]
  saveCollection(app, c)
  c

proc req(app: App, httpMethod: string, url: string, token = "", body = "",
         headers: seq[(string, string)] = @[]): Response =
  var hs = headers
  if token.len > 0:
    hs.add(("Authorization", "Bearer " & token))
  testRequest(app, httpMethod, url, body, hs)

proc bodyJson(res: Response): JsonNode =
  try:
    parseJson(res.body)
  except CatchableError:
    newJObject()

proc makeOtp(app: App, user: Record, password: string,
             sentTo = "", createdOldSeconds = 0): Record =
  let c = app.findCollection(CollectionNameOTPs)
  let otp = newRecord(c)
  otp.set("collectionRef", newJString(user.collection.id))
  otp.set("recordRef", newJString(user.id))
  otp.setPassword(password)
  if sentTo.len > 0:
    otp.set("sentTo", newJString(sentTo))
  saveRecord(app, otp)
  if createdOldSeconds > 0:
    let old = $datetime.fromUnix(getTime().toUnix - createdOldSeconds)
    discard app.db.exec(
      "UPDATE `_otps` SET `created` = ?, `updated` = ? WHERE `id` = ?",
      dbValue(old), dbValue(old), dbValue(otp.id))
    return findRecordById(app, CollectionNameOTPs, otp.id)
  otp

proc makeOrigin(app: App, user: Record, fingerprint: string,
                createdOffsetSecs = 0): Record =
  let c = app.findCollection(CollectionNameAuthOrigins)
  let o = newRecord(c)
  o.set("collectionRef", newJString(user.collection.id))
  o.set("recordRef", newJString(user.id))
  o.set("fingerprint", newJString(fingerprint))
  saveRecord(app, o)
  if createdOffsetSecs != 0:
    let t = $datetime.fromUnix(getTime().toUnix + createdOffsetSecs)
    discard app.db.exec(
      "UPDATE `_authOrigins` SET `created` = ? WHERE `id` = ?",
      dbValue(t), dbValue(o.id))
  findRecordById(app, CollectionNameAuthOrigins, o.id)

proc makeExternalAuth(app: App, user: Record, provider = "google",
                      providerId = "ext1"): Record =
  let c = app.findCollection(CollectionNameExternalAuths)
  let e = newRecord(c)
  e.set("collectionRef", newJString(user.collection.id))
  e.set("recordRef", newJString(user.id))
  e.set("provider", newJString(provider))
  e.set("providerId", newJString(providerId))
  saveRecord(app, e)
  e

proc oauthCollection(app: App, withOtp = false, configure: proc (c: Collection) = nil): Collection =
  let c = app.findCollection("users")
  c.authOptions["oauth2"]["enabled"] = newJBool(true)
  c.authOptions["oauth2"]["providers"] = %*[
    {"name": "google", "clientId": "cid", "clientSecret": "csec",
     "displayName": "", "authURL": "", "tokenURL": "", "userInfoURL": "",
     "pkce": newJNull(), "extra": {}},
    {"name": "github", "clientId": "gid", "clientSecret": "gsec",
     "displayName": "", "authURL": "", "tokenURL": "", "userInfoURL": "",
     "pkce": false, "extra": {}},
    {"name": "apple", "clientId": "aid", "clientSecret": "asec",
     "displayName": "", "authURL": "", "tokenURL": "", "userInfoURL": "",
     "pkce": newJNull(), "extra": {}},
    {"name": "oidc", "clientId": "oid", "clientSecret": "osec",
     "displayName": "My OIDC", "authURL": "https://oidc.example.com/auth",
     "tokenURL": "https://oidc.example.com/token",
     "userInfoURL": "https://oidc.example.com/userinfo",
     "pkce": newJNull(), "extra": {}}
  ]
  c.authOptions["oauth2"]["mappedFields"]["name"] = newJString("name")
  if withOtp:
    c.authOptions["otp"]["enabled"] = newJBool(true)
  if not configure.isNil:
    configure(c)
  saveCollection(app, c)
  c

suite "records auth API":
  var app: App
  var su: Record
  var suToken: string

  setup:
    app = newTestApp()
    su = makeSuperuser(app)
    suToken = newAuthToken(app, su)

  teardown:
    mailTransport = nil
    oauth2FetchToken = nil
    oauth2FetchUser = nil
    app.close()
    removeDir("tmp/test_api_auth")

  test "auth-methods defaults and missing/non-auth collections":
    var res = req(app, "GET", "/api/collections/users/auth-methods")
    check res.status == 200
    var b = bodyJson(res)
    check b["password"]["enabled"].getBool == true
    check b["password"]["identityFields"] == %*["email"]
    check b["oauth2"]["enabled"].getBool == false
    check b["oauth2"]["providers"].kind == JArray and b["oauth2"]["providers"].len == 0
    check b["mfa"]["enabled"].getBool == false and b["mfa"]["duration"].getInt == 0
    check b["otp"]["enabled"].getBool == false and b["otp"]["duration"].getInt == 0
    check b["emailPassword"].getBool == true
    check b["usernamePassword"].getBool == false
    check b["authProviders"].kind == JArray

    # PocketBase ?fields= picker strips the legacy fields
    res = req(app, "GET",
      "/api/collections/users/auth-methods?fields=mfa,otp,password,oauth2")
    check res.status == 200
    b = bodyJson(res)
    check b.len == 4
    check b.hasKey("password") and b.hasKey("oauth2") and
      b.hasKey("mfa") and b.hasKey("otp")
    check not b.hasKey("authProviders")
    check not b.hasKey("emailPassword")
    check not b.hasKey("usernamePassword")

    res = req(app, "GET", "/api/collections/missing/auth-methods")
    check res.status == 404
    check bodyJson(res)["message"].getStr == "Missing or invalid collection context."

    let demo = newCollection(CollectionTypeBase, "demo1")
    saveCollection(app, demo)
    res = req(app, "GET", "/api/collections/demo1/auth-methods")
    check res.status == 404
    check bodyJson(res)["message"].getStr ==
      "Missing or invalid auth collection context."

  test "auth-methods enabled password, otp, mfa and oauth2 providers":
    var c = app.findCollection("users")
    c.authOptions["passwordAuth"]["identityFields"] = %*["email"]
    c.authOptions["otp"]["enabled"] = %*true
    c.authOptions["otp"]["duration"] = %*300
    c.authOptions["mfa"]["enabled"] = %*true
    c.authOptions["mfa"]["duration"] = %*1800
    c.authOptions["oauth2"]["enabled"] = %*true
    c.authOptions["oauth2"]["providers"] = %*[
      {"name": "google", "clientId": "cid", "clientSecret": "csec"},
      {"name": "github", "clientId": "gid", "clientSecret": "gsec", "pkce": false},
      {"name": "apple", "clientId": "aid", "clientSecret": "asec"},
      {"name": "oidc", "clientId": "oid", "clientSecret": "osec",
       "displayName": "My OIDC", "authURL": "https://oidc.example.com/auth",
       "tokenURL": "https://oidc.example.com/token",
       "userInfoURL": "https://oidc.example.com/userinfo"}
    ]
    saveCollection(app, c)

    let res = req(app, "GET", "/api/collections/users/auth-methods")
    check res.status == 200
    let b = bodyJson(res)
    check b["password"]["identityFields"] == %*["email"]
    check b["password"]["enabled"].getBool
    check b["otp"]["enabled"].getBool and b["otp"]["duration"].getInt == 300
    check b["mfa"]["enabled"].getBool and b["mfa"]["duration"].getInt == 1800
    check b["oauth2"]["enabled"].getBool
    let providers = b["oauth2"]["providers"]
    check providers.len == 4
    check b["authProviders"].len == 4
    check b["authProviders"][0]["logo"].getStr == ""
    let google = providers[0]
    check google["name"].getStr == "google"
    check google["displayName"].getStr == "Google"
    check google["logo"].getStr.contains("<svg")
    check google["state"].getStr.len == 30
    check google["codeVerifier"].getStr.len == 43
    check google["codeChallengeMethod"].getStr == "S256"
    check google["codeChallenge"].getStr.len > 0
    let expectedChallenge = base64UrlEncode(
      block:
        let hex = security.sha256(google["codeVerifier"].getStr)
        var raw = newString(hex.len div 2)
        for i in 0 ..< raw.len:
          raw[i] = char(parseHexInt(hex[i * 2 .. i * 2 + 1]))
        raw, pad = false)
    check google["codeChallenge"].getStr == expectedChallenge
    check google["authURL"].getStr.startsWith(
      "https://accounts.google.com/o/oauth2/v2/auth?")
    check "client_id=cid" in google["authURL"].getStr
    check "response_type=code" in google["authURL"].getStr
    check "code_challenge=" & google["codeChallenge"].getStr in google["authURL"].getStr
    check google["authURL"].getStr.endsWith("&redirect_uri=")
    check google["authUrl"].getStr == google["authURL"].getStr

    let github = providers[1]
    check github["codeVerifier"].getStr == ""
    check github["codeChallenge"].getStr == ""
    check github["codeChallengeMethod"].getStr == ""
    check "code_challenge" notin github["authURL"].getStr

    let apple = providers[2]
    check "response_mode=form_post" in apple["authURL"].getStr

    let oidc = providers[3]
    check oidc["displayName"].getStr == "My OIDC"
    check oidc["authURL"].getStr.startsWith("https://oidc.example.com/auth?")

  test "auth-with-password errors and success":
    let demo = newCollection(CollectionTypeBase, "demo1")
    saveCollection(app, demo)
    var res = req(app, "POST", "/api/collections/demo1/auth-with-password",
                  body = """{"identity":"a@b.com","password":"123"}""")
    check res.status == 404
    check bodyJson(res)["message"].getStr == "Missing or invalid auth collection context."

    let nologin = newAuthCollection(app, "nologin")
    nologin.authOptions["passwordAuth"]["enabled"] = newJBool(false)
    saveCollection(app, nologin)
    res = req(app, "POST", "/api/collections/nologin/auth-with-password",
              body = """{"identity":"a@b.com","password":"123"}""")
    check res.status == 403
    check bodyJson(res)["message"].getStr ==
      "The collection is not configured to allow password authentication."
    check bodyJson(res)["data"].len == 0

    res = req(app, "POST", "/api/collections/users/auth-with-password", body = "{bad")
    check res.status == 400
    check bodyJson(res)["message"].getStr ==
      "An error occurred while loading the submitted data."
    check bodyJson(res)["data"].len == 0

    res = req(app, "POST", "/api/collections/users/auth-with-password",
              body = """{"identity":"","password":""}""")
    check res.status == 400
    var b = bodyJson(res)
    check b["message"].getStr ==
      "An error occurred while validating the submitted data."
    check b["data"]["identity"]["code"].getStr == "validation_required"
    check b["data"]["identity"]["message"].getStr == "Cannot be blank."
    check b["data"]["password"]["code"].getStr == "validation_required"

    let user = makeUser(app)
    var authHookFired = 0
    var authReqFired = 0
    discard app.onRecordAuthWithPasswordRequest.bindFn(proc (e: RecordAuthFlowRequestEvent) =
      inc authHookFired
      e.next())
    discard app.onRecordAuthRequest.bindFn(proc (e: RecordAuthRequestEvent) =
      inc authReqFired
      e.next())

    res = req(app, "POST", "/api/collections/users/auth-with-password",
              body = """{"identity":"user@example.com","password":"wrongpass"}""")
    check res.status == 400
    check bodyJson(res)["message"].getStr == "Failed to authenticate."
    check bodyJson(res)["data"].len == 0
    check authHookFired == 1
    check authReqFired == 0

    res = req(app, "POST", "/api/collections/users/auth-with-password",
              body = """{"identity":"user@example.com","password":"1234567890"}""")
    check res.status == 200
    b = bodyJson(res)
    check b["token"].getStr.len > 0
    check b["record"]["id"].getStr == user.id
    check b["record"]["collectionId"].getStr == user.collection.id
    check b["record"]["collectionName"].getStr == "users"
    check b["record"]["email"].getStr == "user@example.com"
    check not b["record"].hasKey("password")
    check not b["record"].hasKey("tokenKey")
    check not b.hasKey("meta")
    let claims = parseUnverifiedJwt(b["token"].getStr)
    check claims["type"].getStr == TokenTypeAuth
    check claims["id"].getStr == user.id
    check claims["collectionId"].getStr == user.collection.id
    check claims["refreshable"].getBool == true
    check authReqFired == 1

    res = req(app, "POST", "/api/collections/users/auth-with-password",
              body = """{"identity":"user@example.com","password":"1234567890","identityField":"name"}""")
    check res.status == 400
    b = bodyJson(res)
    check b["data"]["identityField"]["code"].getStr == "validation_in_invalid"
    check b["data"]["identityField"]["message"].getStr == "Must be a valid value."

  test "auth-with-password username identity, case sensitivity and authRule":
    let c = newAuthCollection(app, "clients", withUsername = true)
    let user = makeUser(app, "clients", email = "c@example.com",
                        username = "bob", name = "Bob")
    var res = req(app, "POST", "/api/collections/clients/auth-with-password",
                  body = """{"identity":"bob","password":"1234567890"}""")
    check res.status == 200
    check bodyJson(res)["record"]["id"].getStr == user.id

    res = req(app, "POST", "/api/collections/clients/auth-with-password",
              body = """{"identity":"BOB","password":"1234567890"}""")
    check res.status == 400

    res = req(app, "POST", "/api/collections/clients/auth-with-password",
              body = """{"identity":"c@example.com","password":"1234567890","identityField":"username"}""")
    check res.status == 400

    # case-insensitive index
    var cc = app.findCollection("clients")
    cc.removeIndex("idx_username_" & cc.id)
    cc.addIndex("idx_username_" & cc.id, true, "`username` COLLATE NOCASE")
    saveCollection(app, cc)
    res = req(app, "POST", "/api/collections/clients/auth-with-password",
              body = """{"identity":"BOB","password":"1234567890"}""")
    check res.status == 200

    # authRule requires verified
    var c3 = app.findCollection("clients")
    c3.authRule = some("verified = true")
    saveCollection(app, c3)
    res = req(app, "POST", "/api/collections/clients/auth-with-password",
              body = """{"identity":"bob","password":"1234567890"}""")
    check res.status == 403
    check bodyJson(res)["message"].getStr ==
      "The request doesn't satisfy the collection requirements to authenticate."

    var u = findRecordById(app, "clients", user.id)
    u.set("verified", newJBool(true))
    saveRecord(app, u)
    res = req(app, "POST", "/api/collections/clients/auth-with-password",
              body = """{"identity":"bob","password":"1234567890"}""")
    check res.status == 200

  test "auth-refresh: guards, static token and authRule":
    let user = makeUser(app)
    let userToken = newAuthToken(app, user)
    var res = req(app, "POST", "/api/collections/users/auth-refresh")
    check res.status == 401
    check bodyJson(res)["message"].getStr ==
      "The request requires valid record authorization token."

    let clients = newAuthCollection(app, "clients")
    let other = makeUser(app, "clients", email = "other@example.com")
    let otherToken = newAuthToken(app, other)
    res = req(app, "POST", "/api/collections/users/auth-refresh", token = otherToken)
    check res.status == 403
    check bodyJson(res)["message"].getStr ==
      "The request requires auth record from clients collection."

    var refreshHook = 0
    discard app.onRecordAuthRefreshRequest.bindFn(proc (e: RecordAuthFlowRequestEvent) =
      inc refreshHook
      e.next())
    res = req(app, "POST", "/api/collections/users/auth-refresh", token = userToken)
    check res.status == 200
    check refreshHook == 1
    var b = bodyJson(res)
    check b["record"]["id"].getStr == user.id
    check b["record"]["email"].getStr == "user@example.com"
    check b["token"].getStr.len > 0

    let staticToken = newStaticAuthToken(app, user, 100)
    res = req(app, "POST", "/api/collections/users/auth-refresh", token = staticToken)
    check res.status == 200
    check bodyJson(res)["token"].getStr == staticToken

    var c = app.findCollection("users")
    c.authRule = some("verified = true")
    saveCollection(app, c)
    let user2 = findRecordById(app, "users", user.id)
    let token2 = newAuthToken(app, user2)
    refreshHook = 0
    res = req(app, "POST", "/api/collections/users/auth-refresh", token = token2)
    check res.status == 403
    check refreshHook == 1

  test "MFA flow with password and OTP":
    let c = app.findCollection("users")
    c.authOptions["passwordAuth"]["enabled"] = %*true
    c.authOptions["otp"]["enabled"] = %*true
    c.authOptions["mfa"]["enabled"] = %*true
    c.authOptions["mfa"]["duration"] = %*600
    saveCollection(app, c)
    let user = makeUser(app, verified = true)

    var res = req(app, "POST", "/api/collections/users/auth-with-password",
                  body = """{"identity":"user@example.com","password":"1234567890"}""")
    check res.status == 401
    var b = bodyJson(res)
    check b.hasKey("mfaId")
    check not b.hasKey("token")
    let mfaId = b["mfaId"].getStr
    check mfaId.len == 15
    let mfaRec = findRecordById(app, CollectionNameMFAs, mfaId)
    check not mfaRec.isNil
    check mfaRec.getString("collectionRef") == user.collection.id
    check mfaRec.getString("recordRef") == user.id
    check mfaRec.getString("method") == "password"

    # same method rejected, mfa kept
    res = req(app, "POST", "/api/collections/users/auth-with-password?mfaId=" & mfaId,
              body = """{"identity":"user@example.com","password":"1234567890"}""")
    check res.status == 400
    check bodyJson(res)["message"].getStr ==
      "A different authentication method is required."
    check not findRecordById(app, CollectionNameMFAs, mfaId).isNil

    # wrong record/collection mfa
    let other = makeUser(app, email = "other@example.com", verified = true)
    let otherOtp = makeOtp(app, other, "12345678", sentTo = other.email())
    res = req(app, "POST", "/api/collections/users/auth-with-otp",
              body = """{"otpId":""" & escapeJson(otherOtp.id) &
                       ""","password":"12345678"}""")
    check res.status == 401
    let otherMfaId = bodyJson(res)["mfaId"].getStr
    let otherOtp2 = makeOtp(app, other, "12345678", sentTo = other.email())
    res = req(app, "POST", "/api/collections/users/auth-with-otp?mfaId=" & mfaId,
              body = """{"otpId":""" & escapeJson(otherOtp2.id) &
                       ""","password":"12345678"}""")
    check res.status == 400
    check bodyJson(res)["message"].getStr == "Invalid MFA session."

    # valid second factor via OTP
    let otp = makeOtp(app, user, "12345678", sentTo = "")
    res = req(app, "POST", "/api/collections/users/auth-with-password",
              body = """{"identity":"user@example.com","password":"1234567890"}""")
    check res.status == 401
    let mfaId2 = bodyJson(res)["mfaId"].getStr
    res = req(app, "POST", "/api/collections/users/auth-with-otp?mfaId=" & mfaId2,
              body = """{"otpId":""" & escapeJson(otp.id) &
                       ""","password":"12345678"}""")
    check res.status == 200
    b = bodyJson(res)
    check b["token"].getStr.len > 0
    check b["record"]["id"].getStr == user.id
    check findRecordById(app, CollectionNameMFAs, mfaId2).isNil
    check findRecordById(app, CollectionNameOTPs, otp.id).isNil

    # invalid / expired MFA session
    res = req(app, "POST", "/api/collections/users/auth-with-password?mfaId=missing",
              body = """{"identity":"user@example.com","password":"1234567890"}""")
    check res.status == 400
    check bodyJson(res)["message"].getStr == "Invalid or expired MFA session."

    # MFA rule skips MFA for non-matching record
    var c2 = app.findCollection("users")
    c2.authOptions["mfa"]["rule"] = newJString("verified = true")
    saveCollection(app, c2)
    let unverified = makeUser(app, email = "unv@example.com")
    res = req(app, "POST", "/api/collections/users/auth-with-password",
              body = """{"identity":"unv@example.com","password":"1234567890"}""")
    check res.status == 200
    check bodyJson(res)["record"]["id"].getStr == unverified.id

  test "request-otp and auth-with-otp validation and flow":
    let demo = newCollection(CollectionTypeBase, "demo1")
    saveCollection(app, demo)
    var res = req(app, "POST", "/api/collections/demo1/request-otp",
                  body = """{"email":"user@example.com"}""")
    check res.status == 404

    res = req(app, "POST", "/api/collections/users/request-otp",
              body = """{"email":"user@example.com"}""")
    check res.status == 403
    check bodyJson(res)["message"].getStr ==
      "The collection is not configured to allow OTP authentication."

    var c = app.findCollection("users")
    c.authOptions["otp"]["enabled"] = newJBool(true)
    c.authOptions["otp"]["length"] = %*6
    c.authOptions["otp"]["duration"] = %*180
    saveCollection(app, c)

    res = req(app, "POST", "/api/collections/users/request-otp", body = "")
    check res.status == 400
    check bodyJson(res)["data"]["email"]["code"].getStr == "validation_required"
    res = req(app, "POST", "/api/collections/users/request-otp", body = "{bad")
    check res.status == 400
    check bodyJson(res)["data"].len == 0
    res = req(app, "POST", "/api/collections/users/request-otp",
              body = """{"email":"invalid"}""")
    check res.status == 400
    check bodyJson(res)["data"]["email"]["code"].getStr == "validation_is_email"

    var otpHook = 0
    discard app.onRecordRequestOTPRequest.bindFn(proc (e: RecordAuthFlowRequestEvent) =
      inc otpHook
      e.next())
    res = req(app, "POST", "/api/collections/users/request-otp",
              body = """{"email":"missing@example.com"}""")
    check res.status == 200
    check bodyJson(res)["otpId"].getStr.len == 15
    check otpHook == 1
    check captured.len == 0

    let user = makeUser(app)
    var mailMeta: JsonNode = nil
    discard app.onMailerRecordOTPSend.bindFn(proc (e: MailerRecordEvent) =
      mailMeta = e.meta
      e.next())
    res = req(app, "POST", "/api/collections/users/request-otp",
              body = """{"email":"user@example.com"}""")
    check res.status == 200
    let otpId = bodyJson(res)["otpId"].getStr
    check otpId.len == 15
    check captured.len == 1
    check mailMeta["otpId"].getStr == otpId
    let otpPass = mailMeta["password"].getStr
    check otpPass.len == 6
    let otpRec = findRecordById(app, CollectionNameOTPs, otpId)
    check not otpRec.isNil
    check otpRec.getString("collectionRef") == user.collection.id
    check otpRec.getString("recordRef") == user.id
    check otpRec.getString("sentTo") == "user@example.com"
    check otpRec.validatePassword(otpPass)
    check not otpRec.getString("password").contains(otpPass)

    # auth-with-otp validation errors
    res = req(app, "POST", "/api/collections/users/auth-with-otp", body = "")
    check res.status == 400
    var b = bodyJson(res)
    check b["data"]["otpId"]["code"].getStr == "validation_required"
    check b["data"]["password"]["code"].getStr == "validation_required"

    res = req(app, "POST", "/api/collections/users/auth-with-otp",
              body = """{"otpId":""" & escapeJson("a".repeat(256)) &
                       ""","password":""" & escapeJson("b".repeat(72)) & """}""")
    check res.status == 400
    b = bodyJson(res)
    check b["data"]["otpId"]["code"].getStr == "validation_length_out_of_range"
    check b["data"]["password"]["code"].getStr == "validation_length_out_of_range"

    res = req(app, "POST", "/api/collections/users/auth-with-otp",
              body = """{"otpId":"missing","password":"123456"}""")
    check res.status == 400
    check bodyJson(res)["message"].getStr == "Invalid or expired OTP."
    check bodyJson(res)["data"].len == 0

    let expired = makeOtp(app, user, "123456", createdOldSeconds = 1000)
    res = req(app, "POST", "/api/collections/users/auth-with-otp",
              body = """{"otpId":""" & escapeJson(expired.id) &
                       ""","password":"123456"}""")
    check res.status == 400
    check bodyJson(res)["message"].getStr == "Invalid or expired OTP."

    let wrong = makeOtp(app, user, "123456")
    res = req(app, "POST", "/api/collections/users/auth-with-otp",
              body = """{"otpId":""" & escapeJson(wrong.id) &
                       ""","password":"999999"}""")
    check res.status == 400
    check bodyJson(res)["message"].getStr == "Invalid or expired OTP."

    # valid OTP with sentTo marks verified and resets password (MFA disabled)
    let oldTokenKey = user.tokenKey()
    let validOtp = makeOtp(app, user, "123456", sentTo = "user@example.com")
    res = req(app, "POST", "/api/collections/users/auth-with-otp",
              body = """{"otpId":""" & escapeJson(validOtp.id) &
                       ""","password":"123456"}""")
    check res.status == 200
    b = bodyJson(res)
    check b["token"].getStr.len > 0
    check b["record"]["id"].getStr == user.id
    let reloaded = findRecordById(app, "users", user.id)
    check reloaded.verified()
    check not reloaded.validatePassword("1234567890")
    check reloaded.tokenKey() != oldTokenKey
    check findRecordById(app, CollectionNameOTPs, validOtp.id).isNil

  test "auth-with-otp manual rate limit":
    var c = app.findCollection("users")
    c.authOptions["otp"]["enabled"] = newJBool(true)
    saveCollection(app, c)
    let user = makeUser(app)
    let otp = makeOtp(app, user, "123456")
    for i in 0 ..< 5:
      let res = req(app, "POST", "/api/collections/users/auth-with-otp",
                    body = """{"otpId":""" & escapeJson(otp.id) &
                             ""","password":"000000"}""")
      check res.status == 400
    let res = req(app, "POST", "/api/collections/users/auth-with-otp",
                  body = """{"otpId":""" & escapeJson(otp.id) &
                           ""","password":"123456"}""")
    check res.status == 429
    check bodyJson(res)["message"].getStr ==
      "Too many attempts, please try again later with a new OTP."

  test "request-otp reuse after 9 recent OTPs (non-dev)":
    var c = app.findCollection("users")
    c.authOptions["otp"]["enabled"] = newJBool(true)
    saveCollection(app, c)
    let user = makeUser(app)
    var newestId = ""
    for i in 0 ..< 10:
      let otp = makeOtp(app, user, "123456")
      let t = $datetime.fromUnix(getTime().toUnix - 100 + i)
      discard app.db.exec(
        "UPDATE `_otps` SET `created` = ? WHERE `id` = ?", dbValue(t), dbValue(otp.id))
      newestId = otp.id
    captured = @[]
    let res = req(app, "POST", "/api/collections/users/request-otp",
                  body = """{"email":"user@example.com"}""")
    check res.status == 200
    check bodyJson(res)["otpId"].getStr == newestId
    check captured.len == 0

  test "verification request and confirmation":
    let demo = newCollection(CollectionTypeBase, "demo1")
    saveCollection(app, demo)
    var res = req(app, "POST", "/api/collections/demo1/request-verification", body = "{}")
    check res.status == 404
    res = req(app, "POST", "/api/collections/_superusers/request-verification", body = "{}")
    check res.status == 400
    check bodyJson(res)["message"].getStr == "All superusers are verified by default."

    res = req(app, "POST", "/api/collections/users/request-verification", body = "")
    check res.status == 400
    check bodyJson(res)["data"]["email"]["code"].getStr == "validation_required"

    res = req(app, "POST", "/api/collections/users/request-verification",
              body = """{"email":"missing@example.com"}""")
    check res.status == 204
    check captured.len == 0

    let user = makeUser(app, email = "verify@example.com")
    let verifiedUser = makeUser(app, email = "verified@example.com", verified = true)
    var hookCount = 0
    discard app.onRecordRequestVerificationRequest.bindFn(proc (e: RecordAuthFlowRequestEvent) =
      inc hookCount
      e.next())

    res = req(app, "POST", "/api/collections/users/request-verification",
              body = """{"email":"verify@example.com"}""")
    check res.status == 204
    check hookCount == 1
    check captured.len == 1
    check captured[0].to[0][1] == "verify@example.com"
    check "/_/#/auth/confirm-verification/" in captured[0].html
    let resendKey = "@limitVerificationEmail_" & user.collection.id & user.id
    check app.store.hasKey(resendKey)

    res = req(app, "POST", "/api/collections/users/request-verification",
              body = """{"email":"verify@example.com"}""")
    check res.status == 204
    check hookCount == 1
    check captured.len == 1

    hookCount = 0
    res = req(app, "POST", "/api/collections/users/request-verification",
              body = """{"email":"verified@example.com"}""")
    check res.status == 204
    check hookCount == 1
    check captured.len == 1

    # confirm verification validation
    let suTokenPath = "/api/collections/_superusers/confirm-verification"
    res = req(app, "POST", suTokenPath, body = """{"token":"x"}""")
    check res.status == 400
    check bodyJson(res)["message"].getStr == "All superusers are verified by default."

    res = req(app, "POST", "/api/collections/users/confirm-verification", body = "")
    check res.status == 400
    check bodyJson(res)["data"]["token"]["code"].getStr == "validation_required"

    res = req(app, "POST", "/api/collections/users/confirm-verification",
              body = """{"token":"bad"}""")
    check res.status == 400
    check bodyJson(res)["data"]["token"]["code"].getStr == "validation_invalid_token_claims"

    let badSig = security.newJwt(%*{
      "id": user.id, "collectionId": user.collection.id,
      "type": TokenTypeVerification, "email": user.email()}, "wrong-key", 3600)
    res = req(app, "POST", "/api/collections/users/confirm-verification",
              body = """{"token":""" & escapeJson(badSig) & "}")
    check res.status == 400
    check bodyJson(res)["data"]["token"]["code"].getStr == "validation_invalid_token"

    let wrongType = newPasswordResetToken(app, findRecordById(app, "users", user.id))
    res = req(app, "POST", "/api/collections/users/confirm-verification",
              body = """{"token":""" & escapeJson(wrongType) & "}")
    check res.status == 400
    check bodyJson(res)["data"]["token"]["code"].getStr == "validation_invalid_token"

    let clients = newAuthCollection(app, "clients")
    let cUser = makeUser(app, "clients", email = "c@example.com")
    let clientToken = newVerificationToken(app, cUser)
    res = req(app, "POST", "/api/collections/users/confirm-verification",
              body = """{"token":""" & escapeJson(clientToken) & "}")
    check res.status == 400
    check bodyJson(res)["data"]["token"]["code"].getStr ==
      "validation_token_collection_mismatch"

    # valid confirmation with external auth cleanup
    let u = findRecordById(app, "users", user.id)
    discard makeExternalAuth(app, u, "google", "extv")
    let vToken = newVerificationToken(app, u)
    res = req(app, "POST", "/api/collections/users/confirm-verification",
              body = """{"token":""" & escapeJson(vToken) & "}")
    check res.status == 204
    let verified = findRecordById(app, "users", user.id)
    check verified.verified()
    check not app.store.hasKey(resendKey)
    let extRows = app.db.query(
      "SELECT * FROM `_externalAuths` WHERE collectionRef = :c AND recordRef = :r",
      @[("c", dbValue(user.collection.id)), ("r", dbValue(user.id))])
    # bind named params expected; use varargs query instead if empty
    check extRows.len == 0

    # already verified token still 204
    res = req(app, "POST", "/api/collections/users/confirm-verification",
              body = """{"token":""" & escapeJson(newVerificationToken(app, verified)) & "}")
    check res.status == 204

  test "password reset request and confirmation":
    let demo = newCollection(CollectionTypeBase, "demo1")
    saveCollection(app, demo)
    var res = req(app, "POST", "/api/collections/demo1/request-password-reset",
                  body = """{"email":"user@example.com"}""")
    check res.status == 404

    let nologin = newAuthCollection(app, "nologin")
    nologin.authOptions["passwordAuth"]["enabled"] = newJBool(false)
    saveCollection(app, nologin)
    res = req(app, "POST", "/api/collections/nologin/request-password-reset",
              body = """{"email":"a@b.com"}""")
    check res.status == 400
    check bodyJson(res)["message"].getStr ==
      "The collection is not configured to allow password authentication."

    res = req(app, "POST", "/api/collections/users/request-password-reset", body = "")
    check res.status == 400
    check bodyJson(res)["data"]["email"]["code"].getStr == "validation_required"

    res = req(app, "POST", "/api/collections/users/request-password-reset",
              body = """{"email":"missing@example.com"}""")
    check res.status == 204
    check captured.len == 0

    let user = makeUser(app, email = "reset@example.com")
    var mailToken = ""
    discard app.onMailerRecordPasswordResetSend.bindFn(proc (e: MailerRecordEvent) =
      mailToken = e.meta["token"].getStr
      e.next())
    res = req(app, "POST", "/api/collections/users/request-password-reset",
              body = """{"email":"reset@example.com"}""")
    check res.status == 204
    check captured.len == 1
    check "/_/#/auth/confirm-password-reset/" & mailToken in captured[0].html
    check app.store.hasKey("@limitPasswordResetEmail_" & user.collection.id & user.id)

    res = req(app, "POST", "/api/collections/users/request-password-reset",
              body = """{"email":"reset@example.com"}""")
    check res.status == 204
    check captured.len == 1

    res = req(app, "POST", "/api/collections/users/confirm-password-reset", body = "{bad")
    check res.status == 400
    check bodyJson(res)["message"].getStr ==
      "An error occurred while loading the submitted data."

    res = req(app, "POST", "/api/collections/users/confirm-password-reset", body = "")
    check res.status == 400
    var b = bodyJson(res)
    check b["data"]["token"]["code"].getStr == "validation_required"
    check b["data"]["password"]["code"].getStr == "validation_required"
    check b["data"]["passwordConfirm"]["code"].getStr == "validation_required"

    res = req(app, "POST", "/api/collections/users/confirm-password-reset",
              body = """{"token":"bad","password":"1234567","passwordConfirm":"7654321"}""")
    check res.status == 400
    b = bodyJson(res)
    check b["data"]["token"]["code"].getStr == "validation_invalid_token"
    check b["data"]["password"]["code"].getStr == "validation_length_out_of_range"
    check b["data"]["password"]["params"]["min"].getInt == 8
    check b["data"]["password"]["params"]["max"].getInt == 255
    check b["data"]["passwordConfirm"]["code"].getStr == "validation_values_mismatch"

    let clients = newAuthCollection(app, "clients")
    let cUser = makeUser(app, "clients", email = "c@example.com")
    let clientToken = newPasswordResetToken(app, cUser)
    res = req(app, "POST", "/api/collections/users/confirm-password-reset",
              body = """{"token":""" & escapeJson(clientToken) &
                       ""","password":"12345678!","passwordConfirm":"12345678!"}""")
    check res.status == 400
    check bodyJson(res)["data"]["token"]["code"].getStr ==
      "validation_token_collection_mismatch"

    let u = findRecordById(app, "users", user.id)
    discard makeExternalAuth(app, u, "google", "extreset")
    res = req(app, "POST", "/api/collections/users/confirm-password-reset",
              body = """{"token":""" & escapeJson(mailToken) &
                       ""","password":"12345678!","passwordConfirm":"12345678!"}""")
    check res.status == 204
    let updated = findRecordById(app, "users", user.id)
    check updated.verified()
    check not updated.validatePassword("1234567890")
    check updated.validatePassword("12345678!")
    check findRecordByToken(app, mailToken, TokenTypePasswordReset).isNil
    check not app.store.hasKey("@limitPasswordResetEmail_" & user.collection.id & user.id)
    let extCount = app.db.query("SELECT * FROM `_externalAuths` WHERE recordRef = :r",
                                @[("r", dbValue(user.id))]).len
    check extCount == 0

  test "resend throttling keys expire after 2 minutes":
    let user = makeUser(app, email = "throttle@example.com")

    let resetKey = "@limitPasswordResetEmail_" & user.collection.id & user.id
    var res = req(app, "POST", "/api/collections/users/request-password-reset",
                  body = """{"email":"throttle@example.com"}""")
    check res.status == 204
    check captured.len == 1
    check app.store.hasKey(resetKey)
    check resendKeyActive(app, resetKey)
    check app.store[resetKey].kind == JObject
    check app.store[resetKey].hasKey("__expiresAt")
    let resetExp = app.store[resetKey]["__expiresAt"].getFloat()
    let now = epochTime()
    check resetExp >= now + float(ResendThrottleSeconds) - 5.0
    check resetExp <= now + float(ResendThrottleSeconds) + 5.0

    # expired key is dropped and a new email can be sent
    setResendThrottle(app, resetKey, -1.0)
    check not resendKeyActive(app, resetKey)
    check not app.store.hasKey(resetKey)
    res = req(app, "POST", "/api/collections/users/request-password-reset",
              body = """{"email":"throttle@example.com"}""")
    check res.status == 204
    check captured.len == 2
    check resendKeyActive(app, resetKey)

    let verificationKey = "@limitVerificationEmail_" &
      user.collection.id & user.id
    res = req(app, "POST", "/api/collections/users/request-verification",
              body = """{"email":"throttle@example.com"}""")
    check res.status == 204
    check captured.len == 3
    check app.store.hasKey(verificationKey)
    check resendKeyActive(app, verificationKey)
    check app.store[verificationKey].kind == JObject
    check app.store[verificationKey].hasKey("__expiresAt")
    let verifyExp = app.store[verificationKey]["__expiresAt"].getFloat()
    let now2 = epochTime()
    check verifyExp >= now2 + float(ResendThrottleSeconds) - 5.0
    check verifyExp <= now2 + float(ResendThrottleSeconds) + 5.0

    setResendThrottle(app, verificationKey, -1.0)
    check not resendKeyActive(app, verificationKey)
    res = req(app, "POST", "/api/collections/users/request-verification",
              body = """{"email":"throttle@example.com"}""")
    check res.status == 204
    check captured.len == 4
    check resendKeyActive(app, verificationKey)

    # an already-expired key value is also rejected lazily
    app.store[verificationKey] = %*{"__expiresAt": 0.0}
    check not resendKeyActive(app, verificationKey)
    check not app.store.hasKey(verificationKey)

  test "email change request and confirmation":
    let user = makeUser(app, email = "user@example.com")
    let userToken = newAuthToken(app, user)
    let other = makeUser(app, email = "taken@example.com")

    var res = req(app, "POST", "/api/collections/users/request-email-change",
                  body = """{"newEmail":"new@example.com"}""")
    check res.status == 401
    check bodyJson(res)["message"].getStr ==
      "The request requires valid record authorization token."

    let demo = newCollection(CollectionTypeBase, "demo1")
    saveCollection(app, demo)
    res = req(app, "POST", "/api/collections/demo1/request-email-change",
              body = """{"newEmail":"new@example.com"}""")
    check res.status == 401

    let clients = newAuthCollection(app, "clients")
    let cUser = makeUser(app, "clients", email = "c@example.com")
    let cToken = newAuthToken(app, cUser)
    res = req(app, "POST", "/api/collections/users/request-email-change",
              token = cToken, body = """{"newEmail":"new@example.com"}""")
    check res.status == 403

    res = req(app, "POST", "/api/collections/_superusers/request-email-change",
              token = suToken, body = """{"newEmail":"new@example.com"}""")
    check res.status == 400
    check bodyJson(res)["message"].getStr ==
      "All superusers can change their emails directly."

    res = req(app, "POST", "/api/collections/users/request-email-change",
              token = userToken, body = "{bad")
    check res.status == 400
    check bodyJson(res)["message"].getStr ==
      "An error occurred while loading the submitted data."

    res = req(app, "POST", "/api/collections/users/request-email-change",
              token = userToken, body = "{}")
    check res.status == 400
    check bodyJson(res)["data"]["newEmail"]["code"].getStr == "validation_required"

    res = req(app, "POST", "/api/collections/users/request-email-change",
              token = userToken, body = """{"newEmail":"bad"}""")
    check res.status == 400
    check bodyJson(res)["data"]["newEmail"]["code"].getStr == "validation_is_email"

    res = req(app, "POST", "/api/collections/users/request-email-change",
              token = userToken, body = """{"newEmail":"user@example.com"}""")
    check res.status == 400
    check bodyJson(res)["data"]["newEmail"]["code"].getStr == "validation_not_in_invalid"

    res = req(app, "POST", "/api/collections/users/request-email-change",
              token = userToken, body = """{"newEmail":"taken@example.com"}""")
    check res.status == 400
    check bodyJson(res)["data"]["newEmail"]["code"].getStr == "validation_invalid_new_email"

    var mailMeta: JsonNode = nil
    discard app.onMailerRecordEmailChangeSend.bindFn(proc (e: MailerRecordEvent) =
      mailMeta = e.meta
      e.next())
    res = req(app, "POST", "/api/collections/users/request-email-change",
              token = userToken, body = """{"newEmail":"new@example.com"}""")
    check res.status == 204
    check captured.len == 1
    check captured[0].to[0][1] == "new@example.com"
    check "/_/#/auth/confirm-email-change/" & mailMeta["token"].getStr in captured[0].html
    let token = mailMeta["token"].getStr
    check parseUnverifiedJwt(token)["newEmail"].getStr == "new@example.com"

    # confirm email change validation
    res = req(app, "POST", "/api/collections/users/confirm-email-change", body = "")
    check res.status == 400
    var b = bodyJson(res)
    check b["data"]["token"]["code"].getStr == "validation_required"
    check b["data"]["password"]["code"].getStr == "validation_required"

    res = req(app, "POST", "/api/collections/users/confirm-email-change",
              body = """{"token":"bad","password":"1234567890"}""")
    check res.status == 400
    check bodyJson(res)["data"]["token"]["code"].getStr == "validation_invalid_token_payload"

    let badSigEmail = security.newJwt(%*{
      "id": user.id, "collectionId": user.collection.id,
      "type": TokenTypeEmailChange, "email": user.email(),
      "newEmail": "new2@example.com"}, "wrong-key", 3600)
    res = req(app, "POST", "/api/collections/users/confirm-email-change",
              body = """{"token":""" & escapeJson(badSigEmail) &
                       ""","password":"1234567890"}""")
    check res.status == 400
    check bodyJson(res)["data"]["token"]["code"].getStr == "validation_invalid_token"

    let authToken = newAuthToken(app, findRecordById(app, "users", user.id))
    res = req(app, "POST", "/api/collections/users/confirm-email-change",
              body = """{"token":""" & escapeJson(authToken) &
                       ""","password":"1234567890"}""")
    check res.status == 400
    check bodyJson(res)["data"]["token"]["code"].getStr ==
      "validation_invalid_token_payload"

    res = req(app, "POST", "/api/collections/users/confirm-email-change",
              body = """{"token":""" & escapeJson(token) &
                       ""","password":"wrongpass"}""")
    check res.status == 400
    check bodyJson(res)["data"]["password"]["code"].getStr == "validation_invalid_password"

    let u = findRecordById(app, "users", user.id)
    discard makeExternalAuth(app, u, "google", "extemail")
    res = req(app, "POST", "/api/collections/users/confirm-email-change",
              body = """{"token":""" & escapeJson(token) &
                       ""","password":"1234567890"}""")
    check res.status == 204
    let updated = findRecordById(app, "users", user.id)
    check updated.email() == "new@example.com"
    check updated.verified()
    check findRecordByToken(app, token, TokenTypeEmailChange).isNil
    let extCount = app.db.query("SELECT * FROM `_externalAuths` WHERE recordRef = :r",
                                @[("r", dbValue(user.id))]).len
    check extCount == 0

  test "impersonate":
    let user = makeUser(app)
    let userToken = newAuthToken(app, user)
    var res = req(app, "POST", "/api/collections/users/impersonate/" & user.id)
    check res.status == 401
    res = req(app, "POST", "/api/collections/users/impersonate/" & user.id,
              token = userToken)
    check res.status == 403
    check bodyJson(res)["message"].getStr ==
      "The authorized record is not allowed to perform this action."

    res = req(app, "POST", "/api/collections/users/impersonate/missing",
              token = suToken)
    check res.status == 404
    check bodyJson(res)["message"].getStr == "The requested resource wasn't found."

    let demo = newCollection(CollectionTypeBase, "demo1")
    saveCollection(app, demo)
    res = req(app, "POST", "/api/collections/demo1/impersonate/" & user.id,
              token = suToken)
    check res.status == 404
    check bodyJson(res)["message"].getStr ==
      "Missing or invalid auth collection context."

    res = req(app, "POST", "/api/collections/users/impersonate/" & user.id,
              token = suToken, body = """{"duration":-1}""")
    check res.status == 400
    check bodyJson(res)["data"]["duration"]["code"].getStr ==
      "validation_min_greater_equal_than_required"

    res = req(app, "POST", "/api/collections/users/impersonate/" & user.id,
              token = suToken, body = """{"duration":100}""")
    check res.status == 200
    var b = bodyJson(res)
    check b["record"]["id"].getStr == user.id
    check not b["record"].hasKey("password")
    check not b["record"].hasKey("tokenKey")
    let claims = parseUnverifiedJwt(b["token"].getStr)
    check claims["id"].getStr == user.id
    check claims["refreshable"].getBool == false
    let now = getTime().toUnix()
    let exp = claims["exp"].getBiggestInt()
    check exp >= now + 100 - 3 and exp <= now + 100 + 3

  test "auth origins, alert emails and pruning":
    let user = makeUser(app, email = "origin@example.com")
    var alertMeta: JsonNode = nil
    var alertCount = 0
    discard app.onMailerRecordAuthAlertSend.bindFn(proc (e: MailerRecordEvent) =
      inc alertCount
      alertMeta = e.meta
      e.next())

    var res = req(app, "POST", "/api/collections/users/auth-with-password",
                  body = """{"identity":"origin@example.com","password":"1234567890"}""",
                  headers = @[("User-Agent", "Agent1")])
    check res.status == 200
    var origins = app.db.query("SELECT * FROM `_authOrigins` WHERE recordRef = :r",
                               @[("r", dbValue(user.id))])
    check origins.len == 1
    check alertCount == 0
    check captured.len == 0

    res = req(app, "POST", "/api/collections/users/auth-with-password",
              body = """{"identity":"origin@example.com","password":"1234567890"}""",
              headers = @[("User-Agent", "Agent1")])
    check res.status == 200
    check alertCount == 0
    origins = app.db.query("SELECT * FROM `_authOrigins` WHERE recordRef = :r",
                           @[("r", dbValue(user.id))])
    check origins.len == 1

    res = req(app, "POST", "/api/collections/users/auth-with-password",
              body = """{"identity":"origin@example.com","password":"1234567890"}""",
              headers = @[("User-Agent", "Agent2")])
    check res.status == 200
    check alertCount == 1
    check captured.len == 1
    check captured[0].to[0][1] == "origin@example.com"
    check captured[0].subject == "Login from a new location"
    check alertMeta["info"].getStr.contains("127.0.0.1 Agent2")
    check "127.0.0.1 Agent2" in captured[0].html
    origins = app.db.query("SELECT * FROM `_authOrigins` WHERE recordRef = :r",
                           @[("r", dbValue(user.id))])
    check origins.len == 2

    # password change clears origins, mfas and otps
    let mfaColl = app.findCollection(CollectionNameMFAs)
    let mfa = newRecord(mfaColl)
    mfa.set("collectionRef", newJString(user.collection.id))
    mfa.set("recordRef", newJString(user.id))
    mfa.set("method", newJString("password"))
    saveRecord(app, mfa)
    let otp = makeOtp(app, user, "123456")
    var u = findRecordById(app, "users", user.id)
    u.setPassword("newpassword123")
    saveRecord(app, u)
    check app.db.query("SELECT * FROM `_authOrigins` WHERE recordRef = :r",
                       @[("r", dbValue(user.id))]).len == 0
    check findRecordById(app, CollectionNameMFAs, mfa.id).isNil
    check findRecordById(app, CollectionNameOTPs, otp.id).isNil

  test "new-login pruning keeps max 5 origins":
    let user = makeUser(app, email = "prune@example.com")
    for i in 1 .. 5:
      discard makeOrigin(app, user, "old" & $i, createdOffsetSecs = -10 * i)
    let res = req(app, "POST", "/api/collections/users/auth-with-password",
                  body = """{"identity":"prune@example.com","password":"1234567890"}""",
                  headers = @[("User-Agent", "NewAgent")])
    check res.status == 200
    let rows = app.db.query(
      "SELECT fingerprint FROM `_authOrigins` WHERE recordRef = :r ORDER BY created ASC",
      @[("r", dbValue(user.id))])
    check rows.len == 5
    var fps: seq[string] = @[]
    for r in rows: fps.add r["fingerprint"].getStr
    check "old1" in fps
    check "old4" in fps
    let expectedNew = security.md5("127.0.0.1NewAgent")
    check expectedNew in fps
    check "old5" notin fps

  test "rate limit labels (collection, wildcard and default path)":
    let user = makeUser(app)
    app.settings["rateLimits"]["enabled"] = newJBool(true)
    app.settings["rateLimits"]["rules"] = %*[
      {"label": "*:auth", "audience": "", "maxRequests": 5, "duration": 60},
      {"label": "users:auth", "audience": "", "maxRequests": 1, "duration": 60}
    ]
    var res = req(app, "POST", "/api/collections/users/auth-with-password",
                  body = """{"identity":"user@example.com","password":"1234567890"}""")
    check res.status == 200
    res = req(app, "POST", "/api/collections/users/auth-with-password",
              body = """{"identity":"user@example.com","password":"1234567890"}""")
    check res.status == 429
    check bodyJson(res)["message"].getStr == "Too Many Requests."
    check bodyJson(res)["data"].len == 0

    # wildcard label
    app.settings["rateLimits"]["rules"] = %*[
      {"label": "*:listAuthMethods", "audience": "", "maxRequests": 0, "duration": 60}
    ]
    app.store["__pbRateLimiters__"] = newJObject()
    res = req(app, "GET", "/api/collections/users/auth-methods")
    check res.status == 429

    # excluded IP
    app.settings["rateLimits"]["excludedIPs"] = %*["127.0.0.1"]
    res = req(app, "GET", "/api/collections/users/auth-methods")
    check res.status == 200

  test "OAuth2 auth-with-oauth2 flow with fake provider and validation":
    let demo = newCollection(CollectionTypeBase, "demo1")
    saveCollection(app, demo)
    var res = req(app, "POST", "/api/collections/demo1/auth-with-oauth2",
                  body = """{"provider":"google","code":"abc"}""")
    check res.status == 404

    res = req(app, "POST", "/api/collections/users/auth-with-oauth2",
              body = """{"provider":"google","code":"abc"}""")
    check res.status == 403
    check bodyJson(res)["message"].getStr ==
      "The collection is not configured to allow OAuth2 authentication."

    discard oauthCollection(app)

    res = req(app, "POST", "/api/collections/users/auth-with-oauth2", body = "{bad")
    check res.status == 400
    check bodyJson(res)["message"].getStr ==
      "An error occurred while loading the submitted data."

    res = req(app, "POST", "/api/collections/users/auth-with-oauth2", body = "{}")
    check res.status == 400
    check bodyJson(res)["message"].getStr ==
      "An error occurred while loading the submitted data."
    var b = bodyJson(res)
    check b["data"]["provider"]["code"].getStr == "validation_required"
    check b["data"]["code"]["code"].getStr == "validation_required"

    res = req(app, "POST", "/api/collections/users/auth-with-oauth2",
              body = """{"provider":"unknown","code":"abc"}""")
    check res.status == 400
    b = bodyJson(res)
    check b["data"]["provider"]["code"].getStr == "validation_invalid_provider"
    check "unknown" in b["data"]["provider"]["message"].getStr

    oauth2FetchToken = proc (p: OAuth2Provider, code,
                             verifier: string): OAuth2Token =
      raise newException(ValueError, "token failed")
    res = req(app, "POST", "/api/collections/users/auth-with-oauth2",
              body = """{"provider":"google","code":"abc"}""")
    check res.status == 400
    check bodyJson(res)["message"].getStr == "Failed to fetch OAuth2 token."

    oauth2FetchToken = proc (p: OAuth2Provider, code,
                             verifier: string): OAuth2Token =
      OAuth2Token(accessToken: "at-" & code, refreshToken: "rt",
                  tokenType: "Bearer", expiry: "2030-01-01 00:00:00.000Z")
    oauth2FetchUser = proc (p: OAuth2Provider, t: OAuth2Token): OAuth2User =
      raise newException(ValueError, "user failed")
    res = req(app, "POST", "/api/collections/users/auth-with-oauth2",
              body = """{"provider":"google","code":"abc"}""")
    check res.status == 400
    check bodyJson(res)["message"].getStr == "Failed to fetch OAuth2 user."

    var seenProvider: OAuth2Provider
    var seenCode = ""
    var seenVerifier = ""
    oauth2FetchToken = proc (p: OAuth2Provider, code,
                             verifier: string): OAuth2Token =
      seenProvider = p
      seenCode = code
      seenVerifier = verifier
      OAuth2Token(accessToken: "at-" & code, refreshToken: "rt",
                  tokenType: "Bearer", expiry: "2030-01-01 00:00:00.000Z")
    oauth2FetchUser = proc (p: OAuth2Provider, t: OAuth2Token): OAuth2User =
      OAuth2User(id: "google-user-1", name: "OAuth User", username: "oauth",
                 email: "oauth@example.com", avatarURL: "https://img/a.png",
                 accessToken: t.accessToken, refreshToken: t.refreshToken,
                 expiry: t.expiry, rawUser: %*{"sub": "google-user-1"})

    res = req(app, "POST", "/api/collections/users/auth-with-oauth2",
              body = """{"provider":"google","code":"code123",
                         "codeVerifier":"verifier123",
                         "redirectURL":"http://app/cb",
                         "createData":{"name":"Explicit Name"}}""")
    check res.status == 200
    b = bodyJson(res)
    check seenProvider.clientId == "cid"
    check seenProvider.clientSecret == "csec"
    check seenProvider.redirectURL == "http://app/cb"
    check seenProvider.pkce == true
    check seenCode == "code123"
    check seenVerifier == "verifier123"
    check b.hasKey("token")
    check b["record"]["email"].getStr == "oauth@example.com"
    check b["record"]["name"].getStr == "Explicit Name"
    check b["record"]["verified"].getBool == true
    check b["meta"]["isNew"].getBool == true
    check b["meta"]["id"].getStr == "google-user-1"
    check b["meta"]["email"].getStr == "oauth@example.com"
    check b["meta"]["avatarURL"].getStr == "https://img/a.png"
    check b["meta"]["avatarUrl"].getStr == "https://img/a.png"
    check b["meta"]["accessToken"].getStr == "at-code123"
    check b["meta"]["rawUser"]["sub"].getStr == "google-user-1"
    let createdId = b["record"]["id"].getStr
    let extRows = app.db.query(
      "SELECT * FROM `_externalAuths` WHERE provider = :p AND providerId = :pid",
      @[("p", dbValue("google")), ("pid", dbValue("google-user-1"))])
    check extRows.len == 1
    check extRows[0]["recordRef"].getStr == createdId

    # second login with same provider id reuses existing record
    res = req(app, "POST", "/api/collections/users/auth-with-oauth2",
              body = """{"provider":"google","code":"code456"}""")
    check res.status == 200
    b = bodyJson(res)
    check b["record"]["id"].getStr == createdId
    check b["meta"]["isNew"].getBool == false

    # reported hook event fires with expected data
    var oauthHook = 0
    discard app.onRecordAuthWithOAuth2Request.bindFn(proc (e: RecordAuthFlowRequestEvent) =
      inc oauthHook
      e.next())
    res = req(app, "POST", "/api/collections/users/auth-with-oauth2",
              body = """{"provider":"github","code":"gh1","createData":{"name":"GH User"}}""")
    check res.status == 200
    check oauthHook == 1
    b = bodyJson(res)
    check b["record"]["collectionName"].getStr == "users"
    check b["record"]["name"].getStr == "Explicit Name"
    check b["record"]["email"].getStr == "oauth@example.com"
    # github pkce false, empty code verifier is passed through
    check seenProvider.pkce == false
    check seenVerifier == ""

    # fallback logged-in auth record
    let fallbackUser = makeUser(app, email = "fallback@example.com")
    let fbToken = newAuthToken(app, fallbackUser)
    res = req(app, "POST", "/api/collections/users/auth-with-oauth2",
              token = fbToken,
              body = """{"provider":"oidc","code":"oidc1"}""")
    check res.status == 200
    b = bodyJson(res)
    check b["record"]["id"].getStr == fallbackUser.id
    check b["meta"]["isNew"].getBool == false

    # unverified existing record matched by email becomes verified and resets old password
    let unv = makeUser(app, email = "unverified@example.com")
    oauth2FetchUser = proc (p: OAuth2Provider, t: OAuth2Token): OAuth2User =
      OAuth2User(id: "google-unv", name: "Unv", email: "unverified@example.com",
                 accessToken: t.accessToken, rawUser: %*{})
    res = req(app, "POST", "/api/collections/users/auth-with-oauth2",
              body = """{"provider":"google","code":"unvcode"}""")
    check res.status == 200
    let unvUpdated = findRecordById(app, "users", unv.id)
    check unvUpdated.verified()
    check not unvUpdated.validatePassword("1234567890")

  test "OAuth2 redirect flow, confirmation and Apple name":
    let client = RealtimeClient(
      id: "state123",
      subscriptions: {"@oauth2": newJObject()}.toTable,
      context: initTable[string, JsonNode](),
      pending: @[],
    )
    app.realtimeClients["state123"] = client

    var res = req(app, "GET", "/api/oauth2-redirect?code=abc")
    check res.status == 400
    check "Authentication failed" in res.body
    check "<script>window.close()</script>" in res.body

    res = req(app, "GET", "/api/oauth2-redirect?code=abc&state=missing")
    check res.status == 400
    check "Authentication failed" in res.body

    let noSub = RealtimeClient(id: "nosub",
      subscriptions: {"other": newJObject()}.toTable)
    app.realtimeClients["nosub"] = noSub
    res = req(app, "GET", "/api/oauth2-redirect?code=abc&state=nosub")
    check res.status == 400

    res = req(app, "GET", "/api/oauth2-redirect?state=state123")
    check res.status == 400
    check "Authentication failed" in res.body
    check not ("@oauth2" in client.subscriptions)
    check client.pending.len == 1

    # fresh clients for success/failure/message checks
    let client2 = RealtimeClient(id: "state-ok",
      subscriptions: {"@oauth2": newJObject()}.toTable)
    app.realtimeClients["state-ok"] = client2
    res = req(app, "GET", "/api/oauth2-redirect?state=state-ok&code=code1&error=oops")
    check res.status == 400
    check client2.pending.len == 1
    check "\"error\":\"oops\"" in client2.pending[0]
    check not ("@oauth2" in client2.subscriptions)

    let client3 = RealtimeClient(id: "state-post",
      subscriptions: {"@oauth2": newJObject()}.toTable)
    app.realtimeClients["state-post"] = client3
    res = req(app, "POST", "/api/oauth2-redirect",
              body = "state=state-post&code=postcode",
              headers = @[("Content-Type", "application/x-www-form-urlencoded")])
    check res.status == 200
    check "Authentication completed" in res.body
    check client3.pending.len == 1
    check "\"code\":\"postcode\"" in client3.pending[0]
    check not ("@oauth2" in client3.subscriptions)

    # Apple user name storage
    let client4 = RealtimeClient(id: "state-apple",
      subscriptions: {"@oauth2": newJObject()}.toTable)
    app.realtimeClients["state-apple"] = client4
    let appleCode = "a".repeat(985)
    let userJson = """{"name":{"firstName":"aaa","lastName":"""" &
                    "b".repeat(200) & """"}}"""
    res = req(app, "POST", "/api/oauth2-redirect",
              body = "state=state-apple&code=" & appleCode &
                     "&user=" & encodeUrl(userJson),
              headers = @[("Content-Type", "application/x-www-form-urlencoded")])
    check res.status == 200
    let storedName = app.store.getOrDefault("@redirect_name_" & appleCode)
    check not storedName.isNil and storedName.kind == JString
    check storedName.str == ("aaa " & "b".repeat(146))

    let longClient = RealtimeClient(id: "state-long",
      subscriptions: {"@oauth2": newJObject()}.toTable)
    app.realtimeClients["state-long"] = longClient
    let longCode = "a".repeat(986)
    res = req(app, "POST", "/api/oauth2-redirect",
              body = "state=state-long&code=" & longCode &
                     "&user=" & encodeUrl(userJson),
              headers = @[("Content-Type", "application/x-www-form-urlencoded")])
    check res.status == 200
    check not app.store.hasKey("@redirect_name_" & longCode)

    # XSRF confirmation when IP differs
    app.settings["trustedProxy"]["headers"] = %*["x-test-ip"]
    let client5 = RealtimeClient(id: "state-confirm",
      subscriptions: {"@oauth2": newJObject()}.toTable,
      context: {"pbRealtimeClientIP": newJString("127.0.0.1")}.toTable)
    app.realtimeClients["state-confirm"] = client5
    res = req(app, "GET", "/api/oauth2-redirect?state=state-confirm&code=confirmcode",
              headers = @[("x-test-ip", "127.0.0.2")])
    check res.status == 200
    check "Confirm authentication" in res.body
    check "<form action=\"/api/oauth2-redirect/confirm\" method=\"POST\"" in res.body
    check "<input type=\"hidden\" name=\"state\" value=\"state-confirm\">" in res.body
    check "name=\"key\" value=\"" in res.body
    check client5.pending.len == 0
    check ("@oauth2" in client5.subscriptions)

    var key = ""
    let idx = res.body.find("name=\"key\" value=\"")
    if idx >= 0:
      let start = idx + "name=\"key\" value=\"".len
      let stop = res.body.find('"', start)
      key = res.body[start ..< stop]
    check key.len == 50

    res = req(app, "POST", "/api/oauth2-redirect/confirm",
              body = """{"state":"state-confirm","key":""" & escapeJson(key) & "}")
    check res.status == 200
    check "Authentication completed" in res.body
    check client5.pending.len == 1
    check "\"code\":\"confirmcode\"" in client5.pending[0]
    check not ("@oauth2" in client5.subscriptions)

    # confirm cancel and invalid key
    let client6 = RealtimeClient(id: "state-cancel",
      subscriptions: {"@oauth2": newJObject()}.toTable)
    app.realtimeClients["state-cancel"] = client6
    res = req(app, "POST", "/api/oauth2-redirect/confirm",
              body = """{"state":"state-cancel"}""")
    check res.status == 400
    check "Authentication failed" in res.body
    check client6.pending.len == 1
    check "Cancelled authentication." in client6.pending[0]

    let client7 = RealtimeClient(id: "state-badkey",
      subscriptions: {"@oauth2": newJObject()}.toTable)
    app.realtimeClients["state-badkey"] = client7
    res = req(app, "POST", "/api/oauth2-redirect/confirm",
              body = """{"state":"state-badkey","key":"nope"}""")
    check res.status == 400
    check "Missing or invalid OAuth2 client data." in client7.pending[0]

  test "superuser auth response and IP whitelist":
    let res = req(app, "POST", "/api/collections/_superusers/auth-with-password",
                  body = """{"identity":"admin@example.com","password":"1234567890"}""")
    check res.status == 200
    var b = bodyJson(res)
    check b["record"]["id"].getStr == su.id
    check b["record"]["verified"].getBool == true
    check b["record"]["email"].getStr == "admin@example.com"
    check not b["record"].hasKey("password")
    check not b["record"].hasKey("tokenKey")

    app.settings["superuserIPs"] = %*["10.0.0.1"]
    let res2 = req(app, "POST", "/api/collections/_superusers/auth-with-password",
                   body = """{"identity":"admin@example.com","password":"1234567890"}""")
    check res2.status == 403
    check bodyJson(res2)["message"].getStr ==
      "You are not allowed to perform this request."

  test "OAuth2 redirect live client id, HTML shell and message send hook":
    let clientId = "s".repeat(40)
    let client = RealtimeClient(
      id: clientId,
      subscriptions: {"@oauth2": newJObject()}.toTable,
      context: {"pbRealtimeClientIP": newJString("127.0.0.1")}.toTable,
      pending: @[],
    )
    app.realtimeClients[clientId] = client

    var hookFired = 0
    discard app.onRealtimeMessageSend.bindFn(proc (e: RealtimeMessageEvent) =
      inc hookFired
      e.next())

    var res = req(app, "GET",
      "/api/oauth2-redirect?state=" & clientId & "&code=x")
    check res.status == 200
    check hookFired == 1
    check client.pending.len == 1
    let frame = client.pending[0]
    check frame.startsWith("id:" & clientId & "\n")
    check "event:@oauth2\n" in frame
    let dataLine = frame.split('\n').filterIt(
      it.startsWith("data:"))[0][5..^1]
    let msg = parseJson(dataLine)
    check msg["state"].getStr == clientId
    check msg["code"].getStr == "x"
    check not msg.hasKey("error")
    check not ("@oauth2" in client.subscriptions)

    # HTML matches PocketBase systemui layout (title, blank lines + CSS link)
    check res.body.startsWith(
      "<!DOCTYPE html>\n<html>\n<head>\n" &
      "    <meta charset=\"utf-8\">\n" &
      "    <meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n" &
      "    <title>Authentication completed</title>\n\n")
    check "\n    \n    \n    <link rel=\"stylesheet\" type=\"text/css\" href=\"/_/assets/index-" in res.body
    check "\n</head>\n<body>\n    \n<div class=\"wrapper p-base txt-center\">\n" &
      "    <h3>Authentication completed</h3>\n" in res.body
    check "        <p>You can close this window and go back to the app.</p>" in res.body
    check "</div>\n\n</body>\n</html>\n" in res.body

    let failRes = req(app, "GET",
      "/api/oauth2-redirect?state=missing&code=x")
    check failRes.status == 400
    check failRes.body.startsWith(
      "<!DOCTYPE html>\n<html>\n<head>\n" &
      "    <meta charset=\"utf-8\">\n" &
      "    <meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n" &
      "    <title>Authentication failed</title>\n\n")
    check "\n    \n    \n    <link rel=\"stylesheet\" type=\"text/css\" href=\"/_/assets/index-" in failRes.body
    check "    <h3>Authentication failed</h3>\n" &
      "    <main class=\"m-t-base txt-lg\">\n" &
      "        <p>You can close this window and go back to the app to try again.</p>\n" in failRes.body
    check "</div>\n\n</body>\n</html>\n" in failRes.body
    check hookFired == 1

    # confirmation page mirrors PB template (including its literal </nav>)
    let confirmClient = RealtimeClient(
      id: "confirm-live",
      subscriptions: {"@oauth2": newJObject()}.toTable,
      context: {"pbRealtimeClientIP": newJString("127.0.0.1")}.toTable,
      pending: @[],
    )
    app.realtimeClients["confirm-live"] = confirmClient
    app.settings["trustedProxy"]["headers"] = %*["x-test-ip"]
    res = req(app, "GET",
      "/api/oauth2-redirect?state=confirm-live&code=c",
      headers = @[("x-test-ip", "127.0.0.2")])
    check res.status == 200
    check "<title>Confirm authentication</title>" in res.body
    check "    <h3>Confirm authentication</h3>\n\n" in res.body
    check "    </nav>\n</div>\n" in res.body
    check confirmClient.pending.len == 0

  test "OAuth2 Apple name workaround and superuser signup rejection":
    discard oauthCollection(app)
    app.store["@redirect_name_codeapple"] = newJString("Apple User Name")
    oauth2FetchToken = proc (p: OAuth2Provider, code,
                             verifier: string): OAuth2Token =
      OAuth2Token(accessToken: "at", refreshToken: "rt", expiry: "")
    oauth2FetchUser = proc (p: OAuth2Provider, t: OAuth2Token): OAuth2User =
      OAuth2User(id: "apple-user", name: "", email: "apple@example.com",
                 accessToken: t.accessToken, rawUser: %*{})
    let res = req(app, "POST", "/api/collections/users/auth-with-oauth2",
                  body = """{"provider":"apple","code":"codeapple"}""")
    check res.status == 200
    let b = bodyJson(res)
    check b["meta"]["name"].getStr == "Apple User Name"
    check not app.store.hasKey("@redirect_name_codeapple")

    # superuser collection cannot sign up via OAuth2
    let suColl = app.findCollection(CollectionNameSuperusers)
    suColl.authOptions["oauth2"]["enabled"] = newJBool(true)
    suColl.authOptions["oauth2"]["providers"] = %*[
      {"name": "google", "clientId": "cid", "clientSecret": "csec"}
    ]
    app.collectionsByName["_superusers"] = suColl
    app.collectionsById[suColl.id] = suColl
    oauth2FetchUser = proc (p: OAuth2Provider, t: OAuth2Token): OAuth2User =
      OAuth2User(id: "new-su", email: "newsu@example.com", rawUser: %*{})
    let suRes = req(app, "POST", "/api/collections/_superusers/auth-with-oauth2",
                    body = """{"provider":"google","code":"sucode"}""")
    check suRes.status == 400
    check bodyJson(suRes)["message"].getStr == "Failed to authenticate."
