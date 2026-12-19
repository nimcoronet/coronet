import std/[unittest, json, os, strutils]
import coronet/core/[app, types, records, tokens, collections_db]
import coronet/core/request
import coronet/apis/[server, middlewares, health]

const DataDir = "tmp/test_api_health"

proc freshApp(): App =
  removeDir(DataDir)
  result = newApp(AppConfig(dataDir: DataDir))
  result.bootstrap()
  result.router.bindMw(loadAuthToken())
  let api = result.router.group("/api")
  bindHealthApi(result, api)

proc makeSuperuserToken(app: App): string =
  let c = app.findCollection(CollectionNameSuperusers)
  let r = newRecord(c)
  r.set(FieldNameEmail, %"admin@example.com")
  r.setPassword("1234567890")
  saveRecord(app, r)
  newAuthToken(app, r)

proc makeUserToken(app: App): string =
  let c = app.findCollection("users")
  let r = newRecord(c)
  r.set(FieldNameEmail, %"user@example.com")
  r.setPassword("12345678")
  saveRecord(app, r)
  newAuthToken(app, r)

suite "api health":
  test "guest health response":
    let app = freshApp()
    defer: app.close()
    let res = app.testRequest("GET", "/api/health")
    check res.status == 200
    check res.headers["Content-Type"] == "application/json"
    let body = parseJson(res.body)
    check body["message"].getStr == "API is healthy."
    check body["code"].getInt == 200
    check body["data"].kind == JObject
    check body["data"].len == 0
    check "canBackup" notin res.body
    check "realIP" notin res.body
    check "possibleProxyHeader" notin res.body

  test "HEAD /api/health":
    let app = freshApp()
    defer: app.close()
    let res = app.testRequest("HEAD", "/api/health")
    check res.status == 200
    check res.headers["Content-Type"] == "application/json"

  test "regular user receives no superuser data":
    let app = freshApp()
    defer: app.close()
    let token = makeUserToken(app)
    let res = app.testRequest("GET", "/api/health",
      headers = [("Authorization", token)])
    check res.status == 200
    let body = parseJson(res.body)
    check body["message"].getStr == "API is healthy."
    check body["code"].getInt == 200
    check body["data"].len == 0
    check "canBackup" notin res.body
    check "realIP" notin res.body
    check "possibleProxyHeader" notin res.body

  test "superuser receives extra health data":
    let app = freshApp()
    defer: app.close()
    let token = makeSuperuserToken(app)
    let res = app.testRequest("GET", "/api/health",
      headers = [("Authorization", token)])
    check res.status == 200
    let body = parseJson(res.body)
    check body["message"].getStr == "API is healthy."
    check body["code"].getInt == 200
    check body["data"]["canBackup"].getBool == true
    check body["data"]["realIP"].getStr == "127.0.0.1"
    check body["data"]["possibleProxyHeader"].getStr == ""

    # active backup flag disables canBackup
    app.store["@activeBackup"] = %*{"key": "test"}
    let res2 = app.testRequest("GET", "/api/health",
      headers = [("Authorization", token)])
    check res2.status == 200
    check parseJson(res2.body)["data"]["canBackup"].getBool == false

  test "superuser possibleProxyHeader detection and trustedProxy realIP":
    let app = freshApp()
    defer: app.close()
    let token = makeSuperuserToken(app)

    let res = app.testRequest("GET", "/api/health",
      headers = [("Authorization", token), ("X-Forwarded-For", "1.2.3.4")])
    check res.status == 200
    check parseJson(res.body)["data"]["possibleProxyHeader"].getStr ==
      "X-Forwarded-For"

    app.settings["trustedProxy"]["headers"] = %*["x-test-ip"]
    app.settings["trustedProxy"]["useLeftmostIP"] = %false
    let res2 = app.testRequest("GET", "/api/health",
      headers = [("Authorization", token),
                 ("x-test-ip", "invalid, 10.0.0.1, 10.0.0.2")])
    let data = parseJson(res2.body)["data"]
    check data["realIP"].getStr == "10.0.0.2"
    check data["possibleProxyHeader"].getStr == "x-test-ip"

    app.settings["trustedProxy"]["useLeftmostIP"] = %true
    let res3 = app.testRequest("GET", "/api/health",
      headers = [("Authorization", token),
                 ("x-test-ip", "10.0.0.1, 10.0.0.2")])
    check parseJson(res3.body)["data"]["realIP"].getStr == "10.0.0.1"

  test "invalid token is treated as guest when only loadAuthToken is bound":
    let app = freshApp()
    defer: app.close()
    let res = app.testRequest("GET", "/api/health",
      headers = [("Authorization", "Bearer invalid.token.value")])
    check res.status == 200
    let body = parseJson(res.body)
    check body["code"].getInt == 200
    check body["data"].kind == JObject
    check body["data"].len == 0
