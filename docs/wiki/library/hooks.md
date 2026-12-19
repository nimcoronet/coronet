# Hooks reference
Source: `src/coronet/core/types.nim`, `src/coronet/core/app.nim`, `src/coronet/tools/hook.nim`, `src/coronet/core/records.nim`, `src/coronet/core/collections_db.nim`, `src/coronet/core/mails.nim`, `src/coronet/core/settings.nim`, `src/coronet/apis/base.nim`, `src/coronet/apis/records_crud.nim`, `src/coronet/apis/records_auth.nim`, `src/coronet/apis/realtime.nim`, `src/coronet/apis/collections.nim`, `src/coronet/apis/settings.nim`, `src/coronet/apis/files.nim`, `src/coronet/apis/backups.nim`, `src/coronet/apis/batch.nim`, `src/coronet/dsl.nim`

Every extension point that runs user code in Coronet is a `Hook[T]` on `App` (plus
the generic hook implementation in `coronet/tools/hook.nim`, used by the `Hook` API
itself). Hooks are synchronous closures and follow PocketBase's chain model: each
handler receives the event and must call `e.next()` to run the next handler and,
finally, the built-in action for that hook.

JavaScript hooks (`pb_hooks/*.pb.js`) are also supported through the opt-in
`coronet/jsvm` module (enabled by default in the `coronet` binary): they bind to
the same `App` hooks, events and router documented on this page. See
[JavaScript hooks (pb_hooks)](js-hooks.md) for the JS API, how to enable it and the
differences from PocketBase's goja VM.


## Hook mechanics

```nim
type
  HookEvent* = ref object of RootObj
    nextFn*: proc () {.closure.}

  HookHandler*[T] = object
    id*: string
    priority*: int
    fn*: proc (e: T) {.closure.}

  Hook*[T] = ref object
    # handlers: seq[HookHandler[T]], idCounter: int

  TaggedHook*[T] = object
    baseHook: Hook[T]
    tagList: seq[string]
```

| Proc | Signature | Behaviour |
|---|---|---|
| `newHook` | `proc newHook*[T](): Hook[T]` | Creates an empty hook |
| `bind` | `proc bind*[T](h: Hook[T], handler: HookHandler[T]): string {.discardable.}` | Registers a handler. If `handler.id` is non-empty and already exists, replaces it in place; if empty/absent, appends. Returns the handler id. Ids are generated as `h1`, `h2`, ... when empty |
| `bindFn` | `proc bindFn*[T](h: Hook[T], fn: proc (e: T)): string {.discardable.}` | Registers an anonymous handler with priority 0 |
| `unbind` | `proc unbind*[T](h: Hook[T], ids: varargs[string])` | Removes the first handler matching each id |
| `unbindAll` | `proc unbindAll*[T](h: Hook[T])` | Removes all handlers |
| `len` | `proc len*[T](h: Hook[T]): int` | Number of registered handlers |
| `trigger` | `proc trigger*[T: HookEvent](h: Hook[T], e: T, final: proc (e: T) = nil)` | Runs handlers in order and then `final`, using `e.next()` continuations. `e.nextFn` is restored in a `finally`, so nested triggers on the same event work. Exceptions propagate |
| `next` | `proc next*(e: HookEvent)` | Calls the next handler/final callback; no-op at the end |
| `tagged` | `proc tagged*[T](h: Hook[T], tags: varargs[string]): TaggedHook[T]` | Creates a filtered view over `h` |
| `bind` (tagged) | `proc bind*[T](h: TaggedHook[T], handler: HookHandler[T]): string {.discardable.}` | Wraps the handler; if the event's tags do not intersect the view's tags, automatically calls `e.next()` |
| `bindFn` (tagged) | `proc bindFn*[T](h: TaggedHook[T], fn: proc (e: T)): string {.discardable.}` | Anonymous version of tagged `bind` |

Rules:

- Handlers are sorted by ascending `priority` (lower runs first); insertion sort keeps
  registration order for equal priorities.
- If a handler returns without calling `e.next()`, the remaining handlers and the
  hook's `final` action do not run. The `trigger` call itself returns normally unless
  the handler raised an exception.
- Raising an exception from a handler aborts the chain and propagates out of
  `trigger`. API handlers let the server convert it (`ApiError` → its status,
  `ValidationError` → 400, anything else → 500).
- A handler may mutate the event or its fields before calling `e.next()`; later
  handlers and the final action see the mutation.
- `TaggedHook` matching uses `tags(e)`: for tagged event types it returns
  `@[collection.id, collection.name]` (or `@[]` when the collection/record is missing).
  A tagged view with no tags matches every event. `bindFn`/`bind` on a tagged view adds
  the same wrapper to the underlying hook.
- The event types with a `tags` overload are: `ModelEvent` (also covering
  `ModelErrorEvent`; record models use the record collection id/name, collection
  models use `@["_collections"]`), `RecordEvent` (also covering
  `RecordErrorEvent`), `RecordEnrichEvent`, `CollectionEvent` (and `CollectionErrorEvent`),
  `MailerRecordEvent`, `RecordRequestEvent`, `RecordsListRequestEvent`,
  `RecordAuthRequestEvent`, `RecordAuthFlowRequestEvent`, `FileTokenRequestEvent`,
  `FileDownloadRequestEvent`. Other events have no collection tagging.

## Event types and fields

All event objects inherit `HookEvent` (`nextFn`). Derived events add fields:

| Event type | Base | Fields |
|---|---|---|
| `BootstrapEvent` | `HookEvent` | `app: App` |
| `ServeEvent` | `HookEvent` | `app: App`, `router: Router[RequestEvent]`, `address: string` |
| `TerminateEvent` | `HookEvent` | `app: App`, `isRestart: bool` |
| `SettingsReloadEvent` | `HookEvent` | `app: App` |
| `BackupEvent` | `HookEvent` | `app: App`, `name: string`, `exclude: seq[string]` |
| `ModelEvent` | `HookEvent` | `app: App`, `model: Model` (`kind: mkRecord`/`mkCollection`, `record: Record`, `collection: Collection`), `requestInfo: RequestInfo` (record models only; nil outside requests / for collections) |
| `ModelErrorEvent` | `ModelEvent` | adds `error: ref CatchableError` |
| `RecordEvent` | `HookEvent` | `app: App`, `record: Record`, `requestInfo: RequestInfo` (nil when not from a request) |
| `RecordErrorEvent` | `RecordEvent` | adds `error: ref Exception` |
| `RecordEnrichEvent` | `HookEvent` | `app: App`, `record: Record`, `requestInfo: RequestInfo` |
| `CollectionEvent` | `HookEvent` | `app: App`, `collection: Collection` |
| `CollectionErrorEvent` | `CollectionEvent` | adds `error: ref Exception` (declared in `types.nim`, but no `App` hook currently uses it) |
| `MailerEvent` | `HookEvent` | `app: App`, `message: MailMessage` |
| `MailerRecordEvent` | `MailerEvent` | adds `record: Record`, `meta: JsonNode` |
| `RequestEvent` | `HookEvent` | `app: App`, `request: Request`, `response: Response`, `auth: Record` (nil = guest), `bodyData: JsonNode`, `bodyFiles: seq[UploadedFile]`, `store: Table[string, JsonNode]`; `bodyData`/`bodyFiles` are lazy and mutated by API handlers |
| `RecordRequestEvent` | `RequestEvent` | `collection: Collection`, `record: Record` |
| `RecordsListRequestEvent` | `RequestEvent` | `collection: Collection`, `records: seq[Record]`, `result: JsonNode` (`{"page","perPage","totalItems","totalPages","items"}`) |
| `RecordAuthRequestEvent` | `RequestEvent` | `collection`, `record`, `token: string`, `meta: JsonNode`, `authMethod: string` (`"password"`, `"oauth2"`, `"otp"`, empty for refresh/impersonate) |
| `RecordAuthFlowRequestEvent` | `RequestEvent` | `collection`, `record`, `data: JsonNode` |
| `CollectionRequestEvent` | `RequestEvent` | `collection: Collection` |
| `CollectionsListRequestEvent` | `RequestEvent` | `collections: seq[Collection]`, `result: JsonNode` |
| `SettingsRequestEvent` | `RequestEvent` | `oldSettings: JsonNode`, `newSettings: JsonNode` |
| `FileTokenRequestEvent` | `RequestEvent` | `record: Record` (authenticated record), `token: string` (generated token; replaceable) |
| `FileDownloadRequestEvent` | `RequestEvent` | `collection`, `record`, `fileField: FileField`, `servedPath: string`, `servedName: string` |
| `RealtimeConnectRequestEvent` | `RequestEvent` | `client: RealtimeClient`, `idleTimeoutMs: int` (default `DefaultIdleTimeoutMs = 300000`) |
| `RealtimeSubscribeRequestEvent` | `RequestEvent` | `client: RealtimeClient`, `subscriptions: seq[string]` |
| `RealtimeMessageEvent` | `HookEvent` | `app: App`, `client: RealtimeClient`, `name: string`, `data: string` |
| `BatchRequestEvent` | `RequestEvent` | `batch: JsonNode` (JSON array of request descriptors) |

`RequestEvent` has `e.body`, `e.files`, `e.filesFor(...)`, `e.requestInfo()`,
`e.pathParam`, `e.queryParam`, response writers, etc.; see [Routing and
middlewares](routing.md). `Record`'s `requestInfo` is a `RequestInfo` with
`httpMethod`, `context`, `query`, `headers`, `body` and `auth` fields.

## Hooks on `App`

### Lifecycle hooks

| Hook | Event | Tagged | When it fires | `e.next()` / no `next()` |
|---|---|---|---|---|
| `onBootstrap` | `BootstrapEvent` | no | In `bootstrap()` before the databases are opened and system/user setup runs | `next()` runs the built-in bootstrap final action (DB open, system migrations, settings, collections, filesystem, system crons, user migrations, `bootstrapped = true`). Without `next()` bootstrap does nothing and leaves `bootstrapped == false` |
| `onServe` | `ServeEvent` | no | In `serve()` after bootstrap and `registerApiRoutes` | `next()` prints the banner/installer URL, starts cron, the log-flush loop and the async HTTP listener. Without `next()` the listener, cron and flush loop never start (but `serve` still calls `runForever()`) |
| `onTerminate` | `TerminateEvent` | no | In `terminate(app, isRestart)` (called by backup restore with `isRestart = true`; `serve` also bound a handler for restart) | `next()` runs the remaining handlers and finally `app.close()`. Without `next()` the app is not closed and `serve`'s restart handler is not reached |
| `onSettingsReload` | `SettingsReloadEvent` | no | In `saveSettings` and `loadSettings`, before `app.settings` is replaced. `newApp` binds an internal handler (id `__coronetFilesystemRefresh__`, priority `1_000_000`) | `next()` assigns `app.settings` (saved copy or loaded merged object), then the internal handler rebuilds `app.filesystem` if `db` is non-nil. A handler that stops the chain prevents both the assignment and the filesystem refresh |

### Generic model hooks

PocketBase's `OnModel*` hooks fire for every persisted model: records (including auth
and system records such as `_otps`/`_mfas`, cascade deletes and relation cleanup) and
collections. Each `onModel*` hook wraps the matching record/collection hook: it is
triggered with a `ModelEvent` whose final callback is the existing record/collection
hook trigger. With no model handlers bound, behaviour and cost are unchanged.

`ModelEvent.model` is a plain `Model` object: `kind` is `mkRecord` or `mkCollection`,
and `record` / `collection` holds the shared ref for that kind (the other is nil).
`e.model.record` / `e.model.collection` are the same refs used by the operation, so
mutations (e.g. `e.model.record.set(...)`) propagate. Record model events also carry
`requestInfo` (nil outside a request); collection model events have `requestInfo == nil`.
Tags: record models use the record's collection id and name (like `RecordEvent`);
collection models use `@["_collections"]`.

```nim
app.onModelCreate.tagged("posts").bindFn(proc (e: ModelEvent) =
  if e.model.kind == mkRecord:
    e.model.record.set("slug", %e.model.record.getString("title").toLowerAscii)
  e.next())

app.onModelAfterCreateError.tagged("_collections").bindFn(
  proc (e: ModelErrorEvent) =
    echo "collection create failed: ", e.error.msg
    e.next())
```

Hook order when every handler calls `e.next()` (a handler that does not call `next()`
stops the chain, skips the wrapped hook and its final action, and skips the operation):

```text
Create:
  onModelCreate → onRecordCreate / onCollectionCreate
    → onModelValidate → onRecordValidate / onCollectionValidate
    → onModelCreateExecute → onRecordCreateExecute / (collection save write)
    → onModelAfterCreateSuccess → onRecordAfterCreateSuccess / onCollectionAfterCreateSuccess
  error before commit or outer-transaction rollback:
    onModelAfterCreateError → onRecordAfterCreateError (no collection after-error hooks)

Update:
  onModelUpdate → onRecordUpdate / onCollectionUpdate
    → onModelValidate → onRecordValidate / onCollectionValidate
    → onModelUpdateExecute → onRecordUpdateExecute / (collection save write)
    → onModelAfterUpdateSuccess → onRecordAfterUpdateSuccess / onCollectionAfterUpdateSuccess
  error → onModelAfterUpdateError → onRecordAfterUpdateError

Delete:
  onModelDelete → onRecordDelete / onCollectionDelete
    → onModelDeleteExecute → onRecordDeleteExecute / (collection delete)
    → onModelAfterDeleteSuccess → onRecordAfterDeleteSuccess / onCollectionAfterDeleteSuccess
  error → onModelAfterDeleteError → onRecordAfterDeleteError
```

Collection hooks keep their existing phase order: validation runs before the
create/update hook (`onModelValidate`/`onCollectionValidate`, then
`onModelCreate`/`onCollectionCreate`, then `onModelCreateExecute`/the save, then the
after-success pair). Collection saves have no collection after-error hooks on `App`;
the model after-error hook still fires on validation or delete failures.
`saveRecord(..., validate = false)` and collection import saves skip validation (and
`onModelValidate`) but fire the create/update/delete model hooks; record
after-success/error model hooks follow the same outermost-transaction deferral as
record hooks. **Known difference:** `saveSettings` persists `_params` directly and
does not fire model hooks (only `onSettingsReload`).

| Hook | Event | Fires |
|---|---|---|
| `onModelValidate` | `ModelEvent` | Before validation of a record/collection (when validation is enabled, and in `validateRecord`) |
| `onModelCreate` | `ModelEvent` | Creating a record/collection, before `onRecordCreate`/`onCollectionCreate` |
| `onModelCreateExecute` | `ModelEvent` | After validation, before `onRecordCreateExecute`/the collection write |
| `onModelAfterCreateSuccess` | `ModelEvent` | After the create commits, before `onRecordAfterCreateSuccess`/`onCollectionAfterCreateSuccess` |
| `onModelAfterCreateError` | `ModelErrorEvent` | On create failure or outer rollback, before `onRecordAfterCreateError` |
| `onModelUpdate` | `ModelEvent` | Updating a record/collection, before `onRecordUpdate`/`onCollectionUpdate` |
| `onModelUpdateExecute` | `ModelEvent` | After validation, before `onRecordUpdateExecute`/the collection write |
| `onModelAfterUpdateSuccess` | `ModelEvent` | After the update commits, before `onRecordAfterUpdateSuccess`/`onCollectionAfterUpdateSuccess` |
| `onModelAfterUpdateError` | `ModelErrorEvent` | On update failure or outer rollback, before `onRecordAfterUpdateError` |
| `onModelDelete` | `ModelEvent` | Deleting a record/collection, before `onRecordDelete`/`onCollectionDelete` |
| `onModelDeleteExecute` | `ModelEvent` | Before `onRecordDeleteExecute`/the collection delete |
| `onModelAfterDeleteSuccess` | `ModelEvent` | After the delete commits, before `onRecordAfterDeleteSuccess`/`onCollectionAfterDeleteSuccess` |
| `onModelAfterDeleteError` | `ModelErrorEvent` | On delete failure or outer rollback, before `onRecordAfterDeleteError` |

### Backup hooks

`BackupEvent` carries `app`, `name: string` and `exclude: seq[string]`. The busy
guard (`@activeBackup`) runs before the hook, matching PocketBase. A handler may
change `e.name` / `e.exclude` before calling `e.next()`; without `e.next()` the
operation is skipped (returns normally). Handler exceptions propagate (`POST
/api/backups` turns one into `400 "Failed to create backup."`; restore failures after
its `204` are logged).

| Hook | Event | Default `exclude` | `e.next()` / no `next()` |
|---|---|---|---|
| `onBackupCreate` | `BackupEvent` | `@["backups", ".pb_temp_to_delete", ".pb_notify", ".autocert_cache", "lost+found"]` | `next()` writes the zip using the current `e.name` (empty autogenerates `pb_backup_<app>_<UTC>.zip`) and skips `e.exclude` top-level entries. Also fired by the `__pbAutoBackup__` cron job via `createBackup`. Without `next()` no backup is written |
| `onBackupRestore` | `BackupEvent` | `@["backups", ".pb_temp_to_delete", ".autocert_cache", "lost+found"]` | `next()` extracts and swaps `e.name` (must exist in the backups filesystem), moving data-dir entries except `e.exclude`, then terminates for restart. Without `next()` the restore is skipped |

```nim
app.onBackupCreate.bindFn(proc (e: BackupEvent) =
  if e.name.len == 0:
    e.name = "manual_upload.zip"
  e.exclude.add "tmp_cache" # leave this data-dir entry out of the zip
  e.next())

app.onBackupRestore.bindFn(proc (e: BackupEvent) =
  # keep the current storage dir across the restore
  e.exclude.add "storage"
  e.next())
```

### Record model hooks

All are tagged by `record.collection.id` and `record.collection.name` (`RecordEvent`,
`RecordErrorEvent`, `RecordEnrichEvent`). Each create/update/delete/validate phase is
wrapped by its generic model hook (`onModelCreate` → `onRecordCreate`, etc.; see
[Generic model hooks](#generic-model-hooks)).

| Hook | Event | When it fires | `e.next()` / no `next()` |
|---|---|---|---|
| `onRecordEnrich` | `RecordEnrichEvent` | Per record when API enrichment runs: list/view/create/update responses, expanded relation records, auth responses, realtime broadcast records | For each record, runs the hook chain; `next()` runs the default enrichment (visibility/email flags, `?expand=` expansion, auth visibility rules). If a handler does not call `next()`, default enrichment for that record and all remaining records in the batch is skipped. For realtime, `next()` runs expansion and email-visibility finalization; the record is still serialized and queued after the hook returns |
| `onRecordValidate` | `RecordEvent` | In `validateRecord` and in `saveRecord` when `validate = true` (default), before per-field validation | `next()` runs per-field `validateValue` checks and raises `ValidationError` on failure. Without `next()` validation is skipped and the save proceeds. `saveRecord(validate = false)` does not fire this hook at all |
| `onRecordCreate` | `RecordEvent` | In `saveRecord` for a new record (`isNew`), after create-time autogeneration of empty `autogeneratePattern`/auth `tokenKey`, before validation | `next()` validates (if enabled), runs `onRecordCreateExecute`, then writes/upload files. Without `next()`, no validation or write happens; no error is raised and `saveRecord` still schedules/fires `onRecordAfterCreateSuccess` (the record remains `isNew` if nothing was written) |
| `onRecordCreateExecute` | `RecordEvent` | After validation (inside the create chain), around the actual DB write/uploads | `next()` uploads pending files and executes the INSERT in a transaction. Without `next()` the write is skipped; no error is raised, and `onRecordAfterCreateSuccess` still fires |
| `onRecordAfterCreateSuccess` | `RecordEvent` | After a successful create, once the outermost DB transaction commits (`onTxComplete`); outside a transaction it runs immediately after the save returns | `next()` runs remaining after-success handlers (including realtime broadcasts bound internally). No final action. Not calling `next()` stops later handlers |
| `onRecordAfterCreateError` | `RecordErrorEvent` | On any error during create save (validation/DB/hook) before `saveRecord` re-raises, and also when an enclosing transaction rolls back (with a `ValueError("the transaction was rolled back")` error) | Error hooks are fired with `trigger` and exceptions are swallowed; `next()` continues to other error handlers. No final action. Not calling `next()` stops later error handlers; the original error is still re-raised or rollback continues |
| `onRecordUpdate` | `RecordEvent` | In `saveRecord` for an existing record (`isNew == false`), before validation | Same as create: `next()` validates, runs `onRecordUpdateExecute` and writes; without `next()` no validation/write and `onRecordAfterUpdateSuccess` still fires |
| `onRecordUpdateExecute` | `RecordEvent` | After validation, around the UPDATE/uploads | `next()` runs field save hooks (autodate, etc.) and the UPDATE/upload transaction; without `next()` the write is skipped but the after-success hook still fires |
| `onRecordAfterUpdateSuccess` | `RecordEvent` | Once the outermost transaction commits after an update; also cleans up replaced/deleted files once committed | `next()` runs later handlers (realtime broadcast, client auth updates internally). No final action; stopping `next()` stops later handlers |
| `onRecordAfterUpdateError` | `RecordErrorEvent` | On update error before re-raise, or outer transaction rollback | Same error-hook semantics as create |
| `onRecordDelete` | `RecordEvent` | In `deleteRecord` before existence checks/delete transaction | `next()` runs `onRecordDeleteExecute` (checks that the record is not new/has an id, then deletes and cascades). Without `next()` nothing is deleted and no error is raised; after-delete-success still fires |
| `onRecordDeleteExecute` | `RecordEvent` | After the delete hook, around the DELETE + relation cascade transaction | `next()` runs the DELETE and cascade updates/deletes. Without `next()` the delete is skipped; after-delete-success still fires. (`deleteRecord` rejects new/id-less records before this hook's final action and raises `ValueError`) |
| `onRecordAfterDeleteSuccess` | `RecordEvent` | Once the outermost transaction commits after a delete; deletes record storage files and thumbnails at that point | `next()` runs remaining handlers (realtime delete broadcast internally). No final action |
| `onRecordAfterDeleteError` | `RecordErrorEvent` | On delete failure before re-raise, or outer transaction rollback | Same error-hook semantics as create/update |

Additional save/delete ordering details (see [Working with records](records.md)): field
`onRecordSave` callbacks (autodate, text autogeneration) run inside
`performSaveExecute` before the INSERT/UPDATE; auth input/email changes may refresh
`tokenKey`; unique constraint failures are converted to a `ValidationError`
(`validation_not_unique`) before the error hooks run. Inside a transaction, record
after-success/after-error hooks and replaced-file deletions are queued with
`db.onTxComplete` and run after the outermost commit/rollback; a rollback also deletes
freshly uploaded files and sets `isNew` back to true for failed creates.

### Collection model hooks

All tagged by `collection.id` and `collection.name`.

| Hook | Event | When it fires | `e.next()` / no `next()` |
|---|---|---|---|
| `onCollectionValidate` | `CollectionEvent` | In `saveCollection` (validate = true) after normalization, before validation | `next()` runs `validateCollection` and raises `ValidationError` on errors. Without `next()` validation is skipped and the collection is saved |
| `onCollectionCreate` | `CollectionEvent` | Saving a new collection (`created` was empty), around the DB transaction | `next()` inserts the collection row, updates/syncs the record table/view, and reloads the cache. Without `next()` nothing is saved, `saveCollection` returns, and `onCollectionAfterCreateSuccess` does not fire |
| `onCollectionAfterCreateSuccess` | `CollectionEvent` | After a new collection was saved, before dependent views are re-saved | `next()` runs later handlers. No final action. Not calling `next()` stops later after-success handlers (dependent-view resave still runs after the trigger returns) |
| `onCollectionUpdate` | `CollectionEvent` | Saving an existing collection, around the DB transaction | Same as create: `next()` updates the row/table/view and reloads the cache; without `next()` nothing is saved and after-success does not fire |
| `onCollectionAfterUpdateSuccess` | `CollectionEvent` | After an existing collection was saved | `next()` runs later handlers; no final action |
| `onCollectionDelete` | `CollectionEvent` | In `deleteCollection` (after system/non-existent/reference checks pass), around the delete transaction | `next()` drops the table/view, checks view dependencies, deletes the row and reloads the cache. Without `next()` deletion is skipped and `onCollectionAfterDeleteSuccess` does not fire |
| `onCollectionAfterDeleteSuccess` | `CollectionEvent` | After `deleteCollection` deleted the collection | `next()` runs later handlers (realtime client auth reset internally). No final action |

There are no collection after-error hooks on `App`; `CollectionErrorEvent` exists in
`types.nim` but no hook uses it (the generic `onModelAfterCreateError` /
`onModelAfterUpdateError` / `onModelAfterDeleteError` hooks still fire for collection
failures). `deleteCollection` rejects system collections, collections referenced by
relation fields, and deletions that would break view queries with a `ValueError`
before the hooks; `importCollections` does not fire `onCollectionValidate` (it
validates separately) and skips collection hooks for missing collections removed with
`deleteMissing = true` (their model delete hooks still fire), but does run
create/update hooks while saving imported collections.

### Mailer hooks

| Hook | Event | Tagged | When it fires | `e.next()` / no `next()` |
|---|---|---|---|---|
| `onMailerSend` | `MailerEvent` | no | In `sendMail` before the transport runs | `next()` calls `mailTransport` (if set) or `defaultMailTransport` (queues to the background SMTP/sendmail thread). Without `next()` the message is not sent |
| `onMailerRecordAuthAlertSend` | `MailerRecordEvent` (`meta = {"info": escapedInfo}`) | by record collection id/name | In `sendRecordAuthAlert`, before sending | `next()` calls `sendMail` with the (possibly modified) message, which fires `onMailerSend`. Without `next()` no mail is sent |
| `onMailerRecordPasswordResetSend` | `MailerRecordEvent` (`meta = {"token": token}`) | by record collection id/name | In `sendRecordPasswordReset`, before sending | `next()` calls `sendMail`. Without `next()` no mail is sent |
| `onMailerRecordVerificationSend` | `MailerRecordEvent` (`meta = {"token": token}`) | by record collection id/name | In `sendRecordVerification`, before sending | `next()` calls `sendMail`. Without `next()` no mail is sent |
| `onMailerRecordEmailChangeSend` | `MailerRecordEvent` (`meta = {"token": token, "newEmail": newEmail}`) | by record collection id/name | In `sendRecordChangeEmail`, before sending | `next()` calls `sendMail`. Without `next()` no mail is sent |
| `onMailerRecordOTPSend` | `MailerRecordEvent` (`meta = {"otpId": otpId, "password": pass}`) | by record collection id/name | In `sendRecordOTP`, before sending and before updating the OTP `sentTo` field | `next()` sends the mail and, if the OTP record exists and `sentTo` is empty, sets `sentTo` to the first recipient address and saves the OTP record. Without `next()` neither happens |

### Realtime hooks

None of these are collection-tagged.

| Hook | Event | When it fires | `e.next()` / no `next()` |
|---|---|---|---|
| `onRealtimeConnectRequest` | `RealtimeConnectRequestEvent` | On `GET /api/realtime` before registering the client and opening SSE streaming | `next()` registers the client, queues the `PB_CONNECT` frame (which fires `onRealtimeMessageSend`), sets response status 200 and the `stream` callback with the (possibly modified) `idleTimeoutMs`. Without `next()` the client is not registered/streamed; dispatch ends with 204 if nothing was written |
| `onRealtimeSubscribeRequest` | `RealtimeSubscribeRequestEvent` | On `POST /api/realtime` after form validation and client/auth checks | `next()` assigns `client.auth = e.auth`, replaces subscriptions and writes 204. Without `next()` subscriptions/auth are not changed; dispatch still writes 204 |
| `onRealtimeMessageSend` | `RealtimeMessageEvent` | In `queueRealtimeMessage` for every queued SSE frame (connect `PB_CONNECT`, record broadcasts) | `next()` appends the formatted `id/event/data` frame to `client.pending` and updates `client.lastActive`. Without `next()` the frame is dropped. An exception is caught by `queueRealtimeMessage` (returns `false`) |

### Record request hooks

All fire on the corresponding REST handler after routing/rate limits/body parsing and
request-info setup, and are tagged by `collection.id` and `collection.name` (for
tagged event types). In every case a handler that does not call `next()` stops the
handler pipeline; the response is usually left unwritten and `dispatch` sets status
204.

| Hook | Event | Request / data | `e.next()` / no `next()` |
|---|---|---|---|
| `onRecordsListRequest` | `RecordsListRequestEvent` | `GET /api/collections/{collection}/records`; `records` loaded and `result` built first | `next()` enriches records (fires `onRecordEnrich`), applies the empty-search timing throttle, rebuilds `result.items`, and responds 200 with `e.result` (replaceable); `e.json()` applies `?fields=` once |
| `onRecordViewRequest` | `RecordRequestEvent` | `GET /api/collections/{collection}/records/{id}`; `record` loaded and access rule checked | `next()` enriches the record and responds 200 |
| `onRecordCreateRequest` | `RecordRequestEvent` | `POST /api/collections/{collection}/records`; `record` created from request data and create rules checked | `next()` submits the record form (validation, then `saveRecord` which fires record model hooks), enriches and responds 200 |
| `onRecordUpdateRequest` | `RecordRequestEvent` | `PATCH /api/collections/{collection}/records/{id}`; `record` loaded and rules checked | `next()` submits the record form, enriches and responds 200 |
| `onRecordDeleteRequest` | `RecordRequestEvent` | `DELETE /api/collections/{collection}/records/{id}`; `record` loaded and rule checked | `next()` calls `deleteRecord(app, record, requestInfo)` and responds 204; delete errors become a 400 `"Failed to delete record..."` |
| `onRecordAuthRequest` | `RecordAuthRequestEvent` | Every successful auth response in `recordAuthResponse` after `authRule` check; `token`, `meta`, `authMethod` set | `next()` runs MFA check (may respond 401 `{"mfaId": ...}`), enriches the record (fires `onRecordEnrich`), sends auth alert if enabled, responds 200 with `{"token", "record", "meta"?}`. A hook that writes `response.written` then calls `next()` makes the built-in final return immediately |
| `onRecordAuthWithPasswordRequest` | `RecordAuthFlowRequestEvent` | `POST /api/collections/{collection}/auth-with-password`; `record` is the found record or nil, `data = {"identity", "password", "identityField"}` | `next()` validates password (timing-equalized failure), then calls `recordAuthResponse` (which fires `onRecordAuthRequest`); without `next()` no auth response/token is sent |
| `onRecordAuthWithOAuth2Request` | `RecordAuthFlowRequestEvent` | `POST /api/collections/{collection}/auth-with-oauth2`; `data` contains `provider`, `providerName`, `code`, `codeVerifier`, `redirectURL`, `createData`, `oauth2User`, `isNewRecord` | `next()` submits the OAuth2 user (`oauth2Submit`), builds meta and calls `recordAuthResponse` (OTP refresh/failed checks inside) |
| `onRecordAuthWithOTPRequest` | `RecordAuthFlowRequestEvent` | `POST /api/collections/{collection}/auth-with-otp` after OTP lookup/expiry/rate-limit/password checks; `data = {"otpId", "password"}` | `next()` deletes the OTP, marks the record verified if the OTP was sent to its email, may randomize password when MFA is disabled, saves, then calls `recordAuthResponse` |
| `onRecordAuthRefreshRequest` | `RecordAuthFlowRequestEvent` | `POST /api/collections/{collection}/auth-refresh`; `data = {}` | `next()` parses the existing token; if it has `refreshable: true` creates a new auth token, then calls `recordAuthResponse` |
| `onRecordRequestOTPRequest` | `RecordAuthFlowRequestEvent` | `POST /api/collections/{collection}/request-otp`; `data = {"email", "password"}` (`password` is the generated OTP) | `next()` returns a fake `otpId` when no record matches; otherwise it creates a new `_otps` record and sends the OTP email, returning `{"otpId"}`. Outside dev mode, when more than 9 non-expired OTP records already exist for the auth record, it returns the newest existing OTP id instead of creating/sending a new one |
| `onRecordRequestPasswordResetRequest` | `RecordAuthFlowRequestEvent` | `POST /api/collections/{collection}/request-password-reset` only if the record exists and no resend key is pending; `data = {}` | `next()` calls `sendRecordPasswordReset` (fires mailer hooks), records the resend key and responds 204 |
| `onRecordConfirmPasswordResetRequest` | `RecordAuthFlowRequestEvent` | `POST /api/collections/{collection}/confirm-password-reset`; `data = {"token", "password"}` | `next()` sets the new password, marks the record verified if the token email matches, saves, clears the resend key and responds 204 |
| `onRecordRequestVerificationRequest` | `RecordAuthFlowRequestEvent` | `POST /api/collections/{collection}/request-verification` when the record exists and is not rate-limited; `data = {}` | `next()` responds 204 immediately if already verified, otherwise calls `sendRecordVerification`, sets the resend key and responds 204 |
| `onRecordConfirmVerificationRequest` | `RecordAuthFlowRequestEvent` | `POST /api/collections/{collection}/confirm-verification`; `data = {}` | `next()` marks the record verified (and randomizes password if password auth is disabled), saves, clears the resend key and responds 204 |
| `onRecordRequestEmailChangeRequest` | `RecordAuthFlowRequestEvent` | `POST /api/collections/{collection}/request-email-change` (authenticated same-collection record); `data = {"newEmail"}` | `next()` calls `sendRecordChangeEmail` and responds 204 |
| `onRecordConfirmEmailChangeRequest` | `RecordAuthFlowRequestEvent` | `POST /api/collections/{collection}/confirm-email-change`; `data = {"newEmail"}` | `next()` sets the email, sets `verified = true`, saves and responds 204 |

The auth flow hooks fire before their final action; `onRecordAuthRequest` fires from
`recordAuthResponse` for password, OAuth2, OTP, refresh and impersonate responses.
`onRecordAuthWithPasswordRequest` etc. are not tagged except through the collection
field on their flow event, which is tagged by collection id/name.

### Collection request hooks

None are collection-tagged (they are not `RecordRequestEvent` and have no `tags`
overload).

| Hook | Event | When it fires | `e.next()` / no `next()` |
|---|---|---|---|
| `onCollectionsListRequest` | `CollectionsListRequestEvent` | `GET /api/collections` after the paginated query; `collections` and `result` built | `next()` responds 200 with `ev.result` |
| `onCollectionViewRequest` | `CollectionRequestEvent` | `GET /api/collections/{collection}` after lookup | `next()` responds 200 with `collectionToJson(ev.collection)` |
| `onCollectionCreateRequest` | `CollectionRequestEvent` | `POST /api/collections` after parsing the body into a new `Collection` | `next()` calls `saveCollection` (which fires collection model hooks), responds 200 with collection JSON; validation errors become 400 `"Failed to create collection."` |
| `onCollectionUpdateRequest` | `CollectionRequestEvent` | `PATCH /api/collections/{collection}` after patch parsing and fresh id lookup | `next()` calls `saveCollection`, responds 200 |
| `onCollectionDeleteRequest` | `CollectionRequestEvent` | `DELETE /api/collections/{collection}` after lookup | `next()` calls `deleteCollection` and responds 204; errors become 400 `"Failed to delete collection..."` |

### Settings hooks

| Hook | Event | When it fires | `e.next()` / no `next()` |
|---|---|---|---|
| `onSettingsListRequest` | `SettingsRequestEvent` | `GET /api/settings`; both `oldSettings` and `newSettings` are clones of `app.settings` | `next()` responds 200 with `redactedSettings(ev.newSettings)` |
| `onSettingsUpdateRequest` | `SettingsRequestEvent` | `PATCH /api/settings`; `oldSettings` clones current settings, `newSettings` is the deep-merged body | `next()` calls `saveSettings(ev.newSettings)` (which validates, persists, fires `onSettingsReload`) and responds with the redacted saved settings; validation errors become 400 `"An error occurred while saving the new settings."` |

### File token hook

| Hook | Event | Tagged | When it fires | `e.next()` / no `next()` |
|---|---|---|---|---|
| `onFileTokenRequest` | `FileTokenRequestEvent` | by collection id/name (from `record.collection`) | `POST /api/files/token` after `requireAuth()` and token generation, before responding; guests/invalid tokens fail 401 before the hook. | `next()` responds `200 {"token": ev.token}` (handlers may replace `ev.token` before `next()`). Without `next()` the built-in response is skipped (handler response or dispatch `204`). Exceptions propagate to the API error handler. |

### File download hook

| Hook | Event | Tagged | When it fires | `e.next()` / no `next()` |
|---|---|---|---|---|
| `onFileDownloadRequest` | `FileDownloadRequestEvent` | by collection id/name | `GET /api/files/{collection}/{recordId}/{filename}` after the file access rule and token checks and after thumbnail preparation (`servedPath`/`servedName` may already point at a generated thumbnail) | `next()` removes `X-Frame-Options`, reads `servedPath` from `app.filesystem`, sets `Content-Disposition`, `Content-Type`, `Content-Security-Policy`, `Cache-Control`, and responds inline/attachment directly or as a stream for large files. The hook may change `servedPath`/`servedName` before calling `next()` |

### Batch hook

| Hook | Event | Tagged | When it fires | `e.next()` / no `next()` |
|---|---|---|---|---|
| `onBatchRequest` | `BatchRequestEvent` | no | `POST /api/batch` after settings/form validation, before executing the batch | `next()` runs the sub-requests in one transaction and responds 200 with results (`400 "Batch transaction failed."` on failure/timeout). Without `next()` the batch is not executed and dispatch responds 204 |

## Typed hooks for DSL collections

Collections declared with the `collection` macro of `coronet/dsl` also get typed binders such as
`app.onPostCreate(proc (e: PostEvent) = e.post.slug = ...; e.next())`. They are bound on the
same `onRecord*` hooks listed above (tagged with the collection name), so they share the chain,
priorities and ids with untyped handlers. `e.next()` writes typed changes back to the record
before the rest of the chain runs. The full list of binders and their semantics is in
[Typed collections (DSL): Typed hooks](dsl.md#typed-hooks).

## Built-in hooks registered by Coronet

For completeness, these handlers are bound to the same `App` hooks by Coronet:

| When bound | Hook | Id / priority | Purpose |
|---|---|---|---|
| `newApp` | `onSettingsReload` | `__coronetFilesystemRefresh__` / `1_000_000` | Calls `next()`, then rebuilds `app.filesystem` |
| `serve` | `onTerminate` | anonymous / priority 0 | Calls `next()`, then re-execs on `isRestart` after 500 ms |
| `registerApiRoutes` | `onRecordAfterCreateSuccess` (tagged `_superusers`) | anonymous / 0 | Deletes the temporary installer superuser when another superuser is created |
| `bindRecordAuthApi` | `onRecordCreateExecute`/`onRecordUpdateExecute` (tagged `_superusers`), `onRecordDelete` (tagged `_superusers`) | `pbSuperusersRecordSaveExec` / -99, `pbSuperusersRecordSaveExecUpdate` / -99, `pbSuperusersRecordDelete` / -99 | Keeps superusers verified and prevents deleting the last superuser |
| `bindRecordAuthApi` | `onRecordUpdateExecute`, `onRecordDeleteExecute` | `coronetAuthRecordCleanup` / 0, `coronetAuthRecordCascadeDelete` / 99 | Auth cleanup (deletes linked `_otps`, `_mfas`, `_authOrigins`, `_externalAuths` on changes/deletion) |
| `bindRecordCrudApi` | `onRecordDelete` (tagged `_superusers`), `onRecordCreateExecute`/`onRecordUpdateExecute` (tagged `_superusers`), `onRecordUpdateExecute`, `onRecordUpdate`, `onRecordDeleteExecute`, etc. | `coronetRecordsCrudSuperuserDeleteGuard` / -100, `coronetRecordsCrudSuperuserSaveExec` / -99, `pbExternalAuthVerifiedUpgrade` / 99, `pbOTPsResetOnTokenKeyChange` / 99, `pbAuthOriginsMfaResetOnPasswordChange` / 99, `pbRecordRefDeleteCleanup` / 99 | Superuser guard/verified + installer cleanup, proxy collection cleanup, auth side effects |
| `bindRealtimeApi` | `onCollectionUpdate`, `onCollectionAfterDeleteSuccess`, `onRecordAfterUpdateSuccess`, `onRecordAfterDeleteSuccess`, `onRecordAfterCreateSuccess` | anonymous / -99 (where set) | Resets realtime client auth on collection/record changes and broadcasts record events |

Hooks added by your code with default priority 0 run around these built-ins according
to the priority/registration ordering rules above.

## Worked examples

### Lifecycle

```nim
import std/json
import coronet

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-hooks-lifecycle"))

app.onServe.bindFn(proc (e: ServeEvent) =
  e.router.get("/api/ping", proc (r: RequestEvent) =
    r.json(200, %*{"pong": true}))
  e.next())

app.onTerminate.bindFn(proc (e: TerminateEvent) =
  echo "stopping (restart=", e.isRestart, ")"
  e.next())

app.runCli()
```

### Model hooks

```nim
import std/json
import coronet

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-hooks-model"))

# Generic model hook: runs for both records and collections; tag filters by
# record collection id/name or "_collections" for collections.
app.onModelCreate.tagged("posts").bindFn(proc (e: ModelEvent) =
  if e.model.kind == mkRecord:
    echo "creating ", e.model.record.id
  e.next())

app.onModelAfterCreateError.bindFn(proc (e: ModelErrorEvent) =
  echo "create failed: ", e.error.msg
  e.next())
```

### Backup hooks

```nim
import coronet

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-hooks-backup"))

app.onBackupCreate.bindFn(proc (e: BackupEvent) =
  if e.name.len == 0:
    e.name = "manual.zip" # otherwise autogenerated after next()
  e.next())

app.onBackupRestore.bindFn(proc (e: BackupEvent) =
  echo "restoring ", e.name, " (excluded: ", e.exclude, ")"
  e.next())
```

### Record model

```nim
import std/[json, strutils]
import coronet

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-hooks-record"))

app.onRecordValidate.tagged("posts").bindFn(proc (e: RecordEvent) =
  if e.record.getString("title").len == 0:
    raise newValidationError("title", "validation_required", "Cannot be blank.")
  e.next())

app.onRecordCreate.tagged("posts").bindFn(proc (e: RecordEvent) =
  e.record.set("slug", %e.record.getString("title").toLowerAscii)
  e.next())

app.onRecordEnrich.tagged("posts").bindFn(proc (e: RecordEnrichEvent) =
  e.record.customData = %*{"computed": true}
  e.next())

app.onRecordAfterCreateSuccess.tagged("posts").bindFn(proc (e: RecordEvent) =
  echo "created ", e.record.id
  e.next())
```

### Collection model

```nim
import std/[json, options]
import coronet

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-hooks-collection"))

app.onCollectionValidate.bindFn(proc (e: CollectionEvent) =
  if e.collection.name == "posts":
    e.collection.listRule = some("")
  e.next())

app.onCollectionAfterCreateSuccess.bindFn(proc (e: CollectionEvent) =
  echo "collection created: ", e.collection.name
  e.next())
```

### Mailer

```nim
import std/json
import coronet

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-hooks-mailer"))

mailTransport = proc (app: App, msg: MailMessage) =
  echo "would send: ", msg.subject

app.onMailerSend.bindFn(proc (e: MailerEvent) =
  e.message.subject = "[App] " & e.message.subject
  e.next())

app.onMailerRecordVerificationSend.tagged("users").bindFn(
  proc (e: MailerRecordEvent) =
    echo "verification for ", e.record.email
    e.next())

sendMail(app, MailMessage(
  fromName: "App", fromAddress: "no-reply@example.com",
  to: @[("", "user@example.com")],
  subject: "Hello", html: "<p>Hi</p>"))
```

### Realtime

```nim
import std/json
import coronet

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-hooks-realtime"))

app.onRealtimeConnectRequest.bindFn(proc (e: RealtimeConnectRequestEvent) =
  e.idleTimeoutMs = 60 * 1000
  e.next())

app.onRealtimeSubscribeRequest.bindFn(proc (e: RealtimeSubscribeRequestEvent) =
  echo e.client.id, " subscriptions: ", e.subscriptions.len
  e.next())

app.onRealtimeMessageSend.bindFn(proc (e: RealtimeMessageEvent) =
  echo "send ", e.name
  e.next())

app.runCli()
```

### Record request

```nim
import std/json
import coronet

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-hooks-record-request"))

app.onRecordCreateRequest.tagged("posts").bindFn(proc (e: RecordRequestEvent) =
  echo "creating in ", e.collection.name
  e.next())

app.onRecordUpdateRequest.tagged("posts").bindFn(proc (e: RecordRequestEvent) =
  echo "updating ", e.record.id
  e.next())
```

### Record auth request

```nim
import std/json
import coronet

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-hooks-auth"))

app.onRecordAuthRequest.tagged("users").bindFn(proc (e: RecordAuthRequestEvent) =
  echo "auth ", e.record.email, " via ", e.authMethod
  e.next())
```

### Auth flow

```nim
import std/json
import coronet

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-hooks-authflow"))

app.onRecordAuthWithPasswordRequest.tagged("users").bindFn(
  proc (e: RecordAuthFlowRequestEvent) =
    if not e.record.isNil:
      echo "login attempt for ", e.record.email
    e.next())

app.onRecordRequestPasswordResetRequest.tagged("users").bindFn(
  proc (e: RecordAuthFlowRequestEvent) =
    echo "password reset requested for ", e.record.email
    e.next())
```

### Collection request

```nim
import std/json
import coronet

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-hooks-collection-request"))

app.onCollectionCreateRequest.bindFn(proc (e: CollectionRequestEvent) =
  echo "about to save ", e.collection.name
  e.next())
```

### Settings

```nim
import std/json
import coronet

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-hooks-settings"))

app.onSettingsReload.bindFn(proc (e: SettingsReloadEvent) =
  echo "settings loaded: ", e.app.settings["meta"]["appName"].getStr
  e.next())

app.onSettingsUpdateRequest.bindFn(proc (e: SettingsRequestEvent) =
  echo e.oldSettings["meta"]["appName"].getStr, " -> ",
       e.newSettings["meta"]["appName"].getStr
  e.next())
```

### File token

```nim
import coronet

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-hooks-file-token"))
app.onFileTokenRequest.tagged("users").bindFn(proc (e: FileTokenRequestEvent) =
  echo "file token for ", e.record.id
  e.next())
```

### File download

```nim
import std/json
import coronet

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-hooks-file"))

app.onFileDownloadRequest.tagged("posts").bindFn(proc (e: FileDownloadRequestEvent) =
  e.servedName = "download-" & e.servedName
  e.next())
```

### Batch

```nim
import std/json
import coronet

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-hooks-batch"))

app.onBatchRequest.bindFn(proc (e: BatchRequestEvent) =
  echo "batch items: ", e.batch.len
  e.next())
```

## Public API signatures

The following are the exported procs and macros of `import coronet` and
`import coronet/dsl` that a library user calls. Details for each area are on the
referenced pages.

### Core types and errors (`coronet/core/types`)

```nim
proc newApiError*(status: int, message: string, data: JsonNode = nil): ref ApiError
proc badRequestError*(message = "Something went wrong while processing your request.", data: JsonNode = nil): ref ApiError
proc unauthorizedError*(message = "The request requires valid record authorization token.", data: JsonNode = nil): ref ApiError
proc forbiddenError*(message = "The authorized record is not allowed to perform this action.", data: JsonNode = nil): ref ApiError
proc notFoundError*(message = "The requested resource wasn't found.", data: JsonNode = nil): ref ApiError
proc tooManyRequestsError*(message = "Too Many Requests.", data: JsonNode = nil): ref ApiError
proc internalError*(message = "Something went wrong while processing your request.", data: JsonNode = nil): ref ApiError
proc newValidationError*(errors: JsonNode): ref ValidationError
proc newValidationError*(field, code, message: string, params: JsonNode = nil): ref ValidationError
proc fieldError*(code, message: string, params: JsonNode = nil): JsonNode
proc isAuth*(c: Collection): bool
proc isView*(c: Collection): bool
proc isBase*(c: Collection): bool
proc isSuperusers*(c: Collection): bool
proc getField*(c: Collection, name: string): Field
proc getFieldById*(c: Collection, id: string): Field
proc id*(r: Record): string
proc isSuperuser*(r: Record): bool
proc newRequestEventBase*(app: App, req: Request, res: Response): RequestEvent
proc parsedBodyFlag*(e: RequestEvent): bool
proc `parsedBodyFlag=`*(e: RequestEvent, v: bool)
```

Exported constants include `CollectionTypeBase/Auth/View`, all `FieldType*` names,
well-known field names (`FieldNameId`, ...), system collection names
(`CollectionNameSuperusers`, `CollectionNameExternalAuths`, `CollectionNameMFAs`,
`CollectionNameOTPs`, `CollectionNameAuthOrigins`), token types (`TokenTypeAuth`,
`TokenTypeFile`, `TokenTypeVerification`, `TokenTypePasswordReset`,
`TokenTypeEmailChange`), and request contexts (`RequestContextDefault/OAuth2/OTP/
Password/Realtime/ProtectedFile`). `tags` overloads exist for the tagged event types
listed above.

### App, filesystem selections, lifecycle (`coronet/core/app`)

```nim
proc dataPath*(app: App, parts: varargs[string]): string
proc newFilesystem*(app: App): FileSystem
proc newBackupsFilesystem*(app: App): FileSystem
proc newApp*(config = AppConfig(dataDir: "data")): App
proc deleteExpiredAuthRecords*(app: App, systemCollection, section: string, defaultDuration: int64)
proc bootstrap*(app: App)
proc close*(app: App)
proc terminate*(app: App, isRestart = false)
proc hasSuperuser*(app: App): bool
```

Constant: `FilesystemRefreshHookId = "__coronetFilesystemRefresh__"`.

### Fields (`coronet/core/fields`)

```nim
method typeName*(f: Field): string {.base.}
method columnType*(f: Field): string {.base.}
method isMultiple*(f: Field): bool {.base.}
method zeroValue*(f: Field): JsonNode {.base.}
method prepareValue*(f: Field, record: Record, raw: JsonNode): JsonNode {.base.}
method toDbValue*(f: Field, record: Record, value: JsonNode): DbValue {.base.}
method fromDbValue*(f: Field, record: Record, v: DbValue): JsonNode {.base.}
method validateValue*(f: Field, app: App, record: Record): JsonNode {.base.}
method validateSettings*(f: Field, app: App, collection: Collection): JsonNode {.base.}
method optionsToJson*(f: Field, node: JsonNode) {.base.}
method optionsFromJson*(f: Field, node: JsonNode) {.base.}
method onRecordSave*(f: Field, app: App, record: Record) {.base.}
proc registerFieldType*(name: string, factory: FieldFactory)
proc newFieldByType*(typeName: string): Field
proc fieldTypes*(): seq[string]
proc fieldToJson*(f: Field): JsonNode
proc fieldFromJson*(node: JsonNode): Field
proc defaultFieldId*(f: Field): string
proc newTextFieldId*(): TextField
proc fieldsToJson*(fields: seq[Field]): JsonNode
proc fieldsFromJson*(arr: JsonNode): seq[Field]
proc registerBuiltinFields*()
```

Each concrete field type overrides the base methods above. `FieldFactory` is
`proc (): Field {.closure.}`.

### Collections and collection persistence (`coronet/core/collections`, `coronet/core/collections_db`)

```nim
proc generateId*(): string
proc collectionChecksumId*(kind, name: string): string
proc optJson*(opt: Option[string]): JsonNode
proc defaultAuthOptions*(): JsonNode
proc addField*(c: Collection, f: Field)
proc getIndex*(c: Collection, name: string): string
proc removeIndex*(c: Collection, name: string)
proc addIndex*(c: Collection, name: string, unique: bool, columnsExpr: string, whereExpr = "")
proc newCollection*(kind, name: string, id = ""): Collection
proc normalizeCollection*(c: Collection)
proc copyCollection*(c: Collection): Collection
proc collectionToJson*(c: Collection, includeSecrets = false): JsonNode
proc collectionFromJson*(node: JsonNode, base: Collection = nil): Collection
proc collectionFromRow*(r: Row): Collection
proc collectionToDbParams*(c: Collection): Params
proc tokenDuration*(c: Collection, tokenName: string): int64
proc tokenSecret*(c: Collection, tokenName: string): string
proc passwordAuthEnabled*(c: Collection): bool
proc identityFields*(c: Collection): seq[string]
proc otpEnabled*(c: Collection): bool
proc mfaEnabled*(c: Collection): bool
proc oauth2Enabled*(c: Collection): bool
proc clearGeneratedCollectionId*(c: Collection)
proc updateGeneratedIdIfExists*(app: App, c: Collection)
proc setGeneratedCollectionId*(c: Collection, id: string)
proc isCollectionNameUnique*(app: App, name: string, excludeId = ""): bool
proc validateCollection*(app: App, c: Collection, original: Collection)

proc createCollectionsTable*(db: DbConn)
proc reloadCollections*(app: App)
proc findCollection*(app: App, nameOrId: string): Collection
proc allCollections*(app: App): seq[Collection]
proc saveCollection*(app: App, c: Collection)
proc deleteCollection*(app: App, c: Collection)
proc importCollections*(app: App, data: JsonNode, deleteMissing: bool)
```

### Records (`coronet/core/records`, `coronet/core/resolver`, `coronet/core/expand`)

```nim
proc newRecord*(c: Collection): Record
proc recordFromRow*(c: Collection, row: Row): Record
proc get*(r: Record, key: string): JsonNode
proc getString*(r: Record, key: string): string
proc getInt*(r: Record, key: string): int
proc getFloat*(r: Record, key: string): float
proc getBool*(r: Record, key: string): bool
proc getStrings*(r: Record, key: string): seq[string]
proc setPassword*(r: Record, plain: string)
proc validatePassword*(r: Record, plain: string): bool
proc email*(r: Record): string
proc verified*(r: Record): bool
proc tokenKey*(r: Record): string
proc refreshTokenKey*(r: Record)
proc isFieldChanged*(r: Record, name: string): bool
proc set*(r: Record, key: string, value: JsonNode)
proc addNewFiles*(r: Record, fieldName: string, files: seq[UploadedFile], mode = "replace")
proc removeFiles*(r: Record, fieldName: string, names: seq[string])
proc recordToJson*(r: Record, showHidden = false): JsonNode
proc validateRecord*(app: App, r: Record)
proc saveRecord*(app: App, r: Record, validate = true, requestInfo: RequestInfo = nil)
proc deleteRecord*(app: App, r: Record, requestInfo: RequestInfo = nil)
proc truncateCollection*(app: App, c: Collection)
proc findRecordById*(app: App, collectionNameOrId, id: string): Record
proc findRecordsByIds*(app: App, collectionNameOrId: string, ids: seq[string]): seq[Record]
proc findFirstRecordByData*(app: App, collectionNameOrId, field: string, value: JsonNode): Record
proc findAuthRecordByEmail*(app: App, collectionNameOrId, email: string): Record
proc countRecords*(app: App, c: Collection, whereSql = "", params: Params = @[]): int

proc newRecordFieldResolver*(app: App, baseCollection: Collection, requestInfo: RequestInfo, allowHiddenFields: bool): RecordFieldResolver
proc allowedFields*(r: RecordFieldResolver): seq[string]
proc setAllowedFields*(r: RecordFieldResolver, newAllowedFields: seq[string])
proc allowHiddenFields*(r: RecordFieldResolver): bool
proc setAllowHiddenFields*(r: RecordFieldResolver, allowHiddenFields: bool)
method updateQuery*(r: RecordFieldResolver, q: var SelectQuery)
method resolve*(r: RecordFieldResolver, field: string): ResolverResult
proc buildRuleFilter*(app: App, c: Collection, rule: string, requestInfo: RequestInfo): tuple[expr: string, params: Params, resolver: RecordFieldResolver]
proc ruleWhere*(app: App, c: Collection, rule: string, requestInfo: RequestInfo): tuple[expr: string, params: Params, resolver: RecordFieldResolver]
proc recordMatchesRule*(app: App, c: Collection, recordId, rule: string, requestInfo: RequestInfo): bool
proc findRecordsByFilter*(app: App, c: Collection, filter: string, sort = "", limit = 0, offset = 0, params: JsonNode = nil): seq[Record]
proc findFirstRecordByFilter*(app: App, c: Collection, filter: string, params: JsonNode = nil): Record
proc canAccessRecord*(app: App, r: Record, requestInfo: RequestInfo, rule: Option[string]): bool
```

`coronet/core/expand` is not re-exported by `coronet`; import it explicitly:

```nim
const MaxExpandDepth* = 6
type ExpandFetchFunc* = proc (relField: RelationField, relIds: seq[string]): seq[Record] {.closure.}
proc recordJson*(r: Record): JsonNode
proc normalizeExpands*(paths: seq[string]): seq[string]
proc expandRecords*(app: App, records: seq[Record], expands: seq[string], fetchFunc: ExpandFetchFunc = nil): Table[string, string] {.discardable.}
proc expandRecord*(app: App, record: Record, expands: seq[string], fetchFunc: ExpandFetchFunc = nil): Table[string, string] {.discardable.}
```

### Tokens, settings, logs, migrations (`core/tokens`, `core/settings`, `core/logs`, `core/migrations`)

```nim
proc newAuthToken*(app: App, r: Record): string
proc newStaticAuthToken*(app: App, r: Record, durationSecs: int64): string
proc newVerificationToken*(app: App, r: Record): string
proc newPasswordResetToken*(app: App, r: Record): string
proc newEmailChangeToken*(app: App, r: Record, newEmail: string): string
proc newFileToken*(app: App, r: Record): string
proc findRecordByToken*(app: App, token: string, tokenTypes: varargs[string]): Record

proc defaultSettings*(): JsonNode
proc validateSettings*(s: JsonNode)
proc redactedSettings*(s: JsonNode): JsonNode
proc saveSettings*(app: App, s: JsonNode)
proc loadSettings*(app: App)

proc createLogsTable*(db: DbConn)
proc flushLogs*(app: App)
proc log*(app: App, level: int, message: string, data: JsonNode = nil)
proc logInfo*(app: App, message: string, data: JsonNode = nil)
proc logWarn*(app: App, message: string, data: JsonNode = nil)
proc logError*(app: App, message: string, data: JsonNode = nil)
proc logDebug*(app: App, message: string, data: JsonNode = nil)
proc logsCleanup*(app: App)

type Migration* = object
  file*: string
  up*: proc (app: App) {.closure.}
  down*: proc (app: App) {.closure.}
proc registerMigration*(file: string, up: proc (app: App), down: proc (app: App) = nil)
proc registeredMigrations*(): seq[Migration]
proc runSystemMigrations*(app: App)
proc runMigrations*(app: App): seq[string]
proc revertMigrations*(app: App, count = 1): seq[string]
```

### Request events (`coronet/core/request`)

```nim
proc setHeader*(e: RequestEvent, key, value: string)
proc json*(e: RequestEvent, status: int, data: JsonNode)
proc str*(e: RequestEvent, status: int, data: string)
proc html*(e: RequestEvent, status: int, data: string)
proc blob*(e: RequestEvent, status: int, contentType: string, data: string)
proc noContent*(e: RequestEvent, status = 204)
proc redirect*(e: RequestEvent, status: int, url: string)
proc stream*(e: RequestEvent, status: int, contentType: string, fn: StreamProc)
proc pathParam*(e: RequestEvent, name: string): string
proc queryParam*(e: RequestEvent, name: string): string
proc hasQueryParam*(e: RequestEvent, name: string): bool
proc header*(e: RequestEvent, name: string): string
proc contentType*(e: RequestEvent): string
proc isSuperuserAuth*(e: RequestEvent): bool
proc parseQueryString*(q: string): seq[(string, string)]
proc parseBody*(e: RequestEvent)
proc body*(e: RequestEvent): JsonNode
proc files*(e: RequestEvent): seq[UploadedFile]
proc filesFor*(e: RequestEvent, fieldName: string): seq[UploadedFile]
proc requestInfo*(e: RequestEvent): RequestInfo
proc bearerToken*(e: RequestEvent): string
```

### Mails (`coronet/core/mails`) and mailer (`coronet/tools/mailer`)

```nim
proc htmlEscape*(s: string): string
proc renderEmailTemplate*(app: App, authRecord: Record, emailTemplate: JsonNode, extraPlaceholders: seq[(string, string)]): tuple[subject, body: string]
var mailTransport*: MailTransportProc
proc sendMail*(app: App, msg: MailMessage)
proc sendRecordAuthAlert*(app: App, authRecord: Record, info: string)
proc sendRecordOTP*(app: App, authRecord: Record, otpId, pass: string)
proc sendRecordPasswordReset*(app: App, authRecord: Record)
proc sendRecordVerification*(app: App, authRecord: Record)
proc sendRecordChangeEmail*(app: App, authRecord: Record, newEmail: string)
```

`MailTransportProc` is `proc (app: App, msg: MailMessage) {.closure.}`. The low-level
mailer exports `SmtpAuthPlain`, `SmtpAuthLogin`, `DefaultTimeoutMs`, `MailAddress`,
`MailAttachment`, `Message`, `SmtpConfig`, `rfc2047Encode`, `encodeHeaderValue`,
`formatAddress`, `formatAddresses`, `qpEncode`, `base64Wrapped`, `dotStuffing`,
`rfc5322Date`, `buildMime`, `sendmail`, `setSocketTimeouts` and `sendSmtp`; see
[Mailer](mailer.md).

### Filesystem (`coronet/core/filesystem`)

```nim
method upload*(fs: FileSystem, content: string, key: string) {.base.}
method read*(fs: FileSystem, key: string): string {.base.}
method exists*(fs: FileSystem, key: string): bool {.base.}
method delete*(fs: FileSystem, key: string) {.base.}
method deletePrefix*(fs: FileSystem, prefix: string) {.base.}
method list*(fs: FileSystem, prefix: string): seq[string] {.base.}
method size*(fs: FileSystem, key: string): int64 {.base.}
method localPath*(fs: FileSystem, key: string): string {.base.}
method attributes*(fs: FileSystem, key: string): FileAttributes {.base.}
proc newLocalFileSystem*(root: string): LocalFileSystem
proc escapeKey*(key: string): string
proc unescapeKey*(key: string): string
proc escapeMetadataKey*(key: string): string
proc escapeMetadataValue*(value: string): string
proc unescapeMetadataKey*(key: string): string
proc unescapeMetadataValue*(value: string): string
proc newS3FileSystem*(client: S3Client): S3FileSystem
proc newS3FileSystem*(bucket, region, endpoint, accessKey, secretKey: string, usePathStyle: bool): S3FileSystem
proc newS3FileSystem*(cfg: JsonNode): S3FileSystem
proc putObjectWithMetadata*(fs: S3FileSystem, key, content: string, contentType = "", metadata: openArray[(string, string)] = @[])
proc recordFileKey*(r: Record, filename: string): string
proc deleteFileWithThumbs*(fs: FileSystem, path: string)
```

The local and S3 variants override the nine base methods above. See
[Filesystem](filesystem.md).

### HTTP server, routes, middleware helpers (`apis/base`, `apis/server`, `apis/middlewares`, `apis/helpers`)

```nim
proc defaultServeConfig*(): ServeConfig
proc registerApiRoutes*(app: App, cfg = defaultServeConfig())
proc installerUrl*(app: App, baseUrl: string): string
proc serve*(app: App, cfg = defaultServeConfig())

proc errorJson*(status: int, message: string, data: JsonNode): JsonNode
proc writeError*(e: RequestEvent, status: int, message: string, data: JsonNode = nil)
proc handleException*(e: RequestEvent, err: ref Exception)
proc dispatch*(app: App, e: RequestEvent)
proc newRequest*(httpMethod, url: string, body = "", headers: HttpHeaders = nil, remoteIp = "127.0.0.1"): Request
proc testRequest*(app: App, httpMethod, url: string, body = "", headers: openArray[(string, string)] = []): Response
proc parseAddress*(address: string): (string, Port)
proc listenAndServe*(app: App, address: string, maxBody = DefaultMaxBody) {.async.}

proc loadAuthToken*(): Middleware[RequestEvent]
proc rejectUnknownToken*(): Middleware[RequestEvent]
proc securityHeaders*(): Middleware[RequestEvent]
proc superuserIPsWhitelist*(): Middleware[RequestEvent]
proc panicRecover*(): Middleware[RequestEvent]
proc exactWildcardMatch*(domain, pattern: string): bool
proc cors*(allowOrigins: seq[string] = @["*"]): Middleware[RequestEvent]
proc bodyLimit*(limitBytes: int64): Middleware[RequestEvent]
proc bodyLimit*(limitBytes: int): Middleware[RequestEvent]
proc rateLimit*(): Middleware[RequestEvent]
proc activityLogger*(): Middleware[RequestEvent]
proc skipSuccessActivityLog*(): Middleware[RequestEvent]
proc SkipSuccessActivityLog*(): Middleware[RequestEvent]
proc requireGuestOnly*(): Middleware[RequestEvent]
proc requireAuth*(collections: varargs[string]): Middleware[RequestEvent]
proc requireSuperuserAuth*(): Middleware[RequestEvent]
proc requireSuperuserOrOwnerAuth*(ownerIdPathParam = "id"): Middleware[RequestEvent]
proc requireSameCollectionContextAuth*(collectionPathParam = "collection"): Middleware[RequestEvent]

proc inherit*[T: RequestEvent](e: RequestEvent, ev: T): T
proc requireCollection*(e: RequestEvent, param = "collection"): Collection
proc remoteIp*(e: RequestEvent): string
proc realIp*(e: RequestEvent): string
proc isIPInList*(ipsOrSubnets: openArray[string], ip: string): bool
```

### CLI (`coronet/cli`)

```nim
const CoronetVersion* = "0.1.0"
proc runCli*(app: App, cmdline: seq[string] = commandLineParams())
```

### Tools re-exported by `coronet` (`security`, `datetime`, `cron`, `hook`, `router`, `mailer`, `multipart`)

```nim
# security
proc randomStringWithAlphabet*(length: int, alphabet: string): string
proc randomString*(length: int): string
proc pseudorandomString*(length: int): string
proc sha256*(s: string): string
proc sha512*(s: string): string
proc md5*(s: string): string
proc hmacSha256Raw*(data, key: string): string
proc hmacSha256*(data, key: string): string
proc equal*(a, b: string): bool
proc base64UrlEncode*(s: string, pad = false): string
proc base64UrlDecode*(s: string): string
proc encrypt*(data: string, key: string): string
proc decrypt*(cipherText: string, key: string): string
proc newJwt*(payload: JsonNode, signingKey: string, durationSecs: int64): string
proc parseJwt*(token: string, verificationKey: string): JsonNode
proc parseUnverifiedJwt*(token: string): JsonNode

# datetime
proc parsePbDate*(s: string): PbDateTime
proc nowPb*(): PbDateTime
proc `$`*(d: PbDateTime): string
proc toUnix*(d: PbDateTime): int64
proc fromUnix*(s: int64): PbDateTime
proc `<`*(a, b: PbDateTime): bool
proc `==`*(a, b: PbDateTime): bool
proc `<=`*(a, b: PbDateTime): bool
proc add*(d: PbDateTime, dur: Duration): PbDateTime
proc add*(d: PbDateTime, interval: TimeInterval): PbDateTime

# cron
proc parseCron*(expr: string): Schedule
proc isDue*(s: Schedule, t: DateTime): bool
proc newCron*(): Cron
proc add*(c: Cron, id, expr: string, fn: proc ())
proc remove*(c: Cron, id: string)
proc removeAll*(c: Cron)
proc jobs*(c: Cron): seq[(string, string)]
proc run*(c: Cron, id: string)
proc tick*(c: Cron, t: DateTime) {.gcsafe.}
proc start*(c: Cron)
proc stop*(c: Cron)

# hook
proc newHook*[T](): Hook[T]
proc next*(e: HookEvent)
proc `bind`*[T](h: Hook[T], handler: HookHandler[T]): string {.discardable.}
proc bindFn*[T](h: Hook[T], fn: proc (e: T)): string {.discardable.}
proc unbind*[T](h: Hook[T], ids: varargs[string])
proc unbindAll*[T](h: Hook[T])
proc len*[T](h: Hook[T]): int
proc trigger*[T: HookEvent](h: Hook[T], e: T, final: proc (e: T) = nil)
proc tagged*[T](h: Hook[T], tags: varargs[string]): TaggedHook[T]
proc `bind`*[T](h: TaggedHook[T], handler: HookHandler[T]): string {.discardable.}
proc bindFn*[T](h: TaggedHook[T], fn: proc (e: T)): string {.discardable.}

# router
proc newRouter*[T](): Router[T]
proc group*[T](g: RouterGroup[T], prefix: string): RouterGroup[T] {.discardable.}
proc route*[T](g: RouterGroup[T], httpMethod, pattern: string, action: proc (e: T)): Route[T] {.discardable.}
proc get*[T](g: RouterGroup[T], pattern: string, action: proc (e: T)): Route[T] {.discardable.}
proc post*[T](g: RouterGroup[T], pattern: string, action: proc (e: T)): Route[T] {.discardable.}
proc patch*[T](g: RouterGroup[T], pattern: string, action: proc (e: T)): Route[T] {.discardable.}
proc put*[T](g: RouterGroup[T], pattern: string, action: proc (e: T)): Route[T] {.discardable.}
proc delete*[T](g: RouterGroup[T], pattern: string, action: proc (e: T)): Route[T] {.discardable.}
proc any*[T](g: RouterGroup[T], pattern: string, action: proc (e: T)): Route[T] {.discardable.}
proc head*[T](g: RouterGroup[T], pattern: string, action: proc (e: T)): Route[T] {.discardable.}
proc options*[T](g: RouterGroup[T], pattern: string, action: proc (e: T)): Route[T] {.discardable.}
proc search*[T](g: RouterGroup[T], pattern: string, action: proc (e: T)): Route[T] {.discardable.}
proc bindMw*[T](g: RouterGroup[T], mw: Middleware[T]): RouterGroup[T] {.discardable.}
proc bindMw*[T](r: Route[T], mw: Middleware[T]): Route[T] {.discardable.}
proc bindMw*[T](r: Router[T], mw: Middleware[T]): Router[T] {.discardable.}
proc bindFn*[T](g: RouterGroup[T], fn: proc (e: T)): RouterGroup[T] {.discardable.}
proc bindFn*[T](r: Route[T], fn: proc (e: T)): Route[T] {.discardable.}
proc bindFn*[T](r: Router[T], fn: proc (e: T)): Router[T] {.discardable.}
proc unbindMw*[T](g: RouterGroup[T], id: string): RouterGroup[T] {.discardable.}
proc unbindMw*[T](r: Route[T], id: string): Route[T] {.discardable.}
proc unbindMw*[T](r: Router[T], id: string): Router[T] {.discardable.}
proc match*[T](r: Router[T], httpMethod, path: string): MatchResult[T]
proc runChain*[T: HookEvent](e: T, middlewares: seq[Middleware[T]], action: proc (e: T))

# mailer
proc rfc2047Encode*(s: string): string
proc encodeHeaderValue*(s: string): string
proc formatAddress*(a: MailAddress, withName = true): string
proc formatAddresses*(list: seq[MailAddress], withName = true): string
proc qpEncode*(s: string): string
proc base64Wrapped*(s: string): string
proc dotStuffing*(payload: string): string
proc rfc5322Date*(dt: DateTime): string
proc buildMime*(m: Message): string
proc sendmail*(m: Message, path = "/usr/sbin/sendmail")
proc setSocketTimeouts*(sock: Socket, readMs, writeMs: int)
proc sendSmtp*(cfg: SmtpConfig, m: Message)
```

`coronet/tools/multipart` is re-exported through `types`:
`parseHeaderParams`, `boundaryFromContentType`, `parseMultipart`, `parseUrlEncoded`.

### Re-exported SQLite and multipart helpers

`coronet/core/types` exports `coronet/db/sqlite` and `coronet/tools/multipart`, so
these are available after `import coronet`:

```nim
# coronet/db/sqlite
const DefaultPragmas*
type
  DbError* = object of CatchableError
    code*: int
  DbValueKind* = enum dvNull, dvInt, dvFloat, dvText, dvBlob
  DbValue* = object
    case kind*: DbValueKind
    of dvNull: discard
    of dvInt: i*: int64
    of dvFloat: f*: float64
    of dvText*: s*: string
    of dvBlob*: b*: seq[byte]
  Row* = object
    cols*: seq[string]
    vals*: seq[DbValue]
  Params* = seq[(string, DbValue)]
  TxCompleteCb* = proc (committed: bool) {.closure.}
  DbConn* = ref object
proc dbValue*(x: int): DbValue
proc dbValue*(x: int64): DbValue
proc dbValue*(x: float): DbValue
proc dbValue*(x: string): DbValue
proc dbValue*(x: bool): DbValue
proc dbValue*(x: seq[byte]): DbValue
proc dbValue*(x: JsonNode): DbValue
proc dbValue*(x: typeof(nil)): DbValue
proc toJson*(v: DbValue): JsonNode
proc `$`*(v: DbValue): string
proc isNull*(v: DbValue): bool
proc getStr*(v: DbValue): string
proc getInt*(v: DbValue): int64
proc getFloat*(v: DbValue): float
proc getBool*(v: DbValue): bool
proc `[]`*(r: Row, col: string): DbValue
proc `[]`*(r: Row, i: int): DbValue
proc toJsonObject*(r: Row): JsonNode
proc openDb*(path: string, pragmas: openArray[string] = DefaultPragmas): DbConn
proc close*(db: DbConn)
proc execScript*(db: DbConn, sql: string)
proc exec*(db: DbConn, sql: string, args: varargs[DbValue]): int64
proc exec*(db: DbConn, sql: string, params: Params): int64
proc query*(db: DbConn, sql: string, args: varargs[DbValue]): seq[Row]
proc query*(db: DbConn, sql: string, params: Params): seq[Row]
proc queryOne*(db: DbConn, sql: string, args: varargs[DbValue]): Option[Row]
proc queryOne*(db: DbConn, sql: string, params: Params): Option[Row]
proc scalar*(db: DbConn, sql: string, args: varargs[DbValue]): DbValue
proc scalar*(db: DbConn, sql: string, params: Params): DbValue
iterator rows*(db: DbConn, sql: string, params: Params): Row
proc lastInsertRowId*(db: DbConn): int64
proc inTransaction*(db: DbConn): bool
proc onTxComplete*(db: DbConn, cb: TxCompleteCb)
proc transaction*(db: DbConn, body: proc ())
proc tableExists*(db: DbConn, name: string): bool
proc tableColumns*(db: DbConn, name: string): seq[string]
proc quoteIdent*(name: string): string
proc backupTo*(db: DbConn, destPath: string)
proc stmtCacheSize*(db: DbConn): int

# coronet/tools/multipart
type
  UploadedFile* = object
    fieldName*, filename*, contentType*, content*, originalName*: string
  FormData* = object
    values*: seq[(string, string)]
    files*: seq[UploadedFile]
proc parseHeaderParams*(s: string): seq[(string, string)]
proc boundaryFromContentType*(ct: string): string
proc parseMultipart*(body, boundary: string): FormData
proc parseUrlEncoded*(body: string): seq[(string, string)]
```

### `coronet/dsl`

```nim
type
  GeoPoint* = object
    lon*, lat*: float
  DslField* = object
    name*, kind*: string
    optionsJson*: string
    target*: string
    maxSelect*: int
  DslCollection* = object
    name*, kind*: string
    optionsJson*: string
    timestamps*: bool
    fields*: seq[DslField]

proc dslCheckCollection*(r: Record, name: string)
proc dslGet*(r: Record, name: string, T: typedesc[string]): string
proc dslGet*(r: Record, name: string, T: typedesc[float]): float
proc dslGet*(r: Record, name: string, T: typedesc[bool]): bool
proc dslGet*(r: Record, name: string, T: typedesc[seq[string]]): seq[string]
proc dslGet*(r: Record, name: string, T: typedesc[JsonNode]): JsonNode
proc dslGet*(r: Record, name: string, T: typedesc[PbDateTime]): PbDateTime
proc dslGet*(r: Record, name: string, T: typedesc[GeoPoint]): GeoPoint
proc dslSet*(r: Record, name: string, v: string)
proc dslSet*(r: Record, name: string, v: float)
proc dslSet*(r: Record, name: string, v: bool)
proc dslSet*(r: Record, name: string, v: seq[string])
proc dslSet*(r: Record, name: string, v: JsonNode)
proc dslSet*(r: Record, name: string, v: PbDateTime)
proc dslSet*(r: Record, name: string, v: GeoPoint)
proc dslSetPassword*(r: Record, name, plain: string)
proc dslBaseRecord*(app: App, name, id: string): Record
proc dslFindRecord*(app: App, name, id: string): Record
proc dslFindRecords*(app: App, name, filter, sort: string, limit, offset: int, params: JsonNode): seq[Record]
proc dslSaveRecord*(app: App, r: Record, uploads: openArray[(string, seq[UploadedFile])])
proc dslDeleteRecord*(app: App, name, id: string)
proc syncDslCollection*(app: App, spec: DslCollection)

macro collection*(name, kind, body: untyped): untyped
macro collection*(name, kind, typeName, body: untyped): untyped
```

`coronet/dsl` also re-exports `std/options`, `std/json`, `datetime`, `multipart`,
`types`, `records` and `migrations`. Each `collection` declaration additionally
generates `const <name>Collection*: DslCollection`, the type `<TypeName>*`, and
`to<TypeName>*`, `apply*(r: Record, p: <TypeName>)`, `toRecord*(p: <TypeName>, app: App): Record`,
`find<TypeName>*(app: App, id: string): Option[<TypeName>]`, `find<Collection>s*(app: App, filter = "", sort = "", limit = 0, offset = 0, params: JsonNode = nil): seq[<TypeName>]`
(or `find<TypeName>List` when the plural name would collide),
`save*(app: App, p: var <TypeName>, uploads: openArray[(string, seq[UploadedFile])] = [])`
and `delete*(app: App, p: <TypeName>)`, plus typed hook binders (`on<TypeName>Create` ...,
see below); see [Typed collections (DSL)](dsl.md).

## See also

- [Embedding Coronet](embedding.md)
- [App lifecycle](app-lifecycle.md)
- [Routing and middlewares](routing.md)
- [Working with records](records.md)
- [Working with collections](collections.md)
- [Migrations](migrations.md)
- [Typed collections (DSL)](dsl.md)
- [Mailer](mailer.md)
- [Hook system (internals)](../internals/hook-system.md)
- [Compatibility with PocketBase](../internals/compatibility.md)
