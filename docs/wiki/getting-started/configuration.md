# Configuration and the data directory

Source: `src/coronet/core/app.nim`, `src/coronet/core/types.nim`, `src/coronet/core/settings.nim`, `src/coronet/apis/base.nim`, `src/coronet/apis/admin_ui.nim`, `src/coronet/cli.nim`, `src/coronet/apis/backups.nim`, `src/coronet/db/sqlite.nim`

Coronet has no configuration file. Options come from command-line flags (which populate `AppConfig`
and `ServeConfig`), from application settings stored in the database, and from one optional
environment variable naming the settings encryption key. This page describes those sources, the
data directory layout, encryption, the public directory and the first-run installer flow. The full
CLI flag table is in [Command line](cli.md#flags).

## Configuration sources and precedence

| Source | What it sets | Notes |
|---|---|---|
| Command line (`coronet serve ...`) | `AppConfig.dataDir`, `AppConfig.isDev`, `AppConfig.encryptionEnv`, and `ServeConfig` fields | Defaults are applied when flags are omitted; see the flag table in [Command line](cli.md#flags). |
| Application settings (`_params` row `settings`) | SMTP, S3, backups, app metadata, rate limits, trusted proxy, batch, logs, superuser IPs, and the Coronet-only `llms.enabled` switch | Edited through the dashboard or `GET`/`PATCH /api/settings` (superuser only), or with the library API. See [Settings](../concepts/settings.md). |
| Environment variable named by `--encryptionEnv` | 32-byte key for encrypting the stored settings JSON | Only this variable is read by the server; there are no `PORT`, `CORONET_*` or `.env` lookups. |

There is no settings file precedence chain: stored settings are merged over built-in defaults
(`defaultSettings()`), with arrays and scalar values replaced and nested objects merged. Missing
keys get default values. See [Settings](../concepts/settings.md) for the full defaults.

### `AppConfig` and `ServeConfig`

`newApp(config = AppConfig(dataDir: "data"))` creates an `App` with no I/O; all hooks, router and
cron are initialized. Its fields (`core/types.nim`):

| Field | Type | Default | Description |
|---|---|---|---|
| `dataDir` | `string` | `"data"` | Data directory. `newApp` replaces an empty string with `"data"`. |
| `isDev` | `bool` | `false` | Set by `--dev`; prints accepted logs and unhandled exception stack traces to stderr and changes OTP request behavior. |
| `encryptionEnv` | `string` | `""` | Name of the environment variable holding the settings encryption key (not the key itself). |
| `queryTimeoutMs` | `int` | `0` | Per-statement SQLite query timeout in milliseconds. `newApp` normalizes `<= 0` to `DefaultQueryTimeoutMs = 30000`; both database connections are opened with it (`openDb` installs a SQLite progress handler every 1000 VM opcodes). |
| `hideStartBanner` | `bool` | `false` | Suppresses the startup banner when true (mirrors PocketBase `AppConfig.HideStartBanner`); `serve` combines it with `ServeConfig.showStartBanner`, so either flag set to hide suppresses the banner. |

`ServeConfig` (`apis/base.nim`, returned by `defaultServeConfig()`):

| Field | Type | Default | Description |
|---|---|---|---|
| `httpAddr` | `string` | `"127.0.0.1:8090"` | HTTP listen address. |
| `allowedOrigins` | `seq[string]` | `@["*"]` | CORS allowed origins. |
| `publicDir` | `string` | `""` | Static directory served at `/`; empty means disabled. The CLI sets it to `"public"` when that directory exists and `--publicDir` was not given. |
| `indexFallback` | `bool` | `true` | SPA fallback to `<publicDir>/index.html` for extensionless unknown paths. |
| `showStartBanner` | `bool` | `true` | Print the "server started" banner unless `AppConfig.hideStartBanner` is also set (the installer URL is printed independently when there is no superuser). |

Library example (compile-checked):

```nim
import coronet

let app = newApp(AppConfig(dataDir: "data", encryptionEnv: "CORONET_KEY"))

var cfg = defaultServeConfig()
cfg.httpAddr = "127.0.0.1:8090"
cfg.allowedOrigins = @["https://example.com"]
cfg.publicDir = "public"
cfg.showStartBanner = false

app.serve(cfg)
```

For CLI behavior use `app.runCli()` instead of `app.serve(...)`; `runCli` is the same entry point
the `coronet` binary uses. See [Embedding Coronet](../library/embedding.md) and
[App lifecycle](../library/app-lifecycle.md).

## Data directory layout

The data directory defaults to `./data`. `bootstrap()` calls `createDir(app.config.dataDir)` if
needed, then opens the databases. Typical contents:

| Path | Description |
|---|---|
| `data.db` | Main SQLite database: collections (`_collections`), all collection record tables (including system collections), `_params` (application settings and other parameters), and `_migrations` (applied migration files). |
| `data.db-wal`, `data.db-shm` | SQLite write-ahead log and shared-memory sidecars while the database is open (WAL mode). |
| `auxiliary.db` | Auxiliary SQLite database holding request/application logs (`_logs`) and its own `_migrations` table (marked with `1640988000_aux_init.go`). |
| `auxiliary.db-wal`, `auxiliary.db-shm` | Sidecars for `auxiliary.db`. |
| `storage/` | Default local filesystem root for uploaded record files and their thumbnails. Created during bootstrap when the local filesystem is used (i.e. `settings.s3.enabled` is false). Files are stored as `<collectionId>/<recordId>/<filename>`; thumbnails as `<collectionId>/<recordId>/thumbs_<filename>/<size>_<filename>`. |
| `backups/` | Default local directory for backup zips (`<name>.zip`). Created on first use of the local backups filesystem (when `settings.backups.s3.enabled` is false). |
| `.pb_temp_to_delete/` | Scratch directory used by backup creation and restore (`<dataDir>/.pb_temp_to_delete`). It is excluded from backups and is not automatically removed; leftovers from an interrupted operation can be removed while the server is stopped. |
| `.pb_notify/`, `.autocert_cache/`, `lost+found/` | Reserved directory names excluded from backup creation if present. Coronet does not create `.pb_notify` or `.autocert_cache` (there is no autocert implementation) or `lost+found`. |

Both databases are opened with these SQLite pragmas: `journal_mode = WAL`, `synchronous = NORMAL`,
`foreign_keys = ON`, `busy_timeout = 10000` (ms), `journal_size_limit = 200000000`,
`temp_store = MEMORY`, `cache_size = -32000` (about 32 MiB).

### Tables in `data.db`

- `_collections` stores collections (id, system flag, type, name, fields JSON, indexes JSON, rules,
  options JSON, created/updated).
- `_params` stores key/value parameters. The row with `id = "settings"` holds the settings JSON (or
  its encryption ciphertext, see below).
- `_migrations` stores applied migration files with an integer `applied` timestamp. On a fresh
  database the system init migration `1640988000_init.go` creates `_collections`, `_params`, the
  system collections `_superusers`, `_mfas`, `_otps`, `_authOrigins`, `_externalAuths` and the
  default `users` auth collection.
- Every collection has its own record table (named after the collection). System collection tables
  and their indexes are created by the bootstrap migrations; user collections are created/updated
  by table sync when a collection is saved.

`auxiliary.db` contains `_logs` (id, level, message, data JSON, created) with indexes on level,
message and hour of `created`. See [Logs](../concepts/logs.md).

### Backup contents

A backup zip contains consistent online-backup snapshots of `data.db` and `auxiliary.db` (created
with the SQLite online backup API), plus the rest of the data directory except `backups/`,
`.pb_temp_to_delete/`, `.pb_notify/`, `.autocert_cache/`, `lost+found/` and the raw
`data.db`/`auxiliary.db` and `-wal`/`-shm` files. Entries are stored uncompressed (zip "stored"
method). Backups go to `<dataDir>/backups/` unless `settings.backups.s3.enabled` is true. See
[Backups](../concepts/backups.md) and [Backups API](../api/backups.md).

### Filesystem selection

- `newFilesystem(app)` returns an S3 filesystem when `settings.s3.enabled` is `true`, otherwise a
  local filesystem rooted at `<dataDir>/storage`.
- `newBackupsFilesystem(app)` returns an S3 filesystem when `settings.backups.s3.enabled` is `true`,
  otherwise a local filesystem rooted at `<dataDir>/backups`.
- Saving settings triggers `onSettingsReload`; an internal hook rebuilds `app.filesystem` from the
  new settings, so switching between local storage and S3 takes effect without a restart.

Do not edit the databases or settings row while the server is running: settings and collections
are cached in memory and loaded at bootstrap/settings reload. Running multiple server processes
against the same data directory is not a supported deployment model.

## Settings encryption

`--encryptionEnv=VAR` (or `AppConfig.encryptionEnv = "VAR"`) names an environment variable. The
encryption key is the value of that variable; it is never stored in the data directory.

- **Encrypting:** in `saveSettings`, if the named environment variable is set and non-empty, the
  settings JSON string is encrypted with AES-256-GCM (`tools/security.encrypt`): a random 12-byte
  nonce, ciphertext, and 16-byte tag are base64-encoded with standard padding and stored in
  `_params.value` for row `id = "settings"`. The key must be exactly 32 bytes (Nim string length);
  there is no KDF or hashing of the key.
- **When no key is present:** if `encryptionEnv` is empty, or the environment variable is unset or
  empty at save time, `saveSettings` stores the settings JSON in plaintext without error. This
  includes a fresh database initialized with `--encryptionEnv=VAR` while `VAR` is not exported: the
  default settings are written as plaintext.
- **Loading:** `loadSettings` reads `_params` row `settings`. It first tries to parse the value as
  JSON. If that fails (encrypted value), it decrypts using the key from the configured environment
  variable. A plaintext value loads successfully regardless of whether `encryptionEnv` is set;
  encryption is applied on the next save.

Failure behavior on load:

| Condition | Result |
|---|---|
| Encrypted settings, `--encryptionEnv` not passed or variable unset/empty | Bootstrap fails with uncaught `ValueError: invalid settings db data or missing encryption key "<VAR>"`. |
| Encrypted settings, key variable set to another 32-byte value | `ValueError: decryption failed: authentication tag mismatch`. |
| Key variable set to a value whose length is not 32 bytes | `ValueError: AES-256 key must be exactly 32 bytes`. |

Generating a 32-character key and starting the server:

```sh
export CORONET_KEY="$(openssl rand -base64 24)"   # 24 bytes -> 32 base64 characters
./coronet serve --dir=/var/lib/coronet --encryptionEnv=CORONET_KEY
```

Keep the key outside the data directory (for example in a root-readable systemd
`EnvironmentFile`) and use the same value on every start. Backups contain the encrypted settings
value but not the key; restoring a backup requires the same key that was active when the backup
was created. There is no CLI command to rotate the key: changing it makes existing encrypted
settings unreadable unless they are re-saved with the new key (for example via the library API:
load with the old environment value, set the new one, call `saveSettings`).

## Public directory

Coronet can serve static files at `/` alongside the API at `/api/` and the admin UI at `/_/`.

- **Automatic default:** if `--publicDir` is not passed and a directory named `public` exists in
  the process working directory when `runCli` parses arguments, `ServeConfig.publicDir` is set to
  `"public"`. Otherwise it remains `""` (disabled).
- **Explicit path:** `--publicDir=/srv/app/public` (or `--publicDir:...`). Relative paths are
  resolved against the working directory with `absolutePath` when routes are registered. A path
  that does not exist (or `--publicDir=`) disables static serving; no error is emitted, and
  unmatched `GET` requests answer `404` with
  `{"data":{},"message":"File not found.","status":404}`.

When enabled, `GET /{path...}` (and `HEAD`, since the router matches `HEAD` to `GET`) serves files:

1. If the path is empty or ends with `/`, `index.html` is appended.
2. `full = absolutePath(root / rel)`; if `full` does not start with the root path, the handler
   raises `404 "File not found."` (path traversal protection).
3. If `full` exists as a file, it is read from disk and returned. The content type is detected by
   magic bytes first, then extension (`detectMime(content, full)`). No cache headers are set, no
   directory listing is produced, and files are read on every request.
4. If `full` is not a file, but `full/index.html` exists, that file is served.
5. Otherwise, if `--indexFallback` is true (default), `<publicDir>/index.html` exists, and the
   requested relative path has no file extension (`splitFile(rel).ext.len == 0`), the root
   `index.html` is served (SPA fallback).
6. Otherwise the handler raises `404 "File not found."`.

API and admin UI routes are registered before the static catch-all and take precedence. Missing
assets with an extension never fall back to `index.html`.

Example:

```sh
mkdir -p public
printf '<!doctype html><title>My app</title>' > public/index.html
./coronet serve --publicDir=public          # / serves index.html
./coronet serve --publicDir=public --indexFallback=false
```

## Installer URL flow

On `serve`, after bootstrap, `hasSuperuser()` checks whether `_superusers` contains any record whose
email is not `__pbinstaller@example.com`. If not, the server prints the installer URL:

```
(!) Launch the URL below in the browser to create your first superuser account:
http://127.0.0.1:8090/_/#/pbinstall/<token>
```

How it works:

1. `installerUrl(app, base)` finds or creates the temporary superuser record with email
   `__pbinstaller@example.com` in `_superusers` (when created, it gets a random 30-character
   alphanumeric password).
2. It issues a static auth token for that record with a 30-minute lifetime
   (`newStaticAuthToken(app, rec, 30 * 60)`; JWT type `auth`, not refreshable) and returns
   `base & "/_/#/pbinstall/" & token`, where `base` is `"http://"` plus the `--http` value (a leading
   `:` is replaced with `127.0.0.1`).
3. The admin dashboard route `#/pbinstall/:token` (HashRouter) validates that the fragment token is
   an unexpired `auth` token and shows a setup form. Submitting it creates the first real superuser
   with `POST /api/collections/_superusers/records`, sending the installer token in the
   `Authorization` header, then logs in as that superuser.
4. Creating any non-installer superuser triggers cleanup hooks that delete the temporary
   `__pbinstaller@example.com` record, which invalidates the installer token (subsequent requests
   with it answer `401`). The dashboard navigates to the main app.
5. The installer page also offers backup initialization: it uploads a `.zip` backup and calls the
   restore endpoint using the installer token; after restore the server's data directory is swapped
   and `serve` re-execs itself (see [Deployment](deployment.md#backups-and-restore)).

Notes:

- The installer URL is printed on every `serve` start while no real superuser exists; if the
  temporary installer record already exists it is reused and a new token is issued. Once a real
  superuser exists, neither the banner section nor the URL is printed.
- The token is a bearer credential valid for 30 minutes (or until a real superuser is created):
  treat the URL as a secret.
- The printed URL uses `http://` and the `--http` address, so behind a TLS reverse proxy or when
  binding `0.0.0.0`/`:port`, open your public URL with the same `/_/#/pbinstall/<token>` path.
- If the admin UI was not embedded (`-d:coronetNoUi` or no `src/coronet/ui_dist/` at compile time), the URL leads
  to the "admin UI was not embedded" page. Use `coronet superuser upsert EMAIL PASSWORD` instead.

## See also

- [Command line](cli.md)
- [Installation and building](installation.md)
- [Quickstart](quickstart.md)
- [Deployment](deployment.md)
- [Settings](../concepts/settings.md)
- [Logs](../concepts/logs.md)
- [Backups](../concepts/backups.md)
- [S3 storage](../concepts/s3-storage.md)
- [Email](../concepts/email.md)
- [Embedding Coronet](../library/embedding.md)
- [Filesystem](../library/filesystem.md)
