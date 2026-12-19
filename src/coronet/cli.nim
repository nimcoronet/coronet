## Command line interface (mirrors the PocketBase CLI).
##
##   coronet serve [--http=127.0.0.1:8090] [--dir=data] [--dev] [--origins=*] [--publicDir=public]
##   coronet superuser upsert|create|update EMAIL PASS
##   coronet superuser delete EMAIL
##   coronet migrate [up|down [N]|history]
##   coronet version

import std/[parseopt, strutils, os, json, tables]
import core/[app, records, collections_db, migrations, types]
import apis/base
import apis/records_anonymous
import tools/typegen

const CoronetVersion* = "0.1.1"
const NimbaseVersion* {.deprecated: "use CoronetVersion".} = CoronetVersion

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

proc runCli*(app: App, cmdline: seq[string] = commandLineParams()) =
  ## Parses the command line and runs the requested command with `app`.
  ## Flags update app.config before bootstrap.
  # `typegen` has its own flags (--lang, --out, ...): hand it the rest of the
  # command line before the global flag parser rejects them.
  for i, a in cmdline:
    if a.startsWith("-"): continue
    if a == "typegen":
      runTypegenCommand(app, cmdline[0 ..< i] & cmdline[i + 1 .. ^1])
      return
    break
  var positional: seq[string]
  var cfg = defaultServeConfig()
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
      else: fail("unknown flag --" & key)
    of cmdEnd: discard
  if not publicDirSet and dirExists("public"): cfg.publicDir = "public"
  let cmd = if positional.len > 0: positional[0] else: "serve"
  let rest = if positional.len > 1: positional[1 .. ^1] else: @[]
  case cmd
  of "serve": serve(app, cfg)
  of "superuser": superuserCmd(app, rest)
  of "migrate": migrateCmd(app, rest)
  of "version": echo "Coronet v", CoronetVersion
  of "help": echo usage()
  else: fail("unknown command " & cmd & "\n\n" & usage())
