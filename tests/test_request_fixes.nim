import std/[unittest, os, json, strutils, options]
import coronet/core/[types, app, collections, collections_db, records,
                    request, tokens, fields, logs]
import coronet/apis/[server, middlewares, records_crud, base]

const TestDir = "tmp/test_request_fixes"

proc freshApp(): App =
  removeDir(TestDir)
  result = newApp(AppConfig(dataDir: TestDir))
  result.bootstrap()

proc bodyJson(res: Response): JsonNode =
  if res.body.len == 0: newJNull() else: parseJson(res.body)

proc makeTestAppWithRecords(): tuple[app: App, rec: Record] =
  result.app = freshApp()
  result.app.router.bindMw(loadAuthToken())
  let api = result.app.router.group("/api")
  result.app.bindRecordsApi(api)
  let c = newCollection(CollectionTypeBase, "picktest")
  c.fields.add TextField(id: "text_title", name: "title")
  c.fields.add EditorField(id: "editor_html", name: "html")
  c.listRule = some("")
  c.viewRule = some("")
  c.createRule = some("")
  saveCollection(result.app, c)
  let saved = result.app.findCollection("picktest")
  let r = newRecord(saved)
  r.set("title", %"Plain title")
  r.set("html", %"<p>Some <b>html</b> body text here</p>")
  saveRecord(result.app, r)
  result.rec = r

suite "request fixes":
  test "fields picker is applied exactly once on record responses":
    let (app, rec) = makeTestAppWithRecords()
    defer:
      app.close()
      removeDir(TestDir)
    let res = app.testRequest("GET",
      "/api/collections/picktest/records/" & rec.id &
      "?fields=id,html:excerpt(10,true)")
    check res.status == 200
    check bodyJson(res)["html"].getStr == "Some html..."

  test "invalid fields on non-record JSON route returns 400": 
    let app = freshApp()
    defer:
      app.close()
      removeDir(TestDir)
    app.router.get("/api/testjson", proc (e: RequestEvent) =
      e.json(200, %*{"name": "x"}))
    let res = app.testRequest("GET", "/api/testjson?fields=name:unknown(1)")
    check res.status == 400
    let b = bodyJson(res)
    check b["message"].getStr == "Something went wrong while processing your request."
    check b["data"].kind == JObject and b["data"].len == 0

  test "unsupported and malformed content types match BindBody":
    let app = freshApp()
    defer:
      app.close()
      removeDir(TestDir)
    app.router.post("/api/body", proc (e: RequestEvent) =
      e.json(200, e.body))
    let unsupported = app.testRequest("POST", "/api/body", "hello",
      [("Content-Type", "text/plain")])
    check unsupported.status == 400
    check bodyJson(unsupported)["message"].getStr == "Unsupported Content-Type."
    check bodyJson(unsupported)["data"].len == 0

    let empty = app.testRequest("POST", "/api/body", "",
      [("Content-Type", "text/plain")])
    check empty.status == 200
    check bodyJson(empty).len == 0

    let jsonPrefixed = app.testRequest("POST", "/api/body", """{"a":1}""",
      [("Content-Type", "application/json; charset=utf-8")])
    check jsonPrefixed.status == 200
    check bodyJson(jsonPrefixed)["a"].getInt == 1

  test "xml body decodes Go exported field names and rejects map binding":
    let app = freshApp()
    defer:
      app.close()
      removeDir(TestDir)
    let req = newRequest("POST", "/api/body",
      "<root><Name>abc</Name><email>ignored</email></root>",
      block:
        var h = newHttpHeaders()
        h["Content-Type"] = "text/xml"
        h)
    let ev = newRequestEventBase(app, req, Response(headers: newHttpHeaders()))
    let b = ev.body
    check b["name"].getStr == "abc"
    check not b.hasKey("email")

    let (rapp, rec) = makeTestAppWithRecords()
    defer:
      rapp.close()
      removeDir(TestDir)
    let xmlRes = rapp.testRequest("POST",
      "/api/collections/picktest/records",
      "<root><Title>xml title</Title></root>",
      [("Content-Type", "text/xml")])
    check xmlRes.status == 400
    check bodyJson(xmlRes)["message"].getStr ==
      "Something went wrong while processing your request."
    let getXml = rapp.testRequest("GET",
      "/api/collections/picktest/records/" & rec.id,
      "<root><Title>x</Title></root>",
      [("Content-Type", "application/xml")])
    check getXml.status == 400
    check bodyJson(getXml)["message"].getStr ==
      "Something went wrong while processing your request."

  test "errors are Sentenized at serialization for message and leaves":
    let app = freshApp()
    defer:
      app.close()
      removeDir(TestDir)
    app.router.get("/api/otp", proc (e: RequestEvent) =
      raise badRequestError("invalid or expired OTP"))
    app.router.get("/api/validation", proc (e: RequestEvent) =
      raise badRequestError("bad data",
        %*{"title": fieldError("validation_required", "cannot be blank")}))
    let otp = app.testRequest("GET", "/api/otp")
    check otp.status == 400
    check bodyJson(otp)["message"].getStr == "Invalid or expired OTP."
    let val = app.testRequest("GET", "/api/validation")
    check val.status == 400
    check bodyJson(val)["message"].getStr == "Bad data."
    check bodyJson(val)["data"]["title"]["message"].getStr == "Cannot be blank."

  test "activity logger stores Sentenized ApiError messages":
    let app = freshApp()
    defer:
      app.close()
      removeDir(TestDir)
    app.router.bindMw(activityLogger())
    app.router.get("/api/lower", proc (e: RequestEvent) =
      raise badRequestError("invalid or expired OTP"))
    let res = app.testRequest("GET", "/api/lower")
    check res.status == 400
    check bodyJson(res)["message"].getStr == "Invalid or expired OTP."
    app.flushLogs()
    let rows = app.auxDb.query(
      "SELECT data FROM `_logs` ORDER BY rowid DESC LIMIT 1")
    check rows.len == 1
    let logged = parseJson(rows[0]["data"].getStr)
    check logged["url"].getStr == "/api/lower"
    check logged["error"].getStr == "Invalid or expired OTP."

  test "hideStartBanner config suppresses the startup banner":
    let app = freshApp()
    defer:
      app.close()
      removeDir(TestDir)
    var cfg = defaultServeConfig()
    check showStartBanner(app, cfg)
    cfg.showStartBanner = false
    check not showStartBanner(app, cfg)
    cfg.showStartBanner = true
    app.config.hideStartBanner = true
    check not showStartBanner(app, cfg)
