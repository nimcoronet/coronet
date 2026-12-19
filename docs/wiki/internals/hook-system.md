# Hook system

Source: `src/coronet/tools/hook.nim`, `src/coronet/tools/router.nim`, `src/coronet/core/types.nim`, `src/coronet/core/app.nim`, `src/coronet/core/records.nim`, `src/coronet/core/collections_db.nim`, `src/coronet/core/settings.nim`, `src/coronet/core/mails.nim`, `src/coronet/apis/base.nim`, `src/coronet/apis/records_crud.nim`, `src/coronet/apis/records_auth.nim`, `src/coronet/apis/collections.nim`, `src/coronet/apis/realtime.nim`, `src/coronet/apis/files.nim`, `src/coronet/apis/settings.nim`, `src/coronet/apis/batch.nim`, `src/coronet/db/sqlite.nim`

Coronet replaces PocketBase's Go/JS event hooks with Nim closures. Every hook is an instance of the generic `Hook[T]` holding an ordered list of handlers. Handlers run synchronously in priority order and must call `e.next()` to pass control to the next handler and ultimately the final callback. Request handling uses the same `next()` chaining mechanism for its middleware chains.

## Hook mechanics

```nim
type
  HookEvent* = ref object of RootObj
    nextFn*: proc () {.closure.}
  HookHandler*[T] = object
    id*: string
    priority*: int                      # lower runs first; stable for ties
    fn*: proc (e: T) {.closure.}
  Hook*[T] = ref object
    handlers: seq[HookHandler[T]]
    idCounter: int
```

API (`tools/hook.nim`):

| Proc | Behavior |
|---|---|
| `newHook[T]()` | Creates an empty hook. |
| `bind(h, HookHandler[T])` / `bindFn(h, fn)` | `bindFn` creates an anonymous handler with `priority = 0` and empty id. Both generate a unique id (`h1`, `h2`, ... per hook) when `id` is empty and return the id (discardable). A non-empty `id` that already exists replaces that handler in place; otherwise the handler is appended. Handlers are kept in ascending priority order using a stable insertion sort (equal priorities preserve registration/replacement order). |
| `unbind(h, ids...)` | Removes the handler matching each id (searching from the end, removing the first match per id). |
| `unbindAll(h)` | Clears all handlers. |
| `len(h)` | Number of registered handlers. |
| `trigger(h, e, final = nil)` | Runs the chain of registered handlers followed by `final` (if non-nil). `e.nextFn` is saved, a continuation chain is built so each `Handler`/`final` calls the next, and `e.nextFn` is restored in a `finally` block so nested triggers on the same event type are safe. Exceptions propagate. |
| `next(e)` | Calls `e.nextFn` if set; no-op at the end or nil event. |

Semantics:

- Every handler is responsible for calling `e.next()`. If a handler returns without calling it, the chain stops and neither later handlers nor the `final` callback run. A handler can therefore short-circuit a request, suppress validation, skip default behavior, or write its own response.
- A handler can mutate the event (for example change a record, replace a field, set `e.auth`, adjust a response) before calling `e.next()`, or raise an `ApiError`/`ValidationError`/other exception to abort. Exceptions unwind through `trigger`; the HTTP layer converts them to error responses (see [Request pipeline](request-pipeline.md)).
- `final` callbacks are the core's default implementation (for example validation in `onRecordValidate`, DB persistence in `onRecordCreateExecute`, response writing in request hooks). They run only if every handler reached the end by calling `e.next()`.
- `trigger` with a nil hook: the core helpers (`fireHook`, `triggerCollectionHook`) call `final` directly if the hook is nil; a normal `newApp` always initializes all hooks.

### Tagged hooks

`tagged(h, tags...)` returns a lightweight `TaggedHook[T]` view over the base `Hook[T]`. Binding through the view (`bind` / `bindFn`) wraps the handler:

- If the event's `tags(e)` (resolved via a `tags` proc overload for `T`) contains at least one of the view's tags, the handler runs normally.
- Otherwise the wrapper automatically calls `e.next()`, skipping the handler.
- A view with no tags always runs.
- Handlers bound through a tagged view live on the base hook and share its id/priority ordering; `unbind` is done on the base hook with the returned id.

Tagged event types defined in `core/types.nim`:

| Event | Tags |
|---|---|
| `RecordEvent`, `RecordEnrichEvent`, `RecordErrorEvent` (inherits `RecordEvent`) | `[collection.id, collection.name]` |
| `CollectionEvent` | `[collection.id, collection.name]` |
| `MailerRecordEvent` | `[collection.id, collection.name]` of `e.record` |
| `RecordRequestEvent`, `RecordsListRequestEvent`, `RecordAuthRequestEvent`, `RecordAuthFlowRequestEvent`, `FileTokenRequestEvent`, `FileDownloadRequestEvent` | `[collection.id, collection.name]` (for `FileTokenRequestEvent`, from `e.record.collection`) |

Other events (lifecycle, request types without collection tags, realtime client events, mailer global event) have no `tags` overload and are bound untagged (using `tagged` on them would not compile).

Example:

```nim
import std/[json, strutils]
import coronet

let app = newApp(AppConfig(dataDir: "tmp/hook-example"))

# Only runs for the "posts" collection (by id or name).
app.onRecordCreate.tagged("posts").bindFn(proc (e: RecordEvent) =
  if e.record.getString("slug").len == 0:
    e.record.set("slug", %e.record.getString("title").toLowerAscii.replace(" ", "-"))
  e.next())

# Higher priority handlers can run before/after normal ones with explicit ids.
app.onRecordCreate.bind(HookHandler[RecordEvent](
  id: "audit",
  priority: -100,
  fn: proc (e: RecordEvent) =
    echo "creating ", e.record.collection.name
    e.next()))

app.runCli()
```

## Lifecycle hooks

All created by `newApp`:

| Hook | Event fields | When / default final |
|---|---|---|
| `onBootstrap` | `BootstrapEvent(app)` | `bootstrap()` wraps opening DBs, system migrations, settings/collections/filesystem loading, system cron registration, migration running, and `bootstrapped = true` in the final callback. |
| `onServe` | `ServeEvent(app, router, address)` | `serve()` uses it to allow route additions before the server starts; final prints the banner, prints installer URL if needed, starts cron, log flush loop and `listenAndServe`, then `runForever()`. |
| `onTerminate` | `TerminateEvent(app, isRestart)` | `terminate()` final calls `app.close()`. `serve()` adds its own terminate handler that re-execs on restart after `e.next()`. |
| `onSettingsReload` | `SettingsReloadEvent(app)` | Fired by `loadSettings` and `saveSettings` with a final callback assigning `app.settings`. The default internal handler (`FilesystemRefreshHookId`, priority `1_000_000`) calls `e.next()` then rebuilds `app.filesystem` from the current settings (when `app.db` is open). |

`newApp` binds the filesystem refresh handler; all other handlers are registered by the application or by API modules at route registration time (e.g. installer cleanup, auth system hooks, realtime event broadcast).

## Record model hooks

Fields on `RecordEvent`: `app`, `record`, `requestInfo` (nil outside a request). Error events (`RecordErrorEvent`) add `error: ref Exception`. Tags are the collection id and name. All are initialized in `newApp`.

Hook execution order in `saveRecord(app, r, validate = true, requestInfo = nil)` (each phase is wrapped by its generic model hook, e.g. `onModelCreate` → `onRecordCreate`, `onModelValidate` → `onRecordValidate`, `onModelAfterCreateSuccess` → `onRecordAfterCreateSuccess`; see [Hooks reference](../library/hooks.md#generic-model-hooks)):

1. If `r.isNew`, `preCreateAutogen` runs **before** any model hook: fills empty text fields that have `autogeneratePattern` using `generateRandomByPattern`, and generates an auth record's `tokenKey` if empty (using the tokenKey field's `autogeneratePattern` or a random 50-char string).
2. For creates:
   - `onRecordCreate` (final callback: validate if `validate`, then `onRecordCreateExecute` final runs the save).
   - Chained inside that final: `onRecordValidate` (final: field validation) runs inside the `onRecordCreate` final before `onRecordCreateExecute` when validation is enabled.
   - `onRecordCreateExecute` (final: `performSaveExecute` — field `onRecordSave` hooks/autodates, autogenerate token refresh, cross-auth id check, uploads, SQL INSERT inside a transaction).
   - `onRecordAfterCreateSuccess` on outermost transaction commit; `onRecordAfterCreateError` on immediate failure or on outermost rollback.
3. For updates (same shape):
   - `onRecordUpdate` → (validation chain if enabled) → `onRecordUpdateExecute` → `onRecordAfterUpdateSuccess` / `onRecordAfterUpdateError`.
4. Deletes:
   - `onRecordDelete` → `onRecordDeleteExecute` (final: verifies record is existing with non-empty id, then transaction { DELETE + relation cascades }) → `onRecordAfterDeleteSuccess` / `onRecordAfterDeleteError`.

Important details:

- Validation hooks (`onRecordValidate`) run only when `validate = true`; its final callback runs per-field `validateValue`. If a handler does not call `next()`, validation and the rest of the create/update chain stop.
- `onRecordAfter*Success` hooks and deletion of replaced/old stored files are deferred through `app.db.onTxComplete` (see [Database layer](database.md)):
  - Outside a transaction `onTxComplete` runs the callback immediately with `committed = true`.
  - Inside a transaction (including nested savepoints and `POST /api/batch`), callbacks registered by successful saves/deletes run only after the **outermost** transaction commits. If the outermost transaction rolls back, the callbacks run with `committed = false`: newly uploaded files for that save are deleted, create records are marked `isNew = true` again, and the corresponding `onRecordAfter*Error` hook is fired with an error whose message is `"the transaction was rolled back"` instead of the success hook. For deletes the record files are kept on rollback.
  - A savepoint rollback fires the after-error callbacks registered inside that savepoint immediately (not the success hooks).
- On immediate errors before/within execute (validation failure, DB error, hook exception), the save path fires `onRecordAfterCreateError` or `onRecordAfterUpdateError` (errors in error hooks are swallowed) and re-raises the original exception.
- `onRecordEnrich` fires from the API response layer for each record being serialized (see `apis/records_crud.nim` `triggerRecordEnrichHooks`); handlers can set custom visibility/data on the record (`customVisibility`, `customData`, `ignoreEmailVisibility`). Realtime also triggers enrich for broadcast records.
- Deleting/updating cascaded relation records invokes the normal record hooks recursively through `saveRecord`/`deleteRecord`.
- Generic `onModel*` hooks wrap the record and collection hooks below (order diagrams and tagging in [Hooks reference](../library/hooks.md#generic-model-hooks)); `onBackupCreate` / `onBackupRestore` cover backups. See [Compatibility](compatibility.md).

Record model hooks list: `onRecordCreate`, `onRecordCreateExecute`, `onRecordAfterCreateSuccess`, `onRecordAfterCreateError`, `onRecordUpdate`, `onRecordUpdateExecute`, `onRecordAfterUpdateSuccess`, `onRecordAfterUpdateError`, `onRecordDelete`, `onRecordDeleteExecute`, `onRecordAfterDeleteSuccess`, `onRecordAfterDeleteError`, `onRecordValidate`, `onRecordEnrich`.

## Collection model hooks

`CollectionEvent` fields: `app`, `collection`; tags are collection id and name. All initialized in `newApp`.

`saveCollection(app, c)` order:

1. Determine existing row by id/lower-case name (when `created` is set); set `created`/`updated`, `normalizeCollection`, auth options defaults.
2. `onCollectionValidate` with final `validateCollection(app, c, orig)`. If validation is disabled (internal import path), this hook is skipped.
3. Rotate `authToken.secret` if an existing auth collection's `authRule` changed.
4. `onCollectionCreate` (new) or `onCollectionUpdate` (existing), whose final callback in one transaction handles view fields/view creation, row insert/update, and `syncRecordTable`; then reloads the collection cache. The hook runs before the DB write, so handlers can modify the collection before it is persisted.
5. On success: `onCollectionAfterCreateSuccess` or `onCollectionAfterUpdateSuccess`. On error during step 4, cache reload is attempted, after-success hooks are skipped, and the exception propagates. There are no collection after-error hooks in `App`.
6. Dependent view collections whose inferred fields changed are re-saved best-effort (errors ignored).

`deleteCollection(app, c)` refuses system collections/relation references/view dependencies; runs `onCollectionDelete` whose final callback transaction drops the record table/view, checks views and deletes the `_collections` row, reloads cache; on success fires `onCollectionAfterDeleteSuccess`. Errors reload cache and propagate; after-success is skipped.

Collection hooks: `onCollectionValidate`, `onCollectionCreate`, `onCollectionAfterCreateSuccess`, `onCollectionUpdate`, `onCollectionAfterUpdateSuccess`, `onCollectionDelete`, `onCollectionAfterDeleteSuccess`.

## Mailer hooks

Fields: `MailerEvent` has `app`, `message: MailMessage`; `MailerRecordEvent` (inherits `MailerEvent`) adds `record`, `meta` and is tagged with the record's collection id/name.

- `onMailerSend` fires in `sendMail(app, msg)` around the final transport send. The default transport (`defaultMailTransport`) builds a payload from the message and the current `smtp` settings and sends it to a background worker thread through a channel; if `mailTransport` is overridden (tests/library) that transport is called synchronously instead. Handlers can modify `e.message` or swallow the send by not calling `e.next()`.
- Record mail hooks fire in the corresponding `mails` helpers before `sendMail`:
  - `onMailerRecordVerificationSend` (`meta: {token}`)
  - `onMailerRecordPasswordResetSend` (`meta: {token}`)
  - `onMailerRecordEmailChangeSend` (`meta: {token, newEmail}`)
  - `onMailerRecordOTPSend` (`meta: {otpId, password}`; the helper also updates the OTP record's `sentTo` after sending)
  - `onMailerRecordAuthAlertSend` (`meta: {info}` escaped)
- Initialized in `newApp`: `onMailerSend`, `onMailerRecordAuthAlertSend`, `onMailerRecordPasswordResetSend`, `onMailerRecordVerificationSend`, `onMailerRecordEmailChangeSend`, `onMailerRecordOTPSend`.

## Realtime hooks

- `onRealtimeConnectRequest` (`RealtimeConnectRequestEvent`: `client: RealtimeClient`, `idleTimeoutMs`): fired when an SSE client connects (GET `/api/realtime`); the default flow writes the `PB_CONNECT` event and starts the connection loop. `e.next()` must be called to proceed.
- `onRealtimeSubscribeRequest` (`RealtimeSubscribeRequestEvent`: `client`, `subscriptions: seq[string]`): fired when a client sends POST `/api/realtime` subscriptions; final applies subscription updates and writes a response.
- `onRealtimeMessageSend` (`RealtimeMessageEvent`: `app`, `client`, `name` SSE event name, `data` serialized payload): fired for each message about to be sent to a client; handlers can inspect/change the message.

## Request and API hooks

These are triggered inside API handlers with the request context copied via `inherit(e, derivedEvent)` (which copies `app`, `request`, `response`, `auth`, `bodyData`, `bodyFiles`, `store`, `parsedBodyFlag`). The final callback typically writes the response. Collection-scoped events are tagged by collection id and name (see table above).

Record hooks:

| Hook | Event | Triggered by |
|---|---|---|
| `onRecordsListRequest` | `RecordsListRequestEvent` (`collection`, `records`, `result`) | `GET /api/collections/{collection}/records` list/search |
| `onRecordViewRequest` | `RecordRequestEvent` (`collection`, `record`) | `GET .../records/{id}` |
| `onRecordCreateRequest` | `RecordRequestEvent` | `POST .../records` |
| `onRecordUpdateRequest` | `RecordRequestEvent` | `PATCH .../records/{id}` |
| `onRecordDeleteRequest` | `RecordRequestEvent` | `DELETE .../records/{id}` |
| `onRecordAuthRequest` | `RecordAuthRequestEvent` (`collection`, `record`, `token`, `meta`, `authMethod`) | Successful auth response helpers (password, oauth2, otp, refresh, impersonate flows) |
| `onRecordAuthWithPasswordRequest` | `RecordAuthFlowRequestEvent` (`collection`, `record`, `data`) | `POST .../auth-with-password` |
| `onRecordAuthWithOAuth2Request` | `RecordAuthFlowRequestEvent` | `POST .../auth-with-oauth2` |
| `onRecordAuthWithOTPRequest` | `RecordAuthFlowRequestEvent` | `POST .../auth-with-otp` |
| `onRecordAuthRefreshRequest` | `RecordAuthFlowRequestEvent` | `POST .../auth-refresh` |
| `onRecordRequestOTPRequest` | `RecordAuthFlowRequestEvent` | `POST .../request-otp` |
| `onRecordRequestPasswordResetRequest` | `RecordAuthFlowRequestEvent` | `POST .../request-password-reset` |
| `onRecordConfirmPasswordResetRequest` | `RecordAuthFlowRequestEvent` | `POST .../confirm-password-reset` |
| `onRecordRequestVerificationRequest` | `RecordAuthFlowRequestEvent` | `POST .../request-verification` |
| `onRecordConfirmVerificationRequest` | `RecordAuthFlowRequestEvent` | `POST .../confirm-verification` |
| `onRecordRequestEmailChangeRequest` | `RecordAuthFlowRequestEvent` | `POST .../request-email-change` |
| `onRecordConfirmEmailChangeRequest` | `RecordAuthFlowRequestEvent` | `POST .../confirm-email-change` |

Collection hooks:

| Hook | Event | Triggered by |
|---|---|---|
| `onCollectionsListRequest` | `CollectionsListRequestEvent` (`collections`, `result`) | `GET /api/collections` |
| `onCollectionViewRequest` | `CollectionRequestEvent` (`collection`) | `GET /api/collections/{collection}` |
| `onCollectionCreateRequest` | `CollectionRequestEvent` | `POST /api/collections` |
| `onCollectionUpdateRequest` | `CollectionRequestEvent` | `PATCH /api/collections/{collection}` |
| `onCollectionDeleteRequest` | `CollectionRequestEvent` | `DELETE /api/collections/{collection}` |

Other API hooks:

| Hook | Event | Triggered by |
|---|---|---|
| `onSettingsListRequest` | `SettingsRequestEvent` (`oldSettings`, `newSettings`) | `GET /api/settings` |
| `onSettingsUpdateRequest` | `SettingsRequestEvent` | `PATCH /api/settings` |
| `onFileTokenRequest` | `FileTokenRequestEvent` (`record`, `token`) | `POST /api/files/token` (after auth check and token generation, before the response; final writes `{"token": ev.token}`) |
| `onFileDownloadRequest` | `FileDownloadRequestEvent` (`collection`, `record`, `fileField`, `servedPath`, `servedName`) | `GET /api/files/{collection}/{recordId}/{filename}` (before opening/sending the file; final invokes the stream) |
| `onBatchRequest` | `BatchRequestEvent` (`batch`) | `POST /api/batch` (before executing the batch transaction) |

All of the hooks listed above are initialized empty in `newApp`.

## Middleware chain vs hooks

Router middlewares use the same `e.next()` model (`tools/router.nim` `runChain`), but they are not `Hook[T]` instances. They have `id`, `priority`, `fn` and are flattened/sorted per matched route. A middleware that doesn't call `e.next()` stops the chain before the route action (used for auth failures by raising, CORS preflight by writing 204 and returning, and activity logger wrapping `next()` to log after completion). See [Request pipeline](request-pipeline.md).

## Transaction completion callbacks

`DbConn.onTxComplete(cb(committed: bool))` is the low-level primitive behind deferred record hooks and post-commit file cleanup; it is not an `App` hook and does not live in `Hook[T]`. Details and savepoint behavior are in [Database layer](database.md#transactions-savepoints-and-completion-callbacks). Registering a callback inside an open transaction defers it to the outermost commit/rollback; outside a transaction it executes immediately with `committed = true`. Callback exceptions are logged and never propagate into the transaction.

## See also

- [Hooks reference](../library/hooks.md)
- [Architecture](architecture.md)
- [Request pipeline](request-pipeline.md)
- [Database layer](database.md)
- [Records](../concepts/records.md)
- [Collections](../concepts/collections.md)
- [Email](../concepts/email.md)
- [Realtime](../concepts/realtime.md)
