## System + user migrations (PocketBase compatible `_migrations` bookkeeping).

import std/[json, options, algorithm, times]
import types, fields, collections, collections_db, logs

type
  Migration* = object
    file*: string
    up*: proc (app: App) {.closure.}
    down*: proc (app: App) {.closure.}

var userMigrations {.threadvar.}: seq[Migration]

proc registerMigration*(file: string, up: proc (app: App), down: proc (app: App) = nil) =
  ## Registers a user migration; applied by runMigrations in file name order.
  userMigrations.add Migration(file: file, up: up, down: down)

proc registeredMigrations*(): seq[Migration] =
  result = userMigrations
  result.sort(proc (a, b: Migration): int = cmp(a.file, b.file))

const
  ParamsTableDDL = """
CREATE TABLE IF NOT EXISTS `_params` (
  `id`      TEXT PRIMARY KEY DEFAULT ('r'||lower(hex(randomblob(7)))) NOT NULL,
  `value`   JSON DEFAULT NULL,
  `created` TEXT DEFAULT (strftime('%Y-%m-%d %H:%M:%fZ')) NOT NULL,
  `updated` TEXT DEFAULT (strftime('%Y-%m-%d %H:%M:%fZ')) NOT NULL
);
"""
  MigrationsTableDDL = "CREATE TABLE IF NOT EXISTS `_migrations` (file VARCHAR(255) PRIMARY KEY NOT NULL, applied INTEGER NOT NULL)"
  InitMigrationFile = "1640988000_init.go"
  AuxInitMigrationFile = "1640988000_aux_init.go"
  OwnerRule = "@request.auth.id != '' && recordRef = @request.auth.id && collectionRef = @request.auth.collectionId"

proc isApplied(db: DbConn, file: string): bool =
  db.scalar("SELECT COUNT(*) FROM `_migrations` WHERE file = ?", dbValue(file)).getInt > 0

proc markApplied(db: DbConn, file: string) =
  discard db.exec("INSERT OR REPLACE INTO `_migrations` (file, applied) VALUES (?, ?)",
                  dbValue(file), dbValue(getTime().toUnix * 1_000_000))

proc sysText(name: string, required = true, hidden = false): TextField =
  TextField(name: name, system: true, required: required, hidden: hidden)

proc sysAutodates(c: Collection, system = true) =
  c.addField AutodateField(name: "created", system: system, onCreate: true)
  c.addField AutodateField(name: "updated", system: system, onCreate: true, onUpdate: true)

proc ownerCollection(name: string, extra: seq[Field], indexes: seq[string],
                     deleteOwner: bool): Collection =
  result = newCollection(CollectionTypeBase, name)
  result.system = true
  result.listRule = some(OwnerRule)
  result.viewRule = some(OwnerRule)
  if deleteOwner: result.deleteRule = some(OwnerRule)
  result.addField sysText("collectionRef")
  result.addField sysText("recordRef")
  for f in extra: result.addField f
  sysAutodates(result)
  result.indexes = indexes

proc createSystemCollections(app: App) =
  # _mfas
  app.saveCollection ownerCollection(CollectionNameMFAs, @[Field(sysText("method"))],
    @["CREATE INDEX `idx_mfas_collectionRef_recordRef` ON `_mfas` (collectionRef, recordRef)"], false)
  # _otps
  app.saveCollection ownerCollection(CollectionNameOTPs,
    @[Field(PasswordField(name: "password", system: true, hidden: true, required: true, cost: 8)),
      Field(sysText("sentTo", required = false, hidden = true))],
    @["CREATE INDEX `idx_otps_collectionRef_recordRef` ON `_otps` (collectionRef, recordRef)"], false)
  # _authOrigins
  app.saveCollection ownerCollection(CollectionNameAuthOrigins, @[Field(sysText("fingerprint"))],
    @["CREATE UNIQUE INDEX `idx_authOrigins_unique_pairs` ON `_authOrigins` (collectionRef, recordRef, fingerprint)"], true)
  # _externalAuths
  app.saveCollection ownerCollection(CollectionNameExternalAuths,
    @[Field(sysText("provider")), Field(sysText("providerId"))],
    @["CREATE UNIQUE INDEX `idx_externalAuths_record_provider` ON `_externalAuths` (collectionRef, recordRef, provider)",
      "CREATE UNIQUE INDEX `idx_externalAuths_collection_provider` ON `_externalAuths` (collectionRef, provider, providerId)"], true)

  # _superusers
  let su = newCollection(CollectionTypeAuth, CollectionNameSuperusers)
  su.system = true
  su.authRule = some("")
  su.authOptions["authToken"]["duration"] = %86400
  su.authOptions["oauth2"]["enabled"] = %false
  su.authOptions["oauth2"]["providers"] = newJArray()
  for f in su.fields: f.system = true
  sysAutodates(su)
  app.saveCollection su

  # users
  let users = newCollection(CollectionTypeAuth, "users", "_pb_users_auth_")
  let ownerOnly = "id = @request.auth.id"
  users.listRule = some(ownerOnly)
  users.viewRule = some(ownerOnly)
  users.createRule = some("")
  users.updateRule = some(ownerOnly)
  users.deleteRule = some(ownerOnly)
  users.addField TextField(name: "name", max: 255)
  users.addField FileField(name: "avatar", maxSelect: 1,
    mimeTypes: @["image/jpeg", "image/png", "image/svg+xml", "image/gif", "image/webp"])
  sysAutodates(users, system = false)
  users.authOptions["oauth2"]["mappedFields"]["name"] = %"name"
  users.authOptions["oauth2"]["mappedFields"]["avatarURL"] = %"avatar"
  app.saveCollection users

proc runSystemMigrations*(app: App) =
  ## Creates the system tables and collections on a fresh database (idempotent).
  createLogsTable(app.auxDb)
  app.auxDb.execScript(MigrationsTableDDL)
  if not app.auxDb.isApplied(AuxInitMigrationFile):
    app.auxDb.markApplied(AuxInitMigrationFile)

  app.db.execScript(MigrationsTableDDL)
  if app.db.isApplied(InitMigrationFile):
    return
  app.db.transaction(proc () =
    createCollectionsTable(app.db)
    app.db.execScript(ParamsTableDDL)
    app.reloadCollections()
    createSystemCollections(app)
    app.db.markApplied(InitMigrationFile))

proc runMigrations*(app: App): seq[string] =
  ## Applies pending registered user migrations (in file order). Returns applied files.
  for mm in registeredMigrations():
    let m = mm
    if app.db.isApplied(m.file): continue
    app.db.transaction(proc () =
      if m.up != nil: m.up(app)
      app.db.markApplied(m.file))
    result.add m.file

proc revertMigrations*(app: App, count = 1): seq[string] =
  ## Reverts the last `count` applied user migrations (that have a down proc).
  var applied: seq[Migration]
  for m in registeredMigrations():
    if app.db.isApplied(m.file): applied.add m
  applied.reverse()
  for i in 0 ..< min(count, applied.len):
    let m = applied[i]
    app.db.transaction(proc () =
      if m.down != nil: m.down(app)
      discard app.db.exec("DELETE FROM `_migrations` WHERE file = ?", dbValue(m.file)))
    result.add m.file
