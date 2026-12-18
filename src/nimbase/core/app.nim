## App construction, bootstrap and shutdown.

import std/[os, json]
import types, settings, collections_db, migrations, logs, filesystem, records
import ../db/sqlite
import ../tools/[cron, datetime]

export types

proc dataPath*(app: App, parts: varargs[string]): string =
  result = app.config.dataDir
  for p in parts: result = result / p

const FilesystemRefreshHookId* = "__nimbaseFilesystemRefresh__"

proc s3ConfigEnabled(cfg: JsonNode): bool =
  if cfg.isNil or cfg.kind != JObject:
    return false
  let enabled = cfg.getOrDefault("enabled")
  not enabled.isNil and enabled.kind == JBool and enabled.bval

proc s3ConfigNode(app: App, backups: bool): JsonNode =
  if app.isNil or app.settings.isNil or app.settings.kind != JObject:
    return nil
  if backups:
    let b = app.settings.getOrDefault("backups")
    if b.isNil or b.kind != JObject: return nil
    b.getOrDefault("s3")
  else:
    app.settings.getOrDefault("s3")

proc newFilesystem*(app: App): FileSystem =
  ## Creates a local or S3 filesystem for regular app files based on the
  ## current app settings (PocketBase `NewFilesystem`).
  let cfg = s3ConfigNode(app, backups = false)
  if s3ConfigEnabled(cfg):
    return newS3FileSystem(cfg)
  newLocalFileSystem(app.dataPath("storage"))

proc newBackupsFilesystem*(app: App): FileSystem =
  ## Creates a local or S3 filesystem for app backups based on the current app
  ## settings (PocketBase `NewBackupsFilesystem`).
  let cfg = s3ConfigNode(app, backups = true)
  if s3ConfigEnabled(cfg):
    return newS3FileSystem(cfg)
  newLocalFileSystem(app.dataPath("backups"))

proc rebuildFilesystem(app: App) =
  try:
    app.filesystem = newFilesystem(app)
  except CatchableError as ex:
    try:
      app.logWarn("Failed to refresh filesystem after settings update",
                  %*{"error": ex.msg})
    except CatchableError:
      discard

proc newApp*(config = AppConfig(dataDir: "data")): App =
  ## Creates an App with all hooks initialised. No I/O happens until bootstrap.
  var cfg = config
  if cfg.dataDir.len == 0: cfg.dataDir = "data"
  result = App(config: cfg)
  result.router = newRouter[RequestEvent]()
  result.cron = newCron()
  result.settings = defaultSettings()

  result.onBootstrap = newHook[BootstrapEvent]()
  result.onServe = newHook[ServeEvent]()
  result.onTerminate = newHook[TerminateEvent]()
  result.onSettingsReload = newHook[SettingsReloadEvent]()

  result.onRecordEnrich = newHook[RecordEnrichEvent]()
  result.onRecordValidate = newHook[RecordEvent]()
  result.onRecordCreate = newHook[RecordEvent]()
  result.onRecordCreateExecute = newHook[RecordEvent]()
  result.onRecordAfterCreateSuccess = newHook[RecordEvent]()
  result.onRecordAfterCreateError = newHook[RecordErrorEvent]()
  result.onRecordUpdate = newHook[RecordEvent]()
  result.onRecordUpdateExecute = newHook[RecordEvent]()
  result.onRecordAfterUpdateSuccess = newHook[RecordEvent]()
  result.onRecordAfterUpdateError = newHook[RecordErrorEvent]()
  result.onRecordDelete = newHook[RecordEvent]()
  result.onRecordDeleteExecute = newHook[RecordEvent]()
  result.onRecordAfterDeleteSuccess = newHook[RecordEvent]()
  result.onRecordAfterDeleteError = newHook[RecordErrorEvent]()

  result.onCollectionValidate = newHook[CollectionEvent]()
  result.onCollectionCreate = newHook[CollectionEvent]()
  result.onCollectionAfterCreateSuccess = newHook[CollectionEvent]()
  result.onCollectionUpdate = newHook[CollectionEvent]()
  result.onCollectionAfterUpdateSuccess = newHook[CollectionEvent]()
  result.onCollectionDelete = newHook[CollectionEvent]()
  result.onCollectionAfterDeleteSuccess = newHook[CollectionEvent]()

  result.onMailerSend = newHook[MailerEvent]()
  result.onMailerRecordAuthAlertSend = newHook[MailerRecordEvent]()
  result.onMailerRecordPasswordResetSend = newHook[MailerRecordEvent]()
  result.onMailerRecordVerificationSend = newHook[MailerRecordEvent]()
  result.onMailerRecordEmailChangeSend = newHook[MailerRecordEvent]()
  result.onMailerRecordOTPSend = newHook[MailerRecordEvent]()

  result.onRealtimeConnectRequest = newHook[RealtimeConnectRequestEvent]()
  result.onRealtimeSubscribeRequest = newHook[RealtimeSubscribeRequestEvent]()
  result.onRealtimeMessageSend = newHook[RealtimeMessageEvent]()

  result.onRecordsListRequest = newHook[RecordsListRequestEvent]()
  result.onRecordViewRequest = newHook[RecordRequestEvent]()
  result.onRecordCreateRequest = newHook[RecordRequestEvent]()
  result.onRecordUpdateRequest = newHook[RecordRequestEvent]()
  result.onRecordDeleteRequest = newHook[RecordRequestEvent]()
  result.onRecordAuthRequest = newHook[RecordAuthRequestEvent]()
  result.onRecordAuthWithPasswordRequest = newHook[RecordAuthFlowRequestEvent]()
  result.onRecordAuthWithOAuth2Request = newHook[RecordAuthFlowRequestEvent]()
  result.onRecordAuthWithOTPRequest = newHook[RecordAuthFlowRequestEvent]()
  result.onRecordAuthRefreshRequest = newHook[RecordAuthFlowRequestEvent]()
  result.onRecordRequestOTPRequest = newHook[RecordAuthFlowRequestEvent]()
  result.onRecordRequestPasswordResetRequest = newHook[RecordAuthFlowRequestEvent]()
  result.onRecordConfirmPasswordResetRequest = newHook[RecordAuthFlowRequestEvent]()
  result.onRecordRequestVerificationRequest = newHook[RecordAuthFlowRequestEvent]()
  result.onRecordConfirmVerificationRequest = newHook[RecordAuthFlowRequestEvent]()
  result.onRecordRequestEmailChangeRequest = newHook[RecordAuthFlowRequestEvent]()
  result.onRecordConfirmEmailChangeRequest = newHook[RecordAuthFlowRequestEvent]()
  result.onCollectionsListRequest = newHook[CollectionsListRequestEvent]()
  result.onCollectionViewRequest = newHook[CollectionRequestEvent]()
  result.onCollectionCreateRequest = newHook[CollectionRequestEvent]()
  result.onCollectionUpdateRequest = newHook[CollectionRequestEvent]()
  result.onCollectionDeleteRequest = newHook[CollectionRequestEvent]()
  result.onSettingsListRequest = newHook[SettingsRequestEvent]()
  result.onSettingsUpdateRequest = newHook[SettingsRequestEvent]()
  result.onFileDownloadRequest = newHook[FileDownloadRequestEvent]()
  result.onBatchRequest = newHook[BatchRequestEvent]()

  # Keep app.filesystem in sync with the settings, whichever way they were
  # saved or reloaded (HTTP API, library code, restore).
  result.onSettingsReload.bind(HookHandler[SettingsReloadEvent](
    id: FilesystemRefreshHookId,
    priority: 1_000_000,
    fn: proc (e: SettingsReloadEvent) =
      e.next()
      if not e.app.db.isNil:
        rebuildFilesystem(e.app)))

proc deleteExpiredAuthRecords*(app: App, systemCollection, section: string,
                               defaultDuration: int64) =
  ## Deletes `_mfas` / `_otps` records older than their auth collection's
  ## `<section>.duration`, through `deleteRecord` so hooks run (PocketBase's
  ## DeleteExpiredMFAs / DeleteExpiredOTPs). Runs even when MFA/OTP is
  ## disabled, so no stale records are left behind.
  for c in app.allCollections():
    if not c.isAuth: continue
    var duration = defaultDuration
    let opts = if c.authOptions.isNil: nil else: c.authOptions{section}
    if not opts.isNil and opts.kind == JObject and opts.hasKey("duration") and
       opts["duration"].kind == JInt and opts["duration"].getBiggestInt > 0:
      duration = opts["duration"].getBiggestInt
    let minValid = $fromUnix(nowPb().toUnix - duration)
    let rows = app.db.query("SELECT `id` FROM `" & systemCollection &
      "` WHERE `collectionRef` = :ref AND `created` < :date",
      @[("ref", dbValue(c.id)), ("date", dbValue(minValid))])
    for row in rows:
      let rec = app.findRecordById(systemCollection, row.vals[0].getStr)
      if not rec.isNil:
        app.deleteRecord(rec)

proc expiredCleanupJob(a: App, sysName, section: string, defDur: int64): proc () =
  result = proc () =
    try:
      a.deleteExpiredAuthRecords(sysName, section, defDur)
    except CatchableError as e:
      a.logWarn("Failed to delete expired " & sysName & " records", %*{"error": e.msg})

proc registerSystemCrons(app: App) =
  let a = app
  a.cron.add("__pbMFACleanup__", "0 * * * *", expiredCleanupJob(a, "_mfas", "mfa", 1800))
  a.cron.add("__pbOTPCleanup__", "0 * * * *", expiredCleanupJob(a, "_otps", "otp", 180))
  a.cron.add("__pbLogsCleanup__", "0 */6 * * *", proc () = a.logsCleanup())
  a.cron.add("__pbDBOptimize__", "0 0 * * *", proc () =
    try:
      a.db.execScript("PRAGMA wal_checkpoint(TRUNCATE); PRAGMA optimize;")
      a.auxDb.execScript("PRAGMA wal_checkpoint(TRUNCATE); PRAGMA optimize;")
    except CatchableError as e:
      a.logError("DB optimize failed", %*{"error": e.msg}))

proc bootstrap*(app: App) =
  ## Opens the databases, runs the system migrations, loads settings and
  ## collections, then triggers onBootstrap. Safe to call once.
  if app.bootstrapped: return
  let ev = BootstrapEvent(app: app)
  app.onBootstrap.trigger(ev, proc (e: BootstrapEvent) =
    createDir(app.config.dataDir)
    app.db = openDb(app.dataPath("data.db"))
    app.auxDb = openDb(app.dataPath("auxiliary.db"))
    runSystemMigrations(app)
    app.loadSettings()
    app.reloadCollections()
    app.filesystem = newFilesystem(app)
    registerSystemCrons(app)
    discard runMigrations(app)
    app.bootstrapped = true)

proc close*(app: App) =
  ## Flushes logs and closes the databases.
  if app.db.isNil: return
  app.flushLogs()
  app.db.close()
  app.auxDb.close()
  app.db = nil
  app.auxDb = nil
  app.bootstrapped = false

proc terminate*(app: App, isRestart = false) =
  app.onTerminate.trigger(TerminateEvent(app: app, isRestart: isRestart), proc (e: TerminateEvent) =
    app.close())

proc hasSuperuser*(app: App): bool =
  app.db.scalar("SELECT COUNT(*) FROM `_superusers` WHERE email != ?",
                dbValue("__pbinstaller@example.com")).getInt > 0
