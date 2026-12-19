# Changelog

All notable changes to Coronet. Versions follow `vX.Y.Z` git tags; Coronet is 0.x, so minor versions may still
change library APIs (the PocketBase-compatible HTTP API stays compatible).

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
