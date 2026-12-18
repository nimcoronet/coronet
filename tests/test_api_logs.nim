import std/[unittest, os, json, strutils, options]
import nimbase/core/[types, app, collections, collections_db, records, tokens, logs]
import nimbase/apis/[server, logs as logsApi]

proc authMiddleware(app: App): proc (e: RequestEvent) {.closure.} =
  result = proc (e: RequestEvent) =
    let tok = e.bearerToken()
    if tok.len > 0:
      let rec = findRecordByToken(app, tok, TokenTypeAuth)
      if not rec.isNil: e.auth = rec
    e.next()

proc newTestApp(): App =
  let dir = "tmp/test_api_logs"
  removeDir(dir)
  result = newApp(AppConfig(dataDir: dir))
  result.bootstrap()
  result.router.bindMw(Middleware[RequestEvent](
    id: "testLoadAuthToken", priority: -1020, fn: authMiddleware(result)))
  let api = result.router.group("/api")
  result.bindLogsApi(api)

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

proc seedLogs(app: App) =
  discard app.auxDb.exec(
    "INSERT INTO `_logs` (`id`, `level`, `message`, `data`, `created`) VALUES (?, ?, ?, ?, ?)",
    dbValue("873f2133-9f38-44fb-bf82-c8f53b310d91"), dbValue(0),
    dbValue("test_message1"), dbValue("""{"status":200}"""),
    dbValue("2022-05-01 10:00:00.123Z"))
  discard app.auxDb.exec(
    "INSERT INTO `_logs` (`id`, `level`, `message`, `data`, `created`) VALUES (?, ?, ?, ?, ?)",
    dbValue("f2133873-44fb-9f38-bf82-c918f53b310d"), dbValue(8),
    dbValue("test_message2"), dbValue("""{"status":400,"extra":"x"}"""),
    dbValue("2022-05-02 10:00:00.123Z"))

suite "logs API":
  var app: App
  var suToken: string
  var userToken: string

  setup:
    app = newTestApp()
    let su = makeSuperuser(app)
    suToken = newAuthToken(app, su)
    let userRec = makeRegularUser(app)
    userToken = newAuthToken(app, userRec)
    seedLogs(app)

  teardown:
    app.close()
    removeDir("tmp/test_api_logs")

  test "auth guards: guest 401, regular user 403":
    for url in ["/api/logs", "/api/logs/stats",
                "/api/logs/873f2133-9f38-44fb-bf82-c8f53b310d91"]:
      var res = request(app, "GET", url)
      check res.status == 401
      var body = parseBody(res)
      check body["message"].str == "The request requires valid record authorization token."
      check body["data"].kind == JObject and body["data"].len == 0

      res = request(app, "GET", url, userToken)
      check res.status == 403
      body = parseBody(res)
      check body["message"].str == "The authorized record is not allowed to perform this action."

  test "list logs: shape, filter, sort, pagination, skipTotal, errors":
    var res = request(app, "GET", "/api/logs", suToken)
    check res.status == 200
    var body = parseBody(res)
    check body["page"].getInt == 1
    check body["perPage"].getInt == 30
    check body["totalItems"].getInt == 2
    check body["totalPages"].getInt == 1
    check body["items"].len == 2
    var byId: seq[string] = @[]
    for item in body["items"].elems:
      byId.add item["id"].str
      check item.hasKey("id") and item.hasKey("created") and
            item.hasKey("data") and item.hasKey("message") and item.hasKey("level")
      check not item.hasKey("updated")
    check "873f2133-9f38-44fb-bf82-c8f53b310d91" in byId
    check "f2133873-44fb-9f38-bf82-c918f53b310d" in byId
    for item in body["items"].elems:
      if item["id"].str == "873f2133-9f38-44fb-bf82-c8f53b310d91":
        check item["created"].str == "2022-05-01 10:00:00.123Z"
        check item["data"]["status"].getInt == 200
        check item["message"].str == "test_message1"
        check item["level"].getInt == 0
      elif item["id"].str == "f2133873-44fb-9f38-bf82-c918f53b310d":
        check item["created"].str == "2022-05-02 10:00:00.123Z"
        check item["data"]["status"].getInt == 400
        check item["data"]["extra"].str == "x"
        check item["message"].str == "test_message2"
        check item["level"].getInt == 8

    res = request(app, "GET", "/api/logs?filter=data.status%3E200", suToken)
    check res.status == 200
    body = parseBody(res)
    check body["totalItems"].getInt == 1
    check body["items"].len == 1
    check body["items"][0]["id"].str == "f2133873-44fb-9f38-bf82-c918f53b310d"

    res = request(app, "GET", "/api/logs?sort=-created", suToken)
    check res.status == 200
    body = parseBody(res)
    check body["items"][0]["id"].str == "f2133873-44fb-9f38-bf82-c918f53b310d"

    res = request(app, "GET", "/api/logs?perPage=1&page=2", suToken)
    check res.status == 200
    body = parseBody(res)
    check body["page"].getInt == 2
    check body["perPage"].getInt == 1
    check body["totalItems"].getInt == 2
    check body["totalPages"].getInt == 2
    check body["items"].len == 1
    check body["items"][0]["id"].str == "f2133873-44fb-9f38-bf82-c918f53b310d"

    res = request(app, "GET", "/api/logs?skipTotal=true&perPage=1", suToken)
    check res.status == 200
    body = parseBody(res)
    check body["totalItems"].getInt == -1
    check body["totalPages"].getInt == -1

    res = request(app, "GET", "/api/logs?filter=invalidfield~1", suToken)
    check res.status == 400
    body = parseBody(res)
    check body["message"].str == "Something went wrong while processing your request."
    check body["data"].kind == JObject and body["data"].len == 0

    res = request(app, "GET", "/api/logs?page=abc", suToken)
    check res.status == 400

  test "list flushes pending logs before reading":
    app.pendingLogs.add LogEntry(level: LogLevelInfo, message: "pending_log",
      data: %*{"status": 201})
    let res = request(app, "GET",
      "/api/logs?filter=message='pending_log'", suToken)
    check res.status == 200
    let body = parseBody(res)
    check body["totalItems"].getInt == 1
    check body["items"][0]["message"].str == "pending_log"
    check body["items"][0]["data"]["status"].getInt == 201

  test "view log: found, missing, empty":
    let res = request(app, "GET",
      "/api/logs/873f2133-9f38-44fb-bf82-c8f53b310d91", suToken)
    check res.status == 200
    let body = parseBody(res)
    check body["id"].str == "873f2133-9f38-44fb-bf82-c8f53b310d91"
    check body["message"].str == "test_message1"
    check body["level"].getInt == 0
    check body["data"]["status"].getInt == 200

    let missing = request(app, "GET", "/api/logs/missing-id", suToken)
    check missing.status == 404
    let mbody = parseBody(missing)
    check mbody["message"].str == "The requested resource wasn't found."
    check mbody["data"].kind == JObject and mbody["data"].len == 0

  test "logs stats: both buckets, filter, invalid filter, empty":
    var res = request(app, "GET", "/api/logs/stats", suToken)
    check res.status == 200
    var body = parseBody(res)
    check body.kind == JArray
    check body.len == 2
    check body[0]["date"].str == "2022-05-01 10:00:00.000Z"
    check body[0]["total"].getInt == 1
    check body[1]["date"].str == "2022-05-02 10:00:00.000Z"
    check body[1]["total"].getInt == 1

    res = request(app, "GET", "/api/logs/stats?filter=data.status%3E200", suToken)
    check res.status == 200
    body = parseBody(res)
    check body.len == 1
    check body[0]["date"].str == "2022-05-02 10:00:00.000Z"
    check body[0]["total"].getInt == 1

    res = request(app, "GET", "/api/logs/stats?filter=invalid~1", suToken)
    check res.status == 400
    body = parseBody(res)
    check body["message"].str == "Invalid filter format."
    check body["data"].kind == JObject and body["data"].len == 0

    # empty table
    discard app.auxDb.exec("DELETE FROM `_logs`")
    res = request(app, "GET", "/api/logs/stats", suToken)
    check res.status == 200
    check parseBody(res).kind == JArray
    check parseBody(res).len == 0
    res = request(app, "GET", "/api/logs", suToken)
    check res.status == 200
    body = parseBody(res)
    check body["totalItems"].getInt == 0
    check body["items"].len == 0

  test "delete/truncate logs":
    var res = request(app, "DELETE", "/api/logs", suToken)
    check res.status == 204
    check res.body.len == 0
    check app.auxDb.scalar("SELECT COUNT(*) FROM `_logs`").getInt == 0

    res = request(app, "DELETE", "/api/logs", userToken)
    check res.status == 403
    res = request(app, "DELETE", "/api/logs")
    check res.status == 401
