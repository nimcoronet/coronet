import std/[unittest, os, json, strutils, monotimes, times, tables]
import coronet/core/[types, app]
import coronet/apis/server
import coronet/jsvm
import coronet/jsvm/[quickjs, vm, config]

# ---------------------------------------------------------------------------
# helpers

proc newCoreVm(timeoutMs = 1000, memoryLimitMb = 0): JsVm =
  newJsVm(nil, JsvmConfig(timeoutMs: timeoutMs, memoryLimitMb: memoryLimitMb))

proc evalJson(vm: JsVm, src: string, name = "test.js"): JsonNode =
  let v = vm.evalString(src, name)
  defer: vm.jsFree(v)
  vm.jsToJson(v)

proc evalStr(vm: JsVm, src: string, name = "test.js"): string =
  let v = vm.evalString(src, name)
  defer: vm.jsFree(v)
  vm.jsToString(v)

proc get(app: App, url: string): Response =
  testRequest(app, "GET", url)

# ---------------------------------------------------------------------------
# VM core

suite "jsvm VM core":
  test "JSValue layout matches the C struct":
    when sizeof(pointer) == 8:
      check sizeof(JSValue) == 16
      check qjs_sizeof_jsvalue() == 16
    else:
      check sizeof(JSValue) == qjs_sizeof_jsvalue().int

  test "eval + JSON roundtrip (unicode, nested, big ints/floats)":
    let jvm = newCoreVm()
    defer: jvm.close()

    check jvm.evalJson("({i: 42, neg: -7, big: 2147483648, large: 9007199254740991, f: 1.5, nf: -0.25, b: true, n: null, s: 'héllo 🌍'})") ==
      parseJson("""{"i":42,"neg":-7,"big":2147483648,"large":9007199254740991,"f":1.5,"nf":-0.25,"b":true,"n":null,"s":"héllo 🌍"}""")

    check jvm.evalJson("({nested: [1, [true, null, 'x'], {k: 'v', deep: {a: [1.25, -3]}}]})") ==
      parseJson("""{"nested":[1,[true,null,"x"],{"k":"v","deep":{"a":[1.25,-3]}}]}""")

    # JSON.stringify via JS -> Nim
    check jvm.evalJson("JSON.parse(JSON.stringify({a: [1, 2, 3], u: 'π≈3.14', z: 0}))") ==
      parseJson("""{"a":[1,2,3],"u":"π≈3.14","z":0}""")

    # Nim JsonNode -> JS -> JSON
    let node = parseJson("""{"x":123,"y":[true,false,null,"✓"],"z":{"n":1.5}}""")
    let jsVal = jvm.jsonToJs(node)
    let back = jvm.jsToJson(jsVal)
    jvm.jsFree(jsVal)
    check back == node

    # big ints/floats that JS represents exactly
    check jvm.evalStr("JSON.stringify([9007199254740991, 2147483648, 1e20, 0.1, -0.0])") ==
      "[9007199254740991,2147483648,100000000000000000000,0.1,0]"

    # scalar fast paths
    check jvm.evalJson("'text'") == %"text"
    check jvm.evalJson("7") == %7
    check jvm.evalJson("true") == %true
    check jvm.evalJson("null") == newJNull()

  test "JS exceptions become JsError with message and stack":
    let jvm = newCoreVm()
    defer: jvm.close()

    try:
      discard jvm.evalString("throw new Error('boom')", "thrower.js")
      check false
    except JsError as e:
      check e.msg == "boom"
      check e.jsName == "Error"
      check e.stack.contains("thrower.js")

    try:
      discard jvm.evalString("throw new TypeError('bad type')", "types.js")
      check false
    except JsError as e:
      check e.msg == "bad type"
      check e.jsName == "TypeError"
      check e.stack.contains("types.js")

    try:
      discard jvm.evalString("throw 'plain string'", "str.js")
      check false
    except JsError as e:
      check e.msg == "plain string"

    try:
      discard jvm.evalString("let = ;", "syntax.js")
      check false
    except JsError as e:
      check e.msg.len > 0

    try:
      discard jvm.evalString("missingFn()", "ref.js")
      check false
    except JsError as e:
      check e.msg.contains("missingFn")
      check e.jsName == "ReferenceError"

  test "Nim exceptions become JS Errors and ApiErrors preserve status/data":
    let jvm = newCoreVm()
    defer: jvm.close()

    jvm.defineFunction("nimFail", proc (vm: JsVm, thisVal: JSValue,
                                       args: seq[JSValue]): JSValue =
      raise newException(ValueError, "nim boom"), 0)
    check jvm.evalStr("try { nimFail(); 'no' } catch (e) { e.name + ':' + e.message }") ==
      "Error:nim boom"

    jvm.defineFunction("apiFail", proc (vm: JsVm, thisVal: JSValue,
                                        args: seq[JSValue]): JSValue =
      raise newApiError(403, "denied", %*{"field": {"code": "x", "message": "y"}}), 0)
    check jvm.evalStr("try { apiFail(); 'no' } catch (e) { e.status + '|' + e.message + '|' + e.data.field.code }") ==
      "403|denied|x"

    # an uncaught Nim ApiError roundtrips as a Nim ApiError
    try:
      discard jvm.evalString("apiFail()")
      check false
    except ApiError as e:
      check e.status == 403
      check e.msg == "denied"
      check e.data["field"]["code"].str == "x"

    # returning a value from a Nim callback
    jvm.defineFunction("add", proc (vm: JsVm, thisVal: JSValue,
                                    args: seq[JSValue]): JSValue =
      vm.newInt(vm.jsToInt(args[0]) + vm.jsToInt(args[1])), 2)
    check jvm.evalStr("String(add(20, 22))") == "42"

  test "timeout interrupt stops infinite loop and VM stays usable":
    let jvm = newCoreVm(timeoutMs = 100)
    defer: jvm.close()

    let start = getMonoTime()
    try:
      discard jvm.evalString("while (true) {}", "loop.js")
      check false
    except JsError as e:
      check e.msg == "JS execution timeout"
    let elapsedMs = inMilliseconds(getMonoTime() - start)
    check elapsedMs >= 50
    check elapsedMs < 3000

    # usable afterwards
    check jvm.evalStr("String(40 + 2)") == "42"
    check jvm.evalJson("({ok: true})") == parseJson("""{"ok":true}""")

    # timeoutMs = 0 disables the timeout
    let jvm2 = newCoreVm(timeoutMs = 0)
    defer: jvm2.close()
    check jvm2.evalStr("let n = 0; for (let i = 0; i < 100000; i++) n += i; String(n)") ==
      "4999950000"

  test "memory limit produces an error":
    let jvm = newCoreVm(timeoutMs = 5000, memoryLimitMb = 1)
    defer: jvm.close()

    try:
      discard jvm.evalString("let a = []; while (true) { a.push(new Array(1000).fill(1)); }")
      check false
    except JsError as e:
      check e.msg.toLowerAscii.contains("memory")

  test "wrapped Nim ref survives JS GC and is released on finalization":
    let jvm = newCoreVm()
    type Box = ref object
      val: int
    var finalized = 0
    let cid = registerWrapperClass[Box](jvm, "Box", proc (vm: JsVm, v: Box) =
      check v.val == 42
      inc finalized)

    var b = Box(val: 42)
    let obj = wrapRef(jvm, b, cid)
    jvm.setGlobal("keep", obj) # consumes obj
    b = nil # GC_ref keeps the Nim object alive

    # still reachable through JS (the class has no JS properties, just check
    # the wrapper is a live object of the expected class)
    check jvm.evalStr("typeof keep") == "object"

    # dropping the JS reference and running GC runs the Nim finalizer
    check jvm.evalStr("(keep = null, 'dropped')") == "dropped"
    JS_RunGC(jvm.rt)
    JS_RunGC(jvm.rt)
    check finalized == 1

    # a wrapper still alive at close() is finalized during JS_FreeRuntime
    var b2 = Box(val: 42)
    jvm.setGlobal("keep2", wrapRef(jvm, b2, cid))
    b2 = nil
    JS_RunGC(jvm.rt)
    check finalized == 1
    jvm.close()
    check finalized == 2
    check jvm.closed
    jvm.close() # idempotent

  test "close frees held values and runtime without leak assertions":
    var jvm = newCoreVm()
    let fn = jvm.evalString("(function(x) { return x + 1; })")
    discard jvm.holdValue(fn)
    jvm.jsFree(fn)
    let v = jvm.callFunction(jvm.heldValue(0), [jvm.newInt(41)])
    check jvm.jsToJson(v) == %42
    jvm.jsFree(v)
    jvm.close()
    check jvm.closed
    check jvm.rt == nil
    check jvm.ctx == nil

# ---------------------------------------------------------------------------
# registerJsvm integration

suite "registerJsvm integration":
  test "missing hooks dir does nothing (no runtime/bindings created)":
    const dir = "tmp/test_jsvm_core/missing"
    removeDir(dir)
    let app = newApp(AppConfig(dataDir: dir / "data"))
    defer: app.close()
    let terminateHandlers = app.onTerminate.len
    registerJsvm(app, JsvmConfig(hooksDir: dir / "does-not-exist",
                                 timeoutMs: 1000, memoryLimitMb: 32))
    check app.onTerminate.len == terminateHandlers
    check not app.router.match("GET", "/anything").found

  test "hooks dir loads sorted .pb.js, console logs, routerAdd and errors":
    const base = "tmp/test_jsvm_core/e2e"
    removeDir(base)
    createDir(base / "hooks")
    writeFile(base / "hooks" / "main.pb.js", """
console.log("jsvm e2e loaded");
onBootstrap((e) => {
  e.next();
  globalThis.__booted = true;
});
routerAdd("GET", "/e2e/hello/{name}", (e) => {
  return e.json(200, {
    message: "Hello " + e.request.pathValue("name"),
    url: e.request.url.path,
    hooks: __hooks,
    booted: globalThis.__booted === true
  });
});
routerAdd("GET", "/e2e/string", (e) => e.string(201, "hi"));
routerAdd("GET", "/e2e/next", (e) => { e.next(); e.json(200, {ok: true}); });
routerAdd("GET", "/e2e/bad", (e) => { throw new BadRequestError("x", {a: 1}); });
routerAdd("GET", "/e2e/notfound", (e) => { throw new NotFoundError(); });
routerAdd("GET", "/e2e/plain", (e) => { throw new Error("boom"); });
routerAdd("GET", "/e2e/spin", (e) => { while (true) {} });
""")
    # .pb.ts is skipped with a warning (its invalid JS must not run)
    writeFile(base / "hooks" / "skip.pb.ts", "this is not valid javascript {{{")

    let app = newApp(AppConfig(dataDir: base / "data"))
    registerJsvm(app, JsvmConfig(hooksDir: base / "hooks",
                                 timeoutMs: 200, memoryLimitMb: 32))
    app.bootstrap()

    # hello route + request helpers + __hooks + onBootstrap
    var res = app.get("/e2e/hello/world")
    check res.status == 200
    var body = parseJson(res.body)
    check body["message"].str == "Hello world"
    check body["url"].str == "/e2e/hello/world"
    check body["hooks"].str == absolutePath(base / "hooks")
    check body["booted"].bval == true

    # e.string
    res = app.get("/e2e/string")
    check res.status == 201
    check res.body == "hi"
    check res.headers["Content-Type"] == "text/plain; charset=utf-8"

    # e.next() then write
    res = app.get("/e2e/next")
    check res.status == 200
    check parseJson(res.body) == parseJson("""{"ok":true}""")

    # thrown BadRequestError with data -> exact PocketBase 400 JSON
    res = app.get("/e2e/bad")
    check res.status == 400
    check res.headers["Content-Type"] == "application/json"
    check res.body ==
      """{"data":{"a":{"code":"validation_invalid_value","message":"Invalid value."}},"message":"X.","status":400}"""

    # default NotFoundError
    res = app.get("/e2e/notfound")
    check res.status == 404
    check res.body ==
      """{"data":{},"message":"The requested resource wasn't found.","status":404}"""

    # plain JS error -> PB's generic 400 and stack logged
    res = app.get("/e2e/plain")
    check res.status == 400
    check res.body ==
      """{"data":{},"message":"Something went wrong while processing your request.","status":400}"""
    var foundStack = false
    for entry in app.pendingLogs:
      if entry.message.contains("JS route handler error") and
         entry.data.kind == JObject and entry.data.hasKey("stack") and
         entry.data["stack"].str.contains("main.pb.js"):
        foundStack = true
    check foundStack

    # console.log went through the app logger
    var foundConsole = false
    for entry in app.pendingLogs:
      if entry.message.contains("jsvm e2e loaded") and entry.level == 0:
        foundConsole = true
    check foundConsole

    # .pb.ts skipped with a warning
    var foundTsWarning = false
    for entry in app.pendingLogs:
      if entry.level == 4 and entry.data.kind == JObject and
         entry.data.hasKey("file") and entry.data["file"].str == "skip.pb.ts":
        foundTsWarning = true
    check foundTsWarning

    # timeout on a route -> 400 generic error, VM still usable after
    let start = getMonoTime()
    res = app.get("/e2e/spin")
    let elapsedMs = inMilliseconds(getMonoTime() - start)
    check res.status == 400
    check res.body ==
      """{"data":{},"message":"Something went wrong while processing your request.","status":400}"""
    check elapsedMs < 3000
    res = app.get("/e2e/string")
    check res.status == 201

    # terminate frees the VM (asserts would catch leaks)
    app.terminate()
    removeDir(base)

  test "default hooksDir is parent(dataDir)/pb_hooks":
    const base = "tmp/test_jsvm_core/default"
    removeDir(base)
    createDir(base / "pb_hooks")
    writeFile(base / "pb_hooks" / "main.pb.js", """
routerAdd("GET", "/hooks-default", (e) => {
  e.json(200, {dir: __hooks, sleepType: typeof sleep, consoleType: typeof console.log});
});
""")
    let app = newApp(AppConfig(dataDir: base / "data"))
    registerJsvm(app) # default config
    let res = app.get("/hooks-default")
    check res.status == 200
    let body = parseJson(res.body)
    check body["dir"].str == absolutePath(base / "pb_hooks")
    check body["sleepType"].str == "function"
    check body["consoleType"].str == "function"
    app.terminate()
    removeDir(base)

  test "load error includes the file name and re-raises":
    const base = "tmp/test_jsvm_core/loaderr"
    removeDir(base)
    createDir(base / "hooks")
    writeFile(base / "hooks" / "bad.pb.js", "throw new Error('load boom');")
    let app = newApp(AppConfig(dataDir: base / "data"))
    var msg = ""
    try:
      registerJsvm(app, JsvmConfig(hooksDir: base / "hooks",
                                   timeoutMs: 1000, memoryLimitMb: 32))
      check false
    except JsError as e:
      msg = e.msg
    check msg.contains("bad.pb.js")
    check msg.contains("load boom")
    app.terminate()
    removeDir(base)

  test "at most one runtime per registration and sleep blocks":
    const base = "tmp/test_jsvm_core/sleep"
    removeDir(base)
    createDir(base / "hooks")
    writeFile(base / "hooks" / "main.pb.js", """
routerAdd("GET", "/sleep-test", (e) => {
  const t0 = Date.now();
  sleep(60);
  e.json(200, {elapsed: Date.now() - t0, hook: __hooks});
});
""")
    let app = newApp(AppConfig(dataDir: base / "data"))
    registerJsvm(app, JsvmConfig(hooksDir: base / "hooks",
                                 timeoutMs: 2000, memoryLimitMb: 32))
    let start = getMonoTime()
    let res = app.get("/sleep-test")
    let elapsed = inMilliseconds(getMonoTime() - start)
    check res.status == 200
    check parseJson(res.body)["elapsed"].getInt >= 40
    check elapsed >= 40
    app.terminate()
    removeDir(base)
