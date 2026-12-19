## jsvm phase B2 utility bindings tests: $security, $os, $http.sendSync,
## cronAdd/cronRemove, require, toString/toBytes.

import std/[unittest, os, json, strutils, tables, times, monotimes, net,
            random, typedthreads]
import coronet/core/[types, app]
import coronet/apis/server
import coronet/tools/[security, cron]
import coronet/jsvm
import coronet/jsvm/[vm, config, utils_binds]

# ---------------------------------------------------------------------------
# local blocking HTTP server (background thread, 127.0.0.1 only)

var httpPortCh: Channel[string]
httpPortCh.open()
var httpThread: Thread[void]
var httpPort = -1

proc recvHttpLine(sock: Socket): string =
  var line = ""
  try:
    line = sock.recvLine(timeout = 5000)
  except CatchableError:
    return ""
  if line.endsWith("\r\n"):
    line.setLen(line.len - 2)
  elif line.endsWith("\n"):
    line.setLen(line.len - 1)
  result = line

proc fakeHttpServer() {.thread.} =
  let srv = newSocket()
  srv.setSockOpt(OptReuseAddr, true)
  srv.bindAddr(Port(0), "127.0.0.1")
  srv.listen()
  let (_, p) = srv.getLocalAddr()
  httpPortCh.send($p)
  while true:
    var client: Socket
    try:
      srv.accept(client)
    except CatchableError:
      continue
    try:
      let first = recvHttpLine(client)
      let parts = first.split(' ')
      let meth = if parts.len > 0: parts[0] else: ""
      var path = if parts.len > 1: parts[1] else: ""
      let qi = path.find('?')
      if qi >= 0: path = path[0 ..< qi]
      var headers = initTable[string, string]()
      while true:
        let line = recvHttpLine(client)
        if line.len == 0: break
        let ci = line.find(':')
        if ci > 0:
          headers[line[0 ..< ci].strip().toLowerAscii] =
            line[ci + 1 .. ^1].strip()
      var body = ""
      if headers.hasKey("content-length"):
        var n = 0
        try: n = parseInt(headers["content-length"]) except ValueError: n = 0
        if n > 0:
          body = newString(n)
          var got = 0
          while got < n:
            let r = client.recv(addr body[got], n - got)
            if r <= 0: break
            got += r
          if got < n: body.setLen(got)

      var status = "200 OK"
      var respBody = ""
      var extra = ""
      if path == "/slow":
        sleep(1500)
        respBody = "slow"
      elif path == "/plain":
        extra = "Content-Type: text/plain\r\n"
        respBody = "hello"
      elif path == "/echo":
        let info = %*{
          "method": meth,
          "body": body,
          "header1": headers.getOrDefault("header1", ""),
          "path": path
        }
        extra = "Content-Type: application/json\r\n"
        respBody = $info
      elif path == "/json":
        let info = %*{"method": meth, "body": body, "ok": true}
        extra = "Content-Type: application/json\r\n" &
                "X-Custom: custom_header\r\n" &
                "Set-Cookie: sessionId=123456; Path=/; HttpOnly\r\n"
        respBody = $info
      else:
        status = "404 Not Found"
        respBody = "missing"
      let resp = "HTTP/1.1 " & status & "\r\n" & extra &
        "Content-Length: " & $respBody.len &
        "\r\nConnection: close\r\n\r\n" & respBody
      client.send(resp)
    except CatchableError:
      discard
    finally:
      try: client.close() except CatchableError: discard

proc ensureHttpServer(): int =
  if httpPort < 0:
    createThread(httpThread, fakeHttpServer)
    let line = httpPortCh.recv()
    httpPort = parseInt(line)
  httpPort

# ---------------------------------------------------------------------------
# vm helpers

proc newUtilsVm(hooksDir = "", timeoutMs = 2000, app: App = nil): JsVm =
  newJsVm(app, JsvmConfig(hooksDir: hooksDir, hooksWatch: false,
                          timeoutMs: timeoutMs, memoryLimitMb: 32))

proc evalJson(vm: JsVm, src: string): JsonNode =
  let v = vm.evalString(src, "test.js")
  defer: vm.jsFree(v)
  vm.jsToJson(v)

proc evalStr(vm: JsVm, src: string): string =
  let v = vm.evalString(src, "test.js")
  defer: vm.jsFree(v)
  vm.jsToString(v)

# ---------------------------------------------------------------------------
# $security

suite "jsvm $security":
  test "hashes, hmacs and constant time equality":
    let vm = newUtilsVm()
    defer: vm.close()
    setupUtilsBinds(vm)

    check evalStr(vm, "$security.md5('123')") == security.md5("123")
    check evalStr(vm, "$security.sha256('123')") == security.sha256("123")
    check evalStr(vm, "$security.sha512('123')") == security.sha512("123")
    check evalStr(vm, "$security.hs256('hello', 'test')") ==
      "f151ea24bda91a18e89b8bb5793ef324b2a02133cce15a28a719acbd2e58a986"
    check evalStr(vm, "$security.hs512('hello', 'test')") ==
      "44f280e11103e295c26cd61dd1cdd8178b531b860466867c13b1c37a26b6389f8af110efbe0bb0717b9d9c87f6fe1c97b3b1690936578890e5669abf279fe7fd"
    check evalStr(vm, "$security.equal('abc', 'abc')") == "true"
    check evalStr(vm, "$security.equal('abc', 'abcd')") == "false"

  test "random strings":
    let vm = newUtilsVm()
    defer: vm.close()
    setupUtilsBinds(vm)

    check evalJson(vm, "({r: $security.randomString(12).length, l: $security.randomString(12)})")["r"].getInt == 12
    check evalStr(vm, "$security.randomStringWithAlphabet(7, 'abc').split('').every(c => 'abc'.includes(c))") == "true"
    check evalStr(vm, "$security.randomStringWithAlphabet(7, 'abc').length") == "7"
    check evalStr(vm, "$security.pseudorandomString(8).length") == "8"
    check evalStr(vm, "$security.pseudorandomStringWithAlphabet(9, 'xy').split('').every(c => c === 'x' || c === 'y')") == "true"
    check evalStr(vm, "$security.randomStringByRegex('abc').length") == "3"

  test "JWT create/parse/unverified":
    let vm = newUtilsVm()
    defer: vm.close()
    setupUtilsBinds(vm)

    let token = evalStr(vm,
      "$security.createJWT({name: 'John Doe', sub: '1234567890'}, 'test', 3600)")
    let claims = parseJwt(token, "test")
    check claims["name"].str == "John Doe"
    check claims["sub"].str == "1234567890"
    check claims.hasKey("exp")

    let parsed = evalJson(vm,
      "$security.parseJWT('" & token & "', 'test')")
    check parsed["name"].str == "John Doe"
    let unverified = evalJson(vm,
      "$security.parseUnverifiedJWT('" & token & "')")
    check unverified["sub"].str == "1234567890"

    # static token from PocketBase's own binds_test.go
    check evalStr(vm,
      "$security.createJWT({exp: 123}, 'test', 0)") ==
      "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJleHAiOjEyM30.7gbv7w672gApdBRASI6OniCtKwkKjhieSxsr6vxSrtw"

    check evalStr(vm,
      "try { $security.parseJWT('" & token & "', 'wrong'); 'no' } catch (e) { 'threw' }") == "threw"
    check evalStr(vm,
      "try { $security.parseJWT('bad', 'test'); 'no' } catch (e) { 'threw' }") == "threw"

  test "encrypt/decrypt roundtrip and tools interoperability":
    let vm = newUtilsVm()
    defer: vm.close()
    setupUtilsBinds(vm)

    let key = "abcdabcdabcdabcdabcdabcdabcdabcd"
    check evalStr(vm, "$security.decrypt($security.encrypt('hello', '" & key & "'), '" & key & "')") == "hello"
    let fromJs = evalStr(vm, "$security.encrypt('from js', '" & key & "')")
    check security.decrypt(fromJs, key) == "from js"
    let fromNim = security.encrypt("from nim", key)
    check evalStr(vm, "$security.decrypt('" & fromNim & "', '" & key & "')") == "from nim"

# ---------------------------------------------------------------------------
# $os

suite "jsvm $os":
  test "getenv is the only exposed helper":
    let vm = newUtilsVm()
    defer: vm.close()
    setupUtilsBinds(vm)

    let old = getEnv("CORONET_JSVM_TEST_ENV")
    putEnv("CORONET_JSVM_TEST_ENV", "hello-env")
    defer:
      if old.len > 0: putEnv("CORONET_JSVM_TEST_ENV", old)
      else: delEnv("CORONET_JSVM_TEST_ENV")

    check evalStr(vm, "$os.getenv('CORONET_JSVM_TEST_ENV')") == "hello-env"
    check evalStr(vm, "$os.getenv('CORONET_JSVM_MISSING_ENV_XYZ')") == ""
    check evalStr(vm, "Object.keys($os).join(',')") == "getenv"

# ---------------------------------------------------------------------------
# $http.sendSync

suite "jsvm $http.sendSync":
  test "returns status, headers array, cookies, raw/body and json":
    let vm = newUtilsVm()
    defer: vm.close()
    setupUtilsBinds(vm)
    let port = ensureHttpServer()

    let res = evalJson(vm, """(() => {
      const r = $http.sendSync({url: 'http://127.0.0.1:""" & $port & """/json'});
      return {
        statusCode: r.statusCode,
        custom: r.headers['X-Custom'][0],
        contentType: r.headers['Content-Type'][0],
        cookie: r.cookies.sessionId.value,
        raw: r.raw,
        bodyText: toString(r.body),
        jsonOk: r.json.ok,
        hasSend: typeof $http.send
      };
    })()""")
    check res["statusCode"].getInt == 200
    check res["custom"].str == "custom_header"
    check res["contentType"].str == "application/json"
    check res["cookie"].str == "123456"
    check res["raw"].str == """{"method":"GET","body":"","ok":true}"""
    check res["bodyText"].str == res["raw"].str
    check res["jsonOk"].bval == true
    check res["hasSend"].str == "undefined"

  test "POST body and custom headers; non-JSON json is null":
    let vm = newUtilsVm()
    defer: vm.close()
    setupUtilsBinds(vm)
    let port = ensureHttpServer()

    let echo = evalJson(vm, """(() => {
      const r = $http.sendSync({
        method: 'post',
        url: 'http://127.0.0.1:""" & $port & """/echo',
        body: '789',
        headers: {'header1': '123'}
      });
      return {status: r.statusCode, json: r.json};
    })()""")
    check echo["status"].getInt == 200
    check echo["json"]["method"].str == "POST"
    check echo["json"]["body"].str == "789"
    check echo["json"]["header1"].str == "123"

    let plain = evalJson(vm, """(() => {
      const r = $http.sendSync({url: 'http://127.0.0.1:""" & $port & """/plain'});
      return {raw: r.raw, isNull: r.json === null, status: r.statusCode};
    })()""")
    check plain["raw"].str == "hello"
    check plain["isNull"].bval == true
    check plain["status"].getInt == 200

  test "timeout throws a JS error":
    let vm = newUtilsVm()
    defer: vm.close()
    setupUtilsBinds(vm)
    let port = ensureHttpServer()

    let start = getMonoTime()
    let msg = evalStr(vm, """(() => {
      try {
        $http.sendSync({url: 'http://127.0.0.1:""" & $port & """/slow', timeout: 1});
        return 'no-error';
      } catch (e) {
        return e.message || String(e);
      }
    })()""")
    let elapsedMs = inMilliseconds(getMonoTime() - start)
    check msg != "no-error"
    check elapsedMs >= 700
    check elapsedMs < 4000

# ---------------------------------------------------------------------------
# cronAdd / cronRemove

suite "jsvm cron":
  test "cronAdd registers a job, runs the JS handler and logs errors":
    const base = "tmp/test_jsvm_utils/cron"
    removeDir(base)
    let app = newApp(AppConfig(dataDir: base / "data"))
    defer:
      app.close()
      removeDir(base)
    let vm = newUtilsVm(base / "hooks", app = app)
    defer: vm.close()
    setupUtilsBinds(vm)

    discard evalStr(vm, """(() => {
      globalThis.cronCount = 0;
      cronAdd('job1', '*/5 * * * *', () => { globalThis.cronCount++; });
      cronAdd('bad', '* * * * *', () => { throw new Error('cron boom'); });
      cronAdd('gone', '* * * * *', () => {});
      cronRemove('gone');
      return 'ok';
    })()""")

    var ids: seq[string] = @[]
    for (id, expr) in app.cron.jobs():
      ids.add id
    check ids == @["bad", "job1"]

    app.cron.run("job1")
    check evalStr(vm, "String(globalThis.cronCount)") == "1"

    # a throwing job is logged and never crashes the caller
    app.cron.run("bad")
    var logged = false
    for entry in app.pendingLogs:
      if entry.message == "[cronAdd] failed to execute cron job" and
         entry.data.kind == JObject and entry.data.hasKey("error") and
         entry.data["error"].str == "cron boom":
        logged = true
    check logged

    # invalid expression throws through the native binding
    check evalStr(vm, """(() => {
      try { cronAdd('x', 'not a cron', () => {}); return 'no'; }
      catch (e) { return 'threw'; }
    })()""") == "threw"

# ---------------------------------------------------------------------------
# require()

suite "jsvm require":
  test "CommonJS local modules, JSON, caching and relative resolution":
    const base = "tmp/test_jsvm_utils/require"
    removeDir(base)
    let hooks = base / "hooks"
    createDir(hooks / "sub")
    writeFile(hooks / "helper.js", """
let count = 0;
exports.inc = function() { count++; return count; };
exports.value = 42;
""")
    writeFile(hooks / "data.json", """{"name":"json","n":7}""")
    writeFile(hooks / "sub" / "mod.js", """
const helper = require("../helper.js");
const data = require("../data.json");
module.exports = {
  inc: helper.inc,
  value: helper.value + data.n,
  dataName: data.name,
  dir: __dirname,
  file: __filename
};
""")
    writeFile(hooks / "reassign.js", "module.exports = function(x) { return x * 2; };")
    writeFile(base / "outside.js", "module.exports = 'escaped';")

    let vm = newUtilsVm(hooks)
    defer: vm.close()
    setupUtilsBinds(vm)

    let result = evalJson(vm, """(() => {
      const a = require('./helper.js');
      const b = require('./helper');
      const d = require('./data.json');
      const m = require('./sub/mod.js');
      const f = require('./reassign');
      return {
        same: a === b,
        inc1: a.inc(),
        inc2: b.inc(),
        value: a.value,
        dataName: d.name,
        dataN: d.n,
        modValue: m.value,
        modData: m.dataName,
        fileName: m.file.endsWith('/sub/mod.js'),
        dirName: m.dir.endsWith('/sub'),
        reassigned: f(21)
      };
    })()""")
    check result["same"].bval == true
    check result["inc1"].getInt == 1
    check result["inc2"].getInt == 2
    check result["value"].getInt == 42
    check result["dataName"].str == "json"
    check result["dataN"].getInt == 7
    check result["modValue"].getInt == 49
    check result["modData"].str == "json"
    check result["fileName"].bval == true
    check result["dirName"].bval == true
    check result["reassigned"].getInt == 42

    let escaped = evalStr(vm, """(() => {
      try { require('../outside.js'); return 'escaped'; }
      catch (e) { return e.message; }
    })()""")
    check escaped != "escaped"
    check escaped.toLowerAscii.contains("escape")

    let absOutside = absolutePath(base / "outside.js")
    let absEscaped = evalStr(vm, """(() => {
      try { require('""" & absOutside & """'); return 'escaped'; }
      catch (e) { return e.message; }
    })()""")
    check absEscaped != "escaped"
    check absEscaped.toLowerAscii.contains("escape")

    removeDir(base)

  test "require works from a loaded pb.js hook":
    const base = "tmp/test_jsvm_utils/reqhook"
    removeDir(base)
    let hooks = base / "hooks"
    createDir(hooks)
    writeFile(hooks / "lib.js", "exports.name = 'from-require';")
    writeFile(hooks / "main.pb.js", """
const lib = require('./lib.js');
routerAdd("GET", "/req-hook", (e) => e.json(200, {name: lib.name}));
""")
    let app = newApp(AppConfig(dataDir: base / "data"))
    registerJsvm(app, JsvmConfig(hooksDir: hooks, timeoutMs: 1000,
                                 memoryLimitMb: 32))
    let res = testRequest(app, "GET", "/req-hook")
    check res.status == 200
    check parseJson(res.body)["name"].str == "from-require"
    app.terminate()
    removeDir(base)

# ---------------------------------------------------------------------------
# toString / toBytes

suite "jsvm toString/toBytes":
  test "minimal conversion subset":
    let vm = newUtilsVm()
    defer: vm.close()
    setupUtilsBinds(vm)

    check evalStr(vm, "toString('hi')") == "hi"
    check evalStr(vm, "toString(null)") == ""
    check evalStr(vm, "toString(123)") == "123"
    check evalStr(vm, "toString(true)") == "true"
    check evalStr(vm, "JSON.stringify(toBytes('hi'))") == "[104,105]"
    check evalStr(vm, "toString(toBytes('hello'))") == "hello"
    check evalStr(vm, "JSON.stringify(toBytes('hé'))") == "[104,195,169]"
    check evalStr(vm, "toString(toBytes('hé'))") == "hé"
    check evalStr(vm, "JSON.stringify(toBytes([65, 66]))") == "[65,66]"
