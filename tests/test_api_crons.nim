import std/[unittest, os, json, asyncdispatch]
import coronet/core/[types, app, collections, collections_db, records, tokens, logs]
import coronet/tools/cron
import coronet/db/sqlite
import coronet/apis/[server, crons as cronsApi]

proc authMiddleware(app: App): proc (e: RequestEvent) {.closure.} =
  result = proc (e: RequestEvent) =
    let tok = e.bearerToken()
    if tok.len > 0:
      let rec = findRecordByToken(app, tok, TokenTypeAuth)
      if not rec.isNil: e.auth = rec
    e.next()

proc newTestApp(): App =
  let dir = "tmp/test_api_crons"
  removeDir(dir)
  result = newApp(AppConfig(dataDir: dir))
  result.bootstrap()
  result.router.bindMw(Middleware[RequestEvent](
    id: "testLoadAuthToken", priority: -1020, fn: authMiddleware(result)))
  let api = result.router.group("/api")
  result.bindCronsApi(api)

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

suite "crons API":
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
    removeDir("tmp/test_api_crons")

  test "auth guards: guest 401, regular user 403":
    var res = request(app, "GET", "/api/crons")
    check res.status == 401
    var body = parseBody(res)
    check body["message"].str == "The request requires valid record authorization token."
    check body["data"].kind == JObject and body["data"].len == 0

    res = request(app, "GET", "/api/crons", userToken)
    check res.status == 403
    body = parseBody(res)
    check body["message"].str == "The authorized record is not allowed to perform this action."

    res = request(app, "POST", "/api/crons/__pbLogsCleanup__")
    check res.status == 401
    res = request(app, "POST", "/api/crons/__pbLogsCleanup__", userToken)
    check res.status == 403

  test "list crons returns jobs with id and expression":
    let res = request(app, "GET", "/api/crons", suToken)
    check res.status == 200
    let body = parseBody(res)
    check body.kind == JArray
    var byId: seq[string] = @[]
    for item in body.elems:
      check item.hasKey("id") and item.hasKey("expression")
      check item.len == 2
      byId.add item["id"].str
    check "__pbLogsCleanup__" in byId
    check "__pbDBOptimize__" in byId
    for item in body.elems:
      if item["id"].str == "__pbLogsCleanup__":
        check item["expression"].str == "0 */6 * * *"
      elif item["id"].str == "__pbDBOptimize__":
        check item["expression"].str == "0 0 * * *"

  test "list crons includes custom jobs and non-pb jobs sort first":
    app.cron.add("test_job", "*/5 * * * *", proc () = discard)
    let res = request(app, "GET", "/api/crons", suToken)
    check res.status == 200
    let body = parseBody(res)
    check body.len == 5
    check body[0]["id"].str == "test_job"
    var ids: seq[string] = @[]
    for item in body.elems: ids.add item["id"].str
    check "__pbMFACleanup__" in ids
    check "__pbOTPCleanup__" in ids
    check body[0]["expression"].str == "*/5 * * * *"

  test "run cron job asynchronously after the response and missing job 404":
    proc drainCallbacks() =
      while hasPendingOperations():
        poll(1)

    var calls = 0
    app.cron.add("test_job", "* * * * *", proc () = inc calls)

    var res = request(app, "POST", "/api/crons/test_job", suToken)
    check res.status == 204
    check res.body.len == 0
    # the job is scheduled after the 204 response is produced
    check calls == 0
    drainCallbacks()
    check calls == 1

    res = request(app, "POST", "/api/crons/test_job", suToken, "{}")
    check res.status == 204
    check calls == 1
    drainCallbacks()
    check calls == 2

    res = request(app, "POST", "/api/crons/missing", suToken)
    check res.status == 404
    let body = parseBody(res)
    check body["message"].str == "Missing or invalid cron job."
    check body["data"].kind == JObject and body["data"].len == 0
    drainCallbacks()
    check calls == 2

  test "empty cron list after removing all jobs":
    app.cron.removeAll()
    let res = request(app, "GET", "/api/crons", suToken)
    check res.status == 200
    check res.body == "[]"

  test "job throwing still returns 204 and is logged":
    app.cron.add("boom", "* * * * *", proc () =
      raise newException(ValueError, "boom"))
    let res = request(app, "POST", "/api/crons/boom", suToken)
    check res.status == 204
    while hasPendingOperations():
      poll(1)
    app.flushLogs()
    let row = app.auxDb.queryOne(
      "SELECT message, data FROM `_logs` WHERE `message` = ?",
      dbValue("Cron job \"boom\" failed"))
    check row.isSome
    check parseJson(row.get["data"].getStr)["error"].getStr == "boom"
