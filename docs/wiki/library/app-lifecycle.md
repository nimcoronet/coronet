# App lifecycle
Source: `src/coronet/core/app.nim`, `src/coronet/core/types.nim`, `src/coronet/core/settings.nim`, `src/coronet/core/migrations.nim`, `src/coronet/core/logs.nim`, `src/coronet/apis/base.nim`, `src/coronet/apis/server.nim`

An `App` owns the database handles, settings, collection cache, router, cron
registry, filesystem, realtime clients, log buffer and every hook. `newApp` only
allocates these objects; opening databases and creating schema happens in
`bootstrap`, or implicitly inside `serve`.

## `App` state

| Field | Type | Meaning |
|---|---|---|
| `config` | `AppConfig` | Data directory, `isDev`, `encryptionEnv`, `queryTimeoutMs` (normalized to default 30000 ms when `<= 0`; see [Embedding Coronet](embedding.md)) |
| `db` | `DbConn` | `data.db` connection; `nil` until bootstrap/close |
| `auxDb` | `DbConn` | `auxiliary.db` connection (logs); `nil` until bootstrap/close |
| `settings` | `JsonNode` | Full settings object in PocketBase shape; `newApp` sets `defaultSettings()` |
| `collectionsById`, `collectionsByName` | `Table[string, Collection]` | Collection cache; name key is lower-cased |
| `router` | `Router[RequestEvent]` | The application router |
| `cron` | `Cron` | Cron job registry (created by `newApp`; timer started by `serve`) |
| `store` | `Table[string, JsonNode]` | Free-form in-memory app store (also used internally for flags, rate-limit buckets and temporary data) |
| `filesystem` | `FileSystem` | Set by bootstrap to local `dataDir/storage` or S3 depending on settings |
| `realtimeClients` | `OrderedTable[string, RealtimeClient]` | Connected SSE clients |
| `bootstrapped` | `bool` | Set to `true` at the end of bootstrap; set back to `false` by `close` |
| `pendingLogs` | `seq[LogEntry]` | Buffered log entries not yet written to `_logs` |
| `mailQueue` | `seq[MailMessage]` | Declared on `App` but not used by the current mailer (mail is queued on a background thread outside `App`) |
| `anonymousAuth` | `Table[string, int]` | Coronet extension: anonymous auth config, auth collection name or id → retention days (0 = no cleanup). Set through `enableAnonymousAuth` (see below) or the `--anonymousAuth` CLI flag; never part of the collection JSON or settings |
| hooks | `Hook[...]` | All lifecycle, record, collection, mailer, realtime and request hooks; see [Hooks reference](hooks.md) |

`app.dataPath(parts...)` joins `app.config.dataDir` with the given path parts using
`/`. `app.hasSuperuser()` returns true when `_superusers` contains a record whose email
is not the temporary installer address `"__pbinstaller@example.com"`.

## `newApp`

```nim
proc newApp*(config = AppConfig(dataDir: "data")): App
```

- Forces an empty `config.dataDir` to `"data"` and a `queryTimeoutMs <= 0`
  to `DefaultQueryTimeoutMs` = 30000 ms (PocketBase's default).
- Creates `router = newRouter[RequestEvent]()`, `cron = newCron()` and
  `settings = defaultSettings()`.
- Allocates a fresh `Hook[...]` for every hook field on `App`.
- Binds two internal `onSettingsReload` handlers (both priority `1_000_000`,
  calling `e.next()` first):
  - `id = "__coronetFilesystemRefresh__"`: if `e.app.db != nil`, replaces
    `app.filesystem` with `newFilesystem(app)`.
  - `id = "__coronetAutoBackupCron__"`: calls `loadAutoBackupJob(app)`, which
    registers/replaces the `__pbAutoBackup__` cron job from
    `settings.backups.cron` (or removes it when empty).
- Performs no file or database I/O.

## `bootstrap`

```nim
proc bootstrap*(app: App)
```

If `app.bootstrapped` is already true, it returns immediately. Otherwise it creates a
`BootstrapEvent(app: app)` and runs `app.onBootstrap` with a final callback that
performs, in this order:

1. `createDir(app.config.dataDir)`.
2. Open `dataDir/data.db` as `app.db` and `dataDir/auxiliary.db` as `app.auxDb`
   (`openDb` with the app's `config.queryTimeoutMs`, default pragmas: WAL,
   synchronous NORMAL, foreign keys on, busy timeout 10 s, cache 32 MB, temp
   store memory).
3. `runSystemMigrations(app)`:
   - Creates `_logs` in `auxiliary.db` and its indexes, creates `_migrations` in
     `auxiliary.db` and marks `1640988000_aux_init.go` applied.
   - Creates `_migrations` in `data.db`. On a fresh database (no
     `1640988000_init.go` row) one transaction creates `_collections`, `_params`,
     reloads collections, creates the system collections and marks
     `1640988000_init.go` applied.
4. `loadSettings(app)`: reads `_params` row `id = "settings"`; if missing saves the
   current `app.settings` (defaults if none) as plain JSON; if present parses it
   (decrypting with the `encryptionEnv` key when the stored value is not plain JSON),
   deep-merges it over `defaultSettings()`, and assigns it through `onSettingsReload`.
   Wrong/missing encryption key or invalid stored JSON raises `ValueError`.
5. `reloadCollections(app)`: clears the collection caches and loads every
   `_collections` row ordered by `rowid`.
6. `app.filesystem = newFilesystem(app)`: returns an `S3FileSystem` when
   `settings.s3.enabled` is `true`, otherwise a `LocalFileSystem` rooted at
   `dataDir/storage`.
7. Registers the system cron jobs on `app.cron`:
   - `__pbMFACleanup__` — `0 * * * *`, deletes expired `_mfas` records older than each
     auth collection's `mfa.duration` (default 1800 s) through `deleteRecord`.
   - `__pbOTPCleanup__` — `0 * * * *`, deletes expired `_otps` records older than
     `otp.duration` (default 180 s).
   - `__pbLogsCleanup__` — `0 */6 * * *`, calls `logsCleanup()`.
   - `__pbDBOptimize__` — `0 0 * * *`, runs `PRAGMA wal_checkpoint(TRUNCATE); PRAGMA
     optimize;` on both databases.
   - `loadAutoBackupJob(app)` — registers `__pbAutoBackup__` with
     `settings.backups.cron` when non-empty (removes it when empty). The job
     creates `@auto_pb_backup_<snakecase(appName≤50)>_<UTC timestamp>.zip`
     through `createBackup` (local or S3); failures are logged with
     `logError`. If `settings.backups.cronMaxKeep > 0`, it lists
     `@auto_pb_backup_*`, sorts by modification time descending, keeps the
     newest `cronMaxKeep`, and deletes the rest.
8. `runMigrations(app)`: applies registered user migrations not yet in `_migrations`.
9. Sets `app.bootstrapped = true`.

`onBootstrap` handlers run before the final callback. A handler must call `e.next()`
to open the databases and run the steps above; a handler that stops the chain leaves
`app.bootstrapped == false` with `db`/`auxDb` still `nil`. Exceptions propagate out of
`bootstrap` and leave `bootstrapped` false; database work already done is not rolled
back across steps (each individual migration and table setup uses transactions).

### System collections created by system migrations

`createSystemCollections` saves these collections through `saveCollection`, so
collection hooks run and their record tables are created:

| Collection | Type | System fields / notes |
|---|---|---|
| `_mfas` | base, system | `collectionRef`, `recordRef`, `method`, `created`, `updated`; owner-only list/view rules (`@request.auth.id != '' && recordRef = @request.auth.id && collectionRef = @request.auth.collectionId`); index on `(collectionRef, recordRef)` |
| `_otps` | base, system | `collectionRef`, `recordRef`, `password` (system hidden required bcrypt cost 8), `sentTo` (hidden optional), created/updated; owner rules; index on `(collectionRef, recordRef)` |
| `_authOrigins` | base, system | `collectionRef`, `recordRef`, `fingerprint`, created/updated; owner rules including delete; unique index on `(collectionRef, recordRef, fingerprint)` |
| `_externalAuths` | base, system | `collectionRef`, `recordRef`, `provider`, `providerId`, created/updated; owner rules including delete; unique indexes on `(collectionRef, recordRef, provider)` and `(collectionRef, provider, providerId)` |
| `_superusers` | auth, system | Auth system fields, `authRule = ""`, `authOptions.authToken.duration = 86400`, `oauth2.enabled = false`, `oauth2.providers = []`; all fields marked system |
| `users` | auth, non-system | id `_pb_users_auth_`, `name` text max 255, `avatar` single file accepting `image/jpeg`, `image/png`, `image/svg+xml`, `image/gif`, `image/webp`; list/view/update/delete rules `id = @request.auth.id`, create rule `""`; `created`/`updated` non-system autodates; oauth2 mapped fields `name -> name`, `avatarURL -> avatar` |

Auth collections created by `newCollection(CollectionTypeAuth, ...)` include the
standard `id`, `password`, `tokenKey`, `email`, `emailVisibility`, `verified` fields and
unique indexes on `tokenKey` and on non-empty `email`.

## Settings loading and saving

| Proc | Behaviour |
|---|---|
| `defaultSettings*(): JsonNode` | Full PocketBase settings shape with defaults (meta, logs, smtp, s3, backups, batch, rateLimits, trustedProxy, superuserIPs) |
| `validateSettings*(s: JsonNode)` | Validates a partial or full settings object; raises `ValidationError` with nested field errors. Missing keys are filled from defaults first |
| `redactedSettings*(s: JsonNode): JsonNode` | Deep copy with `smtp.password`, `s3.secret` and `backups.s3.secret` removed (used by GET/PATCH `/api/settings`) |
| `saveSettings*(app: App, s: JsonNode)` | Validates, persists to `_params` id `"settings"` (encrypting with AES-256-GCM when `encryptionEnv` is set and the environment variable is non-empty), then assigns `app.settings` through `onSettingsReload` |
| `loadSettings*(app: App)` | Loads/merges settings as described in bootstrap step 4; fires `onSettingsReload` |

Empty S3 secrets are omitted from the stored JSON. A change saved via `saveSettings`
(including through the settings API) triggers the internal filesystem refresh hook and
the auto-backup cron reload hook, so switching local/S3 storage or changing
`backups.cron` / `backups.cronMaxKeep` takes effect without restarting;
`app.newBackupsFilesystem()` is built on demand from current settings. The auto-backup
job uses the same `createBackup(app, name)` implementation (now in `core/app.nim`) as
the backups API.

## Logging

`LogLevelDebug = -4`, `LogLevelInfo = 0`, `LogLevelWarn = 4`, `LogLevelError = 8`.

- `log(app, level, message, data = nil)` drops entries when `settings.logs.maxDays <= 0`
  or `level < settings.logs.minLevel`. Otherwise it copies `data`, adds
  `__created = $nowPb()` and appends to `app.pendingLogs`; at 200 entries it flushes.
  In `isDev` mode it also prints one line to stderr.
- `logDebug`, `logInfo`, `logWarn`, `logError` call `log` with the corresponding level.
- `flushLogs(app)` writes buffered entries to `_logs` in one transaction on `auxDb`
  (using the stored `__created` timestamp) and clears the buffer; errors are printed to
  stderr. Before writing, messages are cut to 8000 bytes and `data` is limited to
  `settings.logs.maxDataSize` (default 16384 when 0): oversized data is reduced to the
  complete top-level JSON members that fit plus `"__pb_truncated__": true`.
- `logsCleanup(app)` flushes, then deletes logs older than `settings.logs.maxDays`
  (all logs when `maxDays <= 0`).
- `serve` starts a background async loop that calls `flushLogs` every 2 seconds.
- `_logs` columns: `id`, `level`, `message`, `data`, `created`, with indexes on level,
  message and UTC-hour expression of created.

## Shutdown and restart

```nim
proc close*(app: App)
proc terminate*(app: App, isRestart = false)
```

- `close(app)`: if `app.db` is `nil`, returns immediately. Otherwise flushes logs closes
  `db` and `auxDb`, sets both to `nil`, and sets `bootstrapped = false`. It does not
  delete data or files and does not close realtime clients explicitly.
- `terminate(app, isRestart = false)`: triggers `onTerminate` with
  `TerminateEvent(app: app, isRestart: isRestart)`. Its final callback calls
  `app.close()`. If a handler does not call `e.next()`, the app is not closed.
- `serve` binds an `onTerminate` handler that calls `e.next()` and, when
  `e.isRestart` is true, waits 500 ms and calls `execv` on the current executable with
  the original arguments (on POSIX; exits with status 1 if re-exec fails).
- `restoreBackup` swaps the data dir and calls `terminate(isRestart = true)`; the
  re-exec then starts a fresh process against the restored data.

## `serve` sequence

```nim
proc serve*(app: App, cfg = defaultServeConfig())
```

1. `app.bootstrap()`.
2. `registerApiRoutes(app, cfg)` — idempotent per `App` (uses
   `app.store["__routesRegistered"]`): binds the global middlewares and all standard
   `/api/...`, admin UI `/_/{path...}`, and static `/{path...}` routes (see
   [Routing and middlewares](routing.md)).
3. Binds the `onTerminate` re-exec handler described above.
4. Triggers `onServe` with `ServeEvent(app: app, router: app.router,
   address: cfg.httpAddr)`. Handlers run before the final callback, which:
   - prints the start banner (unless `cfg.showStartBanner` is false);
   - if `app.hasSuperuser()` is false, prints the installer URL created by
     `installerUrl(app, base)`. `installerUrl` creates/reuses the temporary superuser
     `__pbinstaller@example.com` with a random password and returns
     `baseUrl & "/_/#/pbinstall/" & token` where `token` is a 30-minute static auth
     token; while the record hooks registered by the APIs are installed, creating a
     different superuser deletes the installer record;
   - calls `app.cron.start()` (aligned to the next minute boundary);
   - starts the 2-second log flush loop;
   - starts `app.listenAndServe(cfg.httpAddr)` as an async task.
5. Calls `runForever()` and never returns.

A hook that stops the `onServe` chain prevents the banner, cron start, flush loop and
HTTP listener; `runForever()` is still entered. The final callback listens on
`cfg.httpAddr` and requests are dispatched through `app.router`; `e.router` is the same
object as `app.router`, so add routes by mutating it, but changing `e.address` or
replacing `ServeEvent.router` with a different router object has no effect.

`registerApiRoutes(app, cfg)` can also be called directly without `serve` (for
`testRequest`, a custom server, or before `bootstrap`); it only registers routes,
middlewares and internal hooks.

## `deleteExpiredAuthRecords`

```nim
proc deleteExpiredAuthRecords*(app: App, systemCollection, section: string,
                               defaultDuration: int64)
```

Iterates auth collections, reads `<section>.duration` from `authOptions` falling back
to `defaultDuration`, selects records in `systemCollection` whose `collectionRef`
matches and `created < now - duration`, and deletes each through `deleteRecord` so
record hooks and file cleanup run. It is the implementation behind the MFA and OTP
cleanup cron jobs and runs even when MFA/OTP is disabled.

## `enableAnonymousAuth`

```nim
# from coronet/apis/records_anonymous.nim
proc enableAnonymousAuth*(app: App, collection: string,
                          retentionDays = DefaultAnonymousRetentionDays)  # 30
```

Enables the [anonymous auth](../concepts/anonymous-auth.md) extension (a Coronet
addition, not in PocketBase) for `collection` (auth collection name or id; config stored
in `app.anonymousAuth`, never in the collection JSON). May be called before or after
`bootstrap()`:

- Before bootstrap, the validation and collection fix-up run from an `onBootstrap`
  handler (priority `1_000_000`, after the regular bootstrap work, so migrations have run
  and the collection exists).
- On an already-bootstrapped app it runs immediately.

Startup fails with a clear `ValueError` when the collection does not exist, is not an
auth collection, is a system collection (`_superusers`), or has MFA enabled. The setup
adds the regular `anonymous` bool field (logged info) and makes a required `email` field
optional (logged warn), registers the hourly `__coronetAnonymousCleanup__` cron job
(`retentionDays = 0` disables that collection's cleanup) and — together with
`bindRecordAnonymousApi` (called by `registerApiRoutes`) — installs idempotent hooks that
reject client-supplied `anonymous` body fields on create/update and treat
`auth-refresh` of anonymous records as activity. Raises `ValueError` for an empty
collection name or negative `retentionDays`.

## Skeleton for a custom embedded server

```nim
import std/json
import coronet

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-serve"))
app.onServe.bindFn(proc (e: ServeEvent) =
  e.router.get("/api/ping", proc (r: RequestEvent) =
    r.json(200, %*{"pong": true}))
  e.next())
app.serve()   # bootstrap + standard routes + onServe + HTTP server forever
```

To stop programmatically instead of running forever, use `bootstrap` +
`registerApiRoutes` + your own `waitFor app.listenAndServe(...)`, then call
`app.terminate()`.

## See also

- [Embedding Coronet](embedding.md)
- [Hooks reference](hooks.md)
- [Routing and middlewares](routing.md)
- [Migrations](migrations.md)
- [Anonymous auth](../concepts/anonymous-auth.md)
- [Settings](../concepts/settings.md)
- [Logs](../concepts/logs.md)
- [Cron jobs](../concepts/crons.md)
- [Database layer](../internals/database.md)
