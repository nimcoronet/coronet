## Multi-tenancy CLI + closed-tenant maintenance tests.

import std/[unittest, os, json, strutils, tables, options, asyncdispatch,
            times]
import coronet/core/[types, app, records, collections_db, settings]
import coronet/apis/server
import coronet/cli
import coronet/tenants
import coronet/tenants_control
import coronet/tools/datetime
import coronet/db/sqlite

# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------

proc makeCfg(root: string, maintenance = 3600, maxOpen = 50): TenantHostConfig =
  result = defaultTenantHostConfig()
  result.rootDir = root
  result.baseDomain = "example.com"
  result.publicUrl = "https://{slug}.example.com"
  result.serve.showStartBanner = false
  result.maintenanceIntervalSec = maintenance
  result.maxOpen = maxOpen

proc makeHost(root: string, maintenance = 3600, maxOpen = 50): TenantHost =
  newTenantHost(makeCfg(root, maintenance, maxOpen))

proc addExpiredOtp(app: App, id = "otpold") =
  let users = app.findCollection("users")
  let old = $datetime.fromUnix(nowPb().toUnix - 100_000)
  discard app.db.exec(
    "INSERT INTO `_otps` (`id`, `collectionRef`, `recordRef`, `created`, `updated`, `password`, `sentTo`) " &
    "VALUES (:id, :c, 'u1', :t, :t, 'x', '')",
    @[("id", dbValue(id)), ("c", dbValue(users.id)), ("t", dbValue(old))])

proc otpCount(app: App): int64 =
  app.db.scalar("SELECT COUNT(*) FROM `_otps`").getInt

proc setBackupCron(app: App, expr: string) =
  var s = app.settings.copy()
  var b = s.getOrDefault("backups")
  if b.isNil or b.kind != JObject:
    b = newJObject()
    s["backups"] = b
  b["cron"] = %expr
  app.saveSettings(s)

# ---------------------------------------------------------------------------
# CLI parsing
# ---------------------------------------------------------------------------

suite "tenants CLI parsing":
  test "serve flags map onto TenantHostConfig":
    var cfg = defaultTenantHostConfig()
    let o = parseTenantsCommand(cfg, @[
      "tenants", "serve",
      "--root=tenants2", "--domain=example.com", "--mode=both",
      "--http=127.0.0.1:8710", "--publicUrl=https://{slug}.example.com",
      "--maxOpen=7", "--idleTimeout=42", "--queryTimeout=1234",
      "--cacheKb=900", "--maintenance=99",
      "--control=127.0.0.1:8711",
      "--anonymousAuth=users:7,guests:0",
      "--dev", "--encryptionEnv=CORONET_KEY", "--prefix=/p/"])
    check o.command == "serve"
    check o.cfg.rootDir == "tenants2"
    check o.cfg.baseDomain == "example.com"
    check o.cfg.mode == tmBoth
    check o.cfg.serve.httpAddr == "127.0.0.1:8710"
    check o.cfg.publicUrl == "https://{slug}.example.com"
    check o.cfg.maxOpen == 7
    check o.cfg.idleTimeoutSec == 42
    check o.cfg.queryTimeoutMs == 1234
    check o.cfg.sqliteCacheKb == 900
    check o.cfg.maintenanceIntervalSec == 99
    check o.controlAddr == "127.0.0.1:8711"
    check o.anonymousAuth.len == 2
    check o.anonymousAuth[0].collection == "users"
    check o.anonymousAuth[0].retentionDays == 7
    check o.anonymousAuth[1].collection == "guests"
    check o.anonymousAuth[1].retentionDays == 0
    check o.cfg.isDev
    check o.cfg.encryptionEnv == "CORONET_KEY"
    check o.cfg.prefix == "/p/"

  test "mode values and command positional forms":
    var cfg = defaultTenantHostConfig()
    for (raw, mode) in [("subdomain", tmSubdomain), ("prefix", tmPrefix),
                        ("both", tmBoth)]:
      let o = parseTenantsCommand(cfg, @["tenants", "serve", "--mode=" & raw])
      check o.cfg.mode == mode
    var o = parseTenantsCommand(cfg, @[
      "tenants", "create", "acme", "--root=tmp/x",
      "--publicUrl=https://{slug}.example.com",
      "--superuser=a@b.co", "--password=1234567890"])
    check o.command == "create"
    check o.args == @["acme"]
    check o.cfg.rootDir == "tmp/x"
    check o.cfg.publicUrl == "https://{slug}.example.com"
    check o.superuserEmail == "a@b.co"
    check o.superuserPassword == "1234567890"
    o = parseTenantsCommand(cfg, @["tenants", "list", "--root=tmp/x", "--json"])
    check o.command == "list"
    check o.jsonOut
    o = parseTenantsCommand(cfg, @["tenants", "delete", "acme", "--yes"])
    check o.command == "delete"
    check o.args == @["acme"]
    check o.yes
    o = parseTenantsCommand(cfg, @["tenants", "migrate", "--root=tmp/x"])
    check o.command == "migrate"
    check o.cfg.rootDir == "tmp/x"
    # omitting the leading `tenants` also works for library callers
    o = parseTenantsCommand(cfg, @["list"])
    check o.command == "list"

  test "invalid flags and commands report errors":
    var cfg = defaultTenantHostConfig()
    expect ValueError:
      discard parseTenantsCommand(cfg, @["tenants", "serve", "--bogus=1"])
    expect ValueError:
      discard parseTenantsCommand(cfg, @["tenants", "serve", "--mode=x"])
    expect ValueError:
      discard parseTenantsCommand(cfg, @["tenants", "serve", "--maxOpen=abc"])
    expect ValueError:
      discard parseTenantsCommand(cfg, @["tenants", "list", "--json=maybe"])
    expect ValueError:
      discard parseTenantsCommand(cfg, @["tenants", "serve",
        "--anonymousAuth=users:-1"])
    let code = execTenantsCli(cfg, nil, @["tenants"])
    check code == 1
    check execTenantsCli(cfg, nil, @["tenants", "bogus"]) == 1
    check execTenantsCli(cfg, nil, @["tenants", "list", "--bogus"]) == 1

  test "serve --control refuses to start without CORONET_CONTROL_TOKEN":
    let old = getEnv("CORONET_CONTROL_TOKEN")
    putEnv("CORONET_CONTROL_TOKEN", "")
    defer:
      if old.len > 0: putEnv("CORONET_CONTROL_TOKEN", old)
      else: delEnv("CORONET_CONTROL_TOKEN")
    var cfg = defaultTenantHostConfig()
    let root = "tmp/test_tenants_cli_notoken"
    removeDir(root)
    cfg.rootDir = root
    cfg.serve.showStartBanner = false
    let code = execTenantsCli(cfg, nil, @[
      "tenants", "serve", "--root=" & root,
      "--http=127.0.0.1:8712", "--control=127.0.0.1:8713"])
    check code == 1
    removeDir(root)

# ---------------------------------------------------------------------------
# CLI create / list / delete / migrate
# ---------------------------------------------------------------------------

suite "tenants CLI commands":
  var root: string
  var cfg: TenantHostConfig
  setup:
    root = "tmp/test_tenants_cli_ops"
    removeDir(root)
    cfg = makeCfg(root)

  teardown:
    removeDir(root)

  test "create with and without superuser; list; delete requires --yes":
    check execTenantsCli(cfg, nil, @["tenants", "create", "acme",
      "--root=" & root, "--publicUrl=https://{slug}.example.com",
      "--superuser=admin@example.com", "--password=1234567890"]) == 0
    check dirExists(root / "acme")
    check fileExists(root / "acme" / "data.db")
    var host = makeHost(root)
    let app = getOrOpen(host, "acme")
    check not findAuthRecordByEmail(app, CollectionNameSuperusers,
      "admin@example.com").isNil
    check app.settings{"meta", "appURL"}.getStr == "https://acme.example.com"
    host.closeAll()

    check execTenantsCli(cfg, nil, @["tenants", "create", "beta",
      "--root=" & root, "--publicUrl=https://{slug}.example.com"]) == 0
    host = makeHost(root)
    let appB = getOrOpen(host, "beta")
    check not findAuthRecordByEmail(appB, CollectionNameSuperusers,
      "__pbinstaller@example.com").isNil
    host.closeAll()

    # invalid/existing slugs and missing args fail
    check execTenantsCli(cfg, nil, @["tenants", "create", "-bad",
      "--root=" & root]) == 1
    check execTenantsCli(cfg, nil, @["tenants", "create", "acme",
      "--root=" & root]) == 1
    check execTenantsCli(cfg, nil, @["tenants", "create"]) == 1
    check execTenantsCli(cfg, nil, @["tenants", "create", "gamma",
      "--root=" & root, "--superuser=a@b.co"]) == 1
    check not dirExists(root / "gamma")
    check execTenantsCli(cfg, nil, @["tenants", "create", "gamma",
      "--root=" & root, "--password=1234567890"]) == 1

    # list works in both modes
    check execTenantsCli(cfg, nil, @["tenants", "list", "--root=" & root]) == 0
    check execTenantsCli(cfg, nil, @["tenants", "list", "--root=" & root,
      "--json"]) == 0

    # delete requires --yes
    check execTenantsCli(cfg, nil, @["tenants", "delete", "acme",
      "--root=" & root]) == 1
    check dirExists(root / "acme")
    check execTenantsCli(cfg, nil, @["tenants", "delete", "acme",
      "--root=" & root, "--yes"]) == 0
    check not dirExists(root / "acme")
    check execTenantsCli(cfg, nil, @["tenants", "delete", "acme",
      "--root=" & root, "--yes"]) == 1

  test "migrate opens every tenant and reports failures":
    check execTenantsCli(cfg, nil, @["tenants", "create", "a",
      "--root=" & root]) == 0
    check execTenantsCli(cfg, nil, @["tenants", "create", "b",
      "--root=" & root]) == 0
    check execTenantsCli(cfg, nil, @["tenants", "migrate", "--root=" & root]) == 0
    # corrupt one tenant's database: migrate continues and exits nonzero
    let dbFile = root / "b" / "data.db"
    for suffix in ["", "-wal", "-shm"]:
      if fileExists(dbFile & suffix): removeFile(dbFile & suffix)
    writeFile(dbFile, "this is not a sqlite database")
    check execTenantsCli(cfg, nil, @["tenants", "migrate", "--root=" & root]) == 1

# ---------------------------------------------------------------------------
# Closed-tenant maintenance
# ---------------------------------------------------------------------------

suite "closed-tenant maintenance":
  var root: string
  setup:
    root = "tmp/test_tenants_cli_maint"
    removeDir(root)
  teardown:
    removeDir(root)

  test "closed tenant with expired OTP is cleaned; suspended is skipped":
    let host = makeHost(root)
    let appA = createTenant(host, "a")
    addExpiredOtp(appA)
    host.evict("a")
    let appS = createTenant(host, "s")
    addExpiredOtp(appS)
    host.evict("s")
    suspendTenant(host, "s")

    let now = int64(epochTime())
    waitFor host.maintenancePass(nowUnix = now)
    check not host.tenants.hasKey("a")
    check fileExists(root / "a" / MaintenanceMarker)
    check readFile(root / "a" / MaintenanceMarker).strip == $now
    let a = getOrOpen(host, "a")
    check otpCount(a) == 0
    host.evict("a")

    # suspended tenant was skipped entirely
    check not fileExists(root / "s" / MaintenanceMarker)
    let s = getOrOpen(host, "s")
    check otpCount(s) == 1
    host.evict("s")

    # within the interval it is not reopened/content not cleaned again
    let a2 = getOrOpen(host, "a")
    addExpiredOtp(a2, "otp2")
    check otpCount(a2) == 1
    host.evict("a")
    waitFor host.maintenancePass(nowUnix = now + 100)
    check readFile(root / "a" / MaintenanceMarker).strip == $now
    let a3 = getOrOpen(host, "a")
    check otpCount(a3) == 1
    host.evict("a")

    # after the interval it runs again and advances the marker
    waitFor host.maintenancePass(nowUnix = now + 3601)
    check readFile(root / "a" / MaintenanceMarker).strip == $(now + 3601)
    let a4 = getOrOpen(host, "a")
    check otpCount(a4) == 0
    host.closeAll()

  test "maintenance only opens when fewer than maxOpen tenants are open":
    let host = makeHost(root, maxOpen = 1)
    let b = createTenant(host, "b")
    addExpiredOtp(b)
    host.evict("b")
    discard createTenant(host, "a")      # fills the single open slot
    check host.tenants.len == 1
    let now = int64(epochTime())
    waitFor host.maintenancePass(nowUnix = now)
    check host.tenants.hasKey("a")
    check not fileExists(root / "b" / MaintenanceMarker)
    check otpCount(getOrOpen(host, "b")) == 1  # not cleaned (opening b evicts a)
    host.evict("b")
    host.evict("a")
    waitFor host.maintenancePass(nowUnix = now)
    check fileExists(root / "b" / MaintenanceMarker)
    check otpCount(getOrOpen(host, "b")) == 0
    host.closeAll()

  test "auto backup runs when its cron was due since the last maintenance":
    let host = makeHost(root)
    let app = createTenant(host, "a")
    setBackupCron(app, "* * * * *")
    # due-check helper: every minute matches; a daily schedule outside window not
    var s = app.settings.copy()
    s["backups"]["cron"] = %"0 0 * * *"
    app.saveSettings(s)
    let t0 = datetime.parsePbDate("2026-01-02 00:00:00.000Z").toUnix
    check autoBackupDueSince(app, t0 - 60, t0) == true    # midnight included
    check autoBackupDueSince(app, t0, t0 + 3600) == false # already passed
    check autoBackupDueSince(app, t0 - 60, t0 - 30) == false
    # back to every minute and run a maintenance pass
    setBackupCron(app, "* * * * *")
    host.evict("a")
    waitFor host.maintenancePass(nowUnix = int64(epochTime()))
    var found = false
    for kind, path in walkDir(root / "a" / "backups"):
      if kind == pcFile and extractFilename(path).startsWith("@auto_pb_backup_"):
        found = true
    check found
    host.closeAll()
