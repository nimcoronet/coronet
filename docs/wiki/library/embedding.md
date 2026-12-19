# Embedding Coronet
Source: `src/coronet.nim`, `src/coronet_main.nim`, `coronet.nimble`, `src/coronet/apis/base.nim`, `src/coronet/apis/server.nim`, `src/coronet/cli.nim`

Coronet is both the `coronet` standalone server and a Nim library. `import coronet`
gives you the same `App`, collections, records, hooks, router, cron, mailer and
middleware implementations that the server binary uses. The optional `import coronet/dsl`
adds typed collections on top.

## Requirements and imports

`coronet.nimble` declares Nim `>= 2.2.0`, `nimcrypto >= 0.7.0` and `regex >= 0.26.0`,
with `srcDir = "src"` and a `coronet` binary built from `src/coronet_main.nim`.
The repository's `config.nims` sets `--mm:orc`, `-d:ssl` and `--path:src`; TLS
(SMTP STARTTLS / implicit TLS) requires compiling with `-d:ssl`. SQLite is compiled
in from `src/coronet/vendor/sqlite/sqlite3.c`, so no system SQLite library is needed.

Coronet is not in the nimble registry yet. From another project, depend on the git URL
(`requires "https://github.com/nimcoronet/coronet#v0.2.0"`), use Atlas, or add the repository as
a git submodule and put its `src/` on the path; see the README's "Installing" section. The built
dashboard is committed in `src/coronet/ui_dist/`, so it is embedded in library builds automatically.
Inside the repository, compile a library program with `--path:src` (or build from
`src` as a package root). `src/coronet.nim` imports and re-exports:

| Module | What it provides |
|---|---|
| `coronet/core/types` | Core types and constants, `ApiError`, `ValidationError`, error helpers, field/record/request/event types |
| `coronet/core/app` | `newApp`, `bootstrap`, `serve`, `terminate`, `close`, filesystem constructors |
| `coronet/core/fields` | All 14 field types, serialization, validation, field registry |
| `coronet/core/collections`, `collections_db` | Collection model, validation, saving, deleting, importing |
| `coronet/core/records` | Record model, save/delete hooks, finders |
| `coronet/core/resolver` | Record field resolver and API-rule helpers |
| `coronet/core/tokens` | Auth, verification, password reset, email change and file JWT tokens |
| `coronet/core/settings` | Settings defaults, validation, redaction, persistence |
| `coronet/core/logs` | Application logger (`_logs` in `auxiliary.db`) |
| `coronet/core/migrations` | Migration registry, system and user migrations |
| `coronet/core/request` | `RequestEvent` response writers, body parsing, query/path/header accessors |
| `coronet/core/mails` | Record email helpers, template rendering, mailer hooks |
| `coronet/core/filesystem` | Local and S3 filesystem storage |
| `coronet/apis/base` | Route registration, `serve`, `ServeConfig`, installer URL |
| `coronet/apis/server` | HTTP dispatch, exception mapping, `testRequest`, `listenAndServe` |
| `coronet/apis/middlewares` | Built-in CORS, auth, rate-limit, body-limit and logging middlewares |
| `coronet/apis/helpers` | `inherit`, `requireCollection`, IP helpers |
| `coronet/tenants` | Multi-tenant host (`TenantHost`, `serveTenants`) |
| `coronet/cli` | `runCli`, `CoronetVersion` |
| `coronet/tools/security` | Random strings, hashing, base64url, AES-256-GCM, JWT |
| `coronet/tools/datetime` | `PbDateTime` parsing/formatting/arithmetic |
| `coronet/tools/cron` | Cron parser and scheduler |
| `coronet/tools/hook` | Generic hooks and tagged hooks (via `types`) |
| `coronet/tools/router` | Generic router, groups and middleware chain (via `types`) |
| `coronet/tools/mailer` | Low-level MIME builder, `sendmail`, SMTP client (via `mails`) |

`types` also re-exports `std/json`, `std/options`, `std/tables`, `std/httpcore`,
`coronet/db/sqlite`, `coronet/tools/hook`, `coronet/tools/router`,
`coronet/tools/cron` and `coronet/tools/multipart`, so those types and procs are
available after `import coronet`.

Not re-exported by `import coronet`; import them explicitly when needed:

- `coronet/core/expand` (`expandRecords`, `expandRecord`, `recordJson`, `MaxExpandDepth`)
- `coronet/core/tablesync` (`dryRunView`, `inferViewFields`, `createRecordTable`, ...)
- `coronet/tools/[bcrypt, dbindex, fexpr, html2text, inflector, mime, picker,
  randomregex, search, thumbs, zip, s3]`
- individual API modules such as `coronet/apis/files`, `coronet/apis/llms` or
  `coronet/apis/records_crud` if you need their `bind*` procs directly
  (`coronet/apis/base` already registers all standard routes for you).

`import coronet/dsl` is separate and additive; see [Typed collections (DSL)](dsl.md).

## Basic embedding flow

1. Create an `App` with `newApp(AppConfig(...))`. `newApp` performs no I/O; it creates
   the router, cron registry, default settings and all hook objects.
2. Register your hooks, routes, cron jobs and migrations on the `App`.
3. Either call `app.runCli()` (parses command-line arguments and defaults to `serve`),
   call `app.serve(cfg)` (bootstraps, registers the standard routes, triggers
   `onServe` and runs the async HTTP server forever), or drive the lifecycle manually
   with `bootstrap`, `registerApiRoutes`, `testRequest`/`listenAndServe`, and
   `close`/`terminate`.

A complete program:

```nim
import std/[json, strutils]
import coronet

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-data"))

# Custom route, registered once the routes are being set up.
app.onServe.bindFn(proc (e: ServeEvent) =
  e.router.get("/api/hello/{name}", proc (r: RequestEvent) =
    r.json(200, %*{"message": "Hello " & r.pathParam("name")}))
  e.next())

# Untyped record hook: fill a "slug" field before any "posts" record is created.
app.onRecordCreate.tagged("posts").bindFn(proc (e: RecordEvent) =
  if e.record.getString("slug").len == 0:
    e.record.set("slug", %e.record.getString("title").toLowerAscii.replace(" ", "-"))
  e.next())

# A cron job (5-field expression).
app.cron.add("hello", "*/5 * * * *", proc () =
  echo "five minutes passed")

app.runCli()
```

Compile from the repository root with:

```sh
nim c --path:src -o:tmp/wiki_library/embedding tmp/wiki_library/embedding.nim
```

Run it with the normal CLI arguments, for example
`./tmp/wiki_library/embedding serve --http=127.0.0.1:8461 --dir=tmp/wiki_wiki-library-data`.
The same example lives in `examples/custom/main.nim`.

## Configuration objects

### `AppConfig`

`AppConfig` is passed to `newApp`; all fields have zero defaults except `dataDir`,
which defaults to `"data"` in the `newApp` parameter and is forced back to `"data"` if
set to `""`.

| Field | Type | Default | Meaning |
|---|---|---|---|
| `dataDir` | `string` | `"data"` | Directory containing `data.db`, `auxiliary.db`, `storage/` and `backups/` |
| `isDev` | `bool` | `false` | Prints buffered log entries to stderr and unhandled error details/stack traces; in OTP requests it skips the recent-OTP reuse cap and always creates a new OTP record |
| `encryptionEnv` | `string` | `""` | Name of an environment variable holding a 32-byte key; when set, the stored settings JSON is encrypted with AES-256-GCM |
| `queryTimeoutMs` | `int` | `0` | Per-statement SQLite timeout ms; `newApp` normalizes `<= 0` to `DefaultQueryTimeoutMs = 30000`; `bootstrap` passes it to both `openDb` calls (SQLite progress handler; timeout raises `DbError` `SQLITE_INTERRUPT`). |
| `hideStartBanner` | `bool` | `false` | Suppresses the startup banner; combined with `ServeConfig.showStartBanner` (banner shown only if both true). Installer URL still prints when no superuser. |
| `sqliteCacheKb` | `int` | `0` | Per-connection SQLite page cache in KiB (`openDb` `cacheKb`); `0` keeps the default `cache_size = -32000` (32 MB). The multi-tenant host sets 8000 per tenant. |

### `ServeConfig`

`defaultServeConfig()` returns:

```nim
ServeConfig(httpAddr: "127.0.0.1:8090", allowedOrigins: @["*"],
            publicDir: "", indexFallback: true, showStartBanner: true)
```

| Field | Type | Default | Meaning |
|---|---|---|---|
| `httpAddr` | `string` | `"127.0.0.1:8090"` | Listen address passed to `listenAndServe` |
| `allowedOrigins` | `seq[string]` | `@["*"]` | Origins accepted by the CORS middleware; `"*"` allows any origin |
| `publicDir` | `string` | `""` | Directory served at `/` for unmatched GET paths; `""` disables it. CLI `--publicDir` sets it; if not set and `./public` exists, `runCli` uses `"public"` |
| `indexFallback` | `bool` | `true` | For extensionless paths in `publicDir`, serve `publicDir/index.html` when the file is missing |
| `showStartBanner` | `bool` | `true` | Prints the server URL and dashboard URL at startup; combined with `AppConfig.hideStartBanner` (either set to hide suppresses the banner) |

`serve` uses `cfg.httpAddr`; the `address` field on `ServeEvent` is informative and
changing `e.address` does not change the listening address (see
[App lifecycle](app-lifecycle.md)).

## `runCli`

```nim
proc runCli*(app: App, cmdline: seq[string] = commandLineParams())
```

`runCli` parses flags, updates `app.config` (and a local `ServeConfig`) before any
bootstrap, then runs the command. Positional command defaults to `serve`.

| Flag | Effect |
|---|---|
| `--dir=PATH` | Sets `app.config.dataDir` |
| `--http=ADDR` | Sets `ServeConfig.httpAddr` |
| `--origins=LIST` | Sets `ServeConfig.allowedOrigins = LIST.split(',')` |
| `--publicDir=PATH` | Sets `ServeConfig.publicDir`; if omitted, `"public"` is used when that directory exists |
| `--indexFallback[=true]` | Sets `ServeConfig.indexFallback` to `true` when the value is empty or exactly `"true"`, otherwise `false` |
| `--dev` | Sets `app.config.isDev = true` |
| `--encryptionEnv=N` | Sets `app.config.encryptionEnv` |
| `-h`, `--help` | Prints usage and quits with status 0 |
| `-v`, `--version` | Prints `Coronet v0.1.0` (from `CoronetVersion`) and quits with status 0 |
| unknown flag | Prints `Error: unknown flag --<name>` to stderr and quits with status 1 |

Commands:

| Command | Behaviour |
|---|---|
| `serve` (default) | Calls `serve(app, cfg)` |
| `superuser upsert\|create\|update EMAIL PASS` | Bootstraps, creates/updates the auth record in `_superusers` via `newRecord`/`setPassword`/`saveRecord`; `create` fails if it exists, `update` fails if it does not |
| `superuser delete EMAIL` | Bootstraps, deletes the matching `_superusers` record; fails if missing |
| `migrate [up\|down [N]\|history]` | Bootstraps (which applies pending migrations), then runs `runMigrations` (`up`), `revertMigrations(app, N)` (`down`, default 1), or prints the `_migrations.file` rows ordered by `applied, file` (`history`) |
| `version` | Prints `Coronet v0.1.0` |
| `help` | Prints usage |

An unknown superuser action, including `otp`, exits with `unknown superuser action ...`
even though a stale comment in `cli.nim` mentions `superuser otp`.

## Manual lifecycle without `serve`

For tests or custom servers:

```nim
import std/json
import coronet

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-lifecycle", isDev: false))
app.onBootstrap.bindFn(proc (e: BootstrapEvent) =
  e.next()
  echo "bootstrapped=", e.app.bootstrapped,
       " collections=", e.app.allCollections().len)

app.bootstrap()
registerApiRoutes(app)
let res = testRequest(app, "GET", "/api/health")
echo res.status, " ", res.body
echo "has superuser: ", app.hasSuperuser()
echo "storage path: ", app.dataPath("storage")
app.terminate()
```

- `testRequest` (`src/coronet/apis/server.nim`) builds a `Request`, dispatches it
  synchronously without sockets and returns the `Response`; stream responses are not
  executed. `newRequest` builds a standalone `Request` for the same purpose.
- `dispatch(app, e)` routes a `RequestEvent` and converts exceptions to the PocketBase
  error JSON; it never raises.
- `listenAndServe(app, address, maxBody = DefaultMaxBody)` is an async proc that listens
  until the process exits; it expects `bootstrap` to have run and does not register
  routes or start cron. Use it when you want to run your own `asyncdispatch` loop.
- `DefaultMaxBody` (server) is 256 MiB at the socket level; the API's global
  `bodyLimit` middleware defaults to 32 MiB and record routes use a per-collection
  limit (`32 MiB + file/json/editor allowances`).

## Admin UI embedding

The admin UI is embedded at compile time from `src/coronet/ui_dist/`
(`src/coronet/apis/admin_ui.nim`). Compile with:

- `-d:coronetUiDir=/absolute/path` to embed a different build directory, or
- `-d:coronetNoUi` to skip embedding (the `/_/` page then shows a notice telling you
  to build the UI).

## Documentation embedding

`/llm.txt`, `/llms.txt` and `/llms-full.txt` serve docs compiled from `docs/` (`src/coronet/apis/llms.nim`), controlled by `settings.llms.enabled` (default true). `-d:coronetDocsDir=/abs/path` embeds another folder; `-d:coronetNoDocs` embeds nothing (short notice); rebuild after editing docs. See [Installation and building](../getting-started/installation.md#documentation-embedding).

## Limits and divergences

- JavaScript hooks (`pb_hooks`) are available through the opt-in `coronet/jsvm` module
  (the `coronet` binary registers it; `import coronet` alone never compiles QuickJS).
  See [JavaScript hooks](js-hooks.md) for the API, limits and missing pieces. S3 storage
  and thumbnails are implemented; S3 has only been verified against the in-process fake
  S3 in tests, not a real bucket. See `docs/DECISIONS.md` for the current gap list.
- `serve` runs `runForever()` and does not return; the only built-in restart path is
  backup restore triggering `terminate(isRestart = true)`, after which `serve`'s
  terminate handler waits 500 ms and re-executes the current executable with the
  original arguments.
- The library layer is synchronous (handlers, hooks and SQLite calls); only HTTP,
  SSE and large file streaming are async.

## Multi-tenancy

`import coronet` also exports the multi-tenant host API (`src/coronet/tenants.nim`): one
process, many tenants, one SQLite data dir per tenant (`newTenantHost` +
`createTenant`/`getOrOpen` + `serveTenants`), with a per-tenant `configure` callback for
hooks and routes. It is opt-in and does not change single-tenant behaviour. See
[Multi-tenancy](../concepts/multi-tenancy.md) for modes, limits and isolation guarantees.

## See also

- [App lifecycle](app-lifecycle.md)
- [Hooks reference](hooks.md)
- [Routing and middlewares](routing.md)
- [Working with records](records.md)
- [Working with collections](collections.md)
- [Migrations](migrations.md)
- [Typed collections (DSL)](dsl.md)
- [Command line](../getting-started/cli.md)
- [Configuration and the data directory](../getting-started/configuration.md)
- [Compatibility with PocketBase](../internals/compatibility.md)
