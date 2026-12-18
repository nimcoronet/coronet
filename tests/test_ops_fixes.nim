import std/[unittest, os, json, strutils, options, tables, times, asyncdispatch]
import nimbase/core/[types, app, collections, collections_db, records, tokens,
                    logs, request, fields, filesystem, settings]
import nimbase/db/sqlite
import nimbase/tools/[zip, cron]
import nimbase/apis/[server, middlewares, logs as logsApi, files as filesApi]

proc authMiddleware(app: App): proc (e: RequestEvent) {.closure.} =
  result = proc (e: RequestEvent) =
    let tok = e.bearerToken()
    if tok.len > 0:
      let rec = findRecordByToken(app, tok, TokenTypeAuth)
      if not rec.isNil: e.auth = rec
    e.next()

proc makeSuperuser(app: App, email = "admin@example.com"): Record =
  let c = app.findCollection(CollectionNameSuperusers)
  result = newRecord(c)
  result.set(FieldNameEmail, newJString(email))
  result.setPassword("1234567890")
  saveRecord(app, result)

proc makeRegularUser(app: App, email = "user@example.com"): Record =
  let c = app.findCollection("users")
  result = newRecord(c)
  result.set(FieldNameEmail, newJString(email))
  result.setPassword("1234567890")
  saveRecord(app, result)

proc request(app: App, httpMethod, url, token = "", body = "",
             headers: seq[(string, string)] = @[]): Response =
  var hs = headers
  if token.len > 0:
    hs.add(("Authorization", "Bearer " & token))
  testRequest(app, httpMethod, url, body, hs)

proc jobExpr(app: App, id: string): string =
  for (jobId, expr) in app.cron.jobs():
    if jobId == id:
      return expr
  ""

suite "auto backups":
  test "settings.backups.cron registers and removes __pbAutoBackup__":
    let dir = "tmp/test_ops_autobackup_settings"
    removeDir(dir)
    let app = newApp(AppConfig(dataDir: dir))
    app.bootstrap()
    check jobExpr(app, "__pbAutoBackup__") == ""

    var s = app.settings.copy
    s["backups"]["cron"] = %"*/15 * * * *"
    s["backups"]["cronMaxKeep"] = %3
    app.saveSettings(s)
    check jobExpr(app, "__pbAutoBackup__") == "*/15 * * * *"

    s = app.settings.copy
    s["backups"]["cron"] = %"5 * * * *"
    app.saveSettings(s)
    check jobExpr(app, "__pbAutoBackup__") == "5 * * * *"

    s = app.settings.copy
    s["backups"]["cron"] = %""
    app.saveSettings(s)
    check jobExpr(app, "__pbAutoBackup__") == ""
    app.close()
    removeDir(dir)

  test "job creates @auto_pb_backup_* and prunes oldest to cronMaxKeep":
    let dir = "tmp/test_ops_autobackup_run"
    removeDir(dir)
    let app = newApp(AppConfig(dataDir: dir))
    app.bootstrap()
    var s = app.settings.copy
    s["backups"]["cron"] = %"* * * * *"
    s["backups"]["cronMaxKeep"] = %2
    app.saveSettings(s)

    let bdir = app.dataPath("backups")
    createDir(bdir)
    let now = getTime()
    let names = [
      ("@auto_pb_backup_old1.zip", now - initDuration(hours = 3)),
      ("@auto_pb_backup_old2.zip", now - initDuration(hours = 2)),
      ("@auto_pb_backup_old3.zip", now - initDuration(hours = 1)),
    ]
    for (name, t) in names:
      writeFile(bdir / name, "fake backup")
      setLastModificationTime(bdir / name, t)
    writeFile(bdir / "pb_backup_manual.zip", "manual")
    setLastModificationTime(bdir / "pb_backup_manual.zip", now - initDuration(hours = 5))

    app.cron.run("__pbAutoBackup__")

    var autoFiles: seq[string]
    for kind, path in walkDir(bdir):
      if kind == pcFile and path.extractFilename.startsWith("@auto_pb_backup_"):
        autoFiles.add path.extractFilename
    check autoFiles.len == 2
    check "@auto_pb_backup_old3.zip" in autoFiles
    check "@auto_pb_backup_old1.zip" notin autoFiles
    check "@auto_pb_backup_old2.zip" notin autoFiles
    check fileExists(bdir / "pb_backup_manual.zip")
    var generated = ""
    for name in autoFiles:
      if name.startsWith("@auto_pb_backup_acme_"):
        generated = name
    check generated.len > 0
    check generated.endsWith(".zip")
    # the generated backup is a valid zip with the database files
    let entries = readZip(bdir / generated)
    var entryNames: seq[string]
    for (n, _) in entries: entryNames.add n
    check "data.db" in entryNames
    check "auxiliary.db" in entryNames

    app.close()
    removeDir(dir)

suite "logs maxDataSize and message truncation":
  test "truncates data and message on flush":
    let dir = "tmp/test_ops_logs_truncate"
    removeDir(dir)
    let app = newApp(AppConfig(dataDir: dir))
    app.bootstrap()

    # default maxDataSize (16 KiB) when setting is 0
    let big = newJObject()
    big["blob"] = newJString("z".repeat(30000))
    app.settings["logs"]["maxDataSize"] = %0
    app.logInfo("big-default", big)
    app.flushLogs()
    let row1 = app.auxDb.queryOne(
      "SELECT message, data FROM `_logs` WHERE `message` = ?",
      dbValue("big-default")).get
    let data1 = parseJson(row1["data"].getStr)
    check data1.kind == JObject
    check data1["__pb_truncated__"].getBool
    if data1.hasKey("blob"):
      check data1["blob"].getStr.len < 30000

    # explicit small maxDataSize
    app.settings["logs"]["maxDataSize"] = %40
    let d = newJObject()
    d["a"] = newJString("ok")
    d["b"] = newJString("y".repeat(500))
    app.logInfo("small-limit", d)
    app.flushLogs()
    let row2 = app.auxDb.queryOne(
      "SELECT message, data FROM `_logs` WHERE `message` = ?",
      dbValue("small-limit")).get
    let data2 = parseJson(row2["data"].getStr)
    check data2["__pb_truncated__"].getBool
    check row2["data"].getStr.len < 200

    # data within the limit is stored untouched
    app.settings["logs"]["maxDataSize"] = %100000
    d["b"] = newJString("short")
    app.logInfo("fits", d)
    app.flushLogs()
    let row3 = app.auxDb.queryOne(
      "SELECT message, data FROM `_logs` WHERE `message` = ?",
      dbValue("fits")).get
    let data3 = parseJson(row3["data"].getStr)
    check not data3.hasKey("__pb_truncated__")
    check data3["a"].getStr == "ok"
    check data3["b"].getStr == "short"

    # message truncation to 8000 bytes (independent of maxDataSize)
    app.settings["logs"]["maxDataSize"] = %0
    app.logInfo("m".repeat(9000))
    app.flushLogs()
    let row4 = app.auxDb.queryOne(
      "SELECT message FROM `_logs` WHERE `level` = ? AND length(`message`) > 100",
      dbValue(LogLevelInfo)).get
    check row4["message"].getStr.len == 8000
    check row4["message"].getStr == "m".repeat(8000)

    app.close()
    removeDir(dir)

suite "logs API skips success activity logs":
  test "successful GET/DELETE /api/logs are not logged; errors still are":
    let dir = "tmp/test_ops_logs_skip"
    removeDir(dir)
    let app = newApp(AppConfig(dataDir: dir))
    app.bootstrap()
    app.router.bindMw(Middleware[RequestEvent](
      id: "testLoadAuthToken", priority: -1020, fn: authMiddleware(app)))
    app.router.bindMw(activityLogger())
    let api = app.router.group("/api")
    app.bindLogsApi(api)
    let su = makeSuperuser(app)
    let suToken = newAuthToken(app, su)
    discard makeRegularUser(app)

    var res = request(app, "GET", "/api/logs", suToken)
    check res.status == 200
    res = request(app, "DELETE", "/api/logs", suToken)
    check res.status == 204
    app.flushLogs()
    check app.auxDb.scalar("SELECT COUNT(*) FROM `_logs`").getInt == 0

    # error requests are still logged (SkipSuccessActivityLog only skips 2xx/3xx)
    res = request(app, "GET", "/api/logs")
    check res.status == 401
    app.flushLogs()
    check app.auxDb.scalar("SELECT COUNT(*) FROM `_logs`").getInt == 1

    app.close()
    removeDir(dir)

suite "files API view collections":
  test "serves files through view collections, nested views and multi-file fields":
    let dir = "tmp/test_ops_files_view"
    removeDir(dir)
    let app = newApp(AppConfig(dataDir: dir))
    app.bootstrap()
    app.router.bindMw(loadAuthToken())
    let api = app.router.group("/api")
    app.bindFilesApi(api)

    let base = newCollection(CollectionTypeBase, "ops_view_base")
    base.listRule = some("")
    base.viewRule = some("")
    var ff = FileField(id: "f_ops_doc", name: "doc", maxSelect: 1,
                       protected: false)
    base.fields.add ff
    saveCollection(app, base)
    let rec = newRecord(base)
    rec.addNewFiles("doc", @[UploadedFile(fieldName: "doc",
      filename: "hello.txt", contentType: "text/plain",
      content: "hello from view")])
    saveRecord(app, rec)
    let fname = rec.getString("doc")

    let view1 = newCollection(CollectionTypeView, "ops_view_v1")
    view1.viewQuery = "SELECT id, doc FROM ops_view_base"
    saveCollection(app, view1)

    var res = request(app, "GET",
      "/api/files/ops_view_v1/" & rec.id & "/" & fname)
    check res.status == 200
    check res.body == "hello from view"

    let view2 = newCollection(CollectionTypeView, "ops_view_v2")
    view2.viewQuery = "SELECT id, doc AS attachment FROM ops_view_v1"
    saveCollection(app, view2)
    res = request(app, "GET",
      "/api/files/ops_view_v2/" & rec.id & "/" & fname)
    check res.status == 200
    check res.body == "hello from view"

    let multi = newCollection(CollectionTypeBase, "ops_view_multi")
    multi.listRule = some("")
    multi.viewRule = some("")
    var mf = FileField(id: "f_ops_files", name: "files", maxSelect: 3,
                       protected: false)
    multi.fields.add mf
    saveCollection(app, multi)
    let mrec = newRecord(multi)
    mrec.addNewFiles("files", @[
      UploadedFile(fieldName: "files", filename: "one.txt",
                   contentType: "text/plain", content: "file one"),
      UploadedFile(fieldName: "files", filename: "two.txt",
                   contentType: "text/plain", content: "file two"),
    ])
    saveRecord(app, mrec)
    let fileNames = mrec.getStrings("files")
    check fileNames.len == 2
    let mview = newCollection(CollectionTypeView, "ops_view_multi_view")
    mview.viewQuery = "SELECT id, files FROM ops_view_multi"
    saveCollection(app, mview)
    for i, f in fileNames:
      res = request(app, "GET",
        "/api/files/ops_view_multi_view/" & mrec.id & "/" & f)
      check res.status == 200
      check res.body == (if i == 0: "file one" else: "file two")

    app.close()
    removeDir(dir)

suite "query timeout":
  test "openDb and AppConfig queryTimeoutMs interrupt long-running queries":
    let db = openDb(":memory:", queryTimeoutMs = 20)
    var hit = false
    try:
      discard db.query(
        "WITH RECURSIVE cnt(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM cnt WHERE x < 200000000) SELECT sum(x) FROM cnt")
    except DbError as e:
      hit = true
      check e.code != 0
    check hit
    # connection remains usable after an interrupted statement
    check db.scalar("SELECT 1").getInt == 1
    db.close()

    let dir = "tmp/test_ops_query_timeout"
    removeDir(dir)
    let app = newApp(AppConfig(dataDir: dir, queryTimeoutMs: 20))
    check app.config.queryTimeoutMs == 20
    app.bootstrap()
    var appHit = false
    try:
      discard app.db.query(
        "WITH RECURSIVE cnt(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM cnt WHERE x < 200000000) SELECT sum(x) FROM cnt")
    except DbError:
      appHit = true
    check appHit
    check app.db.scalar("SELECT 1").getInt == 1
    app.close()
    removeDir(dir)

  test "default AppConfig queryTimeoutMs matches PocketBase 30s default":
    let app = newApp(AppConfig(dataDir: "tmp/test_ops_query_timeout_default"))
    check app.config.queryTimeoutMs == 30000
    app.config.queryTimeoutMs = 123
    let app2 = newApp(app.config)
    check app2.config.queryTimeoutMs == 123

suite "sqlite JSON BLOB compatibility":
  test "JSON-declared BLOB values are exposed as text; real BLOBs stay blobs":
    let db = openDb(":memory:")
    defer: db.close()
    db.execScript("CREATE TABLE p (v JSON, b BLOB);")
    discard db.exec("INSERT INTO p (v, b) VALUES (CAST(? AS BLOB), ?)",
      dbValue("{\"a\":1}"), dbValue(@[1'u8, 2'u8, 3'u8]))
    let row = db.queryOne("SELECT v, b FROM p").get
    check row["v"].kind == dvText
    check row["v"].getStr == "{\"a\":1}"
    check parseJson(row["v"].getStr)["a"].getInt == 1
    check row["b"].kind == dvBlob
    check row["b"].b == @[1'u8, 2'u8, 3'u8]
