# Compatibility with PocketBase

Source: `docs/DECISIONS.md`, `docs/ARCHITECTURE.md`, `docs/UI-SPEC.md`, `README.md`, `tests/e2e/run.mjs`, `src/nimbase/apis/base.nim`, `src/nimbase/apis/settings.nim`, `src/nimbase/apis/middlewares.nim`, `src/nimbase/apis/llms.nim`, `src/nimbase/core/request.nim`, `src/nimbase/core/settings.nim`, `src/nimbase/core/fields.nim`, `src/nimbase/tools/thumbs.nim`, `src/nimbase/tools/router.nim`, `src/nimbase/apis/batch.nim`, `src/nimbase/apis/backups.nim`, `src/nimbase/core/collections.nim`, `src/nimbase/dsl.nim`, `src/nimbase/apis/records_crud.nim`, `ui/src/App.jsx`, `ui/src/pb.js`, `ui/vite.config.js`, `ui/src/pages/settings/SettingsApplication.jsx`, `ui/src/pages/settings/SettingsSql.jsx`, `ui/src/pages/settings/SettingsCrons.jsx`, `ui/src/pages/settings/SettingsStorage.jsx`, `ui/src/pages/collections/editor/ProviderSettingsModal.jsx`

NimBase targets PocketBase v0.23+ REST/realtime API compatibility (reference snapshot v0.43.1) so the official `pocketbase` JS SDK works unchanged. This page lists the current gaps, deliberate divergences and NimBase-only extensions from `docs/DECISIONS.md`, the e2e harness and source inspection. Everything not listed is intended to match PocketBase.

## NimBase-only extensions

Additive features with no PocketBase counterpart:

| Extension | Details |
|---|---|
| **`llms` setting and `/llm.txt` routes** | `defaultSettings()` adds top-level `llms: {"enabled": true}`. No validation; missing/non-boolean `enabled` is treated as `true` by `llmTextEnabled()`. When enabled, `GET /llm.txt`, `/llms.txt` and `/llms-full.txt` serve one Markdown document assembled on first use from files embedded at compile time (wiki in `Home.md` order, sorted unlisted wiki pages, specs and proposals; not `pocketbase-ref/` or `queued/`) as `text/plain; charset=utf-8` with `Cache-Control: public, max-age=3600`. `-d:nimbaseDocsDir=/abs/path` embeds another docs folder; `-d:nimbaseNoDocs` embeds nothing and serves a short notice. Disabled makes the paths return the same `404 {"data":{},"message":"File not found.","status":404}` as an unknown path. The admin UI toggle is Settings → Application → "LLM documentation (/llm.txt)". The e2e harness strips `llms` from settings comparisons. See [HTTP API overview](../api/overview.md#documentation-routes), [Settings](../concepts/settings.md) and [Installation and building](../getting-started/installation.md). |
| **Typed-collections DSL** | Optional `nimbase/dsl` `collection` macro declares base/auth collections in Nim and generates typed record objects, `to*`/`apply`/`find*`/`save`/`delete`, and a migration syncing the declaration onto the runtime collection (same validation, table sync and API routes as UI-created collections). Plain `Record` access still works. `hooks = false` skips typed binders. See [Typed collections (DSL)](../library/dsl.md) and `docs/DSL-SPEC.md`. |
| **Typed hooks** | Unless `hooks = false`, each DSL collection generates typed binders (`app.onPostCreate(proc (e: PostEvent) = ...; e.next())`) over the untyped `onRecord*` hooks, tagged with the collection name. `e.next()` writes typed changes back before the rest of the chain; after-success/after-error hooks are read-only (mutating typed data then calling `next()` raises `ValueError`). |

## Unimplemented features and platform gaps

| Gap | Details |
|---|---|
| **JS hooks VM (`jsvm` / `pb_hooks`) not implemented** | No JavaScript runtime or `pb_hooks` loading; use Nim `App` hooks and `app.cron`. `docs/DECISIONS.md` leaves jsvm undecided. |
| **No generic `OnModel*` hooks** | Only `onRecord*`, `onCollection*` and other typed hook events exist; Nim has no generic `Model`. See [Hook system](hook-system.md). |
| **No `POST /api/sql` endpoint** | The admin UI SQL console (`ui/src/pages/settings/SettingsSql.jsx`) calls `POST /api/sql`, but `src/nimbase/apis/base.nim` registers no SQL route and no `apis/sql.nim` exists; a stock server answers `404` and the page shows "The SQL console endpoint is not available on this server (404)." |
| **No `POST /api/settings/apple/generate-client-secret` route** | `src/nimbase/apis/settings.nim` registers only `GET/PATCH /api/settings`, `POST /api/settings/test/s3` and `POST /api/settings/test/email`; the Apple provider modal (`ui/src/pages/collections/editor/ProviderSettingsModal.jsx`) tells users to paste a generated secret. Users must generate it elsewhere (`docs/DECISIONS.md`). |
| **Not verified against real external services** | S3 is tested only against the in-process fake S3 (`tests/fakes3.nim`), not a real AWS/MinIO bucket; OAuth2 has all 32 providers but tests mock `oauth2FetchToken`/`oauth2FetchUser` (no live provider); SMTP is tested against an in-process fake SMTP server (`tests/test_mailer.nim`), not a real relay. |
| **No backup hooks** | No `onBackupCreate` / `onBackupRestore`; backup endpoints fire only request logging (and `onTerminate` on a restore restart). |
| **Collection-aware file rate limiting** | Files API does not evaluate PocketBase's `<collection>:file` / `*:file` rate-limit tags; only global rate-limit rules apply (the admin UI rate-limit help lists `*:file`, but the files routes do not bind a collection rate limiter). |

## Accepted and known divergences

| Area | NimBase vs PocketBase |
|---|---|
| **POST with no `Content-Length`/chunked body** | `std/asynchttpserver` answers `411 Content-Length required.` before the handler; PocketBase accepts it. Browsers, Node `fetch` and the SDK send `Content-Length: 0`; only bare requests such as `curl -X POST` are affected. (`src/nimbase/apis/server.nim`) |
| **Request log `data.details` for errors** | NimBase stores the `ApiError.data` copy when non-empty, otherwise `null`; PocketBase stores the wrapped Go error text (e.g. `sql: no rows in result set`). Accepted; `logs_list_filter` exercises it. (`src/nimbase/apis/middlewares.nim`) |
| **Thumbnails and download responses** | Vendored stb decodes png/jpeg/gif/bmp and encodes png/jpeg: GIF/BMP thumbs become PNG; WebP sources cannot be decoded and fall back to the original; sources over 64,000,000 pixels are refused (PocketBase has no limit); output bytes differ from Go's encoders. No `ThumbError` download-event field. Downloads do not implement `Range`, `If-Modified-Since`, `Last-Modified` or ETag; the whole file is read into memory and streamed in 64 KiB chunks above 1 MiB. (`tools/thumbs.nim`, `apis/files.nim`) |
| **Regex options in fields** | Text/password `pattern`, `autogeneratePattern` and `id` pattern use the Nim `regex` package, not Go's RE2. Common invalid patterns return Go's exact error text, but some Go-accepted patterns are rejected (e.g. `(?<name>...)`, `a{,}`, `a{0,1000}`), answering `validation_invalid_regex` `"Invalid regular expression."`. (`core/fields.nim`) |
| **`?fields=` on paginated results** | Picker applies only to `items` inside the envelope; pagination is detected by JSON shape (exact keys `page`, `perPage`, `totalItems`, `totalPages`, `items`) rather than Go type. (`core/request.nim`) |
| **Password fields are never filterable by non-superusers (deliberate divergence)** | PocketBase lets anyone the list rule allows filter or sort on a non-hidden custom `password` field (e.g. `pin~'$2a$10$a%'`), which leaks the bcrypt hash character by character. NimBase treats every password field as hidden for client `filter`/`sort`, including relation paths (`lock.pin`): non-superusers get `400`. API rules may still reference password fields, and superusers are unaffected. Realtime subscription filters follow the same rule (hidden and password fields only for superusers). (`core/resolver.nim` `isNonFilterable`, `apis/realtime.nim`) |
| **Batch sub-requests/middleware and timeout** | Sub-requests are dispatched through the router with a fresh `RequestEvent` sharing parent auth (per-request `Authorization` ignored, like PocketBase), so unlike Go PocketBase they also re-run router middlewares. Because the server is single-threaded, `batch.timeout` is checked around each sub-request (before/after), rolling back on timeout. (`apis/batch.nim`) |
| **Backup restore/auto-backup details** | Restore writes `204`, then runs `restoreBackup` synchronously inline (PocketBase delays a goroutine); the CLI waits 500 ms and `execv`s itself on restart. Zips are written with stored entries but stored and deflated entries are both readable (pure-Nim RFC 1951 inflate). Auto-backup failures only log `[Backup cron] ...` (no superuser alert email). (`apis/backups.nim`, `core/app.nim`, `tools/zip.nim`, `tools/inflate.nim`) |

## Differential e2e harness notes

- Runs each scenario against reference PocketBase and NimBase, normalizing tokens/dates/file names/ids/client ids/`execTime`; placeholders are described in [Testing](testing.md#normalization-diff-and-exit-codes). Settings comparisons strip the NimBase-only `llms` key.
- Two accepted differential failures: `logs_list_filter` (on `data.details`) and `files_thumb_and_url` (on hashed thumbnail bytes). `--self` runs reference against a second reference and must report zero diffs/errors.
- Normal differential mode exits **0** even with DIFF/ERROR; only fatal harness errors exit 1. Use `--self` for the strict exit-code check or inspect the report.
- The harness needs external `tmp/pocketbase-ref` (not committed) and defaults to `tmp/nimbase-dev` (`E2E_NB_BIN` overrides).

## Admin UI differences and unimplemented UI pieces

The dashboard is a re-implementation of PocketBase's UI:

| Difference | Details |
|---|---|
| **No verification/email-change confirmation pages** | `App.jsx` registers only login, installer, request-password-reset and confirm-password-reset routes; default email links to `/_/#/auth/confirm-verification/{TOKEN}` and `confirm-email-change/{TOKEN}` hit the catch-all and redirect to `/`. |
| **`meta.hideControls` not enforced for collections/records** | The Application toggle/help text claims collection and record controls are hidden/locked, but only the SQL console reads it (`SettingsSql.jsx`, first-query confirmation); no collections/records component checks it and the server does not enforce it. |
| **No SQL backend route** | See gaps table; the SQL console page receives 404 on a stock server. |
| **No API preview modal** | `docs/UI-SPEC.md` lists `apiPreview/` as nice-to-have; absent from `ui/src`. |
| **No auth-providers tab/unlink UI** | Record editor has no tabs or `_externalAuths` management UI (`ui/src/pages/collections/RecordEditor.jsx`). |
| **Impersonation SDK tabs** | Only a JS SDK snippet (`RecordImpersonateModal.jsx`), no Dart tab. |
| **Crons page copy** | Says jobs are registered via "Go or JS hooks" (`SettingsCrons.jsx`); NimBase uses `app.cron.add` and has no JS VM. |
| **Storage info copy** | Refers to `pb_data/storage` (`SettingsStorage.jsx`); the data directory is configurable (`--dir`, default `./data`) so it is `<data dir>/storage`. |
| **Dev proxy default** | `UI-SPEC.md` mentions port `8091`; `ui/vite.config.js` proxies `/api` to `http://127.0.0.1:8090`, and `pb.js` uses `VITE_BACKEND_URL || '../'`. |
| **Storage keys** | UI uses `nbColorScheme`, `pbLastActiveCollection`, `pbPinnedCollections`, `pbColumns_<collectionId>`, `pbRecordsSearchHistory_<collectionId>`, `draft_<collectionId>_<recordId>`, `pbLogSuperuserRequests`, `pbLastTestEmail`, `pbSQLConsoleHistory` and SDK `pocketbase_auth`; not `pbSettings` or PocketBase's auth key. |

## Documentation inconsistencies found

- `docs/API-SPEC.md` lists `POST /api/settings/apple/generate-client-secret`, not registered in `src/nimbase/apis/settings.nim`.
- `ui/src/pages/settings/SettingsApplication.jsx` describes `meta.hideControls` as hiding/locking collection and record controls, not implemented there.
- `docs/UI-SPEC.md` describes components absent from `ui/src` (confirmation routes, API preview, auth-provider tab, `VITE_BACKEND_URL` port example).

## See also

- [Architecture](architecture.md)
- [Database layer](database.md)
- [Request pipeline](request-pipeline.md)
- [Hook system](hook-system.md)
- [Testing](testing.md)
- [Overview of the dashboard](../admin-ui/overview.md)
- [Developing the dashboard](../admin-ui/development.md)
- [Installation and building](../getting-started/installation.md)
