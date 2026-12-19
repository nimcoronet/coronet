# Contributing

Source: `docs/ARCHITECTURE.md`, `docs/DECISIONS.md`, `docs/CORE-SPEC.md`, `docs/API-SPEC.md`, `docs/UI-SPEC.md`, `docs/S3-SPEC.md`, `docs/DSL-SPEC.md`, `coronet.nimble`, `config.nims`, `tests/run_all.sh`, `tests/config.nims`, `tests/e2e/run.mjs`, `tests/e2e/accepted-diffs.json`, `scripts/install-check.sh`, `.github/workflows/ci.yml`, `.forgejo/workflows/ci.yml`, `ui/package.json`, `ui/vite.config.js`

This page describes the repository layout, how specifications and decisions are maintained, how
unit and end-to-end tests work, and the coding conventions used across Nim, the admin UI and tests.

## Repository layout

| Path | Contents |
|---|---|
| `src/coronet_main.nim` | The `coronet` executable: `newApp()` + `app.runCli()`. |
| `src/coronet.nim` | Public library module; re-exports the core, API, CLI and tool modules. |
| `src/coronet/cli.nim` | Command-line parsing (`serve`, `superuser`, `migrate`, `version`, `help`). |
| `src/coronet/dsl.nim` | Optional typed-collections DSL (`import coronet/dsl`); nothing in `core/` or `apis/` imports it. |
| `src/coronet/core/` | App bootstrap/lifecycle, collections, fields, records, resolver (rules/filters), tokens, settings, logs, migrations, mails, filesystem, request helpers, table sync, shared types. |
| `src/coronet/apis/` | HTTP layer: server/dispatch, middlewares, base route registration and installer, admin UI, records CRUD, record auth, collections, files, realtime, batch, settings, logs, crons, backups, health. |
| `src/coronet/db/` | SQLite C bindings/amalgamation compilation (`sqlite3_ffi.nim`), `DbConn`/transactions (`sqlite.nim`), SELECT builder (`query.nim`). |
| `src/coronet/tools/` | Leaf modules: security/crypto, bcrypt, hook, router, multipart, mime, datetime, cron, picker, inflector, fexpr, search, mailer, mailer templates, zip, thumbs, s3, dbindex, html2text, randomregex. |
| `ui/` | Admin dashboard: Vite 8 + React 19 (plain JSX), React Router 7 HashRouter, Bootstrap 5.3, `pocketbase` JS SDK. Build output is `src/coronet/ui_dist/`. |
| `docs/` | Architecture, module specs, decisions/gaps, PocketBase behaviour notes (`docs/pocketbase-ref/`), proposals and queued requests, and this wiki under `docs/wiki/`. |
| `tests/` | `std/unittest` suites `tests/test_<module>.nim`, runner `tests/run_all.sh`, `tests/fakes3.nim`, DSL compile-error fixtures in `tests/dsl_errors/`, `tests/dsl_migration_probe.nim`, and the differential SDK harness in `tests/e2e/`. |
| `src/coronet/vendor/sqlite/` | Vendored SQLite 3.55 amalgamation (`sqlite3.c`, `sqlite3.h`) compiled into the binary. |
| `examples/custom/` | Complete library example: typed-collection DSL declaration, custom route, record hook, cron job. Build with `nim c -r examples/custom/main.nim serve`. |
| `config.nims` | Project compiler config: `--mm:orc`, `-d:ssl`, `--path:"$projectDir/src"`, unused-symbol hint off. |
| `coronet.nimble` | Package metadata, dependencies (`nimcrypto`, `regex`) and tasks `test`, `ui`, `release`. |
| `.github/workflows/ci.yml` | GitHub Actions CI on push/PR to `main`: jobs `unit`, `e2e`, `ui` and `install` (see [CI must be green](#ci-must-be-green)). |
| `.forgejo/workflows/ci.yml` | Identical CI workflow for Forgejo Actions with an `ubuntu-latest` runner label, apart from a header comment. |
| `scripts/install-check.sh` | Simulates a library install by copying only `installExt` files from `src/` and compiling/running a tiny `import coronet` app; used by the `install` CI job. |

Generated/untracked artifacts: the root `.gitignore` covers `tmp/`, `data/`, `/coronet` and
`*.exe`; `ui/.gitignore` covers `ui/node_modules/` (plus logs and editor files). The built UI in `src/coronet/ui_dist/` is tracked on purpose.
Tests use `tmp/` for binaries and data directories.

## Specifications and decisions workflow

Repository documents in `docs/`:

| Document | Purpose |
|---|---|
| `ARCHITECTURE.md` | Goals, runtime model, source layout, coding conventions and phase-1 leaf module contracts. |
| `CORE-SPEC.md` | Core module contracts: types, model persistence, tablesync, migrations, settings, filesystem, logs, app. |
| `API-SPEC.md` | HTTP layer contracts: server, request helpers, middlewares, route modules, error format; compatibility with PocketBase v0.23+ API. |
| `UI-SPEC.md` | Admin UI stack, source layout, conventions and work split. |
| `S3-SPEC.md` | S3 client and filesystem integration requirements (AWS SigV4, escaping, fake S3 tests). |
| `DSL-SPEC.md` | Typed-collections DSL syntax, generated API, migration rules and limits. |
| `DECISIONS.md` | Running log of design decisions and known gaps/divergences (newest entries at the bottom of each section). |
| `pocketbase-ref/*.md` | Behavioural reference notes derived from PocketBase's Go source (v0.43.1 snapshot; the Go checkout in `tmp/pocketbase` is not committed). These are the ground truth for API compatibility details. |
| `proposals/` | Unbuilt proposals (for example `TYPED-HOOKS.md`). |
| `queued/` | Queued work requests (`DSL-REQUEST.md`, `WIKI-REQUEST.md`). |

Practical workflow:

- **Start by reading `docs/DECISIONS.md`** (the document says to read it before continuing work in a
  new session) and the relevant spec(s) for the area you are touching. `ARCHITECTURE.md` explains the
  runtime model and conventions; `API-SPEC.md` and `pocketbase-ref/` define HTTP behaviour.
- **Write or update the spec before non-trivial work.** Specs are contracts: implement modules to
  the names, signatures, defaults, error codes/messages and limits described there, and update the
  spec if the design changes.
- **For API-facing changes, compare against PocketBase behaviour.** The reference server is built
  from PocketBase's `examples/base` into `tmp/pocketbase-ref` (uncommitted) and run with superuser
  `admin@example.com` / `1234567890`; the differential e2e harness uses it as ground truth.
- **Record decisions and gaps in `docs/DECISIONS.md`.** Add a row with date, decision/gap, why/where
  and plan; mark resolved gaps with `~~strikethrough~~ RESOLVED <date>` plus what was done/where
  rather than deleting the history. Accepted divergences and deferred work stay listed there.
- **Update tests and docs with the code.** Every module has a matching `tests/test_<module>.nim`
  exercising its public API; API-facing changes should also add or extend e2e scenarios. Update
  `DECISIONS.md`/specs/README/wiki when behavior changes, and do not document unimplemented features
  as present (verify claims against the code and the known-gaps list).

## Coding conventions

### Nim (from `docs/ARCHITECTURE.md` and module specs)

- Nim 2.4, compiled with `--mm:orc` (set in `config.nims`). Use 2-space indentation, export public
  symbols with `*`, and prefix stdlib imports with `std/` (for example `import std/[json, os]`).
- **Dependencies:** do not add new nimble dependencies beyond `nimcrypto` and `regex`. Do **not** use
  `std/re` (it requires libpcre); use the `regex` package for regular expressions.
- **Testing:** every module has a `tests/test_<module>.nim` exercising the public API. Compile/test
  from the repository root: `nim c -r --hints:off tests/test_<x>.nim` (`tests/config.nims` adds
  `../src` to the path and writes binaries to `tmp/testbin/`).
- **Errors:** raise `ValueError`, `DbError` or `ApiError` (and `ValidationError` for validation);
  never return error codes silently. The HTTP server converts `ApiError` to the PocketBase error
  JSON and anything else to a 500 (message hidden from clients; stack traces printed only with
  `--dev`).
- **JSON:** use `std/json`. `JsonNode` objects preserve insertion order, which the code relies on for
  output.
- **Time:** all times are UTC. Use `tools/datetime` for the PocketBase text format
  (`"yyyy-MM-dd HH:mm:ss.fffZ"`).
- **State:** keep modules free of global mutable state; runtime state lives on `App`. (User
  migrations are registered in a compile-time registry, `registerMigration`.)
- **Runtime model:** one OS thread runs a `std/asyncdispatch` event loop with
  `std/asynchttpserver`. Request handlers, hooks and the DB layer are synchronous; only the HTTP
  server, SSE realtime fan-out and file streaming are async. Slow outbound SMTP runs on a background
  thread via a channel.
- **Hooks:** follow PocketBase's model: handlers must call `e.next()` to continue the chain and can
  change the event or raise an `ApiError` to stop. Generic `onModel*` hooks wrap the
  `onRecord*` / `onCollection*` phases (plus `onBackupCreate` / `onBackupRestore`; see
  `docs/wiki/library/hooks.md`). Record after-success hooks inside transactions are deferred
  until the outermost transaction commits (`DbConn.onTxComplete`).
- **SQLite:** the database layer is vendored SQLite through `db/sqlite.nim`; quote identifiers with
  `quoteIdent`; use named parameters (`:name`) or positional `?`; nested transactions use
  savepoints. Tables/columns are created with PocketBase-compatible DDL; collections sync their
  record table schema through `tablesync`.
- **Fields/settings:** fields are an inheritance hierarchy (`Field` plus per-type subclasses) with
  shared option names across types; `Record.data` is a `JObject` of canonical JSON values; auth
  options live in `Collection.authOptions`. Defaults and validation error codes/messages match
  PocketBase (`docs/pocketbase-ref/03-collections-fields.md`).
- **Formatting/verification:** `nimble release` must build; `nimble test` must pass; CI must be
  green. Keep changes consistent with surrounding code and avoid unrelated rewrites.

### Admin UI (`docs/UI-SPEC.md`)

- Vite 8 + React 19 with **plain JSX, no TypeScript**; `react-router-dom` v7 **HashRouter** (URLs
  like `/_/#/collections?collection=posts`).
- Styling is **Bootstrap 5.3** and **bootstrap-icons** only; no other UI/CSS frameworks. Bootstrap JS
  is imported once in `main.jsx`; modals/offcanvas are React-controlled wrappers. Dark mode uses
  `data-bs-theme` persisted in `localStorage.nbColorScheme`.
- All API access goes through the official `pocketbase` JS SDK singleton in `src/pb.js`:
  `new PocketBase(import.meta.env.VITE_BACKEND_URL || '../')` (relative default works because the UI
  is served at `/_/`). Superuser auth is `pb.collection('_superusers')`.
- Components are functional components with hooks, generally under ~300 lines (split if larger).
  Every SDK call should catch errors: ignore aborts (`isAbort(err)`), show `toast.error`,
  `setErrors(getApiErrorData(err))`; a 401 clears `pb.authStore` and redirects to `#/login`. Pass
  `requestKey: null` (or a unique key) to avoid unwanted auto-cancellation. Dates from the API are
  UTC strings. No placeholder "TODO" UIs in required features.
- UI development: `cd ui && npm install`, then `npm run dev` (Vite on port 5173, proxy `/api` to
  `http://127.0.0.1:8090`) or `VITE_BACKEND_URL=http://127.0.0.1:8091 npm run dev` for another
  backend. `npm run lint` runs `oxlint`; `npm run build` must succeed with no errors and writes
  `src/coronet/ui_dist/`, which is embedded into the binary at the next Coronet compile.

## Tests

### Unit tests (`tests/test_*.nim`)

- Written with `std/unittest`. Run everything with `nimble test` (which executes
  `bash tests/run_all.sh`) or run one suite directly:

  ```sh
  nim c -r --hints:off tests/test_records.nim
  ```

  `tests/run_all.sh` iterates over every top-level `tests/test_*.nim` suite (non-test helpers such
  as `tests/fakes3.nim` and `tests/dsl_migration_probe.nim` are not matched), compiles and runs it
  with `nim c -r --hints:off --warnings:off --nimcache:"tmp/nc/run_all/<suite>"` (each suite has its
  own nimcache directory), prints `ok <file> (<n> tests)` on success, collects failures
  (`FAIL <file>`), prints `Summary: <total> suites, <passed> passed, <failed> failed`, and exits 1
  with a `FAILED:` list if any suite failed.

- `tests/config.nims` applies `--mm:orc`, `-d:ssl`, `--path:"$projectDir/../src"` and outdir
  `tmp/testbin`. Tests write temporary data under `tmp/` (typically `tmp/test_<name>...`) and remove
  it in setup/teardown; keep new tests isolated and clean up after themselves.
- API tests construct an app with `newApp(AppConfig(dataDir: "tmp/test_<area>"))`, call
  `bootstrap()`, bind the needed middlewares and routes (or `registerApiRoutes()`), and issue
  in-process requests with `app.testRequest(method, url, body, headers)`. `testRequest` uses the
  normal router/dispatch path without sockets and **does not run stream callbacks** (SSE/file
  streams). Raw SQLite tests use in-memory databases or `tmp/` paths.
- `tests/fakes3.nim` is an in-process S3-compatible test server (thread + channels, path-style,
  SigV4 verification) used by `tests/test_s3.nim`, `tests/test_filesystem.nim`,
  `tests/test_api_backups.nim` and related suites. No real S3 bucket is required for unit tests.
- `tests/test_dsl.nim` also compiles `tests/dsl_migration_probe.nim` with `-d:dsl_probe_changed` to
  check that changing a DSL declaration changes its generated migration name, and runs `nim check`
  on every fixture in `tests/dsl_errors/` expecting the documented compile-time error and line.
- `docs/ARCHITECTURE.md` mentions `tests/runall.nim`; the actual test runner in the repository is
  `tests/run_all.sh`.

### End-to-end tests (JS SDK differential harness)

`tests/e2e/` contains Node.js scenarios that run against a live reference PocketBase binary and a
live Coronet binary, normalize/sort both JSON results, and report identical/different/error results.

Prerequisites:

- Node.js and `pocketbase` installed in `tests/e2e` (`cd tests/e2e && npm install`; declared as
  `pocketbase ^0.26.0` in `tests/e2e/package.json`).
- Reference PocketBase binary at `tmp/pocketbase-ref` (built from PocketBase v0.43.1 source,
  uncommitted; CI downloads the v0.43.1 release there; `run.mjs` fails with `Missing reference
  binary` if absent) or set `E2E_REF_BIN=/path/to/pocketbase-ref`.
- Coronet binary at `tmp/coronet-dev` by default, or set `E2E_NB_BIN=/path/to/binary`.
- The harness creates fresh data directories and runs `superuser upsert admin@example.com
  1234567890` for both servers before starting them.

Run from the repository root:

```sh
node tests/e2e/run.mjs                 # reference vs Coronet
node tests/e2e/run.mjs --self          # reference vs a second reference process
node tests/e2e/run.mjs --only=records  # only scenarios whose name/file contains "records"
```

How it works:

- Loads every `tests/e2e/scenarios/*.mjs` sorted by filename (109 scenarios currently). Each module
  exports `name`, an async `run(pb, ctx)` function, and optionally `timeoutMs` (default 30000 ms).
  `pb` is a `PocketBase` client already authenticated as the superuser (`admin@example.com` /
  `1234567890`); its auto-cancellation is disabled and mutating requests are spaced by 5 ms so
  timestamp ordering is deterministic. `ctx` provides:
  `baseUrl`, `superuserEmail`, `superuserPassword`, `sleep(ms)`, `guest()` (new unauthenticated
  client), `newClient()`, `superuser()` (authenticated client), `capture(fn)` (returns the error as
  `{status, response}` instead of throwing), `waitFor(check, {timeout=5000, interval=50})`, and
  `withTimeout(promise, ms, label)`.
- If a scenario throws a `ClientResponseError`, the harness records its status/response so a
  difference is reported as `DIFF` rather than a harness error. Returned values are JSON-normalized
  and deeply sorted before comparison.
- Servers run on ports `E2E_PORT_BASE` (default `8191`) for the reference and
  `E2E_PORT_BASE + 1` (`8192`) for Coronet. In `--self` mode the second reference uses
  `E2E_PORT_BASE + 2` (`8193`). Server logs are written to `tmp/e2e_ref.log` and `tmp/e2e_nb.log` (or
  `tmp/e2e_ref2.log` in self mode). Data directories are `tmp/e2e_ref`, `tmp/e2e_nb` (or
  `tmp/e2e_ref2`); setting `E2E_SLOT=<name>` appends `_<name>` to the data directories,
  migrations directories and report path (it does not change ports or log file names; use
  `E2E_PORT_BASE` to avoid port conflicts when running concurrently).
- Normalized JSON is compared per scenario: equal is `PASS`; different is `DIFF`, or `ACCEPTED`
  if the scenario name is in the allowlist `tests/e2e/accepted-diffs.json` (with its reason printed
  and the full diff kept in the report); a side failure is `ERROR`. Dates are numbered per
  occurrence in traversal order rather than deduplicated by value, so millisecond collisions
  between servers do not change placeholder numbering.
- The summary line reports `passed`/`accepted`/`diff`/`error` counts, and the full report
  (including diffs) is written to `tmp/e2e_report.txt` (or `tmp/e2e_report_<slot>.txt`).
- Exit code is 1 if any scenario `ERROR`s or produces an unaccepted `DIFF`, or on harness failure
  (missing binaries, malformed allowlist, startup failure, interruption); otherwise 0. Accepted
  diffs do not fail. In differential mode, allowlist entries whose scenario now passes are printed
  as `STALE` (and in the report) without failing, so the list can shrink; `--self` exits 1 on any
  `DIFF`/`ERROR` and does not report stale entries. The harness stops its child servers on exit
  and on SIGINT/SIGTERM.
- Updating the accepted diffs: `tests/e2e/accepted-diffs.json` is a JSON object mapping scenario
  name to a short non-empty reason. Only add an entry for a deliberate, documented divergence (see
  `docs/DECISIONS.md` and `docs/wiki/internals/compatibility.md`); when a scenario starts passing,
  remove its entry (the harness prints `STALE <name>` until you do). See
  [Testing](internals/testing.md#accepted-diffs) for the current entries and CI commands.

A scenario module has this shape (create its own collection with unique names; avoid depending on
state from other scenarios — both sides start from fresh data directories):

```js
export const name = 'my_feature'

export async function run(pb, ctx) {
  await pb.collections.create({
    name: 'my_things',
    type: 'base',
    fields: [{ name: 'title', type: 'text' }],
    listRule: '',
    viewRule: '',
  })
  const created = await pb.collection('my_things').create({ title: 'x' })
  const listed = await ctx.guest().collection('my_things').getList()
  const denied = await ctx.capture(() => ctx.guest().collection('my_things').update(created.id, { title: 'y' }))
  return { created, listed, denied }
}
```

When changing API behavior, run the relevant e2e scenarios against the reference binary to verify
parity, and run `nimble test` for the unit suites.

## CI must be green

CI runs on every push and pull request to `main` via `.github/workflows/ci.yml`, with an identical
Forgejo mirror at `.forgejo/workflows/ci.yml` (it needs Forgejo Actions with a runner labelled
`ubuntu-latest`). All four jobs must pass before a change is considered done:

| Job | What it checks | How to run locally (from the repository root) |
|---|---|---|
| `unit` | Nim 2.4.2, `nimble install -y --depsOnly`, `nimble test` (all `tests/test_*.nim` suites with per-suite nimcache; non-zero on any failure) | `nimble install -y --depsOnly && nimble test` |
| `e2e` | Builds `tmp/coronet-dev`, downloads reference PocketBase v0.43.1 to `tmp/pocketbase-ref`, runs `npm ci` and `node run.mjs` in `tests/e2e`; unaccepted `DIFF`/`ERROR` exits 1; uploads the report as an artifact on failure | Build `tmp/coronet-dev` (`nim c -d:release -o:tmp/coronet-dev src/coronet_main.nim`), place PocketBase v0.43.1 at `tmp/pocketbase-ref` (or set `E2E_REF_BIN`), then `cd tests/e2e && npm ci && node run.mjs` |
| `ui` | Node 22: `cd ui && npm ci && npm run lint && npm run build`, then fails if `git status --porcelain src/coronet/ui_dist` is non-empty (the committed dashboard build must match the sources; the Vite build is deterministic) | `cd ui && npm ci && npm run lint && npm run build && git status --porcelain src/coronet/ui_dist` |
| `install` | Simulates a nimble library install: copies only `src/` files whose extension is in `installExt` from `coronet.nimble` to a temp layout, compiles and runs a tiny program that `import coronet` and bootstraps a throwaway `App` | `bash scripts/install-check.sh` |

The unit, e2e and install jobs install Nim 2.4.2 from the official prebuilt
`nim-2.4.2-linux_x64.tar.xz` tarball (cached under `~/.cache/nim-2.4.2`) and cache `~/.nimble`;
the e2e and ui jobs also use Node 22. The e2e job writes `tmp/e2e_report*.txt` (plus server logs)
and uploads them as the `e2e-report` artifact on failure; see
[Testing](internals/testing.md#ci-jobs-and-running-them-locally) for details.

### Rebuilding `src/coronet/ui_dist`

`src/coronet/ui_dist/` is committed (like PocketBase's `ui/dist`) and embedded into the binary at
compile time. After changing anything under `ui/src` (or UI dependencies), run `cd ui && npm run
build` (or `nimble ui` from the root) and commit the rebuilt `src/coronet/ui_dist/` together with
the source change. The `ui` CI job fails if `git status --porcelain src/coronet/ui_dist` shows
changes after building, i.e. if the committed dashboard build is stale or non-deterministic.
`npm run build` was verified deterministic by building twice into temporary outDirs and diffing.

## Suggested contribution checklist

1. Read `docs/DECISIONS.md` and the relevant spec (`CORE-SPEC`, `API-SPEC`, `UI-SPEC`, `S3-SPEC` or
   `DSL-SPEC`) and the corresponding `docs/pocketbase-ref/` notes.
2. Update the spec/proposal if the change alters a contract or design.
3. Implement the change following the conventions above (no new dependencies, no `std/re`, state on
   `App`, synchronous handlers/hooks, PocketBase-compatible errors and messages).
4. Add or update unit tests (`tests/test_<module>.nim`, run with `nimble test`) and, for API-facing
   changes, differential e2e scenarios (`tests/e2e/scenarios/`).
5. If the UI changed, rebuild `src/coronet/ui_dist/` (`cd ui && npm run build` or `nimble ui`) and commit it with the source change, update
   `UI-SPEC.md`/docs as needed, and recompile the binary.
6. Update `docs/DECISIONS.md` for new decisions/gaps or resolved items, and update the relevant docs
   or wiki page with verified behavior.
7. Verify `nimble release` succeeds and review the final diff for unrelated changes.
8. Make sure CI passes locally where possible (`nimble test`, the e2e harness with `E2E_NB_BIN`,
   `ui` lint/build + clean `src/coronet/ui_dist` status, and `scripts/install-check.sh`); CI must be
   green before merge. If the UI changed, commit the rebuilt `src/coronet/ui_dist`; if an e2e
   scenario starts passing, remove its entry from `tests/e2e/accepted-diffs.json`.

## See also

- [Installation and building](getting-started/installation.md)
- [Command line](getting-started/cli.md)
- [Developing the dashboard](admin-ui/development.md)
- [Architecture](internals/architecture.md)
- [Database layer](internals/database.md)
- [Request pipeline](internals/request-pipeline.md)
- [Hook system](internals/hook-system.md)
- [Testing (unit + JS SDK comparison)](internals/testing.md)
- [Compatibility with PocketBase](internals/compatibility.md)
- [Migrations](library/migrations.md)
- [Typed collections (DSL)](library/dsl.md)
