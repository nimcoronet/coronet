## jsvm CLI wiring, hooks watch and multi-tenant VM tests.

import std/[unittest, os, json, strutils, asyncdispatch, times]
import coronet/core/[types, app]
import coronet/cli
import coronet/tenants
import coronet/jsvm
import coronet/jsvm/[vm, config, watch]

# ---------------------------------------------------------------------------
# CLI flag parsing

suite "jsvm CLI flags":
  test "defaults match PocketBase + Coronet timeout extension":
    let o = defaultCliJsvmOptions()
    check o.hooksDir == ""
    check o.hooksWatch == true
    check o.hooksPool == DefaultHooksPool
    check o.hooksTimeoutMs == 30_000

  test "setCliJsvmOption parses flags and rejects bad values":
    var o = defaultCliJsvmOptions()
    check setCliJsvmOption(o, "hooksDir", "/tmp/hooks")
    check o.hooksDir == "/tmp/hooks"
    check setCliJsvmOption(o, "hooksWatch", "false")
    check not o.hooksWatch
    check setCliJsvmOption(o, "hooksWatch", "true")
    check o.hooksWatch
    check setCliJsvmOption(o, "hooksPool", "25")
    check o.hooksPool == 25
    check setCliJsvmOption(o, "hooksTimeout", "1234")
    check o.hooksTimeoutMs == 1234

    expect ValueError:
      discard setCliJsvmOption(o, "hooksPool", "abc")
    expect ValueError:
      discard setCliJsvmOption(o, "hooksTimeout", "-1")
    expect ValueError:
      discard setCliJsvmOption(o, "hooksWatch", "maybe")
    check not setCliJsvmOption(o, "someOtherFlag", "x")

  test "parseTenantsCommand accepts hooks flags":
    var cfg = defaultTenantHostConfig()
    let o = parseTenantsCommand(cfg, @[
      "tenants", "serve", "--hooksDir=/tmp/h", "--hooksWatch=false",
      "--hooksPool=3", "--hooksTimeout=5000"])
    check o.command == "serve"
    check o.jsvm.hooksDir == "/tmp/h"
    check not o.jsvm.hooksWatch
    check o.jsvm.hooksPool == 3
    check o.jsvm.hooksTimeoutMs == 5000
    expect ValueError:
      discard parseTenantsCommand(cfg, @["tenants", "serve", "--hooksTimeout=-5"])

  test "runCli passes parsed hooks flags to the jsvm hook":
    const dir = "tmp/test_jsvm_cli/runcli"
    removeDir(dir)
    var got: CliJsvmOptions
    var called = false
    let app = newApp(AppConfig(dataDir: dir / "data"))
    app.runCli(@[
      "--dir=" & (dir / "data"),
      "--hooksDir=" & (dir / "hooks"),
      "--hooksWatch=false",
      "--hooksPool=9",
      "--hooksTimeout=4321",
      "superuser", "upsert", "cli@example.com", "1234567890"
    ], proc (a: App, opts: CliJsvmOptions) =
      called = true
      got = opts)
    check called
    check got.hooksDir == dir / "hooks"
    check not got.hooksWatch
    check got.hooksPool == 9
    check got.hooksTimeoutMs == 4321
    check app.config.dataDir == dir / "data"
    app.close()
    removeDir(dir)

# ---------------------------------------------------------------------------
# hooks watch

suite "jsvm hooks watch":
  test "snapshot detects modified and added files":
    const dir = "tmp/test_jsvm_cli/watch_snapshot"
    removeDir(dir)
    createDir(dir)
    writeFile(dir / "main.pb.js", "let a = 1;")
    let w = newHooksWatcher(dir)
    check checkHooksWatcher(w).len == 0
    sleep(20)
    writeFile(dir / "main.pb.js", "let a = 222;")
    let changed = checkHooksWatcher(w)
    check changed.len == 1
    check changed[0].endsWith("main.pb.js")
    check checkHooksWatcher(w).len == 0

    writeFile(dir / "extra.pb.js", "let b = 3;")
    let added = checkHooksWatcher(w)
    check added.len == 1
    check added[0].endsWith("extra.pb.js")
    removeFile(dir / "extra.pb.js")
    check checkHooksWatcher(w).len == 1
    w.stopHooksWatcher()
    check checkHooksWatcher(w).len == 0
    removeDir(dir)

  test "auto watcher logs the change, requests restart and terminates":
    const base = "tmp/test_jsvm_cli/watch_auto"
    removeDir(base)
    createDir(base / "hooks")
    writeFile(base / "hooks" / "main.pb.js", "globalThis.__v = 1;")
    let app = newApp(AppConfig(dataDir: base / "data"))
    registerJsvm(app, JsvmConfig(hooksDir: base / "hooks", hooksWatch: true,
                                 timeoutMs: 1000, memoryLimitMb: 32))

    proc waitForRestart() {.async.} =
      await sleepAsync(100)
      writeFile(base / "hooks" / "main.pb.js", "globalThis.__v = 222222;")
      var waited = 0
      while waited < 5000 and not app.store.hasKey("__restartRequested"):
        await sleepAsync(100)
        waited += 100

    waitFor waitForRestart()
    check app.store.hasKey("__restartRequested")
    check app.store["__restartRequested"].bval == true
    var logged = false
    for entry in app.pendingLogs:
      if entry.message.contains("changed, restarting"):
        logged = true
    check logged
    app.terminate()
    removeDir(base)

# ---------------------------------------------------------------------------
# tenants get one VM each and release it when evicted

suite "jsvm in multi-tenant mode":
  let base = "tmp/test_jsvm_cli/tenants"

  test "each tenant App has its own VM with the same hooksDir":
    removeDir(base)
    let hooks = base / "hooks"
    createDir(hooks)
    writeFile(hooks / "main.pb.js", """
let counter = 0;
routerAdd("GET", "/jsvm-tenant", (e) => {
  counter++;
  e.json(200, {count: counter, hooks: __hooks});
});
""")
    var terminates = 0
    var cfg = defaultTenantHostConfig()
    cfg.rootDir = base / "tenants"
    cfg.baseDomain = "example.com"
    cfg.mode = tmSubdomain
    cfg.serve.showStartBanner = false
    cfg.idleTimeoutSec = 0
    cfg.maintenanceIntervalSec = 0
    let host = newTenantHost(cfg, proc (app: App) =
      app.onTerminate.bindFn(proc (e: TerminateEvent) =
        inc terminates
        e.next())
      registerJsvm(app, JsvmConfig(hooksDir: hooks, hooksWatch: false,
                                   timeoutMs: 2000, memoryLimitMb: 32)))

    try:
      discard createTenant(host, "a")
      discard createTenant(host, "b")

      proc tenantGet(slug, path: string): Response =
        testRequest(host, "GET", path, headers = @[("Host", slug & ".example.com")])

      var res = tenantGet("a", "/jsvm-tenant")
      check res.status == 200
      var body = parseJson(res.body)
      check body["count"].getInt == 1
      check body["hooks"].str == absolutePath(hooks)

      res = tenantGet("a", "/jsvm-tenant")
      check parseJson(res.body)["count"].getInt == 2
      # separate VM for tenant b: its own counter starts at 1
      res = tenantGet("b", "/jsvm-tenant")
      check parseJson(res.body)["count"].getInt == 1

      # evicting a terminates it (so its JS VM is freed) and reopening runs
      # the hooks fresh in a new VM
      evict(host, "a")
      check terminates == 1
      res = tenantGet("a", "/jsvm-tenant")
      check parseJson(res.body)["count"].getInt == 1
      # b kept its VM/counter
      res = tenantGet("b", "/jsvm-tenant")
      check parseJson(res.body)["count"].getInt == 2
    finally:
      host.closeAll()
      removeDir(base)
