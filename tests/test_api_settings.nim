import std/[unittest, os, json, strutils]
import coronet/core/[types, app, collections, collections_db, records, tokens,
                    filesystem]
import coronet/apis/[server, settings as settingsApi]
import fakes3

proc authMiddleware(app: App): proc (e: RequestEvent) {.closure.} =
  result = proc (e: RequestEvent) =
    let tok = e.bearerToken()
    if tok.len > 0:
      let rec = findRecordByToken(app, tok, TokenTypeAuth)
      if not rec.isNil: e.auth = rec
    e.next()

proc newTestApp(): App =
  let dir = "tmp/test_api_settings"
  removeDir(dir)
  result = newApp(AppConfig(dataDir: dir))
  result.bootstrap()
  result.router.bindMw(Middleware[RequestEvent](
    id: "testLoadAuthToken", priority: -1020, fn: authMiddleware(result)))
  let api = result.router.group("/api")
  result.bindSettingsApi(api)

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

proc request(app: App, httpMethod = "", url = "", token = "", body = "",
             headers: seq[(string, string)] = @[]): Response =
  var hs = headers
  if token.len > 0:
    hs.add(("Authorization", "Bearer " & token))
  testRequest(app, httpMethod, url, body, hs)

proc parseBody(res: Response): JsonNode =
  parseJson(res.body)

suite "settings API":
  var app: App
  var suToken: string
  var userToken: string

  setup:
    app = newTestApp()
    let su = makeSuperuser(app)
    suToken = newAuthToken(app, su)
    let userRec = makeRegularUser(app)
    userToken = newAuthToken(app, userRec)

  teardown:
    app.close()
    removeDir("tmp/test_api_settings")

  test "auth guards: guest 401, regular user 403":
    var res = request(app, "GET", "/api/settings")
    check res.status == 401
    var body = parseBody(res)
    check body["message"].str == "The request requires valid record authorization token."
    check body["data"].kind == JObject and body["data"].len == 0

    res = request(app, "GET", "/api/settings", userToken)
    check res.status == 403
    body = parseBody(res)
    check body["message"].str == "The authorized record is not allowed to perform this action."

    res = request(app, "PATCH", "/api/settings", "", "{}")
    check res.status == 401
    res = request(app, "PATCH", "/api/settings", userToken, "{}")
    check res.status == 403
    res = request(app, "POST", "/api/settings/test/s3", userToken, "{}")
    check res.status == 403
    res = request(app, "POST", "/api/settings/test/email", "", "{}")
    check res.status == 401

  test "GET settings defaults, redaction and hook":
    var fired = 0
    var sawOldAppName = ""
    var sawNewAppName = ""
    app.onSettingsListRequest.bindFn(proc (e: SettingsRequestEvent) =
      inc fired
      sawOldAppName = e.oldSettings["meta"]["appName"].str
      sawNewAppName = e.newSettings["meta"]["appName"].str
      e.next())

    let res = request(app, "GET", "/api/settings", suToken)
    check res.status == 200
    check fired == 1
    check sawOldAppName == "Acme"
    check sawNewAppName == "Acme"
    let body = parseBody(res)
    for key in ["superuserIPs", "smtp", "backups", "s3", "meta",
                "rateLimits", "trustedProxy", "batch", "logs"]:
      check body.hasKey(key)
    check body["meta"]["appName"].str == "Acme"
    check body["meta"]["accentColor"].str == "#1055c9"
    check body["smtp"]["port"].getInt == 587
    check body["smtp"]["enabled"].getBool == false
    check body["s3"]["enabled"].getBool == false
    check body["backups"]["s3"]["enabled"].getBool == false
    check body["logs"]["maxDays"].getInt == 5
    check body["batch"]["maxRequests"].getInt == 50
    check body["rateLimits"]["rules"].len == 4
    check not body["smtp"].hasKey("password")
    check not body["s3"].hasKey("secret")
    check not body["backups"]["s3"].hasKey("secret")

  test "PATCH settings partial merge, hook and persistence":
    var fired = 0
    var oldName = ""
    var newName = ""
    app.onSettingsUpdateRequest.bindFn(proc (e: SettingsRequestEvent) =
      inc fired
      oldName = e.oldSettings["meta"]["appName"].str
      newName = e.newSettings["meta"]["appName"].str
      e.next())

    let res = request(app, "PATCH", "/api/settings", suToken,
      """{"meta":{"appName":"NewApp"}}""")
    check res.status == 200
    check fired == 1
    check oldName == "Acme"
    check newName == "NewApp"
    let body = parseBody(res)
    check body["meta"]["appName"].str == "NewApp"
    # untouched nested fields preserved
    check body["meta"]["senderName"].str == "Support"
    check body["meta"]["accentColor"].str == "#1055c9"
    check body["smtp"]["host"].str == "smtp.example.com"
    check app.settings["meta"]["appName"].str == "NewApp"

    # empty PATCH succeeds unchanged
    let resEmpty = request(app, "PATCH", "/api/settings", suToken, "")
    check resEmpty.status == 200
    check parseBody(resEmpty)["meta"]["appName"].str == "NewApp"

  test "PATCH settings secrets round-trip and redaction":
    var res = request(app, "PATCH", "/api/settings", suToken,
      """{"smtp":{"password":"smtp_secret"},"s3":{"secret":"s3_secret"},"backups":{"s3":{"secret":"backup_secret"}}}""")
    check res.status == 200
    check "\"password\"" notin res.body
    check "\"secret\"" notin res.body
    check "smtp_secret" notin res.body
    check "s3_secret" notin res.body
    check "backup_secret" notin res.body
    check app.settings["smtp"]["password"].str == "smtp_secret"
    check app.settings["s3"]["secret"].str == "s3_secret"
    check app.settings["backups"]["s3"]["secret"].str == "backup_secret"

    # sending the redacted GET response back preserves existing secrets
    let getRes = request(app, "GET", "/api/settings", suToken)
    check getRes.status == 200
    res = request(app, "PATCH", "/api/settings", suToken, getRes.body)
    check res.status == 200
    check app.settings["smtp"]["password"].str == "smtp_secret"
    check app.settings["s3"]["secret"].str == "s3_secret"
    check app.settings["backups"]["s3"]["secret"].str == "backup_secret"

    # explicit empty string overwrites
    res = request(app, "PATCH", "/api/settings", suToken,
      """{"smtp":{"password":""}}""")
    check res.status == 200
    check app.settings["smtp"]["password"].str == ""

  test "PATCH settings validation and invalid JSON":
    var res = request(app, "PATCH", "/api/settings", suToken,
      """{"meta":{"appName":""}}""")
    check res.status == 400
    var body = parseBody(res)
    check body["message"].str == "An error occurred while saving the new settings."
    check body["data"]["meta"]["appName"]["code"].str == "validation_required"
    check app.settings["meta"]["appName"].str == "Acme"

    res = request(app, "PATCH", "/api/settings", suToken, "{bad")
    check res.status == 400
    body = parseBody(res)
    check body["message"].str == "An error occurred while loading the submitted data."
    check body["data"].kind == JObject and body["data"].len == 0

    res = request(app, "PATCH", "/api/settings", suToken,
      """{"logs":{"maxDays":-1}}""")
    check res.status == 400
    body = parseBody(res)
    check body["data"]["logs"]["maxDays"]["code"].str ==
      "validation_min_greater_equal_than_required"

    res = request(app, "PATCH", "/api/settings", suToken,
      """{"s3":{"enabled":true}}""")
    check res.status == 400
    body = parseBody(res)
    check body["data"]["s3"]["bucket"]["code"].str == "validation_required"

    res = request(app, "PATCH", "/api/settings", suToken,
      """{"backups":{"cron":"bad"}}""")
    check res.status == 400
    body = parseBody(res)
    check body["data"]["backups"]["cron"]["code"].str == "validation_invalid_cron"

  test "test/s3 validation and not-enabled error":
    var res = request(app, "POST", "/api/settings/test/s3", suToken, "{}")
    check res.status == 400
    var body = parseBody(res)
    check body["message"].str == "Failed to test the S3 filesystem."
    check body["data"]["filesystem"]["code"].str == "validation_required"

    res = request(app, "POST", "/api/settings/test/s3", suToken,
      """{"filesystem":"other"}""")
    check res.status == 400
    body = parseBody(res)
    check body["data"]["filesystem"]["code"].str == "validation_in_invalid"

    res = request(app, "POST", "/api/settings/test/s3", suToken,
      """{"filesystem":"storage"}""")
    check res.status == 400
    body = parseBody(res)
    check body["message"].str ==
      "Failed to test the S3 filesystem. Raw error: \nS3 storage filesystem is not enabled."
    check body["data"].kind == JObject and body["data"].len == 0

    res = request(app, "POST", "/api/settings/test/s3", suToken,
      """{"filesystem":"backups"}""")
    check res.status == 400
    body = parseBody(res)
    check "not enabled" in body["message"].str

    res = request(app, "POST", "/api/settings/test/s3", suToken, "{bad")
    check res.status == 400
    body = parseBody(res)
    check body["message"].str == "An error occurred while loading the submitted data."

  test "test/s3 enabled calls pluggable impl":
    var res = request(app, "PATCH", "/api/settings", suToken,
      """{"s3":{"enabled":true,"bucket":"b","region":"r","endpoint":"https://s3.example.com","accessKey":"a","secret":"s"}}""")
    check res.status == 200

    # override impl to succeed
    let original = settingsApi.testS3Impl
    defer: settingsApi.testS3Impl = original
    var calledFs = ""
    settingsApi.testS3Impl = proc (app: App, config: JsonNode): string =
      calledFs = config["bucket"].str
      ""
    res = request(app, "POST", "/api/settings/test/s3", suToken,
      """{"filesystem":"storage"}""")
    check res.status == 204
    check res.body.len == 0
    check calledFs == "b"

    # override impl to return raw error
    settingsApi.testS3Impl = proc (app: App, config: JsonNode): string =
      "upload failed"
    res = request(app, "POST", "/api/settings/test/s3", suToken,
      """{"filesystem":"storage"}""")
    check res.status == 400
    let body = parseBody(res)
    check body["message"].str ==
      "Failed to test the S3 filesystem. Raw error: \nupload failed."

  test "test/s3 real implementation and filesystem refresh":
    let fake = startFakeS3()
    defer: stopFakeS3(fake)
    let cfg = %*{
      "enabled": true,
      "bucket": "testbucket",
      "region": "us-east-1",
      "endpoint": "http://127.0.0.1:" & $fake.port,
      "accessKey": "test_access",
      "secret": "test_secret",
      "forcePathStyle": true
    }
    var res = request(app, "PATCH", "/api/settings", suToken,
      $(%*{"s3": cfg, "backups": {"s3": cfg}}))
    check res.status == 200
    check app.filesystem of S3FileSystem

    res = request(app, "POST", "/api/settings/test/s3", suToken,
      """{"filesystem":"storage"}""")
    check res.status == 204
    check fake.f3Keys().len == 0
    res = request(app, "POST", "/api/settings/test/s3", suToken,
      """{"filesystem":"backups"}""")
    check res.status == 204
    check fake.f3Keys().len == 0
    check fake.f3SigFailures == 0

    # bad credentials -> 400 with the raw S3 error
    var badCfg = cfg.copy()
    badCfg["secret"] = %"wrong_secret"
    res = request(app, "PATCH", "/api/settings", suToken,
      $(%*{"s3": badCfg}))
    check res.status == 200
    check app.filesystem of S3FileSystem
    let sigBefore = fake.f3SigFailures
    res = request(app, "POST", "/api/settings/test/s3", suToken,
      """{"filesystem":"storage"}""")
    check res.status == 400
    var body = parseBody(res)
    check body["message"].str.startsWith(
      "Failed to test the S3 filesystem. Raw error: \n")
    check "failed to upload a test file" in body["message"].str
    check fake.f3SigFailures > sigBefore
    check fake.f3Keys().len == 0

    # disabling S3 rebuilds the app filesystem back to local
    res = request(app, "PATCH", "/api/settings", suToken,
      """{"s3":{"enabled":false}}""")
    check res.status == 200
    check app.filesystem of LocalFileSystem
    res = request(app, "POST", "/api/settings/test/s3", suToken,
      """{"filesystem":"storage"}""")
    check res.status == 400
    check "not enabled" in parseBody(res)["message"].str

  test "test/email validation":
    var res = request(app, "POST", "/api/settings/test/email", suToken, "{}")
    check res.status == 400
    var body = parseBody(res)
    check body["message"].str == "Failed to send the test email."
    check body["data"]["email"]["code"].str == "validation_required"
    check body["data"]["template"]["code"].str == "validation_required"

    res = request(app, "POST", "/api/settings/test/email", suToken,
      """{"email":"bad","template":"x"}""")
    check res.status == 400
    body = parseBody(res)
    check body["data"]["email"]["code"].str == "validation_is_email"
    check body["data"]["template"]["code"].str == "validation_in_invalid"

    res = request(app, "POST", "/api/settings/test/email", suToken,
      """{"email":"a@b.com","template":"verification","collection":"missing"}""")
    check res.status == 400
    body = parseBody(res)
    check body["data"]["collection"]["code"].str ==
      "validation_invalid_auth_collection"

    res = request(app, "POST", "/api/settings/test/email", suToken,
      """{"email":"a@b.com","template":"verification","collection":"posts"}""")
    # posts collection doesn't exist; still an invalid auth collection
    check res.status == 400
    body = parseBody(res)
    check body["data"]["collection"]["code"].str ==
      "validation_invalid_auth_collection"

    res = request(app, "POST", "/api/settings/test/email", suToken, "{bad")
    check res.status == 400
    body = parseBody(res)
    check body["message"].str == "An error occurred while loading the submitted data."

  test "test/email default error and pluggable impl":
    var res = request(app, "POST", "/api/settings/test/email", suToken,
      """{"email":"a@b.com","template":"verification","collection":"users"}""")
    check res.status == 400
    var body = parseBody(res)
    check body["message"].str ==
      "Failed to send the test email. Raw error: \nSMTP is not configured."
    check body["data"].kind == JObject and body["data"].len == 0

    let original = settingsApi.testEmailImpl
    defer: settingsApi.testEmailImpl = original
    var capturedEmail = ""
    var capturedTemplate = ""
    var capturedCollection = ""
    settingsApi.testEmailImpl = proc (app: App, body: JsonNode): string =
      capturedEmail = body.getOrDefault("email").getStr
      capturedTemplate = body.getOrDefault("template").getStr
      capturedCollection = body.getOrDefault("collection").getStr
      ""
    res = request(app, "POST", "/api/settings/test/email", suToken,
      """{"email":"test@example.com","template":"login-alert","collection":"users"}""")
    check res.status == 204
    check res.body.len == 0
    check capturedEmail == "test@example.com"
    check capturedTemplate == "login-alert"
    check capturedCollection == "users"

    # empty optional collection falls back to _superusers (impl receives body)
    res = request(app, "POST", "/api/settings/test/email", suToken,
      """{"email":"test@example.com","template":"otp"}""")
    check res.status == 204
    check capturedCollection == ""

    settingsApi.testEmailImpl = proc (app: App, body: JsonNode): string =
      "smtp connect failed"
    res = request(app, "POST", "/api/settings/test/email", suToken,
      """{"email":"test@example.com","template":"otp"}""")
    check res.status == 400
    body = parseBody(res)
    check body["message"].str ==
      "Failed to send the test email. Raw error: \nsmtp connect failed."
