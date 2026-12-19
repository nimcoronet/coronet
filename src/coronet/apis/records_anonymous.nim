## Anonymous (guest) auth — a Coronet extension, **not** part of PocketBase.
##
## Lets an app give clients a full auth record with a single call:
##
## * `POST /api/collections/{collection}/auth-anonymous` creates a record
##   (`anonymous = true`, empty email, random password) and answers with the
##   standard `{token, record}` auth response (same shape as `auth-with-password`).
## * `POST /api/collections/{collection}/upgrade-anonymous` (auth as that
##   record) upgrades it to a real email/password account keeping its id/data.
##
## The feature is opt-in per auth collection. The config lives on the `App`
## (`app.anonymousAuth`), **not** in the collection JSON (that is PocketBase's
## format which the SDKs and imports read):
##
## * library: `app.enableAnonymousAuth("users", retentionDays = 30)`;
## * CLI: `coronet serve --anonymousAuth=users:7,guests:0` (`:days` optional,
##   `0` disables the retention cleanup for that collection).
##
## On bootstrap (after migrations, through an `onBootstrap` handler that runs
## after the regular bootstrap work) each enabled collection must exist and be
## a non-system auth collection without MFA, or startup fails with a clear
## error. A regular `anonymous` bool field is added when missing and a
## required `email` field is made optional, because anonymous records have no
## email (the unique email index is partial — `WHERE email != ''` — so many
## empty emails are allowed; this is verified).
##
## Identity keeping: an anonymous record stays usable only by refreshing its
## token before it expires. `auth-refresh` of an anonymous record counts as
## activity: when `updated` is older than 24 h the save bumps it (through
## `saveRecord`, so hooks run; the email/password are unchanged so `tokenKey`
## is NOT rotated). The `__coronetAnonymousCleanup__` cron job (hourly)
## deletes anonymous records whose `updated` is older than the per-collection
## retention days, at most 500 per run, through `deleteRecord` so cascades,
## files and hooks run.
##
## Clients can never set `anonymous` themselves: create/update requests on
## enabled collections that carry an `anonymous` body key from a
## non-superuser are rejected with a per-field `validation_forbidden` error.
## `@request.auth.anonymous` works in API rules like any other auth field.

import std/[json, strutils, tables, times, unicode]
import ../core/[types, request, records, collections, collections_db, fields, logs]
import ../tools/[security, datetime, dbindex, cron]
import ./helpers
import ./records_auth

const
  FieldNameAnonymous* = "anonymous"
    ## Name of the regular (non-system) bool field that marks anonymous records.

  PasswordConfirmField = "passwordConfirm"
  DefaultPasswordMax = 71   # same as the password field fallback in core/fields

  AnonymousAuthBootstrapHookId = "__coronetAnonymousAuthBootstrap__"
  AnonymousAuthCronJobId* = "__coronetAnonymousCleanup__"
  AnonymousGuardCreateHookId = "__coronetAnonymousGuardCreate__"
  AnonymousGuardUpdateHookId = "__coronetAnonymousGuardUpdate__"
  AnonymousRefreshActivityHookId = "__coronetAnonymousRefreshActivity__"

  AnonymousMethod* = "anonymous"
    ## `authMethod` label used for the anonymous auth response.

  DefaultAnonymousRetentionDays* = 30
  AnonymousActivityMaxAgeSecs* = 24 * 60 * 60
    ## `auth-refresh` bumps `updated` when it is older than this.

  AnonymousCleanupBatchSize = 500
    ## Max records deleted per cron run per collection.

  AnonymousDisabledMessage* =
    "The collection is not configured to allow anonymous authentication."
  AnonymousForbiddenFieldMessage* =
    "The \"anonymous\" field cannot be set."

# ---------------------------------------------------------------------------
# Small helpers (same shapes as the private ones in records_auth.nim)

proc jstr(node: JsonNode, key: string, default = ""): string =
  if node.isNil or node.kind != JObject: return default
  let v = node.getOrDefault(key)
  if v.isNil or v.kind == JNull: return default
  case v.kind
  of JString: v.str
  of JInt: $v.getBiggestInt()
  of JFloat: $v.getFloat()
  of JBool: (if v.bval: "true" else: "false")
  else: default

proc requestBody(e: RequestEvent,
                loadMsg = "An error occurred while loading the submitted data."): JsonNode =
  try:
    result = e.body
  except CatchableError:
    raise badRequestError(loadMsg, newJObject())
  if result.isNil or result.kind != JObject:
    result = newJObject()

proc addFieldErr(errs: JsonNode, field, code, message: string) =
  errs[field] = fieldError(code, message)

# ---------------------------------------------------------------------------
# Config access

proc anonymousAuthEnabled*(app: App, c: Collection): bool =
  ## True when anonymous auth is enabled for `c` (config keyed by collection
  ## name or id).
  if app.isNil or c.isNil or app.anonymousAuth.len == 0: return false
  if app.anonymousAuth.hasKey(c.name): return true
  c.id.len > 0 and app.anonymousAuth.hasKey(c.id)

proc anonymousRetentionDays*(app: App, c: Collection): int =
  ## Retention days configured for `c` (0 = cleanup disabled).
  if app.isNil or c.isNil: return 0
  if app.anonymousAuth.hasKey(c.name): return app.anonymousAuth[c.name]
  if c.id.len > 0 and app.anonymousAuth.hasKey(c.id): return app.anonymousAuth[c.id]
  0

proc parseAnonymousAuthSpec*(value: string): seq[tuple[collection: string,
                                                     retentionDays: int]] =
  ## Parses the `--anonymousAuth` CLI value: comma-separated `<collection>`
  ## or `<collection>:<days>` entries. Raises `ValueError` on invalid input.
  result = @[]
  for rawEntry in value.split(','):
    let entry = rawEntry.strip()
    if entry.len == 0: continue
    let parts = entry.split(':')
    if parts.len > 2:
      raise newException(ValueError,
        "invalid entry \"" & entry & "\" (expected <collection>[:<days>])")
    let name = parts[0].strip()
    if name.len == 0:
      raise newException(ValueError,
        "invalid entry \"" & entry & "\" (empty collection name)")
    var days = DefaultAnonymousRetentionDays
    if parts.len == 2:
      let raw = parts[1].strip()
      try:
        days = parseInt(raw)
      except ValueError:
        raise newException(ValueError,
          "invalid retention days \"" & raw & "\" for collection \"" & name & "\"")
      if days < 0:
        raise newException(ValueError,
          "invalid retention days \"" & raw & "\" for collection \"" &
          name & "\" (must be >= 0)")
    result.add((name, days))

# ---------------------------------------------------------------------------
# Cleanup cron

proc runAnonymousCleanup*(a: App) =
  ## Deletes anonymous records whose `updated` is older than the configured
  ## retention days, through `deleteRecord` (cascades, files, hooks), at most
  ## `AnonymousCleanupBatchSize` per collection per run. Also called by the
  ## closed-tenant maintenance loop.
  if a.isNil or a.db.isNil: return
  for key, days in a.anonymousAuth.pairs:
    if days <= 0: continue
    let c = findCollection(a, key)
    if c.isNil or not c.isAuth(): continue
    if c.getField(FieldNameAnonymous).isNil: continue
    if c.getField(FieldNameUpdated).isNil: continue
    let cutoff = $datetime.fromUnix(getTime().toUnix - int64(days) * 86400'i64)
    let rows = a.db.query(
      "SELECT " & quoteIdent(FieldNameId) & " FROM " & quoteIdent(c.name) &
      " WHERE " & quoteIdent(FieldNameAnonymous) & " = 1 AND " &
      quoteIdent(FieldNameUpdated) & " < ? LIMIT " & $AnonymousCleanupBatchSize,
      dbValue(cutoff))
    var deleted = 0
    for row in rows:
      let rec = findRecordById(a, c.id, row.vals[0].getStr)
      if rec.isNil: continue
      try:
        deleteRecord(a, rec)
        inc deleted
      except CatchableError as ex:
        a.logWarn("anonymous auth cleanup: failed to delete record",
          %*{"collection": c.name, "id": rec.id, "error": ex.msg})
    if deleted > 0:
      a.logInfo("anonymous auth cleanup: deleted stale anonymous records",
        %*{"collection": c.name, "count": deleted})

# ---------------------------------------------------------------------------
# Bootstrap setup (validates config, fixes up the collection, registers cron)

proc setupAnonymousAuth(app: App) =
  ## Runs after bootstrap (and immediately when the app is already
  ## bootstrapped): validates every enabled collection, ensures the
  ## `anonymous` field and an optional email, and registers the cleanup cron.
  if app.isNil or app.db.isNil: return
  for key, days in app.anonymousAuth.pairs:
    let c = findCollection(app, key)
    if c.isNil:
      raise newException(ValueError,
        "anonymous auth: collection \"" & key & "\" does not exist")
    if not c.isAuth():
      raise newException(ValueError,
        "anonymous auth: collection \"" & key & "\" is not an auth collection")
    if c.system or c.isSuperusers():
      raise newException(ValueError,
        "anonymous auth is not allowed on the system collection \"" & c.name & "\"")
    if mfaEnabled(c):
      raise newException(ValueError,
        "anonymous auth cannot be enabled on collection \"" & c.name &
        "\" because MFA is enabled (an anonymous user could never complete the MFA challenge)")

    var changed = false
    let fld = c.getField(FieldNameAnonymous)
    if fld.isNil:
      c.addField(BoolField(name: FieldNameAnonymous))
      app.logInfo("anonymous auth: added the \"anonymous\" bool field to collection \"" &
        c.name & "\"", %*{"collection": c.name})
      changed = true
    elif not (fld of BoolField):
      raise newException(ValueError,
        "anonymous auth: collection \"" & c.name & "\" already has a \"" &
        FieldNameAnonymous & "\" field that is not a bool field")

    # The unique email index must allow many empty emails (partial index).
    let (emailIdx, emailIdxFound) = findSingleColumnUniqueIndex(c.indexes, FieldNameEmail)
    if emailIdxFound and emailIdx.where.len == 0:
      raise newException(ValueError,
        "anonymous auth: the unique index on the email field of collection \"" &
        c.name & "\" must allow empty emails (use a partial index, e.g. WHERE `" &
        FieldNameEmail & "` != '')")

    let emailFld = c.getField(FieldNameEmail)
    if not emailFld.isNil and emailFld of EmailField and EmailField(emailFld).required:
      EmailField(emailFld).required = false
      app.logWarn("anonymous auth: the \"email\" field of collection \"" & c.name &
        "\" was required and is now optional (anonymous records have no email)",
        %*{"collection": c.name})
      changed = true

    if days > 0 and c.getField(FieldNameUpdated).isNil:
      raise newException(ValueError,
        "anonymous auth: collection \"" & c.name & "\" has no \"" &
        FieldNameUpdated & "\" field, which the retention cleanup requires")

    if changed:
      saveCollection(app, c)

  if not app.cron.isNil:
    let a = app
    app.cron.add(AnonymousAuthCronJobId, "0 * * * *", proc () = runAnonymousCleanup(a))

proc enableAnonymousAuth*(app: App, collection: string,
                          retentionDays = DefaultAnonymousRetentionDays) =
  ## Enables the anonymous auth endpoints for `collection` (auth collection
  ## name or id). `retentionDays` controls the hourly cleanup of never
  ## upgraded anonymous records; `0` disables it. The collection is validated
  ## on bootstrap (or immediately when the app is already bootstrapped) and
  ## startup fails with a clear error when it is missing, not an auth
  ## collection, a system collection, or MFA-enabled.
  if app.isNil:
    raise newException(ValueError, "anonymous auth requires an App")
  let name = collection.strip()
  if name.len == 0:
    raise newException(ValueError,
      "anonymous auth requires a non-empty collection name or id")
  if retentionDays < 0:
    raise newException(ValueError,
      "anonymous auth retentionDays must be >= 0 (got " & $retentionDays & ")")
  app.anonymousAuth[name] = retentionDays
  # Runs after the regular bootstrap work (priority 1_000_000, e.next() first).
  discard app.onBootstrap.bind(HookHandler[BootstrapEvent](
    id: AnonymousAuthBootstrapHookId,
    priority: 1_000_000,
    fn: proc (e: BootstrapEvent) =
      e.next()
      setupAnonymousAuth(e.app)))
  if app.bootstrapped:
    setupAnonymousAuth(app)

# ---------------------------------------------------------------------------
# Request guards (clients must never set `anonymous` themselves)

proc rejectClientAnonymousField(e: RecordRequestEvent) =
  ## 400 `validation_forbidden` when a non-superuser request body contains
  ## the `anonymous` field on an enabled collection. Superusers may set it.
  if not anonymousAuthEnabled(e.app, e.collection):
    e.next()
    return
  if e.isSuperuserAuth():
    e.next()
    return
  var body: JsonNode = nil
  try:
    body = e.body
  except CatchableError:
    body = nil
  if body.isNil or body.kind != JObject or not body.hasKey(FieldNameAnonymous):
    e.next()
    return
  var errs = newJObject()
  addFieldErr(errs, FieldNameAnonymous, "validation_forbidden",
    AnonymousForbiddenFieldMessage)
  raise badRequestError("An error occurred while validating the submitted data.", errs)

proc bumpAnonymousActivity(e: RecordAuthFlowRequestEvent) =
  ## `auth-refresh` of an anonymous record counts as activity: when the
  ## record's `updated` is older than 24 h it is bumped through `saveRecord`
  ## (autodate fires the update hooks; email/password are unchanged so the
  ## `tokenKey` is NOT rotated).
  let rec = e.record
  if rec.isNil or rec.collection.isNil:
    e.next()
    return
  if not anonymousAuthEnabled(e.app, rec.collection):
    e.next()
    return
  if rec.collection.getField(FieldNameAnonymous).isNil or
     not rec.getBool(FieldNameAnonymous):
    e.next()
    return
  if rec.collection.getField(FieldNameUpdated).isNil:
    e.next()
    return
  let updated = parsePbDate(rec.getString(FieldNameUpdated))
  if updated.isSet and updated.t > (getTime() - AnonymousActivityMaxAgeSecs.seconds):
    e.next()
    return
  try:
    saveRecord(e.app, rec)
  except CatchableError as ex:
    e.app.logWarn("anonymous auth: failed to record auth-refresh activity",
      %*{"collection": rec.collection.name, "id": rec.id, "error": ex.msg})
  e.next()

proc bindAnonymousRequestHooks(app: App) =
  ## Idempotent binding of the create/update guard and the auth-refresh
  ## activity tracker (fixed handler ids).
  discard app.onRecordCreateRequest.bind(HookHandler[RecordRequestEvent](
    id: AnonymousGuardCreateHookId,
    priority: 0,
    fn: proc (e: RecordRequestEvent) = rejectClientAnonymousField(e)))
  discard app.onRecordUpdateRequest.bind(HookHandler[RecordRequestEvent](
    id: AnonymousGuardUpdateHookId,
    priority: 0,
    fn: proc (e: RecordRequestEvent) = rejectClientAnonymousField(e)))
  discard app.onRecordAuthRefreshRequest.bind(HookHandler[RecordAuthFlowRequestEvent](
    id: AnonymousRefreshActivityHookId,
    priority: 0,
    fn: proc (e: RecordAuthFlowRequestEvent) = bumpAnonymousActivity(e)))

# ---------------------------------------------------------------------------
# Handlers

proc recordAuthAnonymous(e: RequestEvent) =
  let collection = findAuthCollection(e)
  if not anonymousAuthEnabled(e.app, collection) or collection.isSuperusers():
    raise forbiddenError(AnonymousDisabledMessage, newJObject())
  if collection.getField(FieldNameAnonymous).isNil:
    e.app.logError("anonymous auth: the \"" & FieldNameAnonymous &
      "\" field is missing on collection \"" & collection.name & "\"",
      %*{"collection": collection.name})
    raise internalError(AnonymousDisabledMessage, newJObject())

  let rec = newRecord(collection)
  rec.set(FieldNameAnonymous, newJBool(true))
  # email stays empty and verified stays false (zero values); the random
  # password is never communicated to the client.
  rec.setPassword(randomString(30))
  saveRecord(e.app, rec)

  # authMethod "anonymous": the new-device auth alert no-ops on the empty
  # email, and MFA is refused at startup (checkMFA would never complete).
  recordAuthResponse(e, rec, AnonymousMethod, nil)

proc recordUpgradeAnonymous(e: RequestEvent) =
  let collection = findAuthCollection(e)
  if not anonymousAuthEnabled(e.app, collection) or collection.isSuperusers():
    raise forbiddenError(AnonymousDisabledMessage, newJObject())
  let rec = e.auth
  if rec.isNil:
    raise unauthorizedError()
  if rec.isSuperuser():
    raise forbiddenError("Superusers are not allowed to upgrade anonymous records.",
                         newJObject())
  if collection.getField(FieldNameAnonymous).isNil or
     not rec.getBool(FieldNameAnonymous):
    raise forbiddenError("Only anonymous records can be upgraded.", newJObject())

  let body = requestBody(e)
  let email = jstr(body, "email").strip()
  let password = jstr(body, "password")
  let passwordConfirm = jstr(body, "passwordConfirm")

  var errs = newJObject()
  # email: required, valid format (+ the field's domain options), unique
  rec.set(FieldNameEmail, newJString(email))
  if email.len == 0:
    addFieldErr(errs, FieldNameEmail, "validation_required", "Cannot be blank.")
  else:
    let emailFld = collection.getField(FieldNameEmail)
    var emailErr: JsonNode = nil
    if not emailFld.isNil and emailFld of EmailField:
      emailErr = EmailField(emailFld).validateValue(e.app, rec)
    if not emailErr.isNil and emailErr.kind == JObject:
      errs[FieldNameEmail] = emailErr
    else:
      let existing = findRecordByEmailRaw(e.app, collection, email)
      if not existing.isNil and existing.id != rec.id:
        addFieldErr(errs, FieldNameEmail, "validation_not_unique",
          "Value must be unique")
  # password: required, min/max from the collection's password field options
  if password.len == 0:
    addFieldErr(errs, FieldNamePassword, "validation_required", "Cannot be blank.")
  else:
    let pf = collection.getField(FieldNamePassword)
    if pf of PasswordField:
      let f = PasswordField(pf)
      let length = runeLen(password)
      if f.min > 0 and length < f.min:
        addFieldErr(errs, FieldNamePassword, "validation_min_text_constraint",
          "Must be at least " & $f.min & " character(s).")
      let maxLength = if f.max > 0: f.max else: DefaultPasswordMax
      if length > maxLength:
        addFieldErr(errs, FieldNamePassword, "validation_max_text_constraint",
          "Must be less than " & $maxLength & " character(s).")
  # passwordConfirm: required and must match
  if passwordConfirm.len == 0:
    addFieldErr(errs, PasswordConfirmField, "validation_required", "Cannot be blank.")
  elif passwordConfirm != password:
    addFieldErr(errs, PasswordConfirmField, "validation_values_mismatch",
      "Values don't match.")
  if errs.len > 0:
    raise newValidationError(errs)

  rec.setPassword(password)
  rec.set(FieldNameAnonymous, newJBool(false))
  # `verified` is left untouched (anonymous records are created unverified).
  # The password/email change rotates `tokenKey`, so the old anonymous token
  # stops working; a fresh token is issued with the response.
  saveRecord(e.app, rec)

  recordAuthResponse(e, rec, MFAMethodPassword, nil)

# ---------------------------------------------------------------------------
# Route registration

proc bindRecordAnonymousApi*(app: App, api: RouterGroup[RequestEvent]) =
  ## Registers the anonymous auth routes on the `/api` group (idempotent
  ## per app). Collections without the feature enabled answer like a
  ## disabled auth method (403) / require same-collection auth.
  bindAnonymousRequestHooks(app)

  let sub = api.group("/collections/{collection}")

  discard sub.post("/auth-anonymous", recordAuthAnonymous).bindMw(
    collectionRateLimitMw(@["authAnonymous", "auth"],
      "/collections/{collection}/auth-anonymous"))

  discard sub.post("/upgrade-anonymous", recordUpgradeAnonymous).bindMw(
    collectionRateLimitMw(@["upgradeAnonymous"],
      "/collections/{collection}/upgrade-anonymous")).bindMw(
    requireSameCollectionContextAuthMw())
