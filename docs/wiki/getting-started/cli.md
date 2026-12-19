# Command line

Source: `src/coronet/cli.nim`, `src/coronet/apis/base.nim`, `src/coronet/apis/server.nim`, `src/coronet/core/migrations.nim`, `src/coronet/core/app.nim`

The `coronet` binary is a thin wrapper around the library: `src/coronet_main.nim` creates
`newApp()` and calls `app.runCli()`. Library programs can call the same `runCli*(app, cmdline)` proc
with a different default `AppConfig`. The version constant is `CoronetVersion* = "0.2.0"`.

## Usage

`coronet help`, `coronet --help` and `coronet -h` print this text (exit code 0):

```
Coronet v0.2.0 - PocketBase compatible backend in a single binary

Usage:
  coronet serve [flags]                  start the web server (default command)
  coronet superuser upsert EMAIL PASS    create or update a superuser
  coronet superuser create EMAIL PASS    create a superuser
  coronet superuser update EMAIL PASS    change a superuser password
  coronet superuser delete EMAIL         delete a superuser
  coronet migrate [up|down N|history]    run/revert registered migrations
  coronet typegen --lang=ts|kotlin [--out=FILE] [--package=P] [--serializable]
                                         generate TypeScript/Kotlin types for the collections
  coronet tenants serve|create|list|delete|migrate ...
                                         manage multiple tenants (see: coronet tenants --help)
  coronet version                        print the version

Flags:
  --dir=PATH         data directory (default "data")
  --http=ADDR        HTTP address (default "127.0.0.1:8090")
  --origins=LIST     comma separated CORS allowed origins (default "*")
  --publicDir=PATH   directory served at "/" (default "public" if it exists)
  --indexFallback    serve publicDir/index.html for unknown paths (default true)
  --dev              verbose logging (prints logs and SQL errors)
  --encryptionEnv=N  env var holding a 32 chars key used to encrypt the settings
  --anonymousAuth=LIST
                     comma separated auth collections with anonymous auth
                     enabled (optional :days retention per entry, e.g. users:7,guests:0)
  --hooksDir=PATH    JS hooks directory (default parent(dataDir)/pb_hooks)
  --hooksWatch       restart on JS hooks file changes (default true; =false disables)
  --hooksPool=N      accepted for PocketBase compatibility (ignored)
  --hooksTimeout=MS  per JS invocation timeout in milliseconds (default 30000; 0 = none)
```

The comment at the top of `src/coronet/cli.nim` also lists `coronet superuser otp EMAIL`, but there
is no `otp` action in the implementation: it answers `Error: unknown superuser action otp` (see
[Superuser](#superuser)).

## Argument parsing

- Flags may appear before or after the command and its arguments. The first positional argument is
  the command; if there is none, the command is `serve`. Remaining positional arguments are passed
  to that command.
- Long options accept a value attached with `=` or `:`:
  `--dir=/var/lib/coronet` or `--dir:/var/lib/coronet`. A space-separated value is **not** parsed
  as the flag's value: `--dir /var/lib/coronet` sets `--dir` to the empty string and treats
  `/var/lib/coronet` as an extra positional argument (ignored by `serve`). Always attach values.
- `-h`, `--h`, `--help` and `-v`, `--v`, `--version` are accepted as flags and handled during
  parsing: they print the usage or `Coronet v0.2.0` and `quit(0)` immediately, even if a command
  follows them.
- `fail(msg)` writes `Error: <msg>` to stderr and exits with code 1. Unknown long/short options
  produce `Error: unknown flag --<key>` (for example `-d` is reported as `--d`); unknown commands
  produce `Error: unknown command <cmd>` followed by the full usage. Nim runtime exceptions (for
  example an uncaught `ValueError` or a bind error) print a Nim stack trace and exit nonzero.

### Flags

| Name | Type | Default | Description |
|---|---|---|---|
| `--dir=PATH` | string | `"data"` | Sets `AppConfig.dataDir`. The directory is created during bootstrap. Relative paths are resolved against the process working directory. `--dir=` assigns the empty string directly to `app.config.dataDir` (unlike `newApp(AppConfig(dataDir: ""))`, which normalizes it to `"data"`), so `--dir=` places `data.db` etc. in the working directory; avoid it. |
| `--http=ADDR` | string | `"127.0.0.1:8090"` | Listen address for `serve`. `parseAddress` splits at the last `:`: `host:port`; a value without `:` uses port `8090`; `:port` gives an empty host (passes `""` to the listener, i.e. all interfaces). The server is plain HTTP only; there are no TLS/HTTPS/certificate flags. |
| `--origins=LIST` | comma-separated strings | `"*"` | Sets `ServeConfig.allowedOrigins` to `split(',')` (no whitespace trimming). CORS matches exact origins, `*`, or wildcard patterns (e.g. `https://*.example.com`; a `*`/`?` glob fallback is also supported). `*` answers `Access-Control-Allow-Origin: *`; a matched origin is echoed. Every response gets `Vary: Origin`. Preflight `OPTIONS` requests for allowed origins answer `204` with `Access-Control-Allow-Methods: GET,HEAD,PUT,PATCH,POST,DELETE` and echo `Access-Control-Request-Headers`; disallowed origins get no allow headers (preflight still answers `204` without them, non-preflight continues normally). |
| `--publicDir=PATH` | string | `"public"` if a directory named `public` exists in the current working directory when `--publicDir` is not passed; otherwise disabled | Directory served at `/` for `GET` (and `HEAD`) `/{path...}`. Resolved with `absolutePath` from the working directory. If the path is set but does not exist, or is empty, no static files are served and unmatched routes answer `404` with `{"data":{},"message":"File not found.","status":404}`. See [Public directory](configuration.md#public-directory). |
| `--indexFallback[=BOOL]` | bool | `true` | With `publicDir` active, serves `<publicDir>/index.html` for unknown paths that have no file extension when `<publicDir>/index.html` exists (SPA fallback). The flag is true when it has no value or the value is exactly `true`; any other non-empty value (for example `--indexFallback=false`) disables it. |
| `--dev` | bool | `false` | Sets `AppConfig.isDev = true`. Accepted log entries are also printed to stderr as `[DEBUG|INFO|WARN|ERROR] message data`, unhandled request-handler exceptions print a stack trace to stderr, and OTP requests create a new OTP instead of reusing a recent one. Settings `logs.minLevel`/`logs.maxDays` still filter what is logged. HTTP 500 responses always hide internal error messages. |
| `--encryptionEnv=VAR` | string | `""` | Sets `AppConfig.encryptionEnv` to the **name** of the environment variable holding the 32-byte settings encryption key. See [Configuration](configuration.md#settings-encryption). |
| `--anonymousAuth=LIST` | comma-separated entries | disabled | Enables the [anonymous auth](../concepts/anonymous-auth.md) extension for the listed auth collections. Each entry is `<collection>` or `<collection>:<days>` (retention days for the hourly cleanup; default 30; `0` disables cleanup for that collection), e.g. `users` or `users:7,guests:0`. Whitespace around entries is stripped. Invalid input (bad/non-integer/negative days, more than one `:`, empty name) fails with `Error: --anonymousAuth: ...` and exit 1. The collections are validated during bootstrap: each must exist, be an auth collection and not use MFA, otherwise startup fails with a clear `anonymous auth: ...` error (the `anonymous` bool field is added and a required `email` field is made optional automatically). |
| `--hooksDir=PATH` | string | `parent(dataDir)/pb_hooks` | JS hooks directory. With the default `--dir=data` the default is `./pb_hooks` (sibling of the data directory), resolved to an absolute path. A missing directory disables JS hooks without error (no QuickJS VM is created). Applied to `serve`, `superuser` and `migrate`; also accepted by the `tenants` parser and applied to every tenant. See [JavaScript hooks](../library/js-hooks.md). |
| `--hooksWatch[=BOOL]` | bool | `true` | Poll the hooks directory every second; on a file change logs a warning, sets `app.store["__restartRequested"] = true` and calls `terminate(isRestart = true)` (the CLI re-execs itself). `--hooksWatch=false` disables. Invalid values fail `Error: --hooksWatch: expected true or false ...`. |
| `--hooksPool=N` | non-negative integer | `15` | Accepted for PocketBase compatibility and **ignored** (Coronet runs one QuickJS VM per `App`). Invalid/negative values fail flag parsing. |
| `--hooksTimeout=MS` | non-negative integer | `30000` | Per top-level JS invocation timeout in milliseconds; `0` disables the timeout. Coronet extension flag. Invalid/negative values fail flag parsing. |
| `--h`, `--help`, `-h` | flag | — | Print usage and exit 0. |
| `--v`, `--version`, `-v` | flag | — | Print `Coronet v0.2.0` and exit 0. |

## Commands

### `serve`

`coronet serve [flags]` is the default command when no command is given. It calls
`app.bootstrap()`, registers all API and UI routes (idempotent per app), installs the restart
handler, triggers `app.onServe` (routes added by hooks, start cron scheduler, start a 2-second log
flush loop, start the HTTP server) and runs forever.

Startup output (from `ServeConfig.showStartBanner`, true for the CLI; a library can turn it off with
`ServeConfig.showStartBanner = false` or `AppConfig.hideStartBanner = true`):

```
Coronet server started at http://127.0.0.1:8090
├─ REST API:  http://127.0.0.1:8090/api/
└─ Dashboard: http://127.0.0.1:8090/_/
```

If `--http` starts with `:`, the displayed base uses `127.0.0.1` followed by the address (for
example `:8090` displays `http://127.0.0.1:8090`). If the listener fails (for example the address is
already in use), Nim raises an unhandled `OSError` and the process exits.

When `app.hasSuperuser()` is false (no `_superusers` record other than the temporary
`__pbinstaller@example.com`), `serve` prints the installer URL as well:

```
(!) Launch the URL below in the browser to create your first superuser account:
http://127.0.0.1:8090/_/#/pbinstall/<token>
```

The URL uses the base derived from `--http` with scheme `http://`; behind a reverse proxy use your
public URL with the same path/fragment (`/_/#/pbinstall/<token>`). See
[Installer URL flow](configuration.md#installer-url-flow).

Other `serve` behavior:

- The default socket body cap is `DefaultMaxBody = 256 MiB` (`apis/server.nim`); the global body
  limit middleware enforces 32 MiB for most routes.
- Requests are handled synchronously on one `asyncdispatch` loop; only HTTP I/O, SSE and file
  streaming are async. Background mail sending uses a thread.
- On successful backup restore (API or library), `restoreBackup` sets
  `app.store["__restartRequested"]` and calls `app.terminate(isRestart = true)`. The CLI `serve`
  installs an `onTerminate` handler that waits 500 ms and, under `when defined(posix)`, re-executes
  the current executable (`getAppFilename()`) with the original `commandLineParams()` via `execv`;
  the PID stays the same. On non-POSIX platforms it just exits with code 1. A library app that calls
  `app.serve(...)` gets the same handler. A library app that drives its own server (or calls
  `restoreBackup` directly) only gets `app.store["__restartRequested"] = true` and
  `terminate(isRestart = true)` and must restart itself.
- Coronet does **not** install a SIGINT/SIGTERM handler calling `App.terminate`/`close`. Stopping the
  process relies on SQLite WAL recovery; buffered logs are flushed every 2 seconds and whenever the
  buffer reaches 200 entries.
- Extra positional arguments after `serve` are ignored (but see the flag-parsing warning above).

### `superuser`

```
coronet superuser upsert EMAIL PASSWORD [--dir=PATH]
coronet superuser create EMAIL PASSWORD [--dir=PATH]
coronet superuser update EMAIL PASSWORD [--dir=PATH]
coronet superuser delete EMAIL [--dir=PATH]
```

Every action calls `app.bootstrap()` first, which creates/initializes the data directory and
databases if necessary. It looks up the `_superusers` collection and finds the record by email.

| Action | Behavior | Failure messages |
|---|---|---|
| `upsert EMAIL PASSWORD` | Creates a new superuser record if the email is not found, sets the password, saves. If found, sets the new password and saves. Prints `Successfully saved superuser "EMAIL"!` | Missing args: `missing arguments` + usage; missing password: `missing password`; validation failure: `failed to save superuser: <JSON errors>` (for example a password shorter than 8 characters gives `{"password":{"code":"validation_min_text_constraint","message":"Must be at least 8 character(s)."}}`). |
| `create EMAIL PASSWORD` | Same as upsert, but fails if the email already exists. | `superuser already exists`; other errors as above. |
| `update EMAIL PASSWORD` | Changes the password of an existing superuser. | `superuser not found`; other errors as above. |
| `delete EMAIL` | Deletes the superuser record. Prints `Successfully deleted superuser "EMAIL"!`. Because the API compatibility hooks are not registered for CLI commands, this can delete the last remaining superuser (the API's "can't delete the only existing superuser" guard does not apply). | `superuser not found`. |

Unknown actions (including `otp`) produce `Error: unknown superuser action <action>`. If
`args.len < 2` (for example `coronet superuser` or `coronet superuser upsert`), it prints
`Error: missing arguments` followed by the usage and exits 1.

### `migrate`

```
coronet migrate [up|down [N]|history] [--dir=PATH]
```

The default action is `up`. `migrateCmd` calls `app.bootstrap()` first; bootstrap already applies
all pending registered user migrations via `runMigrations(app)`. The `coronet` binary itself
registers no user migrations (only the built-in system migrations run during bootstrap).

| Action | Behavior |
|---|---|
| `up` | Calls `runMigrations(app)` and prints `Applied <file>` for each newly applied registered migration, or `No new migrations to apply.` if none. Because bootstrap already ran migrations, this normally prints only the "No new migrations" line. |
| `down [N]` | `N` defaults to 1. Reverts the last `N` applied registered user migrations in reverse file-name order (`registeredMigrations()` is sorted by `file`): runs the migration's `down` proc if it is non-nil, deletes its row from `_migrations`, and prints `Reverted <file>` for each. It ignores `_migrations` rows whose file is not registered in the running binary; with the stock binary no user migrations are registered, so it prints nothing and exits 0. `N` is parsed with `parseInt`; a non-integer raises an uncaught `ValueError`. |
| `history` | Queries `SELECT file, applied FROM \`_migrations\` ORDER BY applied, file` on `data.db` and prints each migration `file` name (one per line; timestamps are not printed). This includes the system init file `1640988000_init.go`; the separate `_migrations` table in `auxiliary.db` is not shown. |
| anything else | `Error: unknown migrate action <action>`, exit 1. |

Migrations are registered in Nim code with `registerMigration(file, up, down)` and stored in the
`_migrations` table of `data.db`; see [Migrations](../library/migrations.md). Note that because
`serve` (and every other command) runs bootstrap, a migration reverted with `migrate down` while
still registered is re-applied by the next bootstrap/serve.

### `typegen`

```text
coronet typegen --lang=ts|kotlin [--out=FILE] [--package=NAME] [--serializable] [--dir=PATH]
```

Bootstraps the app from `--dir` and prints TypeScript interfaces (with a `TypedPocketBase` type for
the JS SDK) or Kotlin data classes for the collections, to `--out` or stdout. `typegen` parses its
own flags, so it must be the first positional argument. Details and examples:
[Type generation](../library/typegen.md).

### `tenants`

Multi-tenancy has its own command group and its own flag parser (the global `serve` flags do not
apply). `runCli` delegates a leading `tenants` command to `runTenantsCli(cfg, configure, cmdline)`
before the global parser; plain `app.runCli()` only adds the help-text hint above. Library callers
use `runTenantsCli(cfg: TenantHostConfig, configure: TenantConfigure, cmdline = commandLineParams())`
(or `execTenantsCli`, which returns the exit code) to run the same commands with their own config
and per-tenant hooks. See [Multi-tenancy](../concepts/multi-tenancy.md).

```text
coronet tenants serve   --root=tenants --domain=localhost --mode=subdomain|prefix|both
                        [--http=127.0.0.1:8090] [--publicUrl=https://{slug}.example.com]
                        [--maxOpen=50] [--idleTimeout=600] [--queryTimeout=5000] [--cacheKb=8000]
                        [--maintenance=3600] [--control=127.0.0.1:8099] [--anonymousAuth=users]
                        [--hooksDir=PATH] [--hooksWatch[=BOOL]] [--hooksPool=N] [--hooksTimeout=MS]
                        [--dev] [--encryptionEnv=NAME] [--prefix=/t/]
coronet tenants create  <slug> [--root=..] [--publicUrl=..] [--superuser=email --password=pass]
coronet tenants list    [--root=..] [--json]
coronet tenants delete  <slug> --yes [--root=..]
coronet tenants migrate [--root=..]
coronet tenants help
```

| Flag | Commands | Behaviour |
|---|---|---|
| `--root=PATH` | all | Tenant root directory (default `tenants`); each tenant is a normal data dir `<root>/<slug>/` |
| `--domain=HOST` | serve | Base domain for subdomain mode (default `localhost`) |
| `--mode=subdomain\|prefix\|both` | serve | Tenant mapping mode (default `subdomain`); invalid values fail |
| `--prefix=PATH` | serve | Path prefix for prefix mode (default `/t/`) |
| `--http=ADDR` | serve | Tenant HTTP listener (default `127.0.0.1:8090`) |
| `--publicUrl=URL` | serve, create | Template with `{slug}` used for tenant URLs, `settings.meta.appURL` on create and installer URLs |
| `--maxOpen=N` | serve | Max open tenant apps (default `50`); LRU eviction beyond it |
| `--idleTimeout=SEC` | serve | Idle-close timeout (default `600`; `<= 0` disables) |
| `--queryTimeout=MS` | serve | Per-tenant SQLite query timeout (default `5000`) |
| `--cacheKb=KB` | serve | Per-tenant SQLite page cache (default `8000`) |
| `--maintenance=SEC` | serve | Closed-tenant maintenance interval (default `3600`; `0` disables) |
| `--control=ADDR` | serve | Start the [control plane](../concepts/multi-tenancy.md#control-plane) listener; requires `CORONET_CONTROL_TOKEN` or startup fails |
| `--anonymousAuth=LIST` | serve | Same syntax as `coronet serve`; applied via `enableAnonymousAuth` to every tenant |
| `--dev` | serve | Verbose logging for every tenant |
| `--encryptionEnv=NAME` | serve | Settings-encryption key env var shared by tenants |
| `--hooksDir=PATH`, `--hooksWatch[=BOOL]`, `--hooksPool=N`, `--hooksTimeout=MS` | all (used by serve) | JS hooks config applied to every tenant `App` (one VM per tenant); `--hooksPool` is ignored. See [JavaScript hooks](../library/js-hooks.md) |
| `--superuser=EMAIL`, `--password=PASS` | create | Create that superuser instead of an installer link (both are required together) |
| `--yes` | delete | Required confirmation for deleting a tenant directory |
| `--json` | list | Print `{"items":[{slug,open,lastUsed,url,suspended}]}` instead of TSV lines |

- `serve` prints a start banner listing mode, root, HTTP address, control address (or `disabled`) and
  an example tenant URL (`https://acme.example.com` or the address-derived fallback), then runs the
  tenant host, optional control listener, idle sweep, log-flush loop and maintenance loop forever.
  With `--anonymousAuth`, `enableAnonymousAuth` runs inside the per-tenant configure chain after any
  library-supplied hooks.
- `create <slug>` creates and bootstraps the tenant, prints its URL, then either `superuser created`
  (when `--superuser`/`--password` were supplied and saved) or the installer URL. Invalid or existing
  slugs, missing slug/password, or invalid superuser data print `Error: ...` and exit 1.
- `list` prints one TSV line per tenant (`<slug>\t<open|closed|suspended>\t<url>`), or the JSON
  object above with `--json`.
- `delete <slug> --yes` evicts the tenant if open and removes `rootDir/<slug>/`. Without `--yes` it
  fails with exit 1; missing/invalid slugs also exit 1.
- `migrate` opens every tenant once (pending migrations run during bootstrap), closes tenants that
  were closed beforehand, prints `OK <slug>` per success and `Failed <slug>: <error>` to stderr per
  failure, and exits 1 if any failed.
- All commands except `serve` return after finishing (and close any tenant apps they opened).
- `serve --control=ADDR` refuses to start when `CORONET_CONTROL_TOKEN` is unset/empty: `Error: control
  plane requires the CORONET_CONTROL_TOKEN environment variable`, exit 1.

### `version` and `help`

- `coronet version` prints `Coronet v0.2.0`. `--version`, `--v` and `-v` print the same and exit
  immediately during argument parsing.
- `coronet help` prints the usage. `--help`, `--h` and `-h` print the usage and exit during argument
  parsing.

## Exit codes

| Code | When |
|---|---|
| `0` | Successful command; `help`/`version`; changes nothing on disk for these two. |
| `1` | `fail()` errors (unknown option/command, missing arguments, superuser already exists/not found, validation failure, unknown action) and uncaught Nim exceptions (for example invalid `migrate down N` or listener bind failure). |

## See also

- [Installation and building](installation.md)
- [Configuration and the data directory](configuration.md)
- [Deployment](deployment.md)
- [Multi-tenancy](../concepts/multi-tenancy.md)
- [Anonymous auth](../concepts/anonymous-auth.md)
- [Migrations](../library/migrations.md)
- [App lifecycle](../library/app-lifecycle.md)
- [Backups](../concepts/backups.md)
- [Backups API](../api/backups.md)
- [Cron jobs](../concepts/crons.md)
