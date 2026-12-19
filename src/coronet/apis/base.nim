## Route registration, superuser installer and the `serve` entry point.

import std/[asyncdispatch, json, os, strutils, times, options]
when defined(posix):
  import std/posix
import ../core/[types, app, request, records, tokens, logs, collections_db]
import ../tools/[security, mime, cron]
import server, admin_ui, llms, middlewares, health, collections, settings, logs as logsApi,
       crons, records_crud, records_auth, records_anonymous, realtime, files, batch, backups, sql, openapi

export server

type ServeConfig* = object
  httpAddr*: string         ## "127.0.0.1:8090"
  allowedOrigins*: seq[string]
  publicDir*: string        ## static files served at "/" (like pb_public); "" = disabled
  indexFallback*: bool      ## serve publicDir/index.html for unknown paths (SPA)
  showStartBanner*: bool

proc defaultServeConfig*(): ServeConfig =
  ServeConfig(httpAddr: "127.0.0.1:8090", allowedOrigins: @["*"],
              publicDir: "", indexFallback: true, showStartBanner: true)

proc servePublicDir(dir: string, indexFallback: bool): proc (e: RequestEvent) =
  let root = absolutePath(dir)
  result = proc (e: RequestEvent) =
    var rel = e.pathParam("path")
    if rel.len == 0 or rel.endsWith("/"): rel.add "index.html"
    var full = absolutePath(root / rel)
    if not full.startsWith(root): raise notFoundError("File not found.")
    if not fileExists(full):
      if fileExists(full / "index.html"): full = full / "index.html"
      elif indexFallback and fileExists(root / "index.html") and splitFile(rel).ext.len == 0:
        full = root / "index.html"
      else: raise notFoundError("File not found.")
    let content = readFile(full)
    e.blob(200, detectMime(content, full), content)

const InstallerEmail* = "__pbinstaller@example.com"

proc bindInstallerCleanup(app: App) =
  ## Deletes the temporary installer superuser once a real one is created.
  discard app.onRecordAfterCreateSuccess.tagged(CollectionNameSuperusers).bindFn(proc (e: RecordEvent) =
    if e.record.email != InstallerEmail:
      let installer = findAuthRecordByEmail(e.app, CollectionNameSuperusers, InstallerEmail)
      if not installer.isNil:
        try: deleteRecord(e.app, installer)
        except CatchableError as err: e.app.logWarn("Failed to delete installer superuser", %*{"error": err.msg})
    e.next())

proc registerApiRoutes*(app: App, cfg = defaultServeConfig()) =
  ## Binds the global middlewares and every API route group (idempotent per app).
  if app.store.hasKey("__routesRegistered"): return
  app.store["__routesRegistered"] = %true
  bindInstallerCleanup(app)
  let r = app.router
  # same set and priorities as PocketBase's apis/base.go (+ cors from serve.go)
  discard r.bindMw(cors(cfg.allowedOrigins))
  discard r.bindMw(activityLogger())
  discard r.bindMw(panicRecover())
  discard r.bindMw(rateLimit())
  discard r.bindMw(loadAuthToken())
  discard r.bindMw(rejectUnknownToken())
  discard r.bindMw(superuserIPsWhitelist())
  discard r.bindMw(securityHeaders())
  discard r.bindMw(bodyLimit(32 * 1024 * 1024))

  let api = r.group("/api")
  bindHealthApi(app, api)
  bindSettingsApi(app, api)
  bindCollectionsApi(app, api)
  bindRecordsApi(app, api)
  bindRecordAuthApi(app, api)
  bindRecordAnonymousApi(app, api)
  bindRealtimeApi(app, api)
  bindFilesApi(app, api)
  bindLogsApi(app, api)
  bindCronsApi(app, api)
  bindBatchApi(app, api)
  bindBackupsApi(app, api)
  bindOpenApi(app, api)
  bindSqlApi(app, api)
  bindAdminUi(app)
  bindLlmText(app)
  if cfg.publicDir.len > 0 and dirExists(cfg.publicDir):
    discard r.get("/{path...}", servePublicDir(cfg.publicDir, cfg.indexFallback))
  else:
    # PocketBase always registers its static "/{path...}" route, so unmatched
    # GET requests answer "File not found." rather than the generic 404.
    discard r.get("/{path...}", proc (e: RequestEvent) =
      raise notFoundError("File not found."))


proc installerUrl*(app: App, baseUrl: string): string =
  ## Creates (or reuses) the temporary installer superuser and returns the
  ## admin UI URL with a short-lived auth token for creating the first superuser.
  let su = app.findCollection(CollectionNameSuperusers)
  var rec = findAuthRecordByEmail(app, CollectionNameSuperusers, InstallerEmail)
  if rec.isNil:
    rec = newRecord(su)
    rec.set("email", %InstallerEmail)
    rec.setPassword(randomString(30))
    saveRecord(app, rec)
  let token = newStaticAuthToken(app, rec, 30 * 60)
  baseUrl & "/_/#/pbinstall/" & token

proc showStartBanner*(app: App, cfg: ServeConfig): bool =
  ## AppConfig.hideStartBanner mirrors PocketBase's app.HideStartBanner
  ## (the CLI passes ShowStartBanner = !hideStartBanner to serve).
  cfg.showStartBanner and (app.isNil or not app.config.hideStartBanner)

proc serve*(app: App, cfg = defaultServeConfig()) =
  ## Bootstraps (if needed), registers routes, triggers onServe and runs the
  ## HTTP server forever.
  app.bootstrap()
  registerApiRoutes(app, cfg)
  # A restart request (e.g. after a backup restore swapped the data dir)
  # re-executes the current process with the same arguments, like PocketBase.
  # The re-exec is delayed briefly so the in-flight response is delivered.
  app.onTerminate.bindFn(proc (e: TerminateEvent) =
    e.next()
    if e.isRestart:
      proc reexec() {.async.} =
        await sleepAsync(500)
        when defined(posix):
          let exe = getAppFilename()
          var args = @[exe]
          for i in 1 .. paramCount(): args.add paramStr(i)
          let argv = allocCStringArray(args)
          stdout.flushFile()
          discard execv(exe.cstring, argv)
          deallocCStringArray(argv)
          stderr.writeLine("[coronet] restart failed: ", osErrorMsg(osLastError()))
        quit(1)
      asyncCheck reexec())
  let ev = ServeEvent(app: app, router: app.router, address: cfg.httpAddr)
  app.onServe.trigger(ev, proc (e: ServeEvent) =
    let base = "http://" & (if cfg.httpAddr.startsWith(":"): "127.0.0.1" & cfg.httpAddr else: cfg.httpAddr)
    if showStartBanner(app, cfg):
      echo "Coronet server started at ", base
      echo "├─ REST API:  ", base, "/api/"
      echo "└─ Dashboard: ", base, "/_/"
    if not app.hasSuperuser():
      echo ""
      echo "(!) Launch the URL below in the browser to create your first superuser account:"
      echo app.installerUrl(base)
    app.cron.start()
    # periodic log flushing
    proc flushLoop() {.async.} =
      while true:
        await sleepAsync(2000)
        {.cast(gcsafe).}:
          app.flushLogs()
    asyncCheck flushLoop()
    asyncCheck app.listenAndServe(cfg.httpAddr))
  runForever()
