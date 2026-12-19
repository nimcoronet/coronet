## Backups API — port of PocketBase `apis/backup*.go` plus the local parts
## of `core/backup_create.go` / `core/backup_restore.go`.
##
## Routes (all on the "/api" group):
##
## * `GET    /api/backups`                  superuser, list `[{key,size,modified}]`
## * `POST   /api/backups`                  superuser, create a backup zip
##   (`{"name": "x.zip"}`; empty name autogenerates `pb_backup_<app>_<ts>.zip`)
## * `POST   /api/backups/upload`           superuser, multipart `file` upload
## * `GET    /api/backups/{key}?token=`     superuser FILE token (no auth header)
## * `DELETE /api/backups/{key}`            superuser
## * `POST   /api/backups/{key}/restore`    superuser
##
## The backup zip contains a consistent snapshot of the data directory
## (the sqlite online backup API copies `data.db` and `auxiliary.db`) with
## the `backups/` and special temp directories excluded.
##
## Restore: PocketBase extracts the archive, swaps the data directory
## contents and then RESTARTS the process. Coronet is single threaded and
## embeddable, so after the swap we instead mark the app with
## `app.store["__restartRequested"] = true` and call `app.terminate(isRestart = true)`
## (which closes the databases). A CLI/embedding host can check the store
## flag and re-exec/bootstrap. The zip writer stores entries uncompressed
## ("stored" method); the reader also supports deflated (method 8) entries,
## so backups created by PocketBase or other zip tools can be restored.

import std/[os, strutils, times, json]
import ../core/[types, request, app, records, tokens, filesystem]
import ../tools/[zip, datetime, mime, security]
import ./[server, helpers, middlewares]

export types

const
  ActiveBackupStoreKey* = "@activeBackup"
    ## Same marker key PocketBase uses (`core.StoreKeyActiveBackup`).
  RestartRequestedStoreKey* = "__restartRequested"
    ## Set after a successful restore so the host can restart the process.
  BackupsDirName* = "backups"
  TempDirName* = ".pb_temp_to_delete"
  NotifyDirName* = ".pb_notify"
  AutocertCacheDirName* = ".autocert_cache"
  LostFoundDirName* = "lost+found"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

proc backupsDir*(app: App): string =
  app.dataPath(BackupsDirName)

proc tempDir*(app: App): string =
  app.dataPath(TempDirName)

proc isActiveBackup(app: App): bool =
  app.store.hasKey(ActiveBackupStoreKey)

proc setActiveBackup(app: App, name: string) =
  app.store[ActiveBackupStoreKey] = %name

proc clearActiveBackup(app: App) =
  app.store.del(ActiveBackupStoreKey)

proc validBackupNameChar(c: char): bool =
  c in {'a'..'z', '0'..'9', '_', '-'}

proc isValidBackupName(name: string): bool =
  ## `^[a-z0-9_-]+\.zip$` (backupNameRegex in backup_create.go).
  if not name.endsWith(".zip"):
    return false
  let stem = name[0 ..< name.len - 4]
  if stem.len == 0:
    return false
  for c in stem:
    if not validBackupNameChar(c):
      return false
  true

proc pbModTime(t: Time): string =
  $(PbDateTime(t: t, isSet: true))

proc moveDirContent(srcDir, dstDir: string, exclude: seq[string]) =
  ## Moves every top-level entry of `srcDir` into `dstDir`, skipping the
  ## excluded top-level names (PocketBase `osutils.MoveDirContent`).
  createDir(dstDir)
  for kind, path in walkDir(srcDir, relative = true):
    let base = path.replace('\\', '/')
    let top = base.split('/')[0]
    if top in exclude:
      continue
    let src = srcDir / path
    let target = dstDir / base
    if kind == pcDir:
      moveDir(src, target)
    else:
      createDir(parentDir(target))
      moveFile(src, target)

# ---------------------------------------------------------------------------
# Backup create / restore core (local or S3 backups filesystem)
# ---------------------------------------------------------------------------

proc restoreBackup*(app: App, name: string) =
  ## Extracts the backup `name` into a temp dir, swaps the data directory
  ## contents (keeping `backups/` and the special temp dirs in place) and
  ## marks the app for restart (`app.store["__restartRequested"]` +
  ## `app.terminate(isRestart = true)`).
  ##
  ## The busy guard runs first, then `onBackupRestore` is triggered with the
  ## actual restore as its final callback. Handlers may change `e.name` /
  ## `e.exclude` before calling `e.next()`; not calling it skips the restore.
  if app.isActiveBackup():
    raise newException(ValueError,
      "try again later - another backup/restore operation has already been started")

  app.setActiveBackup(name)
  defer: app.clearActiveBackup()

  let ev = BackupEvent(app: app, name: name,
    exclude: @[BackupsDirName, TempDirName, AutocertCacheDirName,
               LostFoundDirName])

  proc doRestoreBackup(e: BackupEvent) =
    let a = if e.app.isNil: app else: e.app
    let localTemp = a.tempDir()
    createDir(localTemp)

    let fsys = a.newBackupsFilesystem()
    if not fsys.exists(e.name):
      raise newException(ValueError, "missing or invalid backup file " & e.name)

    let tempZipPath = localTemp / ("pb_restore_zip_" & pseudorandomString(8))
    let extractedDir = localTemp / ("pb_restore_" & pseudorandomString(8))
    let oldDataDir = localTemp / ("old_pb_data_" & pseudorandomString(8))

    try:
      writeFile(tempZipPath, fsys.read(e.name))
      extractZip(tempZipPath, extractedDir)
      if not fileExists(extractedDir / "data.db"):
        raise newException(ValueError, "data.db file is missing or invalid")

      # move the current data out, then the extracted data in
      moveDirContent(a.config.dataDir, oldDataDir, e.exclude)
      try:
        moveDirContent(extractedDir, a.config.dataDir, e.exclude)
      except CatchableError:
        # revert the dir changes on failure
        try:
          moveDirContent(a.config.dataDir, extractedDir, e.exclude)
        except CatchableError:
          discard
        moveDirContent(oldDataDir, a.config.dataDir, e.exclude)
        raise
    finally:
      try:
        if fileExists(tempZipPath):
          removeFile(tempZipPath)
      except CatchableError:
        discard
      try:
        removeDir(extractedDir)
      except CatchableError:
        discard

    # The data files were swapped while open: close the app first (like
    # PocketBase restarting the process) and only then remove the old data.
    a.store[RestartRequestedStoreKey] = %true
    a.terminate(isRestart = true)
    try:
      removeDir(oldDataDir)
    except CatchableError:
      discard # cleaned up on the next start

  if app.onBackupRestore.isNil or app.onBackupRestore.len == 0:
    doRestoreBackup(ev)
  else:
    app.onBackupRestore.trigger(ev, doRestoreBackup)

# ---------------------------------------------------------------------------
# Handlers
# ---------------------------------------------------------------------------

proc backupsList(e: RequestEvent) =
  var fsys: FileSystem
  try:
    fsys = e.app.newBackupsFilesystem()
  except CatchableError:
    raise badRequestError("Failed to load backups filesystem.")

  var keys: seq[string] = @[]
  try:
    keys = fsys.list("")
  except CatchableError as ex:
    raise badRequestError(
      "Failed to retrieve backup items. Raw error: \n" & ex.msg)

  let items = newJArray()
  for key in keys:
    var attrs: FileAttributes
    try:
      attrs = fsys.attributes(key)
    except CatchableError as ex:
      raise badRequestError(
        "Failed to retrieve backup items. Raw error: \n" & ex.msg)
    items.add %*{
      "modified": pbModTime(attrs.modTime),
      "key": key,
      "size": int(attrs.size),
    }
  e.json(200, items)

proc backupCreate(e: RequestEvent) =
  if e.app.isActiveBackup():
    raise badRequestError(
      "Try again later - another backup/restore process has already been started")

  var name = ""
  try:
    let data = e.body
    if data.hasKey("name"):
      let n = data["name"]
      if n.isNil or n.kind notin {JString, JNull}:
        raise badRequestError("An error occurred while loading the submitted data.")
      if n.kind == JString:
        name = n.str
  except ApiError as ex:
    raise badRequestError("An error occurred while loading the submitted data.",
      ex.data)

  # form validation (Length(1,150) + Match(backupNameRegex) + unique name)
  var nameErrs: JsonNode = nil
  if name.len > 0:
    if name.len > 150:
      nameErrs = %*{"code": "validation_length_out_of_range",
        "message": "The length must be between 1 and 150.",
        "params": {"max": 150, "min": 1}}
    elif not isValidBackupName(name):
      nameErrs = %*{"code": "validation_match_invalid",
        "message": "Must be in a valid format."}
    else:
      var exists = false
      try:
        let fsys = e.app.newBackupsFilesystem()
        exists = fsys.exists(name)
      except CatchableError:
        exists = false
      if exists:
        nameErrs = %*{"code": "validation_backup_name_exists",
          "message": "The backup file name is invalid or already exists."}
  if not nameErrs.isNil:
    raise badRequestError("An error occurred while validating the submitted data.",
      %*{"name": nameErrs})

  try:
    e.app.createBackup(name)
  except CatchableError as ex:
    raise badRequestError("Failed to create backup.")

  e.noContent(204)

proc backupUpload(e: RequestEvent) =
  let files = e.filesFor("file")
  if files.len == 0:
    raise badRequestError("An error occurred while validating the submitted data.",
      %*{"file": {"code": "validation_required", "message": "Cannot be blank."}})

  let f = files[0]
  # content sniffing only (like PocketBase's uploaded file validator):
  # the client-declared multipart content type and the file extension are
  # not trusted, otherwise "not a zip" payloads named *.zip would pass
  let detected = detectMime(f.content, "")
  if detected != "application/zip":
    raise badRequestError("An error occurred while validating the submitted data.",
      %*{"file": {"code": "validation_invalid_mime_type",
        "message": "\"" & f.filename &
          "\" mime type must be one of: application/zip."}})

  var fsys: FileSystem
  try:
    fsys = e.app.newBackupsFilesystem()
  except CatchableError:
    raise badRequestError("Failed to upload backup.")

  var exists = false
  try:
    exists = fsys.exists(f.filename)
  except CatchableError:
    exists = false
  if exists:
    raise badRequestError("An error occurred while validating the submitted data.",
      %*{"file": {"code": "validation_backup_name_exists",
        "message": "Backup file with the specified name already exists."}})

  try:
    fsys.upload(f.content, f.filename)
  except CatchableError:
    raise badRequestError("Failed to upload backup.")

  e.noContent(204)

proc backupDownload(e: RequestEvent) =
  let fileToken = e.queryParam("token")
  var allowed = false
  if fileToken.len > 0:
    let authRecord = findRecordByToken(e.app, fileToken, TokenTypeFile)
    allowed = not authRecord.isNil and authRecord.isSuperuser
  if not allowed:
    raise forbiddenError("Insufficient permissions to access the resource.")

  var superuserIPs: seq[string] = @[]
  if not e.app.settings.isNil and e.app.settings.kind == JObject:
    let arr = e.app.settings.getOrDefault("superuserIPs")
    if not arr.isNil and arr.kind == JArray:
      for item in arr:
        if not item.isNil and item.kind == JString:
          superuserIPs.add item.str
  if superuserIPs.len > 0 and not isIPInList(superuserIPs, realIp(e)):
    raise forbiddenError("Insufficient permissions to access the resource.")

  var fsys: FileSystem
  try:
    fsys = e.app.newBackupsFilesystem()
  except CatchableError:
    raise internalError("Failed to load backups filesystem.")

  let key = e.pathParam("key")
  if key.len == 0 or not fsys.exists(key):
    raise notFoundError()

  let content =
    try: fsys.read(key)
    except CatchableError: raise internalError("Failed to load backups filesystem.")

  let basename = extractFilename(key.replace('\\', '/'))
  e.blob(200, detectMime(content, basename), content)
  e.response.headers["Content-Disposition"] = "attachment; filename=\"" & basename & "\""
  e.response.headers["Cache-Control"] = "max-age=2592000, stale-while-revalidate=86400"

proc backupDelete(e: RequestEvent) =
  let key = e.pathParam("key")
  if key.len > 0 and e.app.store.hasKey(ActiveBackupStoreKey) and
      e.app.store[ActiveBackupStoreKey].getStr("") == key:
    raise badRequestError(
      "The backup is currently being used and cannot be deleted.")

  var fsys: FileSystem
  try:
    fsys = e.app.newBackupsFilesystem()
  except CatchableError as ex:
    raise badRequestError(
      "Invalid or already deleted backup file. Raw error: \n" & ex.msg)

  let localPath = if key.len > 0: fsys.localPath(key) else: ""
  if key.len == 0 or (localPath.len > 0 and not fsys.exists(key)):
    let path = e.app.backupsDir() / key
    raise badRequestError(
      "Invalid or already deleted backup file. Raw error: \n[key: " & key &
      "] file not found: " & path)
  try:
    fsys.delete(key)
  except CatchableError as ex:
    raise badRequestError(
      "Invalid or already deleted backup file. Raw error: \n" & ex.msg)
  e.noContent(204)

proc backupRestore(e: RequestEvent) =
  if e.app.isActiveBackup():
    raise badRequestError(
      "Try again later - another backup/restore process has already been started.")

  let key = e.pathParam("key")
  var exists = false
  if key.len > 0:
    try:
      let fsys = e.app.newBackupsFilesystem()
      exists = fsys.exists(key)
    except CatchableError:
      exists = false
  if not exists:
    raise badRequestError("Missing or invalid backup file.")

  # the response is composed before the actual restore so that it can be
  # delivered even though the app is terminated right after the swap
  # (PocketBase sleeps 1s in a goroutine for the same effect)
  e.noContent(204)

  try:
    e.app.restoreBackup(key)
  except CatchableError as ex:
    # PocketBase only logs restore failures; the client already got its 204
    try:
      stderr.writeLine("[coronet] failed to restore backup \"", key,
        "\": ", ex.msg)
    except CatchableError:
      discard

# ---------------------------------------------------------------------------
# Routes
# ---------------------------------------------------------------------------

proc bindBackupsApi*(app: App, api: RouterGroup[RequestEvent]) =
  ## Registers the backups API routes on the "/api" router group.
  let sub = api.group("/backups")
  discard sub.get("", backupsList).bindMw(requireSuperuserAuth())
  discard sub.post("", backupCreate).bindMw(requireSuperuserAuth())
  discard sub.post("/upload", backupUpload).bindMw(requireSuperuserAuth())
    .unbindMw(DefaultBodyLimitMiddlewareId) # BodyLimit(0) in PocketBase
  discard sub.get("/{key}", backupDownload)
  discard sub.delete("/{key}", backupDelete).bindMw(requireSuperuserAuth())
  discard sub.post("/{key}/restore", backupRestore).bindMw(requireSuperuserAuth())
