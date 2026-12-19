# Changelog

All notable changes to Coronet. Versions follow `vX.Y.Z` git tags; Coronet is 0.x, so minor versions may still
change library APIs (the PocketBase-compatible HTTP API stays compatible).

## v0.3.0 (2026-12-19)

### Added
- **JavaScript hooks (`pb_hooks`):** PocketBase-style `pb_hooks/*.pb.js` files on vendored QuickJS-ng v0.18.0, as an
  opt-in module (`coronet/jsvm`; only the `coronet` binary registers it, `import coronet` never compiles QuickJS).
  - API: `routerAdd`/`routerUse` with middlewares, every `on*` hook (tagged or not, including model, backup, realtime
    and request hooks), `Record`/`Collection` wrappers, `$app` queries, `$apis`, `$security`, `$os.getenv`,
    `cronAdd`/`cronRemove`, local CommonJS `require`, PocketBase's `ApiError` classes, `e.request.url.query()`.
  - **Async without blocking the server:** `$http.send` returns a Promise (timeout 30 s default, 120 s max; at most
    32 concurrent requests, `JsvmConfig.httpMaxConcurrent`). `routerAdd` handlers and middlewares may be `async`;
    other requests keep being served while they wait, and a rejected Promise gives the same error response as a
    thrown error. Hooks that run after a save and cron jobs may start async work fire-and-forget (errors logged).
    Hooks inside a save transaction cannot wait: use the blocking `$http.sendSync` there (10 s default).
  - One VM per app (closures and globals persist; `--hooksPool` is accepted and ignored), script timeout and
    memory limit, reload on file change (`--hooksWatch`), flags `--hooksDir` and `--hooksTimeout`, editor types
    written to `<dataDir>/types.d.ts`, one isolated VM per tenant in multi-tenant mode.
  - Differences from PocketBase's VM and the APIs not implemented yet are listed in
    `docs/wiki/library/js-hooks.md`.
- **Generic model hooks:** PocketBase's `onModelValidate`, `onModelCreate`, `onModelCreateExecute`,
  `onModelAfterCreateSuccess`, `onModelAfterCreateError`, and the Update/Delete counterparts (13 hooks total) on
  `App`. Each `ModelEvent` carries `{app, model: Model{kind, record, collection}, requestInfo}` (`ModelErrorEvent`
  adds `error`); model hooks wrap the matching record/collection hook in order, are tagged by collection id/name
  for records and `_collections` for collections, and skip the operation's work when a handler does not call
  `e.next()`. No handlers bound means unchanged behaviour and cost. Settings saves do not fire model hooks
  (known difference; see `docs/DECISIONS.md` and `docs/wiki/library/hooks.md`).
- **Backup hooks:** `onBackupCreate` and `onBackupRestore` (`BackupEvent{app, name, exclude}`) around
  `createBackup` / `restoreBackup`. Handlers can rename the archive, change excluded data-dir entries, or abort
  by not calling `e.next()`; busy guards still run before the hook, exceptions propagate, and the auto-backup
  cron path fires `onBackupCreate`. See `docs/wiki/library/hooks.md` and `docs/wiki/api/backups.md`.

### Testing
- The differential e2e harness also runs Coronet in **multi-tenant prefix (`/t/e2e`) and subdomain
  (`e2e.localhost`) modes** (`E2E_TENANT_MODE`, `make e2e-tenants-prefix|subdomain`, both in CI): every tenant answers
  exactly like a standalone PocketBase (113 passed, 2 accepted, 0 diff in all three modes).

### Fixed
- **Comma-separated request headers were truncated.** Nim's HTTP parser split every header line on commas and
  Coronet read only the first piece. Effects: CORS preflights echoed only the first of
  `Access-Control-Request-Headers` (browsers then blocked cross-origin requests sending `Authorization` +
  `Content-Type`), `@request.headers.*` in API rules saw only the first item, and with `trustedProxy` +
  `useLeftmostIP` the rightmost IP was returned. Header values are now stored one per line, unsplit, like Go's
  net/http (the framing headers excepted), and the trusted-proxy IP comes from the last header line like
  PocketBase. The in-process `testRequest` helper stores headers the same way so tests see what production sees.

### Companion projects
- Coronet JS/TS SDK on npm: `npm install @nimcoronet/sdk` (https://github.com/nimcoronet/js-sdk), extends the
  official PocketBase JS SDK with anonymous auth, tenants, live queries, retries and more.
- Coronet PHP SDK: https://github.com/nimcoronet/php-sdk

## v0.2.0 (2026-12-19)

No breaking changes: everything new is additive or opt-in, and single-tenant `coronet serve` behaves as before.

### Added
- **Multi-tenancy (preview, opt-in):** one process serves many tenants, each a normal data directory with its own
  database, superusers, settings, files, tokens and realtime clients. Tenants are selected by subdomain
  (`acme.example.com`) or path prefix (`example.com/t/acme/`), so the official SDKs just take a different base URL.
  `coronet tenants serve|create|list|delete|migrate`; LRU of open tenants with idle close and pinning; suspend/resume;
  maintenance (cleanup jobs, auto backups) for closed tenants; a separate token-protected control plane
  (`--control`, `CORONET_CONTROL_TOKEN`). See `docs/wiki/concepts/multi-tenancy.md`.
- **Anonymous auth (opt-in per collection):** `POST /api/collections/{c}/auth-anonymous` returns the standard
  `{token, record}`; `POST .../upgrade-anonymous` sets email and password without `oldPassword`; hourly cleanup of
  stale anonymous records; `--anonymousAuth=users[:days]`.
- `POST /api/sql` (superuser SQL console, PocketBase 0.38+ API) and the dashboard's SQL page.
- `POST /api/settings/apple/generate-client-secret` on a pure-Nim ES256 implementation (RFC 6979 nonces).
- File downloads with `Range`, `If-Modified-Since`/`If-None-Match`, `HEAD`, streamed from disk or S3
  (Go `http.ServeContent` semantics).
- `GET /api/openapi.json` (superuser-only by default) and `coronet typegen --lang=ts|kotlin`.
- Dashboard: record external-auth list, Apple secret generator, API preview pages, accent color theme, Dart snippets.
- Docs site with a landing page: https://nimcoronet.github.io/coronet/
- `Makefile` for everyday work: `make dev`, `make dev-tenants`, `make release`, `make test`, `make e2e`, `make docs`
  (`make help` lists all targets).

### Fixed
- `POST` without `Content-Length` gets an empty body instead of `411` (as Go's net/http does).
- Download routes honour `*:file` / `<collection>:file` rate-limit rules.

### Testing and CI
- CI on every push: unit suites (parallel compile), differential e2e against the reference PocketBase v0.43.1 built
  from source (fails on any non-allowlisted diff), mail flows through Mailpit, official Dart SDK and a Kotlin client
  against both servers, UI build, library install check.
- Opt-in real S3 test, verified against Cloudflare R2.

### Companion projects
- Coronet Kotlin SDK: https://github.com/nimcoronet/kotlin-sdk

## v0.1.1 (2026-12-19)
- Installable as a library from the git URL: vendored C sources moved to `src/coronet/vendor/`, the built dashboard
  committed in `src/coronet/ui_dist/` (no Node.js needed), MIT license.

## v0.1.0 (2026-12-19)
- First release under the Coronet name (formerly NimBase): PocketBase-compatible HTTP API, admin dashboard,
  realtime, S3, backups, hooks, DSL for typed collections.
