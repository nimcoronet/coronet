# Architecture

Source: `src/coronet_main.nim`, `src/coronet.nim`, `src/coronet/core/app.nim`, `src/coronet/core/types.nim`, `src/coronet/apis/base.nim`, `src/coronet/apis/server.nim`, `src/coronet/apis/admin_ui.nim`, `src/coronet/apis/llms.nim`, `src/coronet/cli.nim`, `src/coronet/core/mails.nim`, `src/coronet/core/logs.nim`, `src/coronet/core/migrations.nim`, `src/coronet/db/sqlite3_ffi.nim`

Coronet is a PocketBase-compatible backend written in Nim 2.4. It targets the PocketBase v0.23+ REST/realtime API (reference source snapshot v0.43.1) so the official `pocketbase` JS SDK works unchanged. It compiles to a single self-contained binary (vendored SQLite 3.55.0, embedded admin UI) and can also be imported as a Nim library.

## Runtime model

- One OS thread runs a `std/asyncdispatch` event loop with `std/asynchttpserver` (vendored as `src/coronet/vendor/asynchttpserver.nim`, unchanged except that a request without `Content-Length` gets an empty body instead of `411`). The HTTP server accepts requests, maps each to an App through a request resolver (single-tenant mode: a fixed App; see [Multi-tenancy](../concepts/multi-tenancy.md)) and then calls `app.dispatch(e)` **synchronously** (wrapped in `{.cast(gcsafe).}`).
- Request handlers, hooks and database calls are synchronous plain closures, not `{.async.}`. SQLite writes are serialised. Only the HTTP server, realtime SSE fan-out, and file streaming are async.
- A response may carry a `stream` callback (`proc(sock: AsyncSocket): Future[void]`) in `Response.stream`. For SSE and large file downloads the server writes the status line and headers, sets `Connection: close` if absent, awaits the callback, then closes the socket.
- Outbound email is queued to a background `Thread` fed by a `Channel[string]` in `core/mails.nim`; SMTP/sendmail work runs off the event loop, while mailer hooks fire synchronously before queueing (see [Hook system](hook-system.md)).
- Errors are Nim exceptions. `dispatch` catches `CatchableError` and `Defect` and converts them to PocketBase error JSON via `handleException`:
  - `ApiError` → `{"data": <data or {}>, "message": <message>, "status": <status>}`; `errorJson` passes the message and every nested validation `message` through `sentenize` (trim, uppercase first character, append `.` unless it ends with `.`, `?` or `!`).
  - `ValidationError` → status 400, message `"An error occurred while validating the submitted data."`, `data` = the errors object.
  - Any other exception → status 500, message `"Something went wrong while processing your request."`; in dev mode (`AppConfig.isDev`) the error message and stack trace are printed to stderr.
- Logs are buffered in `App.pendingLogs` and flushed to `auxiliary.db` every 200 entries, every 2 seconds by a serve loop, on `close()`, and before log API reads/cleanup. In dev mode `core/logs.log` also prints each entry to stderr. Log filtering uses `settings.logs.maxDays` (0 disables logging) and `settings.logs.minLevel`.

## Source layout

```
src/coronet_main.nim            thin binary entry: newApp() + runCli()
src/coronet.nim                 public library module (re-exports core, apis, cli, tools)
src/coronet/
  db/
    sqlite3_ffi.nim             raw SQLite C bindings, compile flags for vendored sqlite3.c
    sqlite.nim                  DbConn, DbValue, Row, exec/query, named/positional params,
                                statement cache, savepoint transactions, onTxComplete, backupTo
    query.nim                   SelectQuery builder and dbx-style SQL template normalization
  tools/
    security.nim                random, hashes, HMAC, base64url, AES-GCM, JWT HS256
    bcrypt.nim                  bcrypt hash/verify
    hook.nim                    generic Hook[T], TaggedHook[T], next() chaining
    router.nim                  generic Router[T], groups, path params/wildcards, middlewares
    multipart.nim, mime.nim     HTTP body and MIME parsing/sniffing
    datetime.nim                PocketBase DateTime parse/format
    cron.nim                    cron expression parser and scheduler
    picker.nim                  ?fields= picker (including :excerpt)
    inflector.nim               snakecase, columnify, ucFirst, singularize, sentenize
    fexpr.nim, search.nim       filter parser and filter/sort -> SQL compiler
    mailer.nim                  SMTP/sendmail client and message model
    thumbs.nim                  stb-based image thumbnails
    s3.nim                      SigV4 S3 client (uploader/multipart, list, errors)
    dbindex.nim                 CREATE INDEX parse/build helpers
    html2text.nim, randomregex.nim, zip.nim, inflate.nim (pure-Nim RFC 1951 deflate)
  core/
    types.nim                   shared types: App, Collection, Field subclasses, Record,
                                Event types, config, errors
    fields.nim                  14 field type implementations and validation/DB mapping
    collections.nim             collection model, JSON, defaults, validation
    collections_db.nim          collection persistence, cache, hooks, import
    tablesync.nim               record table sync and view query/field inference
    records.nim                 record model, persistence, hooks, cascade delete, finders
    resolver.nim                record field resolver and API rule evaluation
    expand.nim                  relation/back-relation expansion
    settings.nim                settings defaults, validation, redaction, encryption, reload
    migrations.nim              system tables/collections and user migration registry/runner
    logs.nim                    buffered logging and cleanup in auxiliary.db
    filesystem.nim              local and S3 filesystems
    mails.nim                   email templates, mailer helpers, background sender
    request.nim                 RequestEvent helpers: response writers, body parsing, requestInfo
    tokens.nim                  auth/file/verification/reset/email-change tokens
  apis/
    server.nim                  HTTP server adapter, dispatch, error conversion, testRequest
    base.nim                    route registration, installer, serve(), re-exec on restart
    admin_ui.nim                embedded admin UI at /_/, installer page
    middlewares.nim             CORS, auth loading, rate limit, body limit, activity logger, etc.
    helpers.nim                 inherit, requireCollection, realIp/remoteIp, IP/CIDR matching
    health.nim, settings.nim, collections.nim, records_crud.nim, records_auth.nim,
    realtime.nim, files.nim, logs.nim, crons.nim, batch.nim, backups.nim, llms.nim
  cli.nim                       parseopt CLI (serve, superuser, migrate, version)
  tenants.nim                   multi-tenant host: resolver, LRU, per-tenant open/evict
  dsl.nim                       optional typed-collections macro (not imported by core/apis)
  vendor/sqlite/, vendor/stb/   vendored SQLite amalgamation and stb libraries (C, compiled in)
ui/                             Vite + React + Bootstrap dashboard (embedded into binary)
tests/                          std/unittest suites and tests/e2e differential harness
docs/                           specs, PocketBase notes, wiki
```

Package dependencies are limited to the Nim compiler (`>= 2.2.0`), `nimcrypto` and `regex` (`coronet.nimble`). Internal modules are imported by category path (for example `import coronet/core/[app, records]` or `import coronet/apis/server`).

The public `coronet` module exports `core/[types, app, fields, collections, collections_db, records, resolver, tokens, settings, logs, migrations, request, mails, filesystem]`, `apis/[base, server, middlewares, helpers]`, `tenants`, `cli`, and `tools/[security, datetime, cron, hook, router, mailer]`. The optional typed-collections DSL lives in `coronet/dsl` and must be imported explicitly.

## App lifecycle

`newApp(config = AppConfig(dataDir: "data"))` constructs an `App` with no I/O:

- Validates/falls back an empty `dataDir` to `"data"`; normalizes `queryTimeoutMs <= 0` to `DefaultQueryTimeoutMs = 30000` ms.
- Creates `Router[RequestEvent]`, `Cron`, and `defaultSettings()` in memory, and initializes every hook empty (see [Hook system](hook-system.md)).
- Binds two priority-`1_000_000` `onSettingsReload` handlers (each calls `e.next()` first): `FilesystemRefreshHookId` rebuilds `app.filesystem` via `newFilesystem(app)` when `app.db` is open; `__coronetAutoBackupCron__` calls `loadAutoBackupJob(app)` to register/replace/remove `__pbAutoBackup__` from `settings.backups.cron`.

`bootstrap()` is idempotent (`bootstrapped` flag). It triggers `onBootstrap` with a final callback that performs, in order:

1. `createDir(dataDir)`.
2. Open `data.db` into `app.db` and `auxiliary.db` into `app.auxDb`, using `DefaultPragmas` (with the `cache_size` pragma replaced by `app.config.sqliteCacheKb` KiB when it is > 0) and `app.config.queryTimeoutMs` (set per-statement SQLite progress-handler timeout; `DefaultQueryTimeoutMs = 30000`).
3. `runSystemMigrations(app)`:
   - `auxiliary.db`: creates `_logs` table/indexes if not exists, creates `_migrations`, marks `1640988000_aux_init.go`.
   - `data.db`: creates `_migrations`; if `1640988000_init.go` is not yet marked, in one transaction creates `_collections`, `_params`, system collections (`_superusers`, `_externalAuths`, `_mfas`, `_otps`, `_authOrigins`, default `users` collection with id `_pb_users_auth_`), and marks the init migration.
4. `loadSettings()` from `_params` id `settings` (merged over defaults; persists defaults if missing; decrypts if `encryptionEnv` is configured).
5. `reloadCollections()` into `app.collectionsById` and `app.collectionsByName` (lower-cased names).
6. `app.filesystem = newFilesystem(app)` (local `dataDir/storage` or S3 per `settings.s3`).
7. Registers system cron jobs:
   - `__pbMFACleanup__` at `0 * * * *` deletes expired `_mfas` records using each auth collection's `mfa.duration` (default 1800s).
   - `__pbOTPCleanup__` at `0 * * * *` deletes expired `_otps` records using `otp.duration` (default 180s).
   - `__pbLogsCleanup__` at `0 */6 * * *` runs `logsCleanup()`.
   - `__pbDBOptimize__` at `0 0 * * *` runs `PRAGMA wal_checkpoint(TRUNCATE); PRAGMA optimize;` on both DBs.
   - `__pbAutoBackup__` only when `settings.backups.cron` is non-empty (`loadAutoBackupJob`): creates `@auto_pb_backup_<snakecase(appName≤50)>_<UTC timestamp>.zip` and prunes older auto backups to `cronMaxKeep` by modification time.
8. Runs pending registered user migrations (`runMigrations`).
9. Sets `bootstrapped = true`.

Because `onBootstrap` handlers wrap the final callback, a handler that does not call `e.next()` stops the default bootstrap work (same chain semantics as all hooks).

`close()` stops the cron scheduler (`app.cron.stop()`), flushes logs, closes `db` and `auxDb`, nils them and resets `bootstrapped = false`. `terminate(app, isRestart = false)` triggers `onTerminate` with a final callback that calls `app.close()`.

`hasSuperuser()` counts `_superusers` rows whose email is not the temporary installer email `__pbinstaller@example.com`.

## Serving and lifecycle events

`serve(app, cfg = defaultServeConfig())`:

1. Calls `app.bootstrap()`.
2. Calls `registerApiRoutes(app, cfg)`. This marks `app.store["__routesRegistered"] = true` so it is idempotent per app; binds the installer cleanup hook (deletes the temporary installer superuser after any other `_superusers` record is created); binds global middlewares and all `/api` groups plus `/_/` and the static `/{path...}` route.
3. Binds an `onTerminate` handler that, when `e.isRestart` is true, schedules an async 500 ms delay (to let an in-flight response finish) and on POSIX calls `execv(getAppFilename(), original argv)`; if `execv` fails it writes `[coronet] restart failed: ...` and exits 1. Non-POSIX exits 1. This implements the re-exec after backup restore.
4. Triggers `onServe` with a `ServeEvent(app, router, address)`. The default final callback:
   - Prints the startup banner unless `cfg.showStartBanner` is false or `app.config.hideStartBanner` is true: server base URL, REST API URL, Dashboard URL.
   - If `not app.hasSuperuser()`, creates/reuses the temporary installer superuser (`email = "__pbinstaller@example.com"`, random 30-character password), creates a 30-minute static auth token (`newStaticAuthToken`), and prints `http://<base>/_/#/pbinstall/<token>`.
   - Starts the cron scheduler (`app.cron.start()`).
   - Starts an async loop that calls `app.flushLogs()` every 2 seconds.
   - Starts `app.listenAndServe(cfg.httpAddr)`.
5. Calls `runForever()` to run the async event loop until exit.

`ServeConfig` fields (with defaults): `httpAddr = "127.0.0.1:8090"`, `allowedOrigins = @["*"]`, `publicDir = ""`, `indexFallback = true`, `showStartBanner = true`. When `publicDir` is non-empty and exists, it serves static files at `/{path...}` with directory `index.html` handling and optional SPA fallback; otherwise unmatched GET paths answer 404 JSON with `"File not found."` like PocketBase's static route.

### Multi-tenant serving

`serveTenants(host, address)` (`src/coronet/tenants.nim`) serves many tenants from one process, opt-in and separate from the single-tenant flow above: every accepted request is first mapped to a tenant App by a `RequestResolver` (subdomain or path prefix, from operator config only), then dispatched through that App's router unchanged. It runs one log-flush loop and one idle-sweep loop for the whole host; each open tenant's cron runs while it stays open. A restore never re-execs the process — it evicts just that tenant ~500 ms later and the next request reopens it. The open-tenant lifecycle (LRU, pinning, failure 503s, `maxOpen`/idle limits) is documented in [Multi-tenancy](../concepts/multi-tenancy.md).

## Data directory layout

| Path under `dataDir` | Contents |
|---|---|
| `data.db` | Main SQLite database: `_collections`, `_params`, `_migrations`, system collections and their tables (`_superusers`, `_externalAuths`, `_mfas`, `_otps`, `_authOrigins`, `users`) and one table or view per user collection |
| `auxiliary.db` | Auxiliary SQLite database: `_logs` and its own `_migrations` |
| `storage/` | Local uploaded files when S3 storage is disabled (`<collectionId>/<recordId>/<storedName>`, thumbnail cache under `thumbs_<filename>/`) |
| `backups/` | Local backup zip archives when backups S3 is disabled |

The directory is created during bootstrap (`dataDir` itself) and by SQLite open when parent directories are missing. When S3 is enabled in settings for files or backups, the corresponding local directory is not used for new storage.

## CLI

`runCli(app, cmdline = commandLineParams())` parses options with `std/parseopt` before bootstrap. Flags:

| Flag | Effect |
|---|---|
| `--dir=PATH` | Sets `app.config.dataDir` (default `data`) |
| `--http=ADDR` | Sets serve address (default `127.0.0.1:8090`) |
| `--origins=LIST` | Comma-separated CORS allowed origins (default `*`) |
| `--publicDir=PATH` | Static directory served at `/`; if not supplied and a `public` directory exists in the current working directory, it is used |
| `--indexFallback[=bool]` | Enables SPA fallback for the public directory (default true; an empty value or `true` enables it) |
| `--dev` | Sets `app.config.isDev = true` (verbose log/SQL error output) |
| `--encryptionEnv=VAR` | Name of environment variable holding a 32-character settings encryption key |
| `-h` / `--help`, `-v` / `--version` | Print usage/version and exit 0 |

Unknown flags fail with `Error: unknown flag --<name>` and exit 1. The first positional argument is the command (default `serve`), the rest are command arguments:

- `serve` — runs `serve(app, cfg)`.
- `superuser upsert|create|update EMAIL PASSWORD` — bootstraps, finds the superuser by email (case-insensitive), creates or updates it, sets the password and calls `saveRecord`; `create` fails if the email exists, `update` fails if it does not; validation errors exit 1 with `failed to save superuser: <errors>`.
- `superuser delete EMAIL` — deletes an existing superuser via `deleteRecord`.
- `migrate [up|down [N]|history]` — bootstraps (which applies pending migrations automatically); `up` runs and prints applied migrations, `down` reverts `N` (default 1) migrations that have a down proc, `history` prints `_migrations.file` ordered by `applied, file`. There is a usage line `coronet superuser otp EMAIL` in the header comment, but `superuserCmd` does not implement an `otp` action.
- `version` — prints `Coronet v0.1.0`.
- `help` — prints usage.

`CoronetVersion = "0.1.0"` matches `coronet.nimble`.

## HTTP server and embedded admin UI

`apis/server.nim` exposes:

- `dispatch(app, e)` — routes the request through `app.router.match(method, path)`. If matched it sets `pathParams` and runs the flattened middleware chain plus route action with `runChain` (`e.next()` semantics). If not matched it still runs all root middlewares and a final handler that raises 405 `"Method Not Allowed."` on method mismatch or 404 `"The requested resource wasn't found."`. If the handler wrote nothing the response status becomes 204. Exceptions are converted by `handleException`.
- `testRequest(app, method, url, body, headers)` — in-process request/response without sockets, used by unit tests; stream responses are not executed.
- `registerApiRoutes` also binds `GET /llm.txt`, `/llms.txt`, `/llms-full.txt` (`apis/llms.nim`) serving compile-time docs per `settings.llms.enabled`.
- `newRequest` — parses URL/method/query/headers, sets `remoteIp` and `realIp` to the socket IP (`127.0.0.1` in tests).
- `singleAppResolver(app)` — the `RequestResolver` used by single-tenant mode: every request maps to `app`, paths unchanged.
- `listenAndServeResolved(resolver, address, maxBody = DefaultMaxBody)` — the HTTP loop itself: each accepted request goes through `handleHttpResolved`, which calls `resolver(method, Host header, path, rawQuery)` **before** any `RequestEvent` exists and then either dispatches the returned App at the returned path (recording `request.basePath`), answers the resolver's own response (301 prefix redirect; 404 no-tenant; 503 tenant unavailable / too many active), or 500 on an unexpected resolver exception. The returned `finish` callback runs once the response — including a stream — is fully written (used by the multi-tenant host to unpin in-flight counting).
- `listenAndServe(app, address, maxBody = DefaultMaxBody)` — thin wrapper over `listenAndServeResolved(singleAppResolver(app), ...)` with unchanged single-tenant behaviour.
- `parseAddress(address)` — splits on the last `:`; a missing colon defaults the port to 8090.

`apis/admin_ui.nim` embeds `src/coronet/ui_dist/` at compile time and serves it at `/_/` via `GET /_/{path...}` (details in [Developing the dashboard](../admin-ui/development.md)).

## Library usage and static conventions

A library program imports `coronet`, constructs an `App` with `newApp(AppConfig(...))`, registers custom routes/hooks/crons, and calls `runCli()` or `serve()`. A compilable example is in `examples/custom/main.nim`:

```nim
import std/[json, strutils]
import coronet, coronet/dsl

collection posts, base:
  title:     text(required = true, max = 200)
  slug:      text
  published: bool
  listRule = ""
  viewRule = ""

let app = newApp(AppConfig(dataDir: "tmp/example_data"))

app.onServe.bindFn(proc (e: ServeEvent) =
  e.router.get("/api/hello/{name}", proc (r: RequestEvent) =
    r.json(200, %*{"message": "Hello " & r.pathParam("name")}))
  e.next())

app.onRecordCreate.tagged("posts").bindFn(proc (e: RecordEvent) =
  if e.record.getString("slug").len == 0:
    e.record.set("slug", %e.record.getString("title").toLowerAscii.replace(" ", "-"))
  e.next())

app.cron.add("hello", "*/5 * * * *", proc () =
  echo "five minutes passed")

app.runCli()
```

Conventions used throughout the codebase: Nim 2.4 with `--mm:orc`, 2-space indentation, `std/` imports, UTC timestamps in PocketBase text format via `tools/datetime`, JSON via `std/json` (insertion order preserved), `DbError`/`ValidationError`/`ApiError` exceptions, and no mutable module globals other than the user migration registry and process-unique parameter counter (state lives on `App`).

## See also

- [Database layer](database.md)
- [Request pipeline](request-pipeline.md)
- [Hook system](hook-system.md)
- [Testing](testing.md)
- [Compatibility with PocketBase](compatibility.md)
- [App lifecycle](../library/app-lifecycle.md)
- [Embedding Coronet](../library/embedding.md)
- [Command line](../getting-started/cli.md)
- [Configuration and the data directory](../getting-started/configuration.md)
