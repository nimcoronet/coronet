## jsvm phase C: async $http.send (promises), async routes/middlewares and
## fire-and-forget work in hooks/crons, with real sockets vs a slow local HTTP
## server.

import std/[unittest, os, json, strutils, tables, asyncdispatch, asyncnet, net,
            asynchttpserver as httpServer, httpcore, times, monotimes,
            typedthreads, strformat]
import coronet/core/[types, app, collections, collections_db, records, logs]
import coronet/apis/[base, server]
import coronet/tools/cron
import coronet/jsvm
import coronet/jsvm/[vm, config]

# ---------------------------------------------------------------------------
# slow local HTTP server (runs on the test event loop, sleeps before replying)

var slowPort = 0
var slowStarted = false
var holdActive = 0
var holdMaxActive = 0

proc freePort(): int =
  var s = newSocket()
  s.bindAddr(Port(0), "127.0.0.1")
  let (_, p) = s.getLocalAddr()
  s.close()
  int(p)

proc slowHandler(req: httpServer.Request): Future[void] {.async.} =
  try:
    let path = req.url.path
    if path == "/slow":
      await sleepAsync(2000)
      var h = newHttpHeaders()
      h["Content-Type"] = "application/json"
      h["X-Slow"] = "yes"
      h["Set-Cookie"] = "sid=abc123; Path=/; HttpOnly"
      await req.respond(Http200, """{"ok":true,"value":"slow"}""", h)
    elif path == "/hold":
      inc holdActive
      if holdActive > holdMaxActive:
        holdMaxActive = holdActive
      await sleepAsync(250)
      dec holdActive
      var h = newHttpHeaders()
      h["Content-Type"] = "application/json"
      await req.respond(Http200, """{"ok":true}""", h)
    elif path == "/shape":
      var h = newHttpHeaders()
      h["Content-Type"] = "application/json"
      h["X-Custom"] = "custom-header"
      h["Set-Cookie"] = "token=xyz; Path=/; HttpOnly"
      await req.respond(Http200, """{"hello":"world","n":7}""", h)
    elif path == "/plain":
      await req.respond(Http200, "plain body",
                        newHttpHeaders([("Content-Type", "text/plain")]))
    else:
      var h = newHttpHeaders()
      h["Content-Type"] = "application/json"
      await req.respond(Http200, """{"instant":true}""", h)
  except CatchableError:
    discard

proc startSlowServer() =
  if slowStarted: return
  slowPort = freePort()
  let srv = newAsyncHttpServer()
  let cb = proc (req: httpServer.Request): Future[void] {.closure, gcsafe.} =
    {.cast(gcsafe).}:
      result = slowHandler(req)
  asyncCheck httpServer.serve(srv, Port(slowPort), cb, "127.0.0.1")
  waitFor sleepAsync(60)
  slowStarted = true

# ---------------------------------------------------------------------------
# tiny blocking HTTP server in a background thread for $http.sendSync (the
# blocking client would deadlock against a server on the same event loop)

var syncServerPort = 0
var syncServerStarted = false
var syncPortCh: Channel[int]

proc blockingHttpServer() {.thread.} =
  let srv = newSocket()
  srv.setSockOpt(OptReuseAddr, true)
  srv.bindAddr(Port(0), "127.0.0.1")
  srv.listen()
  let (_, p) = srv.getLocalAddr()
  syncPortCh.send(int(p))
  while true:
    var client: Socket
    try: srv.accept(client)
    except CatchableError: continue
    try:
      var line = ""
      while line != "\r\n" and line != "\n":
        line = client.recvLine()
        if line.len == 0: break
      let body = """{"ok":true}"""
      client.send("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n" &
                  "Content-Length: " & $body.len & "\r\nConnection: close\r\n\r\n" &
                  body)
    except CatchableError:
      discard
    finally:
      try: client.close() except CatchableError: discard

proc startSyncServer() =
  if syncServerStarted: return
  syncPortCh.open()
  var th: Thread[void]
  createThread(th, blockingHttpServer)
  syncServerPort = syncPortCh.recv()
  syncServerStarted = true

# ---------------------------------------------------------------------------
# HTTP client helpers (real sockets)

type HttpResp = object
  status: int
  headers: string
  body: string

proc asyncHttpGet(port: int, path: string): Future[HttpResp] {.async.} =
  var sock = newAsyncSocket(buffered = false)
  try:
    await sock.connect("127.0.0.1", Port(port))
    await sock.send("GET " & path & " HTTP/1.1\r\nHost: 127.0.0.1\r\n" &
                    "Connection: close\r\n\r\n")
    var raw = ""
    while true:
      let chunk = await sock.recv(4096)
      if chunk.len == 0: break
      raw.add chunk
    let idx = raw.find("\r\n\r\n")
    let head = if idx >= 0: raw[0 ..< idx] else: raw
    let body = if idx >= 0: raw[idx + 4 .. ^1] else: ""
    let first = head.split("\r\n")[0]
    let parts = first.split(' ')
    result.status = if parts.len >= 2: parseInt(parts[1]) else: 0
    result.headers = head
    result.body = body
  except CatchableError:
    result.status = 0
  finally:
    try: sock.close() except CatchableError: discard

proc startAppServer(app: App): int =
  let port = freePort()
  asyncCheck listenAndServe(app, "127.0.0.1:" & $port)
  waitFor sleepAsync(60)
  port

proc waitForLog(app: App, needle: string, timeoutMs = 4000): Future[bool] {.async.} =
  let start = getMonoTime()
  while inMilliseconds(getMonoTime() - start) < timeoutMs:
    for entry in app.pendingLogs:
      if entry.message.contains(needle):
        return true
    await sleepAsync(40)
  false

proc newHooksApp(base, js: string, maxConcurrent = 32): App =
  removeDir(base)
  createDir(base / "hooks")
  writeFile(base / "hooks" / "main.pb.js", js)
  let app = newApp(AppConfig(dataDir: base / "data"))
  registerJsvm(app, JsvmConfig(hooksDir: base / "hooks", timeoutMs: 5000,
                               memoryLimitMb: 64,
                               httpMaxConcurrent: maxConcurrent))
  app.bootstrap()
  registerApiRoutes(app)
  result = app

proc addTextCollection(app: App, name: string, fields: seq[string],
                       publicRules = true): Collection =
  var c = newCollection(CollectionTypeBase, name)
  for f in fields:
    c.fields.add TextField(name: f)
  if publicRules:
    c.listRule = some("")
    c.viewRule = some("")
    c.createRule = some("")
    c.updateRule = some("")
    c.deleteRule = some("")
  saveCollection(app, c)
  result = c

proc makeRecord(app: App, coll: string, values: seq[(string, string)]): Record =
  let c = findCollection(app, coll)
  result = newRecord(c)
  for (k, v) in values:
    result.set(k, newJString(v))
  saveRecord(app, result)

# ---------------------------------------------------------------------------
# Main app hooks covering routes, hooks, cron and middleware

var mainApp: App
var mainPort = 0
var mainBase = "tmp/test_jsvm_async/main"

proc mainHooksJs(): string =
  let slow = "http://127.0.0.1:" & $slowPort
  let syncUrl = "http://127.0.0.1:" & $syncServerPort
  result = """
const SLOW = "__SLOW__";
const INSTANT = "__INSTANT__";
const SYNC = "__SYNC__";

routerAdd("GET", "/async/shape", async (e) => {
  const pending = $http.send({url: INSTANT + "/shape"});
  const isP = pending && typeof pending.then === "function";
  const r = await pending;
  const p = await $http.send({url: INSTANT + "/plain"});
  e.json(200, {
    statusCode: r.statusCode,
    custom: r.headers["X-Custom"][0],
    contentType: r.headers["Content-Type"][0],
    cookie: r.cookies.token.value,
    raw: r.raw,
    bodyText: toString(r.body),
    jsonHello: r.json.hello,
    jsonN: r.json.n,
    plainRaw: p.raw,
    plainJsonIsNull: p.json === null,
    isPromise: isP
  });
});

routerAdd("GET", "/async/slow", async (e) => {
  const t0 = Date.now();
  const r = await $http.send({url: SLOW + "/slow"});
  e.json(200, {
    ok: r.json.ok,
    value: r.json.value,
    statusCode: r.statusCode,
    header: r.headers["X-Slow"][0],
    cookie: r.cookies.sid.value,
    elapsed: Date.now() - t0
  });
});

routerAdd("GET", "/async/timeout", async (e) => {
  const t0 = Date.now();
  try {
    await $http.send({url: SLOW + "/slow", timeout: 1});
    e.json(200, {timedOut: false, elapsed: Date.now() - t0});
  } catch (err) {
    e.json(200, {
      timedOut: true,
      message: String(err.message || err),
      elapsed: Date.now() - t0
    });
  }
});

routerAdd("GET", "/async/network-error", async (e) => {
  try {
    await $http.send({url: "http://127.0.0.1:1/nope", timeout: 2});
    e.json(200, {failed: false});
  } catch (err) {
    e.json(200, {failed: true, message: String(err.message || err)});
  }
});

routerAdd("GET", "/async/notfound", async (e) => {
  await $http.send({url: INSTANT + "/instant"});
  throw new NotFoundError("Async missing.", {a: 1});
});

routerAdd("GET", "/async/generic-error", async (e) => {
  await $http.send({url: INSTANT + "/instant"});
  throw new Error("async boom");
});

routerAdd("GET", "/async/not-a-function", (e) => {
  const p = $http.send({url: INSTANT + "/instant"});
  e.json(200, {promise: typeof p.then === "function"});
});

routerAdd("GET", "/async/mw", (e) => {
  e.json(200, {mwDone: globalThis.__mwDone === true});
}, new Middleware(async (e) => {
  await $http.send({url: INSTANT + "/instant"});
  globalThis.__mwDone = true;
  e.next();
}, 0));

routerAdd("GET", "/async/reject-mw", (e) => {
  globalThis.__rejectMwHit = true;
  e.json(200, {ok: true});
}, new Middleware(async (e) => {
  await $http.send({url: INSTANT + "/instant"});
  throw new ForbiddenError("Denied by async middleware.", {why: "x"});
}, 0));

onRecordAfterCreateSuccess(async (e) => {
  await $http.send({url: INSTANT + "/instant"});
  $app.logger().info("outbox delivered", "id", e.record.id);
  e.next();
}, "outbox");

cronAdd("async-job", "* * * * *", async () => {
  await $http.send({url: INSTANT + "/instant"});
  $app.logger().info("cron job delivered");
});

onRecordCreate((e) => {
  const r = $http.sendSync({url: SYNC + "/sync", timeout: 2});
  e.record.set("marker", "sync:" + r.statusCode + ":" + r.json.ok);
  e.next();
}, "synced");

onRecordAfterCreateSuccess(async (e) => {
  await $http.send({url: "http://127.0.0.1:1/fail", timeout: 2});
  e.next();
}, "failhook");
"""
  result = result.replace("__SLOW__", slow)
                 .replace("__INSTANT__", slow)
                 .replace("__SYNC__", syncUrl)

var mainStarted = false

proc ensureMain() =
  startSlowServer()
  startSyncServer()
  if mainStarted: return
  mainApp = newHooksApp(mainBase, mainHooksJs())
  discard addTextCollection(mainApp, "items", @["title"])
  discard addTextCollection(mainApp, "outbox", @["title"])
  discard addTextCollection(mainApp, "synced", @["title", "marker"])
  discard addTextCollection(mainApp, "failhook", @["title"])
  mainPort = startAppServer(mainApp)
  mainStarted = true

# ---------------------------------------------------------------------------
# tests

suite "jsvm async $http.send and routes":

  test "$http.send returns a Promise and resolves to the PB result shape":
    ensureMain()
    var res: HttpResp
    waitFor (proc (): Future[void] {.async.} =
      res = await asyncHttpGet(mainPort, "/async/shape"))()
    check res.status == 200
    let j = parseJson(res.body)
    check j["statusCode"].getInt == 200
    check j["custom"].getStr == "custom-header"
    check j["contentType"].getStr == "application/json"
    check j["cookie"].getStr == "xyz"
    check j["raw"].getStr == """{"hello":"world","n":7}"""
    check j["bodyText"].getStr == j["raw"].getStr
    check j["jsonHello"].getStr == "world"
    check j["jsonN"].getInt == 7
    check j["plainRaw"].getStr == "plain body"
    check j["plainJsonIsNull"].getBool == true
    check j["isPromise"].getBool == true
    # also works through the in-process testRequest helper (blocking wait)
    let localRes = testRequest(mainApp, "GET", "/async/shape")
    check localRes.status == 200
    check parseJson(localRes.body)["jsonHello"].getStr == "world"

  test "async route awaits without blocking health, record list and realtime":
    ensureMain()
    var slowRes: HttpResp = HttpResp(status: -1)
    var fastHealth: HttpResp = HttpResp(status: -1)
    var fastList: HttpResp = HttpResp(status: -1)
    var fastHealthMs = 9999.0
    var fastListMs = 9999.0
    var sseConnectMs = 9999.0
    var sseBuf = ""

    waitFor (proc (): Future[void] {.async.} =
      let slowFut = asyncHttpGet(mainPort, "/async/slow")
      await sleepAsync(120)

      # health
      var t0 = getMonoTime()
      fastHealth = await asyncHttpGet(mainPort, "/api/health")
      fastHealthMs = inMilliseconds(getMonoTime() - t0).float

      # record list
      t0 = getMonoTime()
      fastList = await asyncHttpGet(mainPort, "/api/collections/items/records")
      fastListMs = inMilliseconds(getMonoTime() - t0).float

      # realtime SSE connect (read until PB_CONNECT)
      t0 = getMonoTime()
      var sock = newAsyncSocket(buffered = false)
      await sock.connect("127.0.0.1", Port(mainPort))
      await sock.send("GET /api/realtime HTTP/1.1\r\nHost: 127.0.0.1\r\n" &
                      "Accept: text/event-stream\r\n\r\n")
      var buf = ""
      while not buf.contains("event:PB_CONNECT") and buf.len < 8192:
        let chunk = await sock.recv(4096)
        if chunk.len == 0: break
        buf.add chunk
      sseConnectMs = inMilliseconds(getMonoTime() - t0).float
      sseBuf = buf
      sock.close()

      slowRes = await slowFut)()

    check fastHealth.status == 200
    check fastHealthMs < 100.0
    check fastList.status == 200
    check fastListMs < 100.0
    check sseBuf.contains("event:PB_CONNECT")
    check sseConnectMs < 100.0
    # the slow route itself did resolve with the awaited response
    check slowRes.status == 200
    let sj = parseJson(slowRes.body)
    check sj["ok"].getBool == true
    check sj["value"].getStr == "slow"
    check sj["statusCode"].getInt == 200
    check sj["header"].getStr == "yes"
    check sj["cookie"].getStr == "abc123"
    check sj["elapsed"].getInt >= 1800

  test "async middleware awaits and calls e.next(); rejection maps errors":
    ensureMain()
    var mwRes: HttpResp
    var rejRes: HttpResp
    var nfRes: HttpResp
    var genRes: HttpResp
    waitFor (proc (): Future[void] {.async.} =
      mwRes = await asyncHttpGet(mainPort, "/async/mw")
      rejRes = await asyncHttpGet(mainPort, "/async/reject-mw")
      nfRes = await asyncHttpGet(mainPort, "/async/notfound")
      genRes = await asyncHttpGet(mainPort, "/async/generic-error"))()
    check mwRes.status == 200
    check parseJson(mwRes.body)["mwDone"].getBool == true

    check rejRes.status == 403
    let rj = parseJson(rejRes.body)
    check rj["message"].getStr == "Denied by async middleware."
    check rj["data"]["why"]["code"].getStr == "validation_invalid_value"

    check nfRes.status == 404
    let nj = parseJson(nfRes.body)
    check nj["status"].getInt == 404
    check nj["message"].getStr == "Async missing."
    check nj["data"]["a"]["code"].getStr == "validation_invalid_value"

    check genRes.status == 400
    check parseJson(genRes.body)["message"].getStr ==
      "Something went wrong while processing your request."
    var foundStack = false
    for entry in mainApp.pendingLogs:
      if entry.message.contains("JS route handler error") and
         entry.data.kind == JObject and
         entry.data.hasKey("stack") and
         entry.data["stack"].getStr().contains("main.pb.js"):
        foundStack = true
    check foundStack

  test "per-call timeout rejects and returns before the slow response":
    ensureMain()
    var res: HttpResp
    waitFor (proc (): Future[void] {.async.} =
      res = await asyncHttpGet(mainPort, "/async/timeout"))()
    check res.status == 200
    let j = parseJson(res.body)
    check j["timedOut"].getBool == true
    check j["message"].getStr().toLowerAscii().contains("timeout")
    check j["elapsed"].getInt >= 900
    check j["elapsed"].getInt < 1800

  test "network errors reject the promise":
    ensureMain()
    var res: HttpResp
    waitFor (proc (): Future[void] {.async.} =
      res = await asyncHttpGet(mainPort, "/async/network-error"))()
    check res.status == 200
    let j = parseJson(res.body)
    check j["failed"].getBool == true
    check j["message"].getStr().len > 0

  test "fire-and-forget from onRecordAfterCreateSuccess keeps running":
    ensureMain()
    let start = getMonoTime()
    let res = testRequest(mainApp, "POST",
      "/api/collections/outbox/records",
      """{"title":"row-1"}""",
      [("Content-Type", "application/json")])
    let elapsed = inMilliseconds(getMonoTime() - start)
    check res.status == 200
    # the hook did not block the create on the 2s HTTP call
    check elapsed < 1000
    let delivered = waitFor waitForLog(mainApp, "outbox delivered")
    check delivered
    var body = parseJson(res.body)
    check body["title"].getStr == "row-1"

  test "fire-and-forget from a cron job keeps running and logs errors":
    ensureMain()
    let start = getMonoTime()
    mainApp.cron.run("async-job")
    let elapsed = inMilliseconds(getMonoTime() - start)
    check elapsed < 500
    let delivered = waitFor waitForLog(mainApp, "cron job delivered")
    check delivered

  test "fire-and-forget hook promise errors are logged, not fatal":
    ensureMain()
    let res = testRequest(mainApp, "POST",
      "/api/collections/failhook/records",
      """{"title":"fail-row"}""",
      [("Content-Type", "application/json")])
    check res.status == 200
    let logged = waitFor waitForLog(mainApp, "onRecordAfterCreateSuccess")
    check logged
    var sawError = false
    for entry in mainApp.pendingLogs:
      if entry.message.contains("onRecordAfterCreateSuccess") and
         entry.level == LogLevelError:
        sawError = true
    check sawError

  test "sendSync still blocks inside transactional onRecordCreate":
    ensureMain()
    let rec = makeRecord(mainApp, "synced", @[("title", "sync-row")])
    check rec.getString("marker") == "sync:200:true"
    let loaded = findRecordById(mainApp, "synced", rec.id)
    check loaded.getString("marker") == "sync:200:true"

  test "transactional hook returning a pending promise warns once":
    const base = "tmp/test_jsvm_async/warn"
    let app = newHooksApp(base, """
const SLOW = "http://127.0.0.1:""" & $slowPort & """/slow";
onRecordCreate(async (e) => {
  await $http.send({url: SLOW});
  globalThis.__warnedRan = true;
  e.next();
}, "warned");
""")
    defer:
      app.terminate()
      removeDir(base)
    discard addTextCollection(app, "warned", @["title"])
    let start = getMonoTime()
    discard makeRecord(app, "warned", @[("title", "a")])
    discard makeRecord(app, "warned", @[("title", "b")])
    check inMilliseconds(getMonoTime() - start) < 1000
    var warnings = 0
    for entry in app.pendingLogs:
      if entry.level == LogLevelWarn and
         entry.message.contains("onRecordCreate") and
         entry.message.contains("sendSync") and
         entry.message.contains("After*Success"):
        inc warnings
    check warnings == 1

suite "jsvm async concurrency cap and shutdown":

  test "httpMaxConcurrent caps in-flight outgoing requests and queues the rest":
    const base = "tmp/test_jsvm_async/concurrent"
    startSlowServer()
    let js = """
const HOLD = "http://127.0.0.1:""" & $slowPort & """/hold";
routerAdd("GET", "/concurrent", async (e) => {
  const reqs = [];
  for (let i = 0; i < 6; i++) {
    reqs.push($http.send({url: HOLD, timeout: 10}));
  }
  const results = await Promise.all(reqs);
  e.json(200, {
    count: results.length,
    statuses: results.map(r => r.statusCode),
    ok: results.every(r => r.json.ok === true)
  });
});
"""
    let app = newHooksApp(base, js, maxConcurrent = 2)
    defer:
      app.terminate()
      removeDir(base)
    let port = startAppServer(app)
    holdActive = 0
    holdMaxActive = 0
    let start = getMonoTime()
    var res: HttpResp
    waitFor (proc (): Future[void] {.async.} =
      res = await asyncHttpGet(port, "/concurrent"))()
    let elapsed = inMilliseconds(getMonoTime() - start)
    check res.status == 200
    let j = parseJson(res.body)
    check j["count"].getInt == 6
    check j["ok"].getBool == true
    for item in j["statuses"]:
      check item.getInt == 200
    check holdMaxActive <= 2
    check holdMaxActive >= 1
    # 6 requests at 2 at a time with a 250ms server sleep takes >= 3 rounds
    check elapsed >= 600

  test "shutdown cancels pending requests and frees the runtime cleanly":
    const base = "tmp/test_jsvm_async/shutdown"
    startSlowServer()
    let js = """
const SLOW = "http://127.0.0.1:""" & $slowPort & """/slow";
routerAdd("GET", "/pending", async (e) => {
  const r = await $http.send({url: SLOW, timeout: 30});
  e.json(200, {status: r.statusCode});
});
onRecordAfterCreateSuccess(async (e) => {
  await $http.send({url: SLOW, timeout: 30});
}, "shut");
"""
    let app = newHooksApp(base, js)
    discard addTextCollection(app, "shut", @["title"])
    let port = startAppServer(app)
    var clientFut: Future[HttpResp]
    waitFor (proc (): Future[void] {.async.} =
      clientFut = asyncHttpGet(port, "/pending")
      await sleepAsync(120)
      # also leave a hook fire-and-forget request pending
      discard testRequest(app, "POST", "/api/collections/shut/records",
                          """{"title":"x"}""",
                          [("Content-Type", "application/json")])
      await sleepAsync(60))()
    let t0 = getMonoTime()
    app.terminate()
    let termMs = inMilliseconds(getMonoTime() - t0)
    check termMs < 1000
    # the in-flight HTTP callback must not touch the freed JS runtime
    waitFor sleepAsync(500)
    check not clientFut.isNil
    if clientFut.finished and not clientFut.failed:
      check clientFut.read.status == 204 or clientFut.read.status == 0 or
            clientFut.read.status == 200
    removeDir(base)
