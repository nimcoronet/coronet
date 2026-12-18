## App construction, bootstrap and shutdown.

import std/[os, json]
import types, settings, collections_db, migrations, logs, filesystem
import ../tools/cron

export types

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

proc dataPath*(app: App, parts: varargs[string]): string =
  result = app.config.dataDir
  for p in parts: result = result / p

proc registerSystemCrons(app: App) =
  let a = app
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
    app.filesystem = newLocalFileSystem(app.dataPath("storage"))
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
