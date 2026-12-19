import std/[unittest, os, json, strutils, tables]
import coronet/core/[types, app, collections, collections_db, records,
                    filesystem, tokens]
import coronet/apis/[server, middlewares, backups]
import coronet/tools/zip

const Dir = "tmp/test_backup_hooks"

proc newBackupApp(): App =
  removeDir(Dir)
  result = newApp(AppConfig(dataDir: Dir))
  result.bootstrap()

proc zipNames(path: string): seq[string] =
  for (name, _) in readZip(path):
    result.add name

suite "backup hooks":
  var app: App

  setup:
    app = newBackupApp()

  teardown:
    if not app.isNil:
      app.close()
    removeDir(Dir)

  test "OnBackupCreate fires once with the name and can rename":
    var calls = 0
    var seenName = ""
    var seenExclude: seq[string]
    discard app.onBackupCreate.bindFn(proc (e: BackupEvent) =
      inc calls
      seenName = e.name
      seenExclude = e.exclude
      e.next())

    app.createBackup("first.zip")
    check calls == 1
    check seenName == "first.zip"
    check seenExclude == @["backups", ".pb_temp_to_delete", ".pb_notify",
                           ".autocert_cache", "lost+found"]
    check fileExists(app.dataPath("backups", "first.zip"))

    # a handler may rename the backup before the default action runs
    app.onBackupCreate.unbindAll()
    calls = 0
    discard app.onBackupCreate.bindFn(proc (e: BackupEvent) =
      inc calls
      e.name = "renamed.zip"
      e.next())
    app.createBackup("original.zip")
    check calls == 1
    check fileExists(app.dataPath("backups", "renamed.zip"))
    check not fileExists(app.dataPath("backups", "original.zip"))

  test "OnBackupCreate handler can add an exclude":
    app.filesystem.upload("storage content", "pbc_x/rid1/hello.txt")
    discard app.onBackupCreate.bindFn(proc (e: BackupEvent) =
      e.exclude.add "storage"
      e.next())
    app.createBackup("exclude.zip")
    let names = zipNames(app.dataPath("backups", "exclude.zip"))
    check "data.db" in names
    check "auxiliary.db" in names
    check "storage/pbc_x/rid1/hello.txt" notin names

  test "OnBackupCreate handler can abort and exceptions propagate":
    var calls = 0
    discard app.onBackupCreate.bindFn(proc (e: BackupEvent) =
      inc calls) # no e.next()
    app.createBackup("aborted.zip")
    check calls == 1
    check not fileExists(app.dataPath("backups", "aborted.zip"))
    check not app.store.hasKey(ActiveBackupStoreKey)

    app.onBackupCreate.unbindAll()
    discard app.onBackupCreate.bindFn(proc (e: BackupEvent) =
      raise newException(ValueError, "hook failed"))
    var msg = ""
    try:
      app.createBackup("boom.zip")
    except ValueError as ex:
      msg = ex.msg
    check msg == "hook failed"
    check not fileExists(app.dataPath("backups", "boom.zip"))
    check not app.store.hasKey(ActiveBackupStoreKey)

  test "the busy guard runs before OnBackupCreate":
    var calls = 0
    discard app.onBackupCreate.bindFn(proc (e: BackupEvent) =
      inc calls
      e.next())
    app.store[ActiveBackupStoreKey] = %"busy.zip"
    var msg = ""
    try:
      app.createBackup("x.zip")
    except ValueError as ex:
      msg = ex.msg
    check msg ==
      "try again later - another backup/restore operation has already been started"
    check calls == 0
    check not fileExists(app.dataPath("backups", "x.zip"))
    app.store.del(ActiveBackupStoreKey)

  test "auto-backup cron path fires OnBackupCreate":
    var calls = 0
    var seenName = ""
    discard app.onBackupCreate.bindFn(proc (e: BackupEvent) =
      inc calls
      seenName = e.name
      e.next())
    app.runAutoBackup()
    check calls == 1
    check seenName.startsWith("@auto_pb_backup_")
    check seenName.endsWith(".zip")
    check fileExists(app.dataPath("backups", seenName))

  test "OnBackupRestore fires and honors exclude override":
    let users = app.findCollection("users")
    var rec = newRecord(users)
    rec.set(FieldNameEmail, newJString("restore@example.com"))
    rec.setPassword("1234567890")
    app.saveRecord(rec)
    let recId = rec.id

    app.createBackup("restore_me.zip")
    app.deleteRecord(rec)
    check app.findRecordById(users.name, recId).isNil

    let markerPath = app.dataPath("storage", "marker.txt")
    createDir(parentDir(markerPath))
    writeFile(markerPath, "keep me")

    var restoreCalls = 0
    var seenName = ""
    var seenExclude: seq[string]
    var terminatedRestart = false
    discard app.onBackupRestore.bindFn(proc (e: BackupEvent) =
      inc restoreCalls
      seenName = e.name
      seenExclude = e.exclude
      e.exclude.add "storage"
      e.next())
    discard app.onTerminate.bindFn(proc (e: TerminateEvent) =
      if e.isRestart:
        terminatedRestart = true
      e.next())

    app.restoreBackup("restore_me.zip")
    check restoreCalls == 1
    check seenName == "restore_me.zip"
    check "backups" in seenExclude
    check ".pb_temp_to_delete" in seenExclude
    check terminatedRestart
    check app.store.hasKey(RestartRequestedStoreKey)
    check app.store[RestartRequestedStoreKey].getBool
    check app.db.isNil
    check fileExists(markerPath)

    # fresh boot sees the restored record and the preserved storage marker
    var app2 = newApp(AppConfig(dataDir: Dir))
    app2.bootstrap()
    check not app2.findRecordById("users", recId).isNil
    check fileExists(app2.dataPath("storage", "marker.txt"))
    app2.close()

  test "OnBackupRestore guard, abort and exception propagation":
    app.createBackup("keep.zip")
    var calls = 0
    discard app.onBackupRestore.bindFn(proc (e: BackupEvent) =
      inc calls
      e.next())

    # guard runs before the hook
    app.store[ActiveBackupStoreKey] = %"busy.zip"
    var msg = ""
    try:
      app.restoreBackup("keep.zip")
    except ValueError as ex:
      msg = ex.msg
    check msg ==
      "try again later - another backup/restore operation has already been started"
    check calls == 0
    app.store.del(ActiveBackupStoreKey)

    # handler not calling next skips the restore
    app.onBackupRestore.unbindAll()
    discard app.onBackupRestore.bindFn(proc (e: BackupEvent) =
      inc calls)
    app.restoreBackup("keep.zip")
    check calls == 1
    check not app.db.isNil
    check not app.store.hasKey(RestartRequestedStoreKey)

    # handler exceptions propagate
    app.onBackupRestore.unbindAll()
    discard app.onBackupRestore.bindFn(proc (e: BackupEvent) =
      raise newException(ValueError, "restore failed"))
    msg = ""
    try:
      app.restoreBackup("keep.zip")
    except ValueError as ex:
      msg = ex.msg
    check msg == "restore failed"
    check not app.db.isNil
    check not app.store.hasKey(RestartRequestedStoreKey)
    check not app.store.hasKey(ActiveBackupStoreKey)

  test "backup create API turns a hook exception into 400":
    app.router.bindMw(loadAuthToken())
    app.bindBackupsApi(app.router.group("/api"))
    let suCol = app.findCollection(CollectionNameSuperusers)
    var su = newRecord(suCol)
    su.set(FieldNameEmail, newJString("admin@example.com"))
    su.setPassword("1234567890")
    app.saveRecord(su)
    let token = newAuthToken(app, su)

    discard app.onBackupCreate.bindFn(proc (e: BackupEvent) =
      raise newException(ValueError, "hook failed"))

    let res = testRequest(app, "POST", "/api/backups", """{"name":"api.zip"}""",
      @[("Authorization", "Bearer " & token)])
    check res.status == 400
    check parseJson(res.body)["message"].str == "Failed to create backup."
    check not fileExists(app.dataPath("backups", "api.zip"))
    check not app.store.hasKey(ActiveBackupStoreKey)
