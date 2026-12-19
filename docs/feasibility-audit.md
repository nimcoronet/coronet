# Feasibility audit: multi-tenancy, guest auth, dialect layer, rename

> **Note:** item 4 (the rename) was carried out right after this audit. Paths below such as
> `src/nimbase/...` and `nimbase.nimble` describe the pre-rename tree; they are now
> `src/coronet/...` and `coronet.nimble`. See `docs/DECISIONS.md`.

Date: 2026-12-19. Code audited at commit `25e33e3` (clean tree). Read-only audit: no source,
config or test file was changed. Line numbers refer to that commit. Where something could not
be confirmed from code or a local run, it says **unverified**.

Runs done for this audit (all local, no network, build caches kept under `tmp/audit/`):

* Unit suites: every `tests/test_*.nim`, built with `--nimcache:tmp/audit/nimcache/...`.
  Result: **54/54 suites passed, 698 tests** (`tmp/audit/unit.txt`).
* Differential e2e: HEAD built to `tmp/audit/nimbase-audit` and run through `tests/e2e/run.mjs`
  against the local reference PocketBase (`tmp/pocketbase-ref`), JS SDK `pocketbase@0.26.9`.
  Result: **107 passed, 2 diff, 0 error (109 scenarios)**; the two diffs are the accepted ones (`files_thumb_and_url`, `logs_list_filter`). Report: `tmp/e2e_report_audit.txt`.
* `nimble search coronet` was **not** run: it needs network access (see item 4).

---

## 1. Executive summary

| # | Item | Verdict | Effort | SDK-compat risk | One-line reason |
|---|---|---|---|---|---|
| 1 | Multi-tenancy (SQLite file per tenant) | **Feasible now**: no core refactor; needs a dispatcher plus fixes around it | 10–15 working days | **Low** with subdomains, **Medium** with path prefixes | All runtime state already hangs off a passed `App` ref, and the DSL takes `app` as a parameter. The real problems are operational: one event-loop thread is shared by every tenant (noisy neighbours), restore re-execs the whole process, and crons stop while a tenant is closed. |
| 2 | Guest (anonymous) auth endpoint | **Feasible now** | 2–3 days | **None** (custom route; reuses the exact auth response code) | `recordAuthResponse` and the token code can be reused as they are. Upgrading needs a dedicated endpoint, because the standard update path demands `oldPassword`. |
| 3 | DB dialect layer (prepare for Postgres) | **Not recommended now**. Do a cheap 3–4 day "SQL hygiene" pass instead. | Full interface: 3–4 weeks; hygiene pass: 3–4 days | **High** if Postgres is ever shipped | SQL is built in about 20 modules (116 raw `db.*` call sites). PocketBase's filter semantics *are* SQLite semantics (`IS`, LIKE case folding, affinity, `json_each`). Users also store SQLite SQL themselves (view queries **and** index definitions). |
| 3b | MariaDB/MySQL backend (added on request; see §5b) | **Not recommended**. Harder than Postgres on the points that matter. | 5–8 weeks on top of the 3–4 week dialect layer | **High** | No partial indexes (PocketBase's auth email index is one). DDL is not transactional (collection saves rely on rollback). 64-char identifier limit vs. 255/100 allowed today. `_ci` collations make `=` case- and accent-insensitive. TEXT columns cannot be primary keys or indexed without a prefix length. |
| 4 | Rename Nimbase → Coronet | **Feasible now** | 1–1.5 days (code + docs), plus a deprecation release | **None** | Nothing stored in databases or sent over the wire carries the project name. No env vars exist. The `nimbase.h` "collision" only affects search results: no build clash found. |

**Recommended order:** rename first (4), then a two-tenant isolation spike plus the e2e harness
pointed at a prefixed base URL, then multi-tenancy (1), then guest auth (2). Do the SQL hygiene
pass from item 3 opportunistically; do not build a dialect interface. Reasoning is in §7.

---

## 2. Step 0: current state

### 2.1 Architecture and request flow

* **Process model**: one OS thread, `std/asyncdispatch` + `std/asynchttpserver`. Handlers,
  hooks and DB calls are synchronous; only SSE and file streaming are async
  (`docs/DECISIONS.md:11`, `docs/ARCHITECTURE.md:66-79`). SMTP runs on one background thread
  fed by a channel (`src/nimbase/core/mails.nim:297-312`).
* **Entry points**: `src/nimbase_main.nim:4-6` → `newApp()` + `runCli`
  (`src/nimbase/cli.nim:85-123`). `serve` → `src/nimbase/apis/base.nim:111-158`:
  `bootstrap()`, `registerApiRoutes()`, `onServe`, `cron.start()`, a log-flush loop, then
  `listenAndServe`.
* **App construction**: `newApp` (`src/nimbase/core/app.nim:240-332`) creates the router, cron,
  default settings and every hook. `bootstrap` (`app.nim:381-398`) opens
  `<dataDir>/data.db` and `<dataDir>/auxiliary.db`, runs system migrations, loads settings and
  collections, builds the filesystem, registers system crons, then runs user/DSL migrations.
* **Request flow**:
  1. `listenAndServe(app, addr)` (`src/nimbase/apis/server.nim:174-187`) captures **one** `app`
     in the accept callback.
  2. `handleHttp` (`server.nim:131-163`) builds a `Request`/`Response`, then
     `newRequestEventBase(app, …)`, then `app.dispatch(e)`.
  3. `dispatch` (`server.nim:82-99`) calls `app.router.match(method, path)`, then
     `runChain(middlewares, action)`. Global middlewares are bound in `registerApiRoutes`
     (`base.nim:52-61`): cors, activityLogger, panicRecover, rateLimit, loadAuthToken,
     rejectUnknownToken, superuserIPsWhitelist, securityHeaders, bodyLimit.
  4. Handlers live in `src/nimbase/apis/*.nim`, one file per area (`records_crud.nim`,
     `records_auth.nim`, `realtime.nim`, `files.nim`, …).
  5. Record queries: handler → `core/resolver.nim` (a field resolver for `filter`/`sort`/rules)
     → `tools/search.nim` (filter AST → SQL) → `db/query.nim` (`SelectQuery` builder plus the
     `[[col]]`/`{{table}}` quoting placeholders, `query.nim:130-170`) → `db/sqlite.nim`
     (FFI, statement cache, savepoint transactions).
  6. Writes: `core/records.nim` `saveRecord`/`deleteRecord` (validation, hooks, `onTxComplete`
     after-hooks) and `core/tablesync.nim` for schema changes.
* **DSL** (`src/nimbase/dsl.nim`): a thin macro that emits typed objects and procs. Every one of
  them takes `app: App` as an explicit parameter (`dsl.nim:707-727`), and binds a migration through
  the global `registerMigration` (`dsl.nim:735`). The migration calls
  `syncDslCollection(app, spec)` (`dsl.nim:234-294`), which goes through
  `collectionFromJson` + `saveCollection`, like the admin UI. **The generated code never touches
  a global DB handle.**

### 2.2 Global state inventory

`App` itself (`src/nimbase/core/types.nim:359-446`) holds: `db`, `auxDb`, `settings`,
collection caches, `router`, `cron`, `store` (free-form), `filesystem`, `realtimeClients`,
`pendingLogs` (the logger buffer), `mailQueue`, and every hook. **These are per-instance, not global.**
State stored in `app.store` is per-instance too: rate limiters (`__pbRateLimiters__`,
`src/nimbase/apis/middlewares.nim:64,367-372`, `records_crud.nim:22,750-755`,
`records_auth.nim:704-708`), the active-backup marker (`apis/backups.nim:35-62`,
`core/app.nim:88-93`), the restart flag (`backups.nim:37,159`), and the route/hook "already
registered" guards (`base.nim:53`, `realtime.nim:837`, `records_auth.nim:1195`).

Module-level state (complete list from grepping `^var`, `^let`, `{.threadvar.}` and `{.global.}`
under `src/`; no `{.global.}` exists):

| Global | Where | Read/written by | Referenced by DSL-generated code? | Multi-tenant impact |
|---|---|---|---|---|
| `userMigrations {.threadvar.}: seq[Migration]` | `core/migrations.nim:12` | `registerMigration` (`:14`), `registeredMigrations` (`:18`), `runMigrations` | **Yes**: every DSL collection calls `registerMigration` at module init (`dsl.nim:735`) | Process-wide registry, applied to every app at bootstrap. Fits "same schema for all tenants". Being a threadvar, it is **empty on any other thread**. |
| `fieldFactories {.threadvar.}: Table[string, FieldFactory]` | `core/fields.nim:71` | `registerFieldType`, `newFieldByType`, `fieldTypes` | No | Read-only after init; safe to share. Same threadvar caveat. |
| `generatedCollectionIds {.threadvar.}: Table[pointer, string]` | `core/collections.nim:437` | `newCollection` (`:455`), `clearGeneratedCollectionId`, `updateGeneratedIdIfExists`, `setGeneratedCollectionId` (`:945-983`) | Indirectly (DSL creates collections) | Keyed by raw `Collection` pointer. Entries for collections that are never saved are never deleted (a small leak), and a recycled address could match a stale entry (guarded by an id-equality check at `:960-962`). Pre-existing; more tenants mean more churn. |
| `globalParamCounter` | `db/query.nim:353` | `nextParamName` (used by `search.nim`, `resolver.nim`, `records_crud.nim`) | No | Only guarantees unique placeholder names. Harmless. |
| `macroTimeNow*` | `tools/search.nim:112` | `@now`/`@today` filter macros; tests override it | No | Process-wide test seam. Harmless. |
| `mailTransport*` | `core/mails.nim:239` | Tests/integrations override it | No | Process-wide. Each queued job serializes its own SMTP config (`mails.nim:279-293`), so per-tenant SMTP settings already work. |
| `mailChannel`, `mailWorkerThread`, `mailWorkerStarted` | `core/mails.nim:297-300` | `ensureMailWorker`, `defaultMailTransport` | No | One shared mail thread for the whole process. Fine (jobs are self-contained), but there is no per-tenant fairness. |
| `oauth2FetchToken*`, `oauth2FetchUser*` | `apis/records_auth.nim:206,208` | Tests/custom providers | No | Process-wide test seams. Harmless. |
| `testS3Impl*`, `testEmailImpl*` | `apis/settings.nim:131,133` | `/api/settings/test/*` | No | Process-wide test seams. Harmless. |
| `llmTextCache`, `llmTextBuilt` | `apis/llms.nim:217-218` | `/llm.txt` | No | Static docs; shared is correct. |
| `uiFiles` (let) | `apis/admin_ui.nim:25` | `serveAdminUi` | No | Immutable embedded assets. |
| `SQLITE_TRANSIENT/STATIC` (let) | `db/sqlite3_ffi.nim:46-47` | FFI | No | Constants. |

The other items you asked about:

* **Global DB handle**: none. `app.db` / `app.auxDb` (`types.nim:361-362`).
* **Global settings object**: none. `app.settings` (`types.nim:363`).
* **Realtime subscriber registry**: `app.realtimeClients` (`types.nim:370`); every access goes
  through `app` (`realtime.nim:161-176, 360-410, 507-536`).
* **Caches**: the collection caches are on `App` (`types.nim:364-365`); there is a prepared-statement
  cache per `DbConn` (`db/sqlite.nim:51`, `MaxStmtCache = 256`).
* **Cron scheduler**: `app.cron` (`types.nim:367`), started per app in `serve` (`base.nim:146`).
* **Logger**: `app.pendingLogs` → `app.auxDb`, flushed by a per-app loop (`base.nim:148-153`).
  The `[nimbase] …` stderr lines are just `stderr.writeLine`.
* **Process-wide side effects that are not variables**: `serve` binds an `onTerminate` handler
  that **`execv`s the whole process** on restart (`base.nim:117-133`), and `runForever()`
  (`base.nim:158`).

**Bottom line:** the codebase follows its own rule, "Keep modules free of global mutable state;
state lives on `App`" (`docs/ARCHITECTURE.md:124`). Multiple independent `App`s in one
process are structurally possible. The unit tests already create several apps per process,
though only one after another (`tests/test_ops_fixes.nim:47-325`,
`tests/test_api_backups.nim:11,317,353`). **No test holds two bootstrapped apps open at the same
time.**

### 2.3 Compatibility test coverage (honest view)

**What exists:**

* **A real differential harness**: `tests/e2e/run.mjs` starts the reference PocketBase
  (`tmp/pocketbase-ref`, built from upstream v0.43.1 source per `docs/DECISIONS.md:17`; not
  committed) and NimBase. It runs the same scenarios through the **official JS SDK**
  (`tests/e2e/package.json`, installed `0.26.9`), normalizes ids, dates and tokens, and diffs the
  results (`docs/wiki/internals/testing.md`). There are 109 scenarios. Last committed claim:
  107/109 pass, the 2 diffs accepted (`docs/DECISIONS.md:42`; `tmp/e2e_report_lead.txt`). The
  re-run for this audit: **107 passed, 2 diff, 0 error (109 scenarios)**; the two diffs are the accepted ones (`files_thumb_and_url`, `logs_list_filter`). Report: `tmp/e2e_report_audit.txt`.
* **Unit suites**: 54 files under `tests/`, exercising handlers in-process through `testRequest`
  (`server.nim:115-126`). These compare against expectations written from the PocketBase source
  (`docs/pocketbase-ref/*.md`), **not** against a live server.
* The admin UI is itself a JS-SDK client (`ui/src/pb.js:4`).

**What does not exist:**

* **The Kotlin SDK: nothing.** There is no Kotlin, Dart or other non-JS client test anywhere in the
  repo. Also note that PocketBase's official SDKs are JS and Dart. To my knowledge there is no
  *official* Kotlin SDK, so "the Kotlin SDK" is presumably a community one. Which one is
  **unverified**, and it matters (see open questions).
* The JS SDK version is pinned to the `0.26.x` line only. No other SDK versions are tested.
* The harness's exit code is 0 even on DIFF (`docs/wiki/internals/testing.md`, "Exit status"),
  so it is not a CI gate. **No CI config exists in the repo.**

**Least-tested areas** (scenario counts from grepping `tests/e2e/scenarios/*.mjs`):

| Area | Differential coverage |
|---|---|
| OAuth2 login (`authWithOAuth2`) | **0** scenarios. Unit tests mock `oauth2FetchToken/User`; no live provider has ever been used (`docs/wiki/internals/compatibility.md`, gaps table). |
| OTP login (`authWithOTP`) and MFA (`mfaId` flow) | **0** scenarios (only `requestOTP` is tested). |
| Password reset / verification / email-change **success** paths | Only invalid-token cases (`users_confirm_invalid_tokens.mjs`). The success paths need mail capture, which the harness lacks. |
| Backups API (create/upload/restore/download) | **0** differential scenarios (`backups` appears only in settings scenarios). Unit-tested only. |
| File tokens (`getFileToken`) | 0 direct calls; covered only indirectly by `files_protected.mjs`. |
| Realtime | 3 scenarios. No auth-change/disconnect/reconnect or `PB_CONNECT` resume scenarios. |
| S3 | Fake in-process S3 only (`tests/fakes3.nim`); never a real bucket (`docs/DECISIONS.md:25`). |
| HTTP edge cases | POST without Content-Length returns 411 (`docs/DECISIONS.md:29`); no Range/ETag/If-Modified-Since on downloads (`compatibility.md`). |
| Missing endpoints | `POST /api/sql` (the admin UI calls it, `ui/src/pages/settings/SettingsSql.jsx:78`), `POST /api/settings/apple/generate-client-secret`. |

**Verdict on "done":** for the JS SDK on the record/collection/filter/rules/files core, this is
in good shape. That surface has real differential evidence, which most ports never get. Auth flows
beyond password login, backups, realtime edge cases and **any non-JS SDK** are effectively
untested against the reference. Calling Kotlin compatibility "done" today would be a claim with no
evidence behind it.

---

## 3. Item 1: Multi-tenancy (one SQLite database per tenant)

### Findings

* **The app is a value, not a global.** See §2.2. All request state reaches handlers via
  `e.app`. The only thing tying the server to one app is `listenAndServe(app, …)`, which closes
  over a single `app` (`server.nim:174-187`), and `handleHttp(app, req)` (`server.nim:131-137`).
* **The DSL is compatible.** Generated procs take `app: App` (`dsl.nim:707-727`). Typed hook
  binders take `app` and bind on `app.<hookField>` (`dsl.nim:547-556`). The only global they touch
  is the migration registry, which is the behaviour you want ("same schema, migrate each DB when
  it opens", since `bootstrap` runs `runMigrations` at `app.nim:396`).
* **But user setup code is written against one app.** Library users write
  `let app = newApp(); app.onX…; app.router.get(…); app.runCli()` (`src/nimbase.nim:4-18`,
  `examples/custom/main.nim`). Multi-tenancy needs a **per-tenant setup callback**
  (`proc configure(app: App)`), run for every tenant app the dispatcher opens. That is a
  library API addition, not a refactor.

### Proposed design and estimate

Build a dispatcher **without** a prior core refactor:

1. `TenantHost` object: operator config (root data dir, base domain, prefix mode, max open
   tenants, idle timeout, a `configure` callback) and an LRU `Table[slug, App]`.
2. `handleHttp` resolves the tenant **before** building the `RequestEvent`:
   * subdomain: from the `Host` header (`Request.host` is already filled, `server.nim:113`). This
     must use **operator** config, never per-tenant `trustedProxy` settings (`helpers.nim:119-135`),
     which only exist after the tenant is open;
   * prefix: match `/t/{slug}/…`, strip it, then dispatch with the rest as `path`.
   * It then calls `getOrOpen(slug)`: `newApp(AppConfig(dataDir: root/slug))`, `configure(app)`,
     `bootstrap()`, `registerApiRoutes(app, cfg)`, then `app.cron.start()`.
3. **Eviction**: close idle apps (`app.close()`, `app.nim:400-408`). An app is **pinned** while
   `app.realtimeClients.len > 0`, while a stream response is in flight, or while a backup is
   active (`@activeBackup` in `app.store`).
4. Replace the process-wide `execv` restart (`base.nim:117-133`) with "evict and reopen this
   tenant" when `TerminateEvent.isRestart` fires. Today a single tenant restoring a backup would
   restart **every** tenant.

| Work | Estimate |
|---|---|
| Dispatcher, LRU, idle close, pinning | 2–3 d |
| Server split (`listenAndServe` over a resolver instead of one app) | 0.5 d |
| Prefix stripping; fix the absolute `/_/` redirect (`admin_ui.nim:39-41`); installer URL base (`base.nim:85-96`) | 0.5–1 d |
| `configure(app)` API, docs, DSL example | 1 d |
| Per-tenant restore (no `execv`) | 1 d |
| Cron for closed tenants (central scheduler for auto-backups/cleanup) | 1–2 d |
| Per-tenant PRAGMA/cache limits and query timeout | 0.5 d |
| Control plane (separate listener) | 2 d |
| Tests: two-tenant isolation suite; e2e harness run against `http://acme.localhost:port` and `http://host/t/acme` | 2–3 d |
| **Total** | **≈ 10–15 working days** |

A "refactor first" path (for example moving to thread-per-tenant or a worker pool) is **not
needed for correctness**. It would only be needed to fix noisy neighbours (see Concurrency), and
it would cost several more weeks: ORC refs cannot be shared across threads, and every threadvar
registry (`migrations.nim:12`, `fields.nim:71`) is empty on other threads.

### Token isolation

* The signing key is `record.tokenKey || collection.authOptions.<tokenName>.secret`
  (`core/tokens.nim:44-48`, verification at `:155-160`). Both are random per database: the
  collection secret is `randomString(50)` when the collection is created (`core/collections.nim:208-211`),
  and `tokenKey` is per record.
* Collection IDs are deterministic (`pbc_<crc32(type+name)>`, `collections.nim:109-110`), so
  a tenant-A token's `collectionId` claim **will** resolve in tenant B. Lookup then needs the same
  record id (15 random chars) **and** a signature that verifies against B's key. Result: **rejected**
  (`tokens.nim:150-162`). I did not run a test for this (**unverified at runtime**), but the logic is
  plain. Add it as the first isolation test.
* **Hazard: never provision tenants by copying a template `data.db`.** A copy shares every
  collection secret and every seeded record's `tokenKey`, and then tokens *are* valid across
  tenants. Tenants must be created by bootstrapping an empty dir, with the schema applied by migrations.

### Realtime (SSE)

* Already per-app (`app.realtimeClients`, `types.nim:370`). Broadcasts come from record hooks of
  that app (`realtime.nim:557-640`). Once there is one `App` per tenant, nothing more is needed.
* Constraints: an open SSE connection pins its tenant in the LRU; and with prefixes the SDK
  connects to `<base>/api/realtime`, which works once the prefix is stripped.

### Files

* Local: `newLocalFileSystem(app.dataPath("storage"))` (`core/app.nim:42-48`), so storage is
  already scoped by `dataDir`. Backups go to `<dataDir>/backups` (`app.nim:50-56`).
* S3: config comes from **the tenant's own settings** (`app.nim:31-40`). Every tenant can bring its
  own bucket now. **A shared operator bucket with per-tenant key prefixes is not possible**:
  PocketBase's `s3` settings have no prefix field. Options: a host-level wrapper around
  `newFilesystem` that prepends `<slug>/`, which is **server-side only**, so the SDK is unaffected;
  or a NimBase-only settings key (avoid, because it changes settings JSON).
* Thumbnails and file tokens go through `app.filesystem`, so there is nothing tenant-specific to add.

### Migrations and schema

* "Same schema for all tenants, migrate on open" is **exactly** how it works today: the registry is
  global (`migrations.nim:12`) and `bootstrap` applies pending ones (`app.nim:396`). DSL migration
  names include a hash of the declaration (`docs/DECISIONS.md:39`), so a changed schema re-runs
  once per tenant, the next time that tenant opens.
* What breaks with **different schemas per tenant**: tenant superusers can create and alter
  collections through the API/admin UI (stock PocketBase behaviour). That is fine for
  UI-created collections. For **DSL** collections, a tenant who changes a DSL-declared field type
  makes the next DSL sync fail ("existing fields never altered (type mismatch = error)",
  `docs/DECISIONS.md:39`). That would make `bootstrap` raise and **that tenant fails to open**.
  The dispatcher must turn this into a per-tenant 503, not a crashed process. If schemas must stay
  fixed, lock DSL collections for tenant superusers (`meta.hideControls` already exists per commit
  `25e33e3`, but it is UI-only and the API still allows changes, **unverified**).
* Migrations run lazily, so the first request after a deploy pays the migration cost, and a broken
  migration only shows up when each tenant next opens. Provide a control-plane "migrate all" command.

### Admin UI

* The SDK base URL is **relative**: `new PocketBase(import.meta.env.VITE_BACKEND_URL || '../')`
  (`ui/src/pb.js:4`), and Vite uses `base: './'` (`ui/vite.config.js:6`). Under `/t/acme/_/`,
  `../` resolves to `/t/acme/`, so it **works under a prefix**. Exceptions:
  * `serveAdminUi` redirects `/_` → the **absolute** `/_/` (`admin_ui.nim:39-41`); it must become
    relative or prefix-aware.
  * The OAuth2 redirect page and installer link build URLs from the server side
    (`records_auth.nim:2239-2255`, `base.nim:85-96`). Check both (**unverified** beyond reading).
  * **localStorage collides across tenants on one origin.** The SDK key `pocketbase_auth` and the
    UI keys (`nbColorScheme`, `pbLastActiveCollection`, `pbPinnedCollections`, …,
    `docs/wiki/internals/compatibility.md`, "Storage keys") are per origin, not per path. Logging into
    tenant B's dashboard overwrites tenant A's session in the same browser. A's dashboard then
    sends B's token and gets 401. That is not a security hole (tokens are rejected, see above),
    but it is a broken UX. The same applies to **end-user apps** that use the JS SDK's default
    `LocalAuthStore` for two tenants on one origin.
* **Subdomains avoid all of this** (separate origins, separate storage, absolute paths fine).
  Recommendation: subdomains as the primary mode; prefix mode documented with the localStorage
  caveat.
* Either way, each tenant must set `settings.meta.appURL` to its own public URL, otherwise email
  links point to the wrong place.

### Other per-tenant concerns

| Concern | Today | Per tenant |
|---|---|---|
| Cron | `app.cron` per app, started in `serve` (`base.nim:146`); system jobs in `registerSystemCrons` (`app.nim:363-375`) | Works while the tenant is open. **Closed tenants run no jobs**: no auto-backup (`app.nim:224-238`), no OTP/MFA cleanup, no log cleanup. Needs a host-level scheduler that briefly opens due tenants, or document that cleanup happens on open. |
| Logs DB | `auxiliary.db` per `dataDir` (`app.nim:388-389`) | Already per tenant. That is 2 SQLite connections per tenant (see fds below). |
| Rate limiters | `app.store["__pbRateLimiters__"]` | Already per tenant, but **lost on eviction**, so an attacker can reset limits by making a tenant idle-close. Pin or persist the limiter state, or set idle timeout > rate-limit window. |
| Mail settings | Per-tenant `settings.smtp`, serialized into each job (`mails.nim:279-293`) | Already per tenant. One shared worker thread: one tenant's slow SMTP server delays every tenant's mail (no per-tenant queue). |
| `--dev`, `queryTimeoutMs`, `encryptionEnv` | `AppConfig` per app (`app.nim:240-245`) | Host passes them per tenant. One encryption key for all tenants is acceptable. |
| Superuser powers | Restore, settings, collections | Restore → process `execv` today (see above). SMTP/S3 "test" endpoints make outbound connections (same SSRF surface as PocketBase, but now any tenant admin of your service has it). |
| View collections | Raw SELECT per tenant DB (`tablesync.nim:155-162`) | Confined to that tenant's SQLite file. `load_extension` is not enabled at runtime (`grep` finds no `enable_load_extension`); ATTACH cannot appear inside a view. Low risk, **unverified** by test. |

### Control plane

* Put it on a **separate listener** (for example `--control=127.0.0.1:9000`), or on a reserved
  host (`admin.host.com`) that the resolver never maps to a tenant. Do not put it under `/api/…` of
  any tenant: that namespace belongs to PocketBase.
* Operations: create (mkdir, bootstrap, create the first superuser or return an installer URL;
  `installerUrl` already exists at `base.nim:85-96`), delete (evict, then remove the dir), list,
  migrate-all, suspend. Authenticate with an operator token from env/config, not a PocketBase
  superuser.

### Concurrency, file handles, memory

* **Noisy neighbours: this is the structural weakness.** Everything is synchronous on one thread
  (`docs/DECISIONS.md:11`). One tenant's slow filter, view query or 30 s query timeout
  (`DefaultQueryTimeoutMs = 30_000`, `app.nim:16`) freezes **every** tenant for that long. Bootstrapping
  a tenant that has pending migrations blocks everyone too. Mitigations: a much lower per-tenant
  `queryTimeoutMs`; or shard tenants across several processes behind the proxy you already need
  for subdomains.
* **File descriptors**: each open tenant holds 2 WAL databases, roughly 3 fds each (db, -wal, -shm),
  plus the shm mmaps. That is about 6 fds per tenant plus sockets. With the default `ulimit -n 1024`,
  cap open tenants well below 150.
* **Memory**: the `cache_size = -32000` PRAGMA (`db/sqlite.nim:47-49`) allows up to ~32 MB page cache
  **per connection**, so ~64 MB per tenant worst case, plus up to 256 cached statements per
  connection (`sqlite.nim:51`), the collection caches and the router. 100 hot tenants could reach
  about 6 GB worst case. Use a smaller per-tenant cache and an LRU cap.
* **The blunt alternative**: if you expect tens of tenants rather than thousands, **one process per
  tenant behind a reverse proxy** gives the same SDK view, full fault and CPU isolation, and needs
  zero code. In-process multi-tenancy pays off only with many mostly-idle tenants.

### Files that would change

`apis/server.nim` (resolver-based serve), `apis/base.nim` (serve/restart, route registration per
tenant), `apis/admin_ui.nim` (redirect), `cli.nim` (multi-tenant flags), new
`src/nimbase/tenants.nim` (dispatcher, LRU, control plane), `core/app.nim` (optional pragma/cache
override in `AppConfig`), docs, new tests.

### SDK compatibility risks

* Subdomain mode: **none known**. Each tenant is a full PocketBase surface.
* Prefix mode: the SDK only needs a base URL, so requests work. Risks: localStorage collisions,
  absolute redirects, and server-generated URLs (`appURL`, OAuth2 redirect).

### Test plan

1. Unit: two bootstrapped apps open at once. Token from A rejected by B (all 5 token types). Realtime
   event in A not delivered to B's clients. File in A not readable via B. Rate limiters
   independent. A restore in A leaves B serving.
2. Dispatcher: LRU eviction, pinning with an open SSE client, reopen after eviction, migration
   failure gives 503 for that tenant only.
3. e2e: run the existing 109 differential scenarios with the candidate base URL set to
   `http://t1.localhost:PORT` and to `http://127.0.0.1:PORT/t/t1`. The harness only needs its URL
   construction parameterized. Expect 107/109 in both modes.

### Open questions for you

1. Expected tenant count and activity profile (tens of busy tenants, or thousands of idle ones)?
   This decides in-process versus process-per-tenant.
2. Do tenants get their own superusers who may change schemas, or are DSL collections locked?
3. One shared S3 bucket with prefixes, or bring-your-own-bucket per tenant?
4. Is prefix mode a must, or is subdomain-only acceptable?

---

## 4. Item 2: Guest (anonymous) auth

### Naming warning first

In PocketBase, "guest" already means *an unauthenticated request*: the rate-limit audience is
`@guest` (`docs/API-SPEC.md:41`, `docs/pocketbase-ref/01-records-api.md:215`), there is a
`requireGuestOnly()` middleware (`docs/API-SPEC.md:41`), and the docs use "guest" for no token
(`01-records-api.md:44`). A "guest-authenticated" user would fall under the **`@auth`** audience.
Calling the feature "guest" will confuse rate-limit config and docs. **Call it "anonymous"**
(`auth-with-anonymous`, field `anonymous`).

### Where it goes and what it reuses

* New file `src/nimbase/apis/records_anonymous.nim`, registered next to `bindRecordAuthApi`
  (`records_auth.nim:2455`) on `/api/collections/{collection}/auth-anonymous`. Make it
  **opt-in** per collection through server/library config (for example
  `app.enableAnonymousAuth("users")` or a DSL option). **Do not** put it in
  `authOptions`: that is PocketBase's collection JSON, which the SDK and admin UI read and which
  real PocketBase would reject or drop on import.
* Reuse:
  * `newRecord(col)`, `rec.setPassword(randomString(30))`, and `saveRecord(app, rec)`: the same
    pattern the installer superuser uses (`base.nim:89-94`).
  * `recordAuthResponse(e, rec, "anonymous", nil)` (`records_auth.nim:1177-1184`). This builds
    `{token, record}` with the same enrich/expand path, `authRule` check and `onRecordAuthRequest`
    hook as every other auth method (`records_auth.nim:1106-1175`). The **response shape is
    identical by construction.**
  * Rate limiting: `collectionRateLimitMw(@["authAnonymous", "auth"], …)` (`records_auth.nim:746`),
    the same as the other auth routes (`:2476-2478`).
* Gotchas in that reuse:
  * `recordAuthResponse` calls `checkMFA` (`records_auth.nim:1135`). On a collection with MFA
    enabled, an anonymous user gets `401 {mfaId}` and can never finish. Refuse to enable anonymous
    auth on MFA collections.
  * A non-empty `authMethod` triggers the new-device auth alert if enabled (`:1159-1163`). With an
    empty email it should no-op (**unverified**). Check it, or pass an empty authMethod.
  * The email field is `required: true` by default on new auth collections
    (`collections.nim:344-346`). The anonymous collection needs `email.required = false`. The
    unique index already allows many empty emails (`WHERE email != ''`, `collections.nim:347-350`).
    The endpoint should check this at startup and fail loudly.

### Identifying anonymous records

* Use an explicit custom `bool` field, `anonymous`. It is a **regular** (non-system) field, so it
  shows up in record JSON as an extra key. The SDKs treat records as open maps, so an extra key is
  shape-compatible (the same as any user-defined field).
* Do **not** infer anonymity from `email = ''`. OAuth2 users without email (and stock PocketBase
  setups with optional email) also have empty emails.
* Clients must not be able to set it. Add
  `@request.body.anonymous:isset = false` to the collection's create and update rules, or enforce
  it in an `onRecordCreateRequest`/`onRecordUpdateRequest` hook.

### Upgrade path (without touching standard endpoints)

* The standard update form requires `oldPassword` whenever a non-manager changes the password
  (`records_crud.nim:470-490`). An anonymous user does not know their random password.
* **Recommended**: a dedicated `POST /api/collections/{c}/upgrade-anonymous`, which requires
  auth as an anonymous record of the same collection (`requireSameCollectionContextAuthMw`,
  already used at `records_auth.nim:2473`). Body: `{email, password, passwordConfirm}`. Server side:
  validate, set the fields, set `anonymous=false`, keep `verified=false`, then `saveRecord`. This
  bypasses the HTTP form, so `oldPassword` is never consulted. `saveRecord` rotates `tokenKey` on
  a password/email change (`core/records.nim:849-858`), so the old anonymous token dies. Return
  `recordAuthResponse(...)` with a fresh token. Then the client calls the standard
  `requestVerification`.
* Rejected alternative: give anonymous records manage access over themselves (a manageRule like
  `id = @request.auth.id && @request.auth.anonymous = true`). That skips `oldPassword`
  (`records_crud.nim:470`), but it **also** lets them set `verified` and `email` directly
  (`:437-452`). That is a hole.
* Also offer "link via OAuth2", which works with the standard `authWithOAuth2` if the client then
  merges data. Out of scope.

### Rules and the DSL

* `@request.auth.anonymous = false` works like any auth-record field in a rule (the resolver handles
  `@request.auth.*`; covered by e2e `filter_request_auth.mjs`). In the DSL, rules are strings
  (`tests/dsl_errors/non_string_rule.nim` enforces that), and `anonymous` is declared as a `bool`
  field, so it is fully expressible.

### Abuse protection

* Rate limit: the `authAnonymous` tag, plus the global `@guest` audience on that route, through the
  existing `settings.rateLimits`. Whether rate-limit label validation accepts a new label is
  **unverified** (see `core/settings.nim` validation).
* Cleanup: a cron job like `__pbMFACleanup__` (`app.nim:363-366`, the pattern in `app.nim:333-355`)
  that deletes `anonymous = true` records whose `updated` is older than N days, through
  `deleteRecord` so cascades and hooks run.
* Optional: a per-IP cap on live anonymous records; a captcha or attestation hook through
  `onRecordAuthRequest`.

### Client side (SDK)

* JS SDK: `const r = await pb.send('/api/collections/users/auth-anonymous', {method: 'POST'});
  pb.authStore.save(r.token, r.record);`. Both APIs exist in the JS SDK; the admin UI already uses
  `pb.send` (`SettingsSql.jsx:78`).
* Kotlin: **unverified**. There is no Kotlin code in this repo, and PocketBase has no official
  Kotlin SDK. Whether "your" Kotlin SDK exposes a raw-request call plus a writable auth store
  needs the SDK name and a look at its source (network).

### Estimate, files, tests

* Effort: **2–3 days**: endpoint and upgrade (1 d), cleanup cron, config/DSL option and docs (0.5–1 d),
  tests (0.5–1 d).
* Files: new `apis/records_anonymous.nim`; `apis/base.nim` (registration); `core/app.nim` (cleanup
  cron); optionally `dsl.nim` (an option); docs.
* Tests: unit tests for the response shape (diff it against the `auth-with-password` response, minus
  `meta`); token works on standard endpoints (`authRefresh`, list with rules); rule
  `@request.auth.anonymous = false` denies; client cannot set `anonymous`; upgrade rotates the token,
  needs no `oldPassword`, and leaves `verified=false`; MFA collection refuses; cleanup deletes only
  stale anonymous records. An e2e scenario cannot be differential (PocketBase has no such
  endpoint). Add it as a NimBase-only JS SDK check, plus one using the Kotlin SDK once it is named.
* SDK risk: **none** for standard endpoints. The new endpoint is additive.

### Open questions

1. Which Kotlin SDK (artifact coordinates)?
2. Anonymous records in the main `users` collection, or a separate auth collection?
3. Retention period for never-upgraded anonymous records?

---

## 5. Item 3: Database dialect layer (prepare for Postgres)

### Where SQL is built: scattered

* **Builder and quoting seam**: `db/query.nim` (`SelectQuery`, `[[col]]`/`{{table}}` placeholder
  normalization, `query.nim:77-170, 264-345`). This is the closest thing to a central point, but it
  only covers SELECT assembly and identifier quoting.
* **Filter/sort/rule compiler**: `tools/search.nim` (equality `:465-510`, LIKE `:624-641`,
  `strftime()` `:273-346`, `geoDistance` `:230-262`, `@rowid` sort `:33, 957`).
* **Field resolver** (relations, `:each`, `:length`, JSON paths): `core/resolver.nim:188-202,
  737-752`.
* **Expand**: `core/expand.nim:179`. **Record queries and auth lookups**: `core/records.nim`
  (e.g. `:1158-1159, 1355`), `apis/records_auth.nim:880-891, 2004`.
* **Schema DDL / table sync / views**: `core/tablesync.nim` (28 literals, `PRAGMA table_info` `:40`,
  `sqlite_master` `:57, 735`, `CREATE VIEW` `:162`, JSON migrations `:754-760`), and the per-field
  column DDL in `core/fields.nim` (`columnType` methods `:20-22, 875-879, 1059, 1131, 1315, 1432,
  1491, 1611, 1751, 1968`).
* **System tables / migrations / collections persistence**: `core/migrations.nim:24-40`,
  `core/collections_db.nim`, `core/collections.nim:1213`, `core/logs.nim:19-23`.
* **Handlers with raw SQL**: `apis/files.nim:357`, `apis/logs.nim:100, 148`,
  `apis/records_crud.nim`, `apis/collections.nim`, `apis/realtime.nim`, `cli.nim:79`.
* **DSL macros**: they emit **no SQL**. They go through `saveCollection`/`findRecordsByFilter`
  (`dsl.nim:90-127, 215-217`).
* **Counts** (grep at `25e33e3`): 23 source files contain SQL string literals; 116 direct
  `db.exec/query/queryOne/scalar/execScript/rows` call sites across 20 files; about 55 literals use
  MySQL/SQLite **backtick** quoting, which Postgres rejects.

### SQLite-specific constructs in use

| Construct | Where |
|---|---|
| `json_each`, `json_valid`, `json_type`, `json_array_length`, `json_extract` with the `'$[#-1]'` path | `resolver.nim:188-202, 737, 752`; `records.nim:1158`; `expand.nim:179`; `tablesync.nim:754-760`; `files.nim:357`; `search.nim` |
| `iif()` | `resolver.nim`, `records.nim`, `expand.nim` |
| `strftime(...)` in schema defaults, indexes, stats **and exposed to users in filters** | `migrations.nim:27-28`; `collections_db.nim`; `logs.nim:19,23`; `apis/logs.nim:100`; `search.nim:273-346` |
| `lower(hex(randomblob(7)))` id defaults | `fields.nim:877`; `migrations.nim:26`; `logs.nim`; `collections_db.nim` |
| `COLLATE NOCASE` | `records_auth.nim:880, 891, 2004`; `records.nim:1355`; `fields.nim:946` |
| `LIKE … ESCAPE '\'` relying on SQLite's ASCII case-insensitivity; `-DSQLITE_LIKE_DOESNT_MATCH_BLOBS` | `search.nim:624-641`; `sqlite3_ffi.nim:5` |
| `a IS b` as null-safe equality for arbitrary values | `search.nim:465-489` |
| Multi-argument scalar `min()`/`max()` | `search.nim:252-256` (geoDistance) |
| `rowid`/`_rowid_` | `search.nim:957`; `collections_db.nim`; `records_crud.nim` |
| `INSERT OR REPLACE` | `migrations.nim:40` |
| `sqlite_master`/`sqlite_schema`, `PRAGMA table_info`, `PRAGMA optimize`, `PRAGMA wal_checkpoint`, `VACUUM` | `tablesync.nim:40, 57, 735`; `collections.nim:1213`; `sqlite.nim:734`; `app.nim:371-372`; `apis/logs.nim:148` |
| Connection PRAGMAs (WAL, `busy_timeout`, `foreign_keys`, `cache_size`, …) | `sqlite.nim:47-49` |
| Query timeout via `sqlite3_progress_handler` | `sqlite.nim:14, 215` |
| Online backup API (`backupTo`), and backups that zip the `.db` files | `sqlite.nim:745`; `app.nim:111-117` |
| Column type names relying on affinity (`JSON`, `NUMERIC`, `BOOLEAN DEFAULT FALSE`), JSON stored as TEXT | `fields.nim` `columnType` methods |
| View field inference using SQLite column metadata (`-DSQLITE_ENABLE_COLUMN_METADATA`) | `tablesync.nim:547-571`; `sqlite3_ffi.nim:8` |
| Custom registered functions | Only the FFI binding exists (`sqlite3_ffi.nim:88`); no registration call found. Math functions come from `-DSQLITE_ENABLE_MATH_FUNCTIONS`. |
| `-DSQLITE_DQS=0` (double-quoted strings are identifiers, never literals) | `sqlite3_ffi.nim:4` |

### PocketBase filter semantics that would silently change on Postgres

* `~` / `!~` (LIKE): SQLite LIKE folds ASCII case only. Postgres LIKE is case-sensitive, and
  `ILIKE` also folds non-ASCII. Either choice changes results for some inputs.
* `=` / `!=`: emitted as `COALESCE(x,'') = COALESCE(y,'')` and `IS`/`IS NOT`
  (`search.nim:465-510`). On Postgres, `COALESCE(numeric_col, '')` is a type error, and `IS`
  only works with NULL/TRUE/FALSE (it needs `IS [NOT] DISTINCT FROM`).
* Loose comparisons: `total > '5'`, `active = 1`, and `bool = 'true'` work in SQLite through
  affinity. On Postgres they error or compare as text.
* `?=`, `?~`, …, `:each`: any/all-match via `json_each` subqueries (`search.nim:571-600`). These
  would translate to `jsonb_array_elements`, but NULL, non-array and invalid-JSON values behave
  differently. The `CASE WHEN iif(json_valid…)` guards are SQLite-specific.
* `:length`: `json_array_length` behind guards. `jsonb_array_length` raises on non-arrays.
* `:lower`: SQLite `lower()` is ASCII-only, Postgres is Unicode-aware, so results differ for
  non-ASCII.
* JSON field paths (`data.a.b`): `JSON_EXTRACT` returns SQL-typed values. The equivalent `->>`
  returns text, which changes numeric comparisons.
* `strftime()` in user filters: SQLite format specifiers are part of the public filter language.
  Postgres `to_char` differs.
* `@rowid` sort: Postgres has no rowid.
* Null vs empty: PocketBase's design (`NOT NULL DEFAULT ''`, COALESCE to `''`) is built around
  SQLite. It is portable only if every comparison is rewritten consistently.

### View collections and user-written SQL

* View collections run user-written SELECTs verbatim (`tablesync.nim:155-162`), and their field
  inference depends on SQLite metadata. **They cannot be made portable.**
* **Also user-written: collection `indexes`.** They are stored as raw `CREATE INDEX` strings with
  backticks (for example `collections.nim:347-350`) and are part of the collection JSON that the SDK
  and admin UI send and receive. They are just as non-portable as views, and you did not list them.
* The only honest handling: on a Postgres backend, view queries and index strings would have to be
  in **that backend's dialect**, and export/import between backends would not round-trip. That is a
  visible divergence from PocketBase.

### Verdict

* A dialect interface with SQLite as its only implementation is **not small or contained**. It
  touches about 20 modules, including the most heavily tested and most delicate ones
  (`search.nim` and `resolver.nim`, ported line by line from PocketBase). Estimate: **3–4 weeks**
  to extract it with zero behaviour change, and it would add **no value** until a second backend
  exists.
* Postgres itself would have further problems: a new network client dependency (it would break
  the rule "No new nimble dependencies except nimcrypto, regex", `docs/ARCHITECTURE.md:118-119`),
  blocking network I/O on the single event-loop thread, file-based backups that no longer make
  sense, and semantics that are not PocketBase's. **I recommend against pursuing Postgres
  for a PocketBase-compatible server.** PocketBase itself is SQLite-only, and the filter language
  is defined by SQLite behaviour.
* **Do instead** (3–4 days, contained, useful now, keeps a future option open):
  1. Replace backtick-quoted identifiers with `quoteIdent` / `[[…]]` placeholders. This is
     mechanical, and `DQS=0` already enforces quoting discipline.
  2. Move the repeated JSON fragments (`json_each(CASE WHEN iif(json_valid…`, duplicated in
     `resolver.nim:188`, `records.nim:1158` and `expand.nim:179`) and `COLLATE NOCASE` email lookups
     into one small `db/sqlfrag.nim` with named procs.
  3. Gather the PRAGMA/maintenance calls (`app.nim:371-372`, `apis/logs.nim:148`,
     `tablesync.nim`) behind `db/sqlite.nim` procs.
  These are good hygiene even if Postgres never happens. Re-run the unit suite and e2e after each.

### Open questions

1. What is driving Postgres: scale, ops policy, or managed hosting? If it is multi-tenancy,
   item 1 (SQLite file per tenant) covers it better.

---

## 5b. Addendum: MariaDB / MySQL feasibility

Same premise as §5: SQLite stays the default and MySQL/MariaDB would be a second backend behind
the dialect layer. Everything in §5 (the scattered SQL, user-written view and index SQL,
filter semantics defined by SQLite, a new client dependency, blocking network I/O on the single
event-loop thread, file-based backups) applies here unchanged. Below are the **MySQL-specific**
findings. I did not run anything against a MySQL/MariaDB server, so behaviour claims about those
servers come from their documented semantics, not from tests here.

### Hard blockers (worse than Postgres)

| Problem | Where it hits | Consequence |
|---|---|---|
| **No partial indexes.** MySQL and MariaDB do not support `CREATE INDEX … WHERE …`. | Every auth collection gets `CREATE UNIQUE INDEX … (email) WHERE email != ''` (`core/collections.nim:347-350`). That is how many accounts can share an empty email (OAuth2 users without email, the anonymous accounts from item 2). Users can also write partial indexes in the collection `indexes` JSON, which the SDK and admin UI send. | You need to emulate it with a generated column (`NULLIF(email,'')`) plus a unique index on that column, and the index string in the collection JSON would no longer match what exists in the DB. User-written partial indexes cannot be supported at all, so a valid PocketBase collection import would fail. |
| **DDL is not transactional.** In MySQL/MariaDB, `CREATE/ALTER/DROP` commit the current transaction implicitly. | Collection saves wrap the table DDL and the `_collections` row in one transaction (`core/collections_db.nim:249`, `:325`). Table sync and view operations do the same (`core/tablesync.nim:159, 503, 551, 720, 775, 852`). View field inference creates a temporary view inside a transaction and relies on cleanup (`tablesync.nim:500-510`). Batch requests can mix record writes with these. | A failed collection save can leave a half-altered table with no matching `_collections` row (or the reverse). Postgres has transactional DDL; MySQL does not. Fixing this means reworking schema changes as compensating steps, which is a design change, not a dialect swap. |
| **64-character identifier limit.** | Collection names are accepted up to 255 characters (`core/collections.nim:1591-1593`), collection ids up to 100 (`:1560`), field names up to 100 (`core/fields.nim:786`). Index names are built from names and ids. | Names that pass validation today, and on real PocketBase, would fail at DDL time on MySQL. Lowering the limits changes the API's validation responses (an SDK-visible divergence). |
| **TEXT columns cannot be primary keys, and cannot be indexed without a prefix length.** Before MySQL 8.0.13, TEXT columns cannot have a literal DEFAULT either. | The `id` column is `TEXT PRIMARY KEY DEFAULT (…)` (`core/fields.nim:877`). Every text/email/url/select/relation column is `TEXT DEFAULT '' NOT NULL` (`fields.nim:879, 1179, 1225, 1432, 1752`, …) and many are indexed (email, tokenKey, relations, user indexes). | Column types have to change to `VARCHAR(n)`, which adds a length limit PocketBase does not have (PocketBase text fields have only an optional `max`). Rows also hit MySQL's 65,535-byte row-size limit with many VARCHAR columns. Either a silent behaviour change or new validation errors. |

### Semantics that change silently (SDK-visible)

* **Collations.** The default `utf8mb4` collations (`utf8mb4_0900_ai_ci` on MySQL 8,
  `utf8mb4_general_ci` on many MariaDB versions) are case-insensitive, and the `0900_ai` ones are
  also accent-insensitive. That affects **`=` as well as LIKE**. A filter `name = 'Jose'` would
  match `josé`, and record ids (case-sensitive in SQLite) would compare case-insensitively. Older
  `PAD SPACE` collations, still the default in MariaDB, also make `'a' = 'a '` true. Using a binary
  or `_bin` collation fixes `=`, but then `~` (LIKE) becomes case-sensitive and needs an explicit
  collation per expression. There is no setting that reproduces SQLite's "ASCII-only, `=` exact,
  LIKE case-insensitive" behaviour.
* **Null-safe equality.** `IS` / `IS NOT` between arbitrary values (`tools/search.nim:465-489`)
  becomes `<=>` / `NOT (a <=> b)`. That one translates cleanly.
* **Loose comparisons.** MySQL coerces types like SQLite does, so `total > '5'` and `active = 1`
  keep working. That is closer than Postgres. But its rules differ: `'1abc'` converts to `1`
  (with a warning), and string-vs-number compares as floating point. Edge cases change quietly.
* **JSON.**
  * MySQL 8 has `JSON_TABLE` instead of `json_each`, and `JSON_TYPE` returns `'ARRAY'` (uppercase)
    where SQLite returns `'array'`.
  * `$[last]` replaces SQLite's `'$[#-1]'` path (`core/tablesync.nim:760`).
  * MariaDB stores `JSON` as `LONGTEXT` and has `JSON_TABLE` only from 10.6.
  * Every guarded `json_each(CASE WHEN iif(json_valid…` fragment (`core/resolver.nim:188-202`,
    `core/records.nim:1158`, `core/expand.nim:179`) needs rewriting, including how NULL and invalid
    JSON behave. That changes the edge cases of the `?=`, `:each` and `:length` operators.
* **`strftime()` in user filters** (`search.nim:273-346`) becomes `DATE_FORMAT` with different format
  specifiers. The SQLite specifiers are part of the public filter language.
* **Smaller items:**
  * `iif()` → `IF()`; multi-argument `min/max` → `LEAST/GREATEST` (`search.nim:252-256`).
  * `INSERT OR REPLACE` → `REPLACE INTO` (`core/migrations.nim:40`). `REPLACE` deletes and
    re-inserts, which matters if foreign keys or triggers are ever added.
  * `lower(hex(randomblob(7)))` id defaults → `RANDOM_BYTES` on MySQL, which MariaDB lacks.
    Ids would have to be generated in Nim instead.
  * `COLLATE NOCASE` → a named collation.
  * `PRAGMA`s, `sqlite_master`, `VACUUM` and the online backup API have no equivalent →
    `information_schema`, `OPTIMIZE TABLE`, `mysqldump`.

### One thing that is easier than Postgres

The code already uses backtick quoting in about 55 places, and MySQL accepts backticks natively.
But `quoteIdent` and the `[[…]]` placeholders emit **double quotes** (`db/sqlite.nim:742-743`), which
MySQL treats as strings unless the session sets `sql_mode=ANSI_QUOTES`. That mode is workable,
because `-DSQLITE_DQS=0` already forbids double-quoted string literals. So quoting is a smaller
problem than on Postgres, but nothing else is.

### Other costs

* **Client library.** You would need libmysqlclient (GPL with a FOSS exception) or MariaDB
  Connector/C (LGPL), as a system dependency or vendored C code. That breaks the "single
  self-contained binary" goal (`docs/ARCHITECTURE.md:55-59`) and the dependency rule
  (`:118-119`). Licensing needs a check before vendoring (**unverified** for your distribution model).
* **Query timeout.** It is done with `sqlite3_progress_handler` today (`db/sqlite.nim:14, 215`).
  It would become `MAX_EXECUTION_TIME` (MySQL, SELECT only) or `max_statement_time` (MariaDB).
  The two servers differ here too, so "MySQL support" really means two targets.
* **Testing.** The differential harness compares against SQLite-backed PocketBase. With a MySQL
  backend, every collation, JSON and name-length divergence above shows up as a diff. You would be
  maintaining a list of accepted diffs rather than claiming compatibility.

### Estimate and verdict

* Prerequisite: the full dialect layer from §5 (3–4 weeks).
* MySQL/MariaDB backend on top: column-type mapping with VARCHAR lengths, partial-index emulation,
  non-transactional schema changes reworked, the JSON/collation/date rewrites, client FFI, backups,
  and tests against both MySQL 8 and MariaDB. Estimate: **5–8 weeks**. The non-transactional DDL
  rework and the partial-index emulation are the uncertain parts.
* **Verdict: not recommended.** It is a worse fit than Postgres. Postgres at least has transactional
  DDL, partial indexes and unlimited TEXT. MySQL/MariaDB fails PocketBase's own schema (the auth
  email index) and its atomic collection saves, and it would make `=` case-insensitive by default.
  If the motivation is "the ops team runs MySQL", the honest answer is that a PocketBase-compatible
  server should stay on SQLite. Back up with Litestream-style WAL shipping or the built-in backups
  instead.

### Open question

1. What is driving the MySQL/MariaDB interest: existing infrastructure, managed hosting, or
   reporting/BI access to the data? For BI, a read-only export or replication job from SQLite would
   meet the need without touching the API server.

---

## 6. Item 4: Rename Nimbase → Coronet

### Inventory (case-insensitive `nim_?base`, tracked files only)

824 matches in total. Variant counts: `nimbase` 589, `NimBase` 214, `Nimbase` 10, `NIMBASE` 6,
`nimBase` 0, `nim_base` 0. 513 of the matches are in `docs/wiki/`.

| Category | Occurrences |
|---|---|
| **nimble package** | `nimbase.nimble` (file name; `description`; `bin = @["nimbase_main"]`; `namedBin {"nimbase_main": "nimbase"}`; release task `-o:nimbase`), lines 3-26. |
| **Modules, files, imports** | `src/nimbase.nim` (library root), the `src/nimbase/` directory (59 modules), `src/nimbase_main.nim`. 70 test/example files `import nimbase…` (for example `examples/custom/main.nim:5`). Internal imports under `src/nimbase/` are relative and need no edits. |
| **Binary and CLI text** | `cli.nim:1-30` (usage), `NimbaseVersion` (`cli.nim:13`, used at `:15, 110, 121`), start banner (`base.nim:137`), the `[nimbase]` stderr prefix (`server.nim:72, 96`; `base.nim:130`; `backups.nim:379`; `logs.nim:180`; `mails.nim:295`; `sqlite.nim:621`), `.gitignore:6` (`/nimbase`). |
| **Compile-time defines (user-facing build flags)** | `-d:nimbaseUiDir`, `-d:nimbaseNoUi` (`admin_ui.nim:9-12`; `records_auth.nim:2239-2242`), `-d:nimbaseDocsDir`, `-d:nimbaseNoDocs` (`llms.nim:25, 139`), `-d:nimbaseDslDebug` (`dsl.nim:737`). |
| **Environment variables** | **None exist.** The only env read is the user-named `--encryptionEnv` (`settings.nim:718`). `CORONET_*` would be new, so there is nothing to alias. |
| **Default data dir and file names** | `data/`, `data.db`, `auxiliary.db`, `storage/`, `backups/` (`app.nim:240-243, 386-389`). **None contain the name.** Backup names use PocketBase's `pb_backup_…` (`app.nim:64-80`). |
| **Stored in a DB / sent to clients** | **Nothing name-bearing is persisted or sent over the API.** DSL migration names are `0000000000_dsl_<order>_<name>_<hash>` (`docs/DECISIONS.md:39`). There is no JWT `iss` claim (`tokens.nim:50-56`). Outbound HTTP uses the Nim default UA (`s3.nim:760`, `records_auth.nim:505, 575`). Email templates use PocketBase defaults (`Acme`/`Support`, `settings.nim:109-111`). In-memory only: hook/middleware ids (`nimbaseRequireSuperuserAuth*` at `collections.nim:311`, `crons.nim:85`, `logs.nim:161`, `settings.nim:293`; `nimbaseRecordsCrud*` at `records_crud.nim:1013, 1029`; `nimbaseAuth*` at `records_auth.nim:1248, 1290`; `__nimbaseFilesystemRefresh__`/`__nimbaseAutoBackupCron__` at `app.nim:14, 323`), `app.store` keys (`realtime.nim:837`, `records_auth.nim:1195`), the batch multipart boundary `nimbasebatch` (`batch.nim:161`), and the DSL compile-time `CacheTable"nimbase.dsl.*"` (`dsl.nim:301-302`). |
| **Admin UI branding** | `ui/index.html:7` (title), `AppLayout.jsx:59`, `GuestLayout.jsx:24`, `Installer.jsx:96`, `SettingsApplication.jsx:548`, `SettingsBackups.jsx:170`, `pb.js:3` (comment). localStorage key `nbColorScheme` (`AppContext.jsx:37, 98`); renaming it only resets a saved theme. The served fallback page `admin_ui.nim:27-29`. `/llm.txt` header (`llms.nim:198-221`). |
| **Tests / harness** | `tests/e2e/run.mjs` (default `tmp/nimbase-dev`, `:35`; labels; `isNimBase`), `tests/e2e/package.json:2,6` (`nimbase-e2e`), `tests/dsl_errors/*` (13 matches, expected-error text may embed module paths), assorted `tests/test_*.nim`. |
| **Docs / repo** | README (17), `docs/ARCHITECTURE.md`, `docs/DECISIONS.md`, specs, `docs/wiki/**` (513). Git remote `…/deathnotehub/nimbase.git`. No CI config exists. |

### Collision check

* The compiler's header exists at `~/.choosenim/toolchains/nim-2.4.2/lib/nimbase.h`. The repo has
  **no** `nimbase.h` or `nimbase.c`, and no `passC -I` include paths (`config.nims`; the only C
  compiled is `vendor/sqlite/sqlite3.c` and `vendor/stb/stb_impl.c`). Generated C files are named
  `@mnimbase…nim.c` (nimcache inspected: 160 C files, all `#include "nimbase.h"` resolved from the
  compiler lib, and no generated `.h`). Builds and the unit suite pass. **No clash has happened, and
  I found no mechanism for one.** The collision is about search engines and human confusion, not the
  build.
* `coronet`: no match in the Nim 2.4.2 stdlib, in `~/.nimble/pkgs2` (all installed packages,
  including the deps `nimcrypto` and `regex`), or in the repo. **No clash locally.** Nimble registry
  availability is **unverified** (see below).

### SDK compatibility

Nothing PocketBase-compatible depends on the name. No header, cookie, JSON key, token claim or
route contains it (see the "stored/sent" row). The `/llm.txt` content and dashboard branding change,
and neither is part of the PocketBase API. **Exceptions: none.**

### Breaking changes for existing installs

| Change | Breaks | Mitigation |
|---|---|---|
| Binary `nimbase` → `coronet` | Scripts and systemd units | Release notes. Optionally ship a `nimbase` symlink for one release. |
| `import nimbase` → `import coronet` | Every library user | Keep a deprecated shim `src/nimbase.nim` (`{.deprecated: "use coronet".}` + `import coronet; export coronet`) and a `nimbase/dsl` shim for one release. Note that keeping a module named `nimbase` continues the search-results problem only in source, not in builds. |
| `-d:nimbase*` defines → `-d:coronet*` | Custom builds | Accept both for one release (`when defined(coronetNoUi) or defined(nimbaseNoUi)`; `strdefine` falling back to the old name). |
| Hook/middleware ids | Library code that `unbind`s by id (rare) | Rename them; mention it in the changelog. |
| Data dir, DB contents, env vars | **Nothing** | None needed. |

### Name availability

`nimble search coronet` needs network access to the package list, so **I did not run it**. It is
pending your OK.

### Rename plan (safe order, not executed)

1. Pre-flight: green unit suite + e2e baseline (this audit's runs).
2. `git mv nimbase.nimble coronet.nimble`; update `description`, `bin`/`namedBin`, and the release task
   output. Rename `src/nimbase_main.nim` → `src/coronet_main.nim`.
3. `git mv src/nimbase src/coronet` and `src/nimbase.nim` → `src/coronet.nim`. Fix the root module's
   imports (`src/coronet.nim:20-27`). Leave the internal relative imports unchanged.
4. Add the deprecated `src/nimbase.nim` and `src/nimbase/dsl.nim` shims.
5. Compile defines: add the `coronet*` names and keep the `nimbase*` fallbacks.
6. CLI/banner/stderr text, `NimbaseVersion` → `CoronetVersion` (keep a deprecated alias), the batch
   boundary, hook ids, store keys.
7. Tests: update imports (70 files), `tests/dsl_errors` expected messages, e2e harness defaults
   (`tmp/coronet-dev`), and `package.json`. Run everything.
8. Admin UI strings, `index.html` title, optionally `nbColorScheme`; rebuild the UI and confirm it is
   embedded.
9. Docs: README, ARCHITECTURE, specs, wiki (bulk replace, then a manual review of the prose);
   rebuild and check `/llm.txt`. Log the decision in `docs/DECISIONS.md`.
10. Rename the git remote/repo (your action); update `.gitignore`.
11. One release later: remove the shims and the define fallbacks.

Estimate: **1–1.5 days** for steps 2–9, mostly mechanical plus test reruns; 15 minutes for step 11 later.

---

## 7. Recommended order

1. **Rename (item 4) first.** It is cheap, has zero compatibility risk, and every later item adds
   new files, flags and docs that would otherwise carry the old name. `CORONET_*` env vars (needed
   for multi-tenant host config) then start out with the right prefix.
2. **Harden the differential harness before multi-tenancy.** Specifically: parameterize the
   candidate base URL (needed to test both tenant modes), make DIFF/ERROR return a non-zero exit
   code, and add a CI job. Optionally add mail capture so the confirm-* success paths, OTP and MFA
   get covered. Without this, a dispatcher regression would only surface in the SDK. About 2–3 days.
3. **Two-tenant isolation spike** (about 1 day): two bootstrapped apps in one process, with the token,
   realtime, files and restore tests from §3. That proves §2.2 at runtime before you commit to the
   10–15 day build. If you only need tens of tenants, decide here whether process-per-tenant behind
   a proxy is enough.
4. **Multi-tenancy (item 1).** Use subdomain mode first; add prefix mode after the admin-UI fixes.
5. **Anonymous auth (item 2).** It is independent and small, but it should be built *after* item 1 if
   tenants are coming. Its cleanup cron and rate limits then inherit the per-tenant scheduler
   design instead of being redone.
6. **Item 3**: only the 3–4 day SQL hygiene pass, done when convenient (good after step 2, so the
   harness catches any drift). Do not build a dialect interface; do not plan Postgres,
   and MariaDB/MySQL even less (§5b).
7. A Kotlin SDK smoke test (the SDK you actually use) belongs alongside step 2 if Kotlin
   compatibility is a hard requirement. Today there is zero evidence for it.

---

## 8. Follow-up answers (2026-12-19)

* **Name check**: `nimble search coronet` returned "No package found", so the name is free on
  the nimble registry. The rename (item 4) has been done; see `docs/DECISIONS.md`.
* **Kotlin**: the owner is open to "the PocketBase SDK" or to direct API calls. PocketBase's
  official SDKs are JavaScript and Dart only; there is no official Kotlin SDK (community ones
  exist). This changes little:
  * **Direct API calls** (OkHttp/Ktor plus a small token store) are the lowest-risk option. The API
    is plain REST plus SSE (`/api/realtime`), and the anonymous-auth endpoint from item 2 is a
    single POST whose `{token, record}` you store yourself, then send as `Authorization: <token>`.
  * If a community Kotlin SDK is used, check that it has a raw-request call and a writable auth
    store before relying on it for item 2.
  * Either way, add a small Kotlin smoke test (password login, list with filter, realtime
    subscribe, anonymous auth) next to the JS e2e harness.
* **Tenant count: unknown.** Multi-tenancy is a Coronet-only addition (Go PocketBase has
  nothing like it). Recommendation given the uncertainty:
  * Build the in-process dispatcher from §3, but keep it **opt-in** (a single-tenant `serve`
    stays the default and unchanged).
  * Start with **subdomain mode only**.
  * Ship with hard limits: max open tenants (default ~50, well under the fd limit), idle close, a
    low per-tenant query timeout (for example 5 s instead of 30 s), and a smaller per-tenant
    SQLite page cache.
  * Treat process-per-tenant behind a proxy as the documented escape hatch for tenants that need
    real isolation. Both modes present the same API, so a tenant can move later without SDK changes.
  * Revisit threads or sharding only if real usage shows noisy-neighbour problems.
