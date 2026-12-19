## Command line interface (mirrors the PocketBase CLI).
##
##   coronet serve [--http=127.0.0.1:8090] [--dir=data] [--dev] [--origins=*] [--publicDir=public]
##   coronet superuser upsert|create|update EMAIL PASS
##   coronet superuser delete EMAIL
##   coronet migrate [up|down [N]|history]
##   coronet version

import std/[parseopt, strutils, os, json, asyncdispatch]
import core/[app, records, collections_db, migrations, types]
import apis/base
import apis/records_anonymous
import tools/typegen
import tenants
import tenants_control

const CoronetVersion* = "0.3.0"
const NimbaseVersion* {.deprecated: "use CoronetVersion".} = CoronetVersion
const DefaultHooksPool* = 15

type
  CliJsvmOptions* = object
    hooksDir*: string
    hooksWatch*: bool
    hooksPool*: int
    hooksTimeoutMs*: int

  CliJsvmHook* = proc (app: App, options: CliJsvmOptions) {.closure.}

proc usage(): string = """Coronet v""" & CoronetVersion & """ - PocketBase compatible backend in a single binary

Usage:
  coronet serve [flags]                  start the web server (default command)
  coronet superuser upsert EMAIL PASS    create or update a superuser
  coronet superuser create EMAIL PASS    create a superuser
  coronet superuser update EMAIL PASS    change a superuser password
  coronet superuser delete EMAIL         delete a superuser
  coronet migrate [up|down N|history]    run/revert registered migrations
  coronet typegen --lang=ts|kotlin [--out=FILE] [--package=P] [--serializable]
                                         generate TypeScript/Kotlin types for the collections
  coronet tenants serve|create|list|delete|migrate ...
                                         manage multiple tenants (see: coronet tenants --help)
  coronet version                        print the version

Flags:
  --dir=PATH         data directory (default "data")
  --http=ADDR        HTTP address (default "127.0.0.1:8090")
  --origins=LIST     comma separated CORS allowed origins (default "*")
  --publicDir=PATH   directory served at "/" (default "public" if it exists)
  --indexFallback    serve publicDir/index.html for unknown paths (default true)
  --dev              verbose logging (prints logs and SQL errors)
  --encryptionEnv=N  env var holding a 32 chars key used to encrypt the settings
  --anonymousAuth=LIST
                     comma separated auth collections with anonymous auth
                     enabled (optional :days retention per entry, e.g. users:7,guests:0)
  --hooksDir=PATH    JS hooks directory (default parent(dataDir)/pb_hooks)
  --hooksWatch       restart on JS hooks file changes (default true; =false disables)
  --hooksPool=N      accepted for PocketBase compatibility (ignored)
  --hooksTimeout=MS  per JS invocation timeout in milliseconds (default 30000; 0 = none)
"""

proc fail(msg: string) =
  stderr.writeLine("Error: ", msg)
  quit(1)

proc superuserCmd(app: App, args: seq[string]) =
  if args.len < 2: fail("missing arguments\n\n" & usage())
  let action = args[0]
  let email = args[1]
  app.bootstrap()
  let col = app.findCollection(CollectionNameSuperusers)
  var rec = findAuthRecordByEmail(app, CollectionNameSuperusers, email)
  case action
  of "upsert", "create", "update":
    if args.len < 3: fail("missing password")
    if action == "create" and not rec.isNil: fail("superuser already exists")
    if action == "update" and rec.isNil: fail("superuser not found")
    if rec.isNil:
      rec = newRecord(col)
      rec.set("email", %email)
    rec.setPassword(args[2])
    try:
      saveRecord(app, rec)
    except ValidationError as e:
      fail("failed to save superuser: " & $e.errors)
    echo "Successfully saved superuser \"", email, "\"!"
  of "delete":
    if rec.isNil: fail("superuser not found")
    deleteRecord(app, rec)
    echo "Successfully deleted superuser \"", email, "\"!"
  else:
    fail("unknown superuser action " & action)

proc migrateCmd(app: App, args: seq[string]) =
  app.bootstrap()   # applies pending migrations automatically
  let action = if args.len > 0: args[0] else: "up"
  case action
  of "up":
    let applied = runMigrations(app)
    if applied.len == 0: echo "No new migrations to apply."
    for f in applied: echo "Applied ", f
  of "down":
    let n = if args.len > 1: parseInt(args[1]) else: 1
    for f in revertMigrations(app, n): echo "Reverted ", f
  of "history":
    for row in app.db.query("SELECT file, applied FROM `_migrations` ORDER BY applied, file"):
      echo row["file"].getStr
  else:
    fail("unknown migrate action " & action)

# ---------------------------------------------------------------------------
# Multi-tenant `tenants` command group
# ---------------------------------------------------------------------------

type
  TenantsOptions* = object
    command*: string
    args*: seq[string]
    cfg*: TenantHostConfig
    jsvm*: CliJsvmOptions
    controlAddr*: string
    anonymousAuth*: seq[tuple[collection: string, retentionDays: int]]
    superuserEmail*: string
    superuserPassword*: string
    yes*: bool
    jsonOut*: bool

proc tenantsUsage(): string = """Coronet tenants - multi-tenant server management

Usage:
  coronet tenants serve   --root=tenants --domain=localhost --mode=subdomain|prefix|both
                          [--http=127.0.0.1:8090] [--publicUrl=https://{slug}.example.com]
                          [--maxOpen=50] [--idleTimeout=600] [--queryTimeout=5000] [--cacheKb=8000]
                          [--maintenance=3600] [--control=127.0.0.1:8099] [--anonymousAuth=users]
                          [--hooksDir=PATH] [--hooksWatch=BOOL] [--hooksPool=N]
                          [--hooksTimeout=MS] [--dev] [--encryptionEnv=NAME] [--prefix=/t/]
  coronet tenants create  <slug> [--root=..] [--publicUrl=..]
                          [--superuser=email --password=pass]
  coronet tenants list    [--root=..] [--json]
  coronet tenants delete  <slug> --yes [--root=..]
  coronet tenants migrate [--root=..]

Control listener (--control=ADDR) requires CORONET_CONTROL_TOKEN in the environment.
"""

proc parseBoolOpt(name, val: string): bool =
  if val.len == 0 or val == "true" or val == "1":
    return true
  if val == "false" or val == "0":
    return false
  raise newException(ValueError,
    "--" & name & ": expected true or false (got \"" & val & "\")")

proc parseIntOpt(name, val: string): int =
  try:
    result = parseInt(val)
  except ValueError:
    raise newException(ValueError, "--" & name & ": invalid integer \"" & val & "\"")

proc defaultCliJsvmOptions*(): CliJsvmOptions =
  ## Defaults matching PocketBase's JSVM flags (plus Coronet's --hooksTimeout).
  CliJsvmOptions(hooksDir: "", hooksWatch: true, hooksPool: DefaultHooksPool,
                 hooksTimeoutMs: 30_000)

proc setCliJsvmOption*(opts: var CliJsvmOptions, key, val: string): bool =
  ## Applies a JSVM-related CLI flag (`key` without leading dashes).
  ## Returns false when `key` is not a JSVM flag; raises ValueError on bad values.
  case key
  of "hooksDir":
    opts.hooksDir = val
    true
  of "hooksWatch":
    opts.hooksWatch = parseBoolOpt("hooksWatch", val)
    true
  of "hooksPool":
    let n = parseIntOpt("hooksPool", val)
    if n < 0:
      raise newException(ValueError, "--hooksPool: expected a non-negative integer")
    opts.hooksPool = n
    true
  of "hooksTimeout":
    let n = parseIntOpt("hooksTimeout", val)
    if n < 0:
      raise newException(ValueError, "--hooksTimeout: expected a non-negative integer")
    opts.hooksTimeoutMs = n
    true
  else:
    false

proc parseTenantsCommand*(cfg: TenantHostConfig,
                          cmdline: seq[string]): TenantsOptions =
  ## Parses a `tenants` command line (with or without the leading `tenants`
  ## positional). Raises `ValueError` on unknown flags/invalid values.
  result.cfg = cfg
  result.jsvm = defaultCliJsvmOptions()
  var positional: seq[string] = @[]
  var help = false
  var p = initOptParser(cmdline)
  for kind, key, val in p.getopt():
    case kind
    of cmdArgument:
      positional.add key
    of cmdLongOption, cmdShortOption:
      case key
      of "root": result.cfg.rootDir = val
      of "domain": result.cfg.baseDomain = val
      of "prefix": result.cfg.prefix = val
      of "mode":
        case val
        of "subdomain": result.cfg.mode = tmSubdomain
        of "prefix": result.cfg.mode = tmPrefix
        of "both": result.cfg.mode = tmBoth
        else:
          raise newException(ValueError,
            "--mode: expected subdomain, prefix or both (got \"" & val & "\")")
      of "http": result.cfg.serve.httpAddr = val
      of "publicUrl": result.cfg.publicUrl = val
      of "maxOpen": result.cfg.maxOpen = parseIntOpt("maxOpen", val)
      of "idleTimeout": result.cfg.idleTimeoutSec = parseIntOpt("idleTimeout", val)
      of "queryTimeout": result.cfg.queryTimeoutMs = parseIntOpt("queryTimeout", val)
      of "cacheKb": result.cfg.sqliteCacheKb = parseIntOpt("cacheKb", val)
      of "maintenance": result.cfg.maintenanceIntervalSec =
        parseIntOpt("maintenance", val)
      of "control": result.controlAddr = val
      of "anonymousAuth":
        try:
          for entry in parseAnonymousAuthSpec(val):
            result.anonymousAuth.add entry
        except ValueError as e:
          raise newException(ValueError, "--anonymousAuth: " & e.msg)
      of "dev": result.cfg.isDev = parseBoolOpt("dev", val)
      of "encryptionEnv": result.cfg.encryptionEnv = val
      of "superuser": result.superuserEmail = val
      of "password": result.superuserPassword = val
      of "yes": result.yes = parseBoolOpt("yes", val)
      of "json": result.jsonOut = parseBoolOpt("json", val)
      of "h", "help": help = true
      else:
        if not setCliJsvmOption(result.jsvm, key, val):
          raise newException(ValueError, "unknown flag --" & key)
    of cmdEnd: discard
  if help:
    result.command = "help"
    return
  if positional.len > 0 and positional[0] == "tenants":
    positional.delete(0)
  if positional.len == 0:
    result.command = ""
    return
  result.command = positional[0]
  if positional.len > 1:
    result.args = positional[1 .. ^1]

proc exampleUrlFor(host: TenantHost): string =
  tenantPublicUrl(host, "acme")

proc tenantItemJson(host: TenantHost, info: TenantInfo): JsonNode =
  result = newJObject()
  result["slug"] = %info.slug
  result["open"] = %info.isOpen
  result["lastUsed"] = %info.lastUsed
  result["url"] = %tenantPublicUrl(host, info.slug)
  result["suspended"] = %info.suspended

proc modeName(mode: TenantMode): string =
  case mode
  of tmSubdomain: "subdomain"
  of tmPrefix: "prefix"
  of tmBoth: "both"

proc execTenantsCli*(cfg: TenantHostConfig, configure: TenantConfigure,
                     cmdline: seq[string] = commandLineParams(),
                     jsvmHook: CliJsvmHook = nil): int =
  ## Runs a `tenants` subcommand and returns the process exit code (0 on
  ## success, 1 on errors). `serve` runs forever; the other commands return.
  try:
    let opts = parseTenantsCommand(cfg, cmdline)
    let userConfigure = configure
    let hook = jsvmHook
    let hookOpts = opts.jsvm
    let configureWithHooks: TenantConfigure = proc (app: App) =
      if not userConfigure.isNil:
        userConfigure(app)
      if not hook.isNil:
        hook(app, hookOpts)
    case opts.command
    of "help":
      echo tenantsUsage()
      return 0
    of "":
      raise newException(ValueError,
        "missing tenants command\n\n" & tenantsUsage())
    of "serve":
      var controlToken = ""
      if opts.controlAddr.len > 0:
        controlToken = getEnv(ControlTokenEnv)
        if controlToken.len == 0:
          raise newException(ValueError,
            "control plane requires the " & ControlTokenEnv &
            " environment variable")
      var hostCfg = opts.cfg
      hostCfg.serve.showStartBanner = false
      let anon = opts.anonymousAuth
      let configureAll: TenantConfigure = proc (app: App) =
        configureWithHooks(app)
        for entry in anon:
          app.enableAnonymousAuth(entry.collection, entry.retentionDays)
      let host = newTenantHost(hostCfg, configureAll)
      let base = "http://" & (if hostCfg.serve.httpAddr.startsWith(":"):
        "127.0.0.1" & hostCfg.serve.httpAddr else: hostCfg.serve.httpAddr)
      echo "Coronet multi-tenant server started at ", base
      if hostCfg.mode == tmPrefix:
        echo "├─ Mode:      ", modeName(hostCfg.mode), " (prefix ",
          normalizedPrefix(hostCfg), ")"
      else:
        echo "├─ Mode:      ", modeName(hostCfg.mode), " (domain ",
          hostCfg.baseDomain, ")"
      echo "├─ Root:      ", hostCfg.rootDir
      echo "├─ Address:   ", hostCfg.serve.httpAddr
      echo "├─ Control:   ",
        (if opts.controlAddr.len > 0: opts.controlAddr else: "disabled")
      echo "└─ Example:   ", exampleUrlFor(host)
      startTenants(host, hostCfg.serve.httpAddr)
      if opts.controlAddr.len > 0:
        asyncCheck startControlPlane(host, opts.controlAddr, controlToken)
      runForever()
      return 0
    of "create":
      if opts.args.len < 1 or opts.args[0].len == 0:
        raise newException(ValueError, "missing tenant slug")
      let slug = opts.args[0]
      if opts.superuserEmail.len > 0 and opts.superuserPassword.len == 0:
        raise newException(ValueError, "missing --password for --superuser")
      if opts.superuserPassword.len > 0 and opts.superuserEmail.len == 0:
        raise newException(ValueError, "missing --superuser for --password")
      let host = newTenantHost(opts.cfg, configureWithHooks)
      try:
        let app = createTenant(host, slug)
        if opts.superuserEmail.len > 0:
          let col = app.findCollection(CollectionNameSuperusers)
          let rec = newRecord(col)
          rec.set("email", %opts.superuserEmail)
          rec.setPassword(opts.superuserPassword)
          try:
            saveRecord(app, rec)
          except ValidationError as e:
            try:
              deleteTenant(host, slug)
            except CatchableError:
              discard
            raise newException(ValueError,
              "failed to save superuser: " & $e.errors)
        echo tenantPublicUrl(host, slug)
        if opts.superuserEmail.len > 0:
          echo "superuser created"
        else:
          echo installerUrlFor(host, slug)
      finally:
        host.closeAll()
      return 0
    of "list":
      let host = newTenantHost(opts.cfg, configureWithHooks)
      let items = listTenants(host)
      if opts.jsonOut:
        var arr = newJArray()
        for info in items:
          let o = tenantItemJson(host, info)
          arr.add o
        let root = newJObject()
        root["items"] = arr
        echo $root
      else:
        for info in items:
          let state =
            if info.suspended: "suspended"
            elif info.isOpen: "open"
            else: "closed"
          echo info.slug, "\t", state, "\t", tenantPublicUrl(host, info.slug)
      host.closeAll()
      return 0
    of "delete":
      if opts.args.len < 1 or opts.args[0].len == 0:
        raise newException(ValueError, "missing tenant slug")
      if not opts.yes:
        raise newException(ValueError, "delete requires --yes")
      let slug = opts.args[0]
      let host = newTenantHost(opts.cfg, configureWithHooks)
      try:
        deleteTenant(host, slug)
      except ValueError as e:
        raise newException(ValueError, e.msg)
      echo "Deleted tenant \"", slug, "\"."
      return 0
    of "migrate":
      let host = newTenantHost(opts.cfg, configureWithHooks)
      let res = migrateAllTenants(host)
      for slug in res.ok:
        echo "OK ", slug
      var failures = 0
      for item in res.failed:
        inc failures
        stderr.writeLine("Failed ", item.slug, ": ", item.error)
      host.closeAll()
      if failures > 0: return 1
      return 0
    else:
      raise newException(ValueError,
        "unknown tenants command " & opts.command & "\n\n" & tenantsUsage())
  except ValueError as e:
    stderr.writeLine("Error: ", e.msg)
    return 1
  except CatchableError as e:
    stderr.writeLine("Error: ", e.msg)
    return 1

proc runTenantsCli*(cfg: TenantHostConfig, configure: TenantConfigure,
                    cmdline: seq[string] = commandLineParams(),
                    jsvmHook: CliJsvmHook = nil) =
  ## Multi-tenant CLI entry point mirroring `runCli`: library users call this
  ## with their own TenantHostConfig and per-tenant `configure` hook.
  let code = execTenantsCli(cfg, configure, cmdline, jsvmHook)
  if code != 0:
    quit(code)

proc runCli*(app: App, cmdline: seq[string] = commandLineParams(),
            jsvmHook: CliJsvmHook = nil) =
  ## Parses the command line and runs the requested command with `app`.
  ## Flags update app.config before bootstrap. `jsvmHook`, when provided (the
  ## binary sets it to register the JS hooks plugin), receives each App right
  ## before it is served/bootstrapped; the library facade coronet.nim does not
  ## depend on jsvm.
  # `typegen` has its own flags (--lang, --out, ...): hand it the rest of the
  # command line before the global flag parser rejects them.
  for i, a in cmdline:
    if a.startsWith("-"): continue
    if a == "typegen":
      runTypegenCommand(app, cmdline[0 ..< i] & cmdline[i + 1 .. ^1])
      return
    if a == "tenants":
      runTenantsCli(defaultTenantHostConfig(), nil, cmdline, jsvmHook)
      return
    break
  var positional: seq[string]
  var cfg = defaultServeConfig()
  var jsvmOpts = defaultCliJsvmOptions()
  var publicDirSet = false
  var p = initOptParser(cmdline)
  for kind, key, val in p.getopt():
    case kind
    of cmdArgument: positional.add key
    of cmdLongOption, cmdShortOption:
      case key
      of "dir": app.config.dataDir = val
      of "http": cfg.httpAddr = val
      of "origins": cfg.allowedOrigins = val.split(',')
      of "publicDir":
        cfg.publicDir = val
        publicDirSet = true
      of "indexFallback": cfg.indexFallback = val.len == 0 or val == "true"
      of "dev": app.config.isDev = true
      of "encryptionEnv": app.config.encryptionEnv = val
      of "anonymousAuth":
        try:
          for entry in parseAnonymousAuthSpec(val):
            app.enableAnonymousAuth(entry.collection, entry.retentionDays)
        except ValueError as ve:
          fail("--anonymousAuth: " & ve.msg)
      of "h", "help":
        echo usage()
        quit(0)
      of "v", "version":
        echo "Coronet v", CoronetVersion
        quit(0)
      else:
        if not setCliJsvmOption(jsvmOpts, key, val):
          fail("unknown flag --" & key)
    of cmdEnd: discard
  if not publicDirSet and dirExists("public"): cfg.publicDir = "public"
  let cmd = if positional.len > 0: positional[0] else: "serve"
  let rest = if positional.len > 1: positional[1 .. ^1] else: @[]
  if not jsvmHook.isNil and cmd in ["serve", "superuser", "migrate"]:
    jsvmHook(app, jsvmOpts)
  case cmd
  of "serve": serve(app, cfg)
  of "superuser": superuserCmd(app, rest)
  of "migrate": migrateCmd(app, rest)
  of "version": echo "Coronet v", CoronetVersion
  of "help": echo usage()
  else: fail("unknown command " & cmd & "\n\n" & usage())
