# Testing

Source: `Makefile`, `tests/run_all.sh`, `tests/config.nims`, `tests/test_*.nim`, `tests/fakes3.nim`, `tests/e2e/run.mjs`, `tests/e2e/lib/helpers.mjs`, `tests/e2e/lib/mail.mjs`, `tests/e2e/scenarios/`, `tests/e2e/accepted-diffs.json`, `tests/e2e/package.json`, `scripts/install-check.sh`, `.github/workflows/ci.yml`, `.forgejo/workflows/ci.yml`, `coronet.nimble`

Coronet has two test layers: Nim `std/unittest` suites under `tests/` (`tests/test_*.nim`) and a differential Node.js end-to-end harness under `tests/e2e/` (115 scenario files) that runs the official PocketBase JS SDK against a reference PocketBase server and Coronet (or two reference servers) and diffs normalized results. CI (GitHub Actions, with a Forgejo mirror) runs unit tests, the differential e2e harness, the UI build check and a library-install check; see [CI jobs and running them locally](#ci-jobs-and-running-them-locally).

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

`make test` wraps the same script (passing `JOBS` through for the parallel suite compiles), and
`make test-one T=test_<name>` compiles and runs a single suite; see
[Installation and building](../getting-started/installation.md#make-targets).

Direct execution of one suite from the repository root:

```sh
nim c -r --hints:off tests/test_<name>.nim
# or explicitly:
nim c -r --hints:off --warnings:off tests/test_api_records.nim
```

`tests/run_all.sh` changes to the repository root (`cd "$(dirname "$0")/.."`), iterates `for f in tests/test_*.nim` (non-test helpers such as `tests/fakes3.nim` and `tests/dsl_migration_probe.nim` do not match the glob and are excluded), and for each file runs `nim c -r --hints:off --warnings:off --nimcache:"tmp/nc/run_all/<suite>" "$f"` capturing combined stdout/stderr. Giving each suite its own nimcache directory (`tmp/nc/run_all/test_<name>`) keeps repeated/CI runs deterministic and avoids stale cache collisions. On success it prints `ok   <file> (<N> tests)` where N is the count of `[OK]` lines in the output; on failure it prints `FAIL <file>` and up to 10 lines matching `FAILED|Error|Check failed` from the captured output. It does not stop on the first failure; at the end it prints `Summary: <total> suites, <passed> passed, <failed> failed`, then `FAILED: <files...>` and exits 1 if any suite failed, otherwise `All test suites passed.` and exits 0.

Most API/core suites construct an app against a directory under `tmp/` (for example `newApp(AppConfig(dataDir: "tmp/test_api_records"))`), call `bootstrap()`, bind only the API module under test to a router, and drive requests with `testRequest(app, method, url, body, headers)` using the in-process dispatch (sockets are not opened). Tests clean or overwrite their `tmp/test_*` directories. S3 tests use `tests/fakes3.nim`, an in-process path-style S3-compatible HTTP server running in a background thread with in-memory objects, multipart upload support, ListObjectsV2, XML errors, and SigV4 verification via `coronet/tools/s3` (a signature mismatch answers 403 `SignatureDoesNotMatch` and increments `sigFailures`).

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

### Real S3 test

`tests/test_real_s3.nim` is an opt-in end-to-end test against a real S3-compatible bucket (for example Cloudflare R2). It runs only when all of `CORONET_TEST_S3_ENDPOINT`, `CORONET_TEST_S3_BUCKET`, `CORONET_TEST_S3_ACCESS_KEY` and `CORONET_TEST_S3_SECRET` are set; otherwise it prints `SKIP: real S3 env not set` and exits 0, so it is safe in `tests/run_all.sh` and CI. Optional `CORONET_TEST_S3_REGION` defaults to `auto` (what R2 expects; use the bucket's region for AWS S3) and `CORONET_TEST_S3_FORCE_PATH_STYLE` defaults to `true`. Credentials are never printed. The test configures a fresh app's `s3` and `backups.s3` settings through the settings API, checks `/api/settings/test/s3` for both filesystems, uploads/downloads text, PNG and ~6 MiB files (Range, 304, thumbnail, protected file with file token, space/unicode filename), verifies file replacement and record deletion remove bucket objects, and creates/downloads/deletes a backup. Because the bucket may be shared, all objects live under random collection/record namespaces or a random backup name; the test lists and deletes them at the end and fails if anything it created is left behind. To run it locally against `tests/fakes3.nim`, start a fake server with the same access/secret/region and point the env vars at its `http://127.0.0.1:<port>` endpoint with bucket `testbucket`.

## End-to-end differential harness

Location: `tests/e2e/`. It is a separate Node.js ES-module package (`tests/e2e/package.json`, dependency `pocketbase` `^0.26.0` in the package manifest; `node_modules/` is git-ignored). Run from the repository root with Node:

```sh
node tests/e2e/run.mjs                # differential: reference PocketBase vs Coronet
node tests/e2e/run.mjs --self         # self-check: reference vs second reference
node tests/e2e/run.mjs --only=files   # only scenarios whose name or filename contains "files"
E2E_TENANT_MODE=prefix node tests/e2e/run.mjs      # Coronet serves one tenant under /t/e2e
E2E_TENANT_MODE=subdomain node tests/e2e/run.mjs   # Coronet serves one tenant at e2e.localhost
```

See [Multi-tenant modes](#multi-tenant-modes-e2e_tenant_mode) for the last two.

### Prerequisites and environment variables

| Variable / arg | Default | Meaning |
|---|---|---|
| `tmp/pocketbase-ref` | — | Default reference PocketBase binary (built from `tmp/pocketbase/examples/base` per `docs/DECISIONS.md`; not committed; CI downloads the v0.43.1 release there). Missing binary fails with `Missing reference binary: ...`. |
| `E2E_REF_BIN` | `tmp/pocketbase-ref` | Overrides the reference PocketBase binary path (resolved with `path.resolve`); used by CI after downloading the release. |
| `E2E_NB_BIN` | `tmp/coronet-dev` | Coronet binary under test (path resolved with `path.resolve`, so relative paths are relative to the current directory; run from repo root). Ignored in `--self` mode. Missing binary fails with `Missing Coronet binary: ...`. |
| `--self` | off | Runs reference vs a second reference instance instead of Coronet. Uses ports `PORT_BASE` and `PORT_BASE + 2`, reference dirs `tmp/e2e_ref<suffix>` and `tmp/e2e_ref2<suffix>`, and separate migrations dirs. Exits 1 if any scenario DIFFs or ERRORs (and does not report stale allowlist entries). |
| `--only=<substring>` | none | Runs only scenario modules where `mod.name.includes(substring)` or the scenario filename includes the substring. Only the first `--only=` argument is considered. If none match: `No scenarios found` (throws, exit 1). |
| `E2E_SLOT` | empty | Suffix `_<slot>` appended to `tmp/e2e_ref`, `tmp/e2e_nb`, `tmp/e2e_ref2`, their migrations dirs, and `tmp/e2e_report<suffix>.txt`, for isolating concurrent runs. It does not change ports; combine with distinct `E2E_PORT_BASE`. Server log files (`tmp/e2e_ref.log`, `tmp/e2e_nb.log`, `tmp/e2e_ref2.log`) do not include the slot suffix. |
| `E2E_PORT_BASE` | `8191` | Base port: reference = base, Coronet (or second reference) = base + 1, self second reference = base + 2. |
| `E2E_TENANT_MODE` | empty | Empty = today's behaviour exactly (Coronet side is single-tenant `coronet serve`). `prefix` or `subdomain` runs the Coronet side as `coronet tenants serve` serving one tenant; see [Multi-tenant modes](#multi-tenant-modes-e2e_tenant_mode). Rejected (exit 1) with `--self` or any other value. |
| `E2E_TENANT_SLUG` | `e2e` | Slug of the tenant under test (`coronet tenants create <slug>`, path prefix `/t/<slug>`, host `<slug>.<domain>`). |
| `E2E_TENANT_DOMAIN` | `localhost` | Base domain for `subdomain` mode (`<slug>.<domain>` must resolve to loopback without touching system config). |
| `E2E_MAILPIT_BIN` | `tmp/tools/mailpit` | Mailpit binary spawned by the harness (SMTP + HTTP API on free ports, fresh DB under `tmp/e2e_mailpit<suffix>.db`, log `tmp/e2e_mailpit<suffix>.log`). Download the linux amd64 release binary there (not committed). Missing binary and no external service → mail scenarios are skipped. |
| `E2E_MAILPIT_SMTP` | — | Existing Mailpit SMTP address (`host:port`, e.g. `127.0.0.1:1025` or `mailpit:1025`); use together with `E2E_MAILPIT_API` instead of spawning the binary (CI service container). |
| `E2E_MAILPIT_API` | — | Existing Mailpit HTTP API base URL (`http://host:port` or `host:port`); must be set with `E2E_MAILPIT_SMTP`. |

Ports and files (without `E2E_SLOT`):

| Item | Differential | `--self` |
|---|---|---|
| Reference port | `8191` | `8191` |
| Second server port | `8192` (Coronet) | `8193` (reference) |
| Reference data dir | `tmp/e2e_ref` | `tmp/e2e_ref` and `tmp/e2e_ref2` |
| Coronet data dir | `tmp/e2e_nb` | — |
| Reference migrations dirs | `tmp/e2e_ref_migrations` | `tmp/e2e_ref_migrations`, `tmp/e2e_ref2_migrations` |
| Report | `tmp/e2e_report.txt` | `tmp/e2e_report.txt` |
| Server logs | `tmp/e2e_ref.log`, `tmp/e2e_nb.log` | `tmp/e2e_ref.log`, `tmp/e2e_ref2.log` |
| Mailpit (when spawned) | free SMTP/API ports, DB `tmp/e2e_mailpit<suffix>.db`, log `tmp/e2e_mailpit<suffix>.log` | same |

### Server lifecycle

For each of the two servers (in differential mode: reference and Coronet; in self mode: reference and reference2):

1. `prepareDir` removes and recreates the data dir and (for reference servers) the migrations dir. `tests/e2e/run.mjs` explains that PocketBase resolves its default migrations dir to `<dataDir>/../pb_migrations` and writes auto-migrations there, so each reference server gets a freshly cleared separate migrations directory.
2. Creates the superuser before serving:
   - Coronet: `<NB_BIN> superuser upsert admin@example.com 1234567890 --dir=<dir>`.
   - Reference: `<REF_BIN> superuser upsert admin@example.com 1234567890 --dir <dir>`.
   - A non-zero exit throws with stdout/stderr.
3. Starts the server as a child process with stdout/stderr redirected to the log file:
   - Coronet: `serve --http=127.0.0.1:<port> --dir=<dir>`.
   - Reference: `serve --http 127.0.0.1:<port> --dir <dir> --migrationsDir <migrationsDir>`.
4. Waits up to 30 seconds for `GET /api/health` to return HTTP ok with JSON `code === 200` (polls every 100 ms; checks whether the process exited early and includes the log tail on failure).
5. On shutdown (normal end, SIGINT/SIGTERM, uncaught exception/rejection, or process exit) sends SIGTERM to all live children, waits up to 2.5 seconds, then SIGKILLs any survivors. The test superuser credentials are constants `admin@example.com` / `1234567890`.

### Multi-tenant modes (E2E_TENANT_MODE)

`E2E_TENANT_MODE` proves the [multi-tenancy](../concepts/multi-tenancy.md) promise that each tenant
looks exactly like a standalone PocketBase to the SDK. The reference side stays a plain PocketBase;
only the Coronet side changes:

| Mode | Coronet side | SDK / raw URL base |
|---|---|---|
| unset | `serve --http=... --dir=tmp/e2e_nb` | `http://127.0.0.1:<port>` (unchanged behaviour) |
| `prefix` | `tenants serve --mode=prefix --root=tmp/e2e_nb --domain=<E2E_TENANT_DOMAIN> --http=...` | `http://127.0.0.1:<port>/t/<slug>` |
| `subdomain` | `tenants serve --mode=subdomain --root=tmp/e2e_nb --domain=<E2E_TENANT_DOMAIN> --http=...` | `http://<slug>.<E2E_TENANT_DOMAIN>:<port>` |

The tenant is provisioned first with `tenants create <slug> --root=tmp/e2e_nb --superuser=admin@example.com
--password=1234567890` (the multi-tenant equivalent of the single-tenant `superuser upsert --dir=...`;
both create the same superuser before serving). `tmp/e2e_nb` is then the *tenants root* and the
tenant's data dir is `tmp/e2e_nb/<slug>/`. Everything hand-built goes through the tenant base URL:
`ctx.baseUrl` is the tenant URL, so file URLs, `fetchResult`, raw `fetch` calls and the realtime
EventSource all hit `/t/<slug>/api/...` or the tenant host, and the health probe targets
`<tenant base>/api/health`. Mail settings are PATCHed through the tenant's own `/api/settings`.

Subdomain mode needs `<slug>.<domain>` to resolve to loopback *without touching system config*:
`localhost` works (verified with `node -e "require('dns').lookup('e2e.localhost', console.log)"` and
`getent ahosts e2e.localhost` — glibc/systemd honour RFC 6761 for `.localhost`, Node's fetch
happy-eyeballs falls through to 127.0.0.1 where the server listens, and the `Host` header that
selects the tenant comes from the URL). The harness checks the resolution at startup and fails with
a clear error otherwise. A "custom fetch that rewrites the host to 127.0.0.1 and sets `Host`" is
deliberately not used: Node's undici fetch treats `Host` as a forbidden header name and drops a
caller-set value, so that fallback would need a node:http-based fetch.

Expected result in all three modes is identical (`113 passed, 2 accepted, 0 diff, 0 error`); any
scenario that differs in the tenant modes is a tenant-routing or URL-building bug. Makefile:

```sh
make e2e                    # single-tenant (builds tmp/coronet-dev or E2E_NB_BIN)
make e2e-tenants-prefix     # same build step, tmp/coronet-mte, E2E_TENANT_MODE=prefix
make e2e-tenants-subdomain  # same build step, tmp/coronet-mte, E2E_TENANT_MODE=subdomain
```

### Mailpit capture and mail-driven scenarios

Email-driven auth flows (OTP codes, MFA, verification, password reset, email change, template rendering) are tested end-to-end with [Mailpit](https://mailpit.axllent.org/) as the SMTP sink. The harness:

1. Uses an existing Mailpit when both `E2E_MAILPIT_SMTP` and `E2E_MAILPIT_API` are set; otherwise spawns `E2E_MAILPIT_BIN` (default `tmp/tools/mailpit`) on two free localhost ports with an isolated SQLite DB. The Mailpit process is tracked as a harness child and stopped on shutdown.
2. Once both servers are healthy, PATCHes each target's `/api/settings` as superuser to enable `smtp` (`host`, `port`, no TLS/auth, sender `mailflows@example.com`) pointing at Mailpit. Each target gets a distinct plus-tag suffix in every recipient address (`<local>+<runId>-<target>@mailflows.test` via `ctx.mail.address(local)`), so messages from the two servers never mix even when sharing one Mailpit instance. `ctx.mail.canonical` / `canonicalize` strip the suffix again before comparison.
3. If neither the binary nor an external Mailpit is available, scenarios exporting `requiresMail = true` are not run: they print `SKIP     NN <name>`, are counted in the summary as skipped, and do not fail the run (exit 0). The report's `mailpit:` line records the API/SMTP endpoints or the skip reason.

`tests/e2e/lib/mail.mjs` exports `createMailHelper({apiUrl, target, runId})`; the harness puts the instance on `ctx.mail` with:

- `address(local)` → target-unique recipient address; `canonical(str)` / `canonicalize(value)` → strip the target suffix (deep for objects/arrays).
- `waitFor({to, subjectIncludes, timeoutMs = 15000})` → polls Mailpit's `/api/v1/messages` list, then fetches `/api/v1/message/{ID}`, returning the full message (subject, HTML/Text, recipients, ...) once matched.
- `extractTokenFromLink(messageOrBody, route)` → token from `.../_/#/auth/confirm-verification|confirm-password-reset|confirm-email-change/<token>` links (fallback: any JWT).
- `extractOTP(messageOrBody, length = 8)` → code from `<strong>...</strong>` or the first `length`-digit run.
- `bodyText(message)` → Mailpit `Text` or stripped HTML text; `normalizeMailContent(text, appUrl)` → replaces the app URL with `__APP_URL__`, JWT tokens with `__TOKEN__` and canonicalizes recipient addresses.

Mail-driven scenarios (each runs against both servers and compares normalized outputs):

- `users_otp_auth_success`: `requestOTP` → read code → wrong code rejected, correct `authWithOTP` returns `{token, record}`, reused code is rejected.
- `users_mfa_password_then_otp`: MFA+OTP collection; `authWithPassword` answers 401 with `mfaId`, `requestOTP` → read code → `authWithOTP` with `mfaId` succeeds.
- `users_password_reset_confirm`: reset link token → `confirmPasswordReset`; old password fails, new works, reset token and pre-reset auth token are invalidated.
- `users_verification_confirm`: verification link token → `confirmVerification` sets `verified: true`; token reuse returns 204.
- `users_email_change_confirm`: authenticated `requestEmailChange` (mail goes to the new address) → wrong password rejected, `confirmEmailChange` changes email + marks verified, old email login fails, new email works, token reuse fails.
- `mail_template_rendering`: custom `verificationTemplate` using `{APP_NAME}`, `{APP_URL}`, `{TOKEN}`, `{RECORD:email}`; compares normalized subject and body text with tokens/URLs/recipient suffixes placeholderized.

### Scenarios and context

Scenarios live in `tests/e2e/scenarios/*.mjs`, are imported and sorted by filename, and must export:

- `name`: non-empty string (required; loader throws otherwise).
- `run(pb, ctx)`: async function (required).
- `timeoutMs`: optional scenario timeout, default 30000 ms. Note that `timeoutMs` is read from the scenario object created by `{...mod, file}`.
- `requiresMail`: optional `true` for scenarios that need Mailpit/`ctx.mail`; skipped when Mailpit is unavailable.

`run` receives:

- `pb`: a fresh PocketBase client for that server with auto-cancellation disabled (`autoCancellation(false)`) and a `beforeSend` hook that sleeps 5 ms before non-GET/HEAD/OPTIONS requests (so separate mutating requests get distinct timestamps for deterministic date normalization). Before `run`, the harness authenticates `pb` as the superuser (`authWithPassword`).
- `ctx`: object with `baseUrl`, `superuserEmail`, `superuserPassword`, `sleep(ms)`, `guest()` (new unauthenticated client), async `newClient()`, async `superuser()` (new superuser-authenticated client), `capture(fn)` (returns the awaited result or, if a `ClientResponseError` is thrown, `{status, response}`), `waitFor(check, {timeout = 5000, interval = 50})` (polls until truthy or throws with timeout), `withTimeout(promise, ms, label = 'operation')`, and `mail` (the Mailpit helper described above; only valid when Mailpit is available).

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

Scenarios cover collections CRUD/defaults/validation/import/indexes/truncate/scaffolds/dry-run, records CRUD/modifiers/normalization/validation/autodates/password/relations/view errors, auth (users/superusers password refresh OTP/MFA/reset/verification/email-change/impersonate/auth methods, including the Mailpit-backed confirmation flows and mail template rendering), rules, filters, sort, pagination, fields picker/excerpt, expand, files/protected/thumb/validation, realtime CRUD/subscriptions/validation, logs, settings/secrets/validation/partial update, crons, health, and batch CRUD/limits/rollback/disabled.

The harness also installs a minimal `MiniEventSource` polyfill for Node (global `EventSource` when absent) that parses SSE `id`/`event`/`data` frames over `fetch` streams.

### Normalization, diff and exit codes

Each side's raw result is converted with `JSON.parse(JSON.stringify(result))` (fallback deep sort/sanitize), recursively key-sorted, and normalized with placeholder maps so random and environment-dependent values compare equal:

- JWT-like tokens (`eyJ...`) → `__TOKEN_n__`.
- Dates (`YYYY-MM-DD[T ]HH:MM:SS...` with optional fractional seconds and zone) → `__DATE_n__`, numbered per *occurrence* in first-seen traversal order (objects are key-sorted, arrays keep their order) instead of deduplicating equal raw values. Wall-clock timestamps differ by a millisecond between servers, so two writes in one request can produce equal timestamps on one server and adjacent milliseconds on the other; deduplicating equal strings used to collapse two placeholders into one on one side and shift every later number (the `collections_import` flake). Occurrence numbering compares date-field presence/position/shape independently of millisecond collisions, at the cost of not comparing exact or near-equal timestamp values/equality.
- Stored upload filenames matching `<base>_<10 alphanumeric>.<ext>` → `__FILE_n__`.
- 40-character alphanumeric realtime client ids → `__CLIENT_n__`.
- Random scaffold auth index suffixes (`idx_tokenKey_...`, `idx_email_...`), view clone ids (`_clone_<4>`), dry-run temp view names (`temp_view_<5>`), collection ids (`pbc_...`), UUIDs, and 15-character lowercase alphanumeric record/log ids → `__ID_n__`.
- Any numeric `execTime` property is replaced with `0`.
- Non-finite numbers become `null`, `-0` becomes `0`, bigints become strings, undefined becomes null.

If both sides completed, the two normalized pretty-printed JSON strings are compared:

- Equal → `PASS`.
- Different and the scenario name is listed in `tests/e2e/accepted-diffs.json` → `ACCEPTED`: the console line is followed by the allowlist reason, and the full unified line diff is still written to the report for review.
- Different and not allowlisted → `DIFF`, with a unified line diff (LCS with 3 lines of context) shown first; compact console output shows up to 40 diff lines per scenario, while the report file contains the full diff.
- Either side failed → `ERROR` with up to 20 lines of error text in the console and full error in the report.
- Scenario exports `requiresMail = true` and Mailpit is unavailable → `SKIP` (the only case a scenario is not run); reported with the skip reason in the report.

Output lines are `PASS     NN <scenario name>` / `ACCEPTED` / `SKIP` / `DIFF` / `ERROR` (status column padded to 8 characters), followed by a summary `DIFFERENTIAL SUMMARY: <p> passed, <a> accepted, <d> diff, <e> error, <s> skipped (<total> scenarios)` (or `SELF-CHECK SUMMARY: ...`) and `Full report: tmp/e2e_report.txt`. The full report includes mode, server URLs/binaries, Mailpit endpoint/status, scenario count, allowlist path, per-scenario statuses/diffs/errors/skip reasons, stale allowlist warnings, summary, and elapsed seconds.

Allowlist entries (`tests/e2e/accepted-diffs.json`, a JSON object mapping scenario name to a short reason string) are loaded at startup; a missing/malformed file or non-string/empty reason throws and exits 1. In differential runs, an allowlisted scenario that now `PASS`es produces a `STALE` line (also recorded in the report) telling you to remove it from the allowlist; an allowlist key matching no scenario in a full (non-`--only`) run is reported the same way. Stale entries do not fail the run. In `--self` mode stale entries are not reported.

Exit status (both differential and `--self` modes):

- Exit **1** if any scenario is `ERROR`, or `DIFF` without being allowlisted; or on fatal harness failures (missing binaries, bad allowlist, startup failure, no scenarios, uncaught exception/rejection, interruption).
- Exit **0** otherwise — `PASS`, allowlisted `ACCEPTED` diffs and `SKIP`ped mail scenarios do not fail the run. Stale allowlist warnings do not change the exit code.

This makes differential mode safe as a CI gate. `--self` mode (reference vs reference) is still useful to verify that the reference server and normalization are deterministic (a self-check should report zero diffs and errors).

### Accepted diffs

The allowlist lives in `tests/e2e/accepted-diffs.json` and currently accepts two deliberate divergences:

- `files_thumb_and_url`: hashed thumbnail bytes differ from Go's image encoders (Coronet uses vendored stb PNG/JPEG; dimensions and headers match).
- `logs_list_filter`: request log `data.details` for errors stores Coronet's `ApiError` data or `null` vs PocketBase's wrapped Go error text.

Only add an entry for a deliberate, already documented divergence (see `docs/DECISIONS.md` and [Compatibility](compatibility.md)) with a short reason; when a scenario starts passing, remove its entry (the harness prints `STALE` until you do). The harness also strips the Coronet-only `llms` key from settings before comparison.

## Kotlin client smoke test

`tests/kotlin/CoronetSmoke.kt` is a dependency-free Kotlin client (JDK `HttpClient` plus a tiny hand-written JSON parser; no Gradle or third-party libraries) that calls the API directly the way an Android app would. It exercises superuser auth and collection creation, user creation/password auth/token refresh and the raw `Authorization: <token>` header, record CRUD, list filter/sort/expand/fields and pagination, multipart upload/download plus a file token for a protected file, realtime SSE (`PB_CONNECT`, subscribe, record event, disconnect), batch requests (enabling `settings.batch` first), and—when passed `--anonymous`—the Coronet anonymous auth flow (sign-in, token use, upgrade, old token rejected, password login). `tests/kotlin/run.sh` compiles it with `kotlinc -include-runtime -d tmp/kotlin/smoke.jar` (JDK 21 and the Kotlin compiler live in `tmp/tools/`, overridable via `JAVA_HOME` and `KOTLINC`), builds `tmp/coronet-kotlin` if missing, starts a fresh Coronet with `--anonymousAuth=users` and the reference PocketBase on free ports in 8950–8999 with temp data dirs, creates a superuser on each via the CLI, runs the smoke test against the reference (no anonymous checks) and Coronet (with `--anonymous`), stops both servers, prints one `OK <check>` / `FAIL <check>: <detail>` line per check, and exits non-zero if either run fails; see [Calling Coronet / PocketBase from Kotlin](../getting-started/kotlin-client.md).

## Dart/Flutter SDK smoke test

`tests/dart/bin/smoke.dart` is a Dart package (`tests/dart/pubspec.yaml`, pinned to `pocketbase: 0.26.0` with `http` and a committed `pubspec.lock`) that exercises the official PocketBase Dart SDK through its typed API: superuser auth and collection creation (text/number/bool/select/relation/file/json/date fields), user creation/password auth/token refresh/`authStore` contents/`listAuthMethods`, record CRUD with `getList` (`pb.filter` params, sort, expand, fields, `skipTotal`), `getFullList`, `getFirstListItem`, `getOne`, update and delete, multipart upload via `http.MultipartFile`, public download, thumbnail URL, file token for a protected file, realtime `subscribe`/`unsubscribe`, batch create/update/delete (enabling `settings.batch`), `ClientException` status/response for 400 and 404 errors, health check, and—only with `--anonymous`—the Coronet anonymous auth flow via `pb.send` + `authStore.save` (sign-in, token use, upgrade, old token rejected, password login). `tests/dart/run.sh` resolves dependencies with `dart pub get` (offline when `tests/dart/.dart_tool` exists), builds `tmp/coronet-dart` if missing, starts a fresh Coronet with `--anonymousAuth=users` and the reference PocketBase on free ports in 8650–8699 with temp data dirs, creates a superuser on each via the CLI, runs the smoke test against the reference and Coronet (printing `OK <name>` / `FAIL <name>: <detail>` per check), stops both servers and exits non-zero if either run fails; the Dart binary defaults to `tmp/tools/dart-sdk/dart-sdk/bin/dart` and can be overridden with `DART`, the reference binary with `E2E_REF_BIN`; see [Using the official Dart SDK (Flutter)](../getting-started/dart-flutter.md).

## CI jobs and running them locally

`.github/workflows/ci.yml` runs on `push` and `pull_request` to `main` with four `ubuntu-latest` jobs; `.forgejo/workflows/ci.yml` is an identical copy (apart from a header comment) for Forgejo Actions with an `ubuntu-latest` runner label. The unit/e2e/install jobs install Nim 2.4.2 from the official prebuilt tarball (`nim-2.4.2-linux_x64.tar.xz`), cache `~/.cache/nim-2.4.2`, add its `bin/` to `PATH`, cache `~/.nimble`, and run `nimble install -y --depsOnly`. The e2e and ui jobs use Node 22 via `actions/setup-node`.

| Job | What CI runs | Run locally from the repository root |
|---|---|---|
| `unit` | `nimble test` (all `tests/test_*.nim` suites via `tests/run_all.sh`, each with its own `--nimcache`) | `nimble install -y --depsOnly && nimble test` (or `bash tests/run_all.sh`) |
| `e2e` | Builds `tmp/coronet-dev` (`nim c -d:release -o:tmp/coronet-dev src/coronet_main.nim`), downloads the PocketBase v0.43.1 linux_amd64 release zip and unpacks its `pocketbase` binary as `tmp/pocketbase-ref`, runs `npm ci` in `tests/e2e`, then `node run.mjs` with `E2E_REF_BIN=$GITHUB_WORKSPACE/tmp/pocketbase-ref` (and a Mailpit service container via `E2E_MAILPIT_SMTP=mailpit:1025`, `E2E_MAILPIT_API=http://mailpit:8025`); uploads `tmp/e2e_report*.txt` and `tmp/e2e_*.log` as the `e2e-report` artifact on failure | Put the reference binary at `tmp/pocketbase-ref` (or set `E2E_REF_BIN=/path/to/pocketbase-ref`), put the Mailpit binary at `tmp/tools/mailpit` (or run one and set `E2E_MAILPIT_SMTP`/`E2E_MAILPIT_API`), build `nim c -d:release -o:tmp/coronet-dev src/coronet_main.nim`, then `cd tests/e2e && npm ci && node run.mjs` (or `node tests/e2e/run.mjs` from the root). Without Mailpit the six mail scenarios print `SKIP`. For concurrent local runs use `E2E_SLOT=<name> E2E_PORT_BASE=<port>`. |
| `ui` | Node 22: `cd ui && npm ci && npm run lint && npm run build`, then fails if `git status --porcelain src/coronet/ui_dist` shows changes | `cd ui && npm ci && npm run lint && npm run build && git status --porcelain src/coronet/ui_dist`. `npm run build` is deterministic (two builds into temporary outDirs are byte-identical), so the committed `src/coronet/ui_dist/` must match the sources; rebuild with `npm run build`/`nimble ui` and commit it with the source change. |
| `install` | Runs `bash scripts/install-check.sh` | `nimble install -y --depsOnly && bash scripts/install-check.sh`. The script copies only files under `src/` whose extension is in `installExt` from `coronet.nimble` (the same filter nimble applies) into a temporary package layout, checks `coronet.nim` and `ui_dist/index.html` are present, then compiles and runs a tiny program that does `import coronet`, bootstraps an `App` against a temporary data directory, checks the system collections exist and closes it. |

The `e2e` upload step uses `actions/upload-artifact` with `if: failure()`; `if-no-files-found: ignore`. The `ui` build determinism was checked locally by building twice with `npx vite build --outDir ...` and diffing the outputs.

## See also

- [Testing API/records etc.](../api/overview.md)
- [Architecture](architecture.md)
- [Database layer](database.md)
- [Request pipeline](request-pipeline.md)
- [Hook system](hook-system.md)
- [Compatibility with PocketBase](compatibility.md)
- [Developing the dashboard](../admin-ui/development.md)
