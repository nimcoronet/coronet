# Testing

Source: `tests/run_all.sh`, `tests/config.nims`, `tests/test_*.nim`, `tests/fakes3.nim`, `tests/e2e/run.mjs`, `tests/e2e/lib/helpers.mjs`, `tests/e2e/scenarios/`, `tests/e2e/package.json`, `nimbase.nimble`

NimBase has two test layers: Nim `std/unittest` suites under `tests/` (54 `tests/test_*.nim` files, 698 tests, at the time of writing) and a differential Node.js end-to-end harness under `tests/e2e/` (109 scenario files) that runs the official PocketBase JS SDK against a reference PocketBase server and NimBase (or two reference servers) and diffs normalized results.

## Unit tests

Configuration (`tests/config.nims`):

```nim
switch("mm", "orc")
switch("define", "ssl")
switch("path", "$projectDir/../src")
switch("hint", "XDeclaredButNotUsed:off")
switch("outdir", "$projectDir/../tmp/testbin")
```

Run all suites with either:

```sh
bash tests/run_all.sh
# or
nimble test        # runs: exec "bash tests/run_all.sh"
```

Direct execution of one suite from the repository root:

```sh
nim c -r --hints:off tests/test_<name>.nim
# or explicitly:
nim c -r --hints:off --warnings:off tests/test_api_records.nim
```

`tests/run_all.sh` changes to the repository root (`cd "$(dirname "$0")/.."`), iterates `for f in tests/test_*.nim`, and for each file runs `nim c -r --hints:off --warnings:off "$f"` capturing combined stdout/stderr. On success it prints `ok   <file> (<N> tests)` where N is the count of `[OK]` lines in the output; on failure it prints `FAIL <file>` and up to 10 lines matching `FAILED|Error|Check failed` from the captured output. It does not stop on the first failure; at the end it prints `FAILED: <files...>` and exits 1 if any suite failed, otherwise `All test suites passed.`

Most API/core suites construct an app against a directory under `tmp/` (for example `newApp(AppConfig(dataDir: "tmp/test_api_records"))`), call `bootstrap()`, bind only the API module under test to a router, and drive requests with `testRequest(app, method, url, body, headers)` using the in-process dispatch (sockets are not opened). Tests clean or overwrite their `tmp/test_*` directories. S3 tests use `tests/fakes3.nim`, an in-process path-style S3-compatible HTTP server running in a background thread with in-memory objects, multipart upload support, ListObjectsV2, XML errors, and SigV4 verification via `nimbase/tools/s3` (a signature mismatch answers 403 `SignatureDoesNotMatch` and increments `sigFailures`).

Suite files by area:

| Area | Files |
|---|---|
| Low-level DB/query | `test_sqlite.nim`, `test_query.nim`, `test_dbindex.nim`, `test_tablesync.nim` |
| Tools | `test_security.nim`, `test_bcrypt.nim`, `test_datetime.nim`, `test_cron.nim`, `test_hook.nim`, `test_router.nim`, `test_fexpr.nim`, `test_search.nim`, `test_picker.nim`, `test_multipart.nim`, `test_mime.nim`, `test_inflector.nim`, `test_randomregex.nim`, `test_html2text.nim`, `test_thumbs.nim`, `test_zip.nim`, `test_mailer.nim`, `test_s3.nim` |
| Core models | `test_fields.nim`, `test_collections.nim`, `test_collections_db.nim`, `test_records.nim`, `test_resolver.nim`, `test_expand.nim`, `test_tokens.nim`, `test_settings.nim`, `test_settings_reload.nim`, `test_app.nim`, `test_auth_cleanup.nim`, `test_filesystem.nim`, `test_mails.nim`, `test_dsl.nim`, `test_dsl_hooks.nim`, `test_llms.nim` |
| HTTP API | `test_api_health.nim`, `test_api_settings.nim`, `test_api_collections.nim`, `test_api_records.nim`, `test_api_auth.nim`, `test_api_realtime.nim`, `test_api_files.nim`, `test_api_logs.nim`, `test_api_backups.nim`, `test_api_crons.nim`, `test_api_batch.nim`, `test_api_middlewares.nim` |
| Fix regression suites | `test_request_fixes.nim`, `test_ops_fixes.nim`, `test_core_fixes.nim`, `test_password_filter.nim` |
| Shared helper | `tests/fakes3.nim` (not a `test_*.nim` suite) |

`test_dsl.nim` also compiles intentionally invalid DSL programs from `tests/dsl_errors/` and checks compiler error messages; `tests/dsl_migration_probe.nim` is a helper used by the DSL migration tests.

## End-to-end differential harness

Location: `tests/e2e/`. It is a separate Node.js ES-module package (`tests/e2e/package.json`, dependency `pocketbase` `^0.26.0` in the package manifest; `node_modules/` is git-ignored). Run from the repository root with Node:

```sh
node tests/e2e/run.mjs                # differential: reference PocketBase vs NimBase
node tests/e2e/run.mjs --self         # self-check: reference vs second reference
node tests/e2e/run.mjs --only=files   # only scenarios whose name or filename contains "files"
```

### Prerequisites and environment variables

| Variable / arg | Default | Meaning |
|---|---|---|
| `tmp/pocketbase-ref` | — | Required reference PocketBase binary (built from `tmp/pocketbase/examples/base` per `docs/DECISIONS.md`; not committed). Missing binary fails with `Missing reference binary: ...`. |
| `E2E_NB_BIN` | `tmp/nimbase-dev` | NimBase binary under test (path resolved with `path.resolve`, so relative paths are relative to the current directory; run from repo root). Ignored in `--self` mode. Missing binary fails with `Missing NimBase binary: ...`. |
| `--self` | off | Runs reference vs a second reference instance instead of NimBase. Uses ports `PORT_BASE` and `PORT_BASE + 2`, reference dirs `tmp/e2e_ref<suffix>` and `tmp/e2e_ref2<suffix>`, and separate migrations dirs. Exits 1 if any scenario DIFFs or ERRORs. |
| `--only=<substring>` | none | Runs only scenario modules where `mod.name.includes(substring)` or the scenario filename includes the substring. Only the first `--only=` argument is considered. If none match: `No scenarios found` (throws, exit 1). |
| `E2E_SLOT` | empty | Suffix `_<slot>` appended to `tmp/e2e_ref`, `tmp/e2e_nb`, `tmp/e2e_ref2`, their migrations dirs, and `tmp/e2e_report<suffix>.txt`, for isolating concurrent runs. It does not change ports; combine with distinct `E2E_PORT_BASE`. Server log files (`tmp/e2e_ref.log`, `tmp/e2e_nb.log`, `tmp/e2e_ref2.log`) do not include the slot suffix. |
| `E2E_PORT_BASE` | `8191` | Base port: reference = base, NimBase (or second reference) = base + 1, self second reference = base + 2. |

Ports and files (without `E2E_SLOT`):

| Item | Differential | `--self` |
|---|---|---|
| Reference port | `8191` | `8191` |
| Second server port | `8192` (NimBase) | `8193` (reference) |
| Reference data dir | `tmp/e2e_ref` | `tmp/e2e_ref` and `tmp/e2e_ref2` |
| NimBase data dir | `tmp/e2e_nb` | — |
| Reference migrations dirs | `tmp/e2e_ref_migrations` | `tmp/e2e_ref_migrations`, `tmp/e2e_ref2_migrations` |
| Report | `tmp/e2e_report.txt` | `tmp/e2e_report.txt` |
| Server logs | `tmp/e2e_ref.log`, `tmp/e2e_nb.log` | `tmp/e2e_ref.log`, `tmp/e2e_ref2.log` |

### Server lifecycle

For each of the two servers (in differential mode: reference and NimBase; in self mode: reference and reference2):

1. `prepareDir` removes and recreates the data dir and (for reference servers) the migrations dir. `tests/e2e/run.mjs` explains that PocketBase resolves its default migrations dir to `<dataDir>/../pb_migrations` and writes auto-migrations there, so each reference server gets a freshly cleared separate migrations directory.
2. Creates the superuser before serving:
   - NimBase: `<NB_BIN> superuser upsert admin@example.com 1234567890 --dir=<dir>`.
   - Reference: `<REF_BIN> superuser upsert admin@example.com 1234567890 --dir <dir>`.
   - A non-zero exit throws with stdout/stderr.
3. Starts the server as a child process with stdout/stderr redirected to the log file:
   - NimBase: `serve --http=127.0.0.1:<port> --dir=<dir>`.
   - Reference: `serve --http 127.0.0.1:<port> --dir <dir> --migrationsDir <migrationsDir>`.
4. Waits up to 30 seconds for `GET /api/health` to return HTTP ok with JSON `code === 200` (polls every 100 ms; checks whether the process exited early and includes the log tail on failure).
5. On shutdown (normal end, SIGINT/SIGTERM, uncaught exception/rejection, or process exit) sends SIGTERM to all live children, waits up to 2.5 seconds, then SIGKILLs any survivors. The test superuser credentials are constants `admin@example.com` / `1234567890`.

### Scenarios and context

Scenarios live in `tests/e2e/scenarios/*.mjs`, are imported and sorted by filename, and must export:

- `name`: non-empty string (required; loader throws otherwise).
- `run(pb, ctx)`: async function (required).
- `timeoutMs`: optional scenario timeout, default 30000 ms. Note that `timeoutMs` is read from the scenario object created by `{...mod, file}`.

`run` receives:

- `pb`: a fresh PocketBase client for that server with auto-cancellation disabled (`autoCancellation(false)`) and a `beforeSend` hook that sleeps 5 ms before non-GET/HEAD/OPTIONS requests (so separate mutating requests get distinct timestamps for deterministic date normalization). Before `run`, the harness authenticates `pb` as the superuser (`authWithPassword`).
- `ctx`: object with `baseUrl`, `superuserEmail`, `superuserPassword`, `sleep(ms)`, `guest()` (new unauthenticated client), async `newClient()`, async `superuser()` (new superuser-authenticated client), `capture(fn)` (returns the awaited result or, if a `ClientResponseError` is thrown, `{status, response}`), `waitFor(check, {timeout = 5000, interval = 50})` (polls until truthy or throws with timeout), and `withTimeout(promise, ms, label = 'operation')`.

If `run` throws a `ClientResponseError`, the harness converts it into `{status, response}` as the side's result (so a failure on one server and success on the other becomes a DIFF). Any other thrown error (or timeout) marks that side as failed and the scenario as ERROR. The same scenario runs sequentially against the reference then the candidate; each server keeps state between scenarios (scenarios create uniquely prefixed collections).

Shared scenario helpers in `tests/e2e/lib/helpers.mjs`:

- `sleep(ms)`
- `makeCollection(pb, name, fields = [], extra = {})` → `pb.collections.create({name, type:'base', fields, ...extra})`
- `makeAuthCollection(pb, name, fields = [], extra = {})` → auth collection create
- `createUser(pb, email, password = 'password123', extra = {})` → `pb.collection('users').create({email, password, passwordConfirm: password, ...extra})`
- `signInUser(ctx, email, password = 'password123')` → guest client + `users.authWithPassword`
- `signedInCustomAuth(ctx, collection, identity, password)` → guest client + custom collection auth
- `brief(items, keys)` → projects selected keys
- `fetchResult(url, options = {})` → fetches response, returns `{status, contentType, contentDisposition, cacheControl, contentSecurityPolicy, contentLength}` plus `text` for JSON/text content types or `sha256` for binary content
- `PNG_1X1_BASE64` test image constant

Scenarios cover collections CRUD/defaults/validation/import/indexes/truncate/scaffolds/dry-run, records CRUD/modifiers/normalization/validation/autodates/password/relations/view errors, auth (users/superusers password refresh OTP reset/verification/impersonate/auth methods), rules, filters, sort, pagination, fields picker/excerpt, expand, files/protected/thumb/validation, realtime CRUD/subscriptions/validation, logs, settings/secrets/validation/partial update, crons, health, and batch CRUD/limits/rollback/disabled.

The harness also installs a minimal `MiniEventSource` polyfill for Node (global `EventSource` when absent) that parses SSE `id`/`event`/`data` frames over `fetch` streams.

### Normalization, diff and exit codes

Each side's raw result is converted with `JSON.parse(JSON.stringify(result))` (fallback deep sort/sanitize), recursively key-sorted, and normalized with placeholder maps so random and environment-dependent values compare equal:

- JWT-like tokens (`eyJ...`) → `__TOKEN_n__`.
- Dates (`YYYY-MM-DD[T ]HH:MM:SS...` with optional fractional seconds and zone) → `__DATE_n__`.
- Stored upload filenames matching `<base>_<10 alphanumeric>.<ext>` → `__FILE_n__`.
- 40-character alphanumeric realtime client ids → `__CLIENT_n__`.
- Random scaffold auth index suffixes (`idx_tokenKey_...`, `idx_email_...`), view clone ids (`_clone_<4>`), dry-run temp view names (`temp_view_<5>`), collection ids (`pbc_...`), UUIDs, and 15-character lowercase alphanumeric record/log ids → `__ID_n__`.
- Any numeric `execTime` property is replaced with `0`.
- Non-finite numbers become `null`, `-0` becomes `0`, bigints become strings, undefined becomes null.

If both sides completed, the two normalized pretty-printed JSON strings are compared:

- Equal → `PASS`.
- Different → `DIFF`, with a unified line diff (LCS with 3 lines of context) shown first; compact console output shows up to 40 diff lines per scenario, while the report file contains the full diff.
- Either side failed → `ERROR` with up to 20 lines of error text in the console and full error in the report.

Output lines are `PASS  NN <scenario name>` / `DIFF` / `ERROR`, followed by a summary `DIFFERENTIAL SUMMARY: <p> passed, <d> diff, <e> error (<total> scenarios)` (or `SELF-CHECK SUMMARY: ...`) and `Full report: tmp/e2e_report.txt`. The full report includes mode, server URLs/binaries, scenario count, per-scenario statuses/diffs/errors, summary, and elapsed seconds.

Exit status:

- Normal differential mode: exit code is **0 even when scenarios DIFF or ERROR** (only fatal harness failures such as missing binaries, startup failure, no scenarios, or uncaught exceptions exit 1).
- `--self` mode: exit code is 1 if there is any DIFF or ERROR; otherwise 0. This is used to verify that the reference server and normalization are deterministic (a self-check should report zero diffs and errors).

### Known accepted diff

Two scenarios are accepted differential diffs: `logs_list_filter` (NimBase stores `ApiError` data or `null` in request log `data.details` for errors vs PocketBase's wrapped Go error text) and `files_thumb_and_url` (hashed thumbnail bytes differ from Go's encoders; dimensions/headers match). The harness strips the NimBase-only `llms` key from settings before comparison. See [Compatibility](compatibility.md).

## See also

- [Testing API/records etc.](../api/overview.md)
- [Architecture](architecture.md)
- [Database layer](database.md)
- [Request pipeline](request-pipeline.md)
- [Hook system](hook-system.md)
- [Compatibility with PocketBase](compatibility.md)
- [Developing the dashboard](../admin-ui/development.md)
