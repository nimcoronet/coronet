# Compatibility with PocketBase

Source: `docs/DECISIONS.md`, `docs/ARCHITECTURE.md`, `docs/UI-SPEC.md`, `README.md`, `tests/e2e/run.mjs`, `src/nimbase/apis/base.nim`, `src/nimbase/apis/settings.nim`, `src/nimbase/apis/middlewares.nim`, `src/nimbase/core/request.nim`, `src/nimbase/core/fields.nim`, `src/nimbase/tools/thumbs.nim`, `src/nimbase/tools/router.nim`, `src/nimbase/tools/hook.nim`, `src/nimbase/apis/batch.nim`, `src/nimbase/core/collections.nim`, `src/nimbase/apis/records_crud.nim`, `ui/src/App.jsx`, `ui/src/pb.js`, `ui/vite.config.js`, `ui/src/pages/settings/SettingsApplication.jsx`, `ui/src/pages/settings/SettingsSql.jsx`, `ui/src/pages/settings/SettingsCrons.jsx`, `ui/src/pages/settings/ProviderSettingsModal.jsx`

NimBase targets PocketBase v0.23+ REST/realtime API compatibility, with the reference source snapshot v0.43.1, so the official `pocketbase` JS SDK works unchanged. This page collects the known gaps, deliberate divergences and accepted differences from `docs/DECISIONS.md`, the differential e2e harness, and source inspection. Everything not listed here is intended to match PocketBase's behaviour; the e2e suite is the ongoing verification of that.

## Unimplemented features and platform gaps

| Gap | Details / source |
|---|---|
| **JS hooks VM (`jsvm` / `pb_hooks`) not implemented** | There is no JavaScript runtime or `pb_hooks` loading. Use Nim `App` hooks and `app.cron` instead. Status in `docs/DECISIONS.md:25`: "jsvm: undecided." |
| **No generic `OnModel*` hooks** | Only `onRecord*`, `onCollection*` and the other typed hook events exist. Nim has no generic `Model` type, so PocketBase's `OnModelValidate`, `OnModelCreate`, etc., are not provided (`docs/DECISIONS.md:15`; see [Hook system](hook-system.md)). |
| **No `POST /api/sql` endpoint** | The admin UI has a SQL console page (`ui/src/pages/settings/SettingsSql.jsx:78`) that calls `POST /api/sql`, but `src/nimbase/apis/base.nim:68-80` registers no SQL route and no `apis/sql.nim` exists. On a stock NimBase server the page receives 404 and displays "The SQL console endpoint is not available on this server (404)." |
| **No `POST /api/settings/apple/generate-client-secret` route** | `docs/API-SPEC.md:48` and PocketBase expose this route, and the admin UI tells users to paste a generated Apple client secret (`ui/src/pages/settings/ProviderSettingsModal.jsx:512-516`), but `src/nimbase/apis/settings.nim:289-299` only registers `GET/PATCH /api/settings`, `POST /test/s3` and `POST /test/email`. |
| **S3 storage not verified against real object storage** | S3 client/filesystem/backups are implemented and tested against the in-process fake S3 server only (`tests/fakes3.nim`), not a real AWS/MinIO bucket (`docs/DECISIONS.md:25`). The same settings shape (`s3`, `backups.s3`) is used. |
| **OAuth2 providers not verified against live providers** | Providers (including Apple, Google, Microsoft, OIDC, Lark/Feishu, etc.) are implemented but have not been tried against a live OAuth2 provider (`docs/DECISIONS.md:25`). |
| **S3/OAuth2 caveats are operational, not API format differences** | Existing files are not moved when switching between local and S3 storage (same as PocketBase). |

## Accepted and known divergences

| Area | NimBase behaviour vs PocketBase | Source / notes |
|---|---|---|
| **POST with no `Content-Length` and no chunked body** | `std/asynchttpserver` answers `411 Content-Length required.` before NimBase's handler runs; PocketBase accepts the request. Browsers, Node `fetch` and the JS SDK always send `Content-Length: 0`, so only bare requests such as `curl -X POST` are affected. | `docs/DECISIONS.md:29`, `src/nimbase/apis/server.nim` |
| **Request log `data.details` for errors** | PocketBase stores the wrapped Go error text (e.g. `sql: no rows in result set`); NimBase stores the `ApiError.data` copy when non-empty, otherwise `null`. Accepted divergence. The e2e scenario `logs_list_filter` diffs only on this. | `docs/DECISIONS.md:30`, `src/nimbase/apis/middlewares.nim:514-525`, `tests/e2e/scenarios/logs_list_filter.mjs` |
| **Thumbnails** | Implemented with vendored stb (`vendor/stb`). Decodes png/jpeg/gif/bmp; encodes png/jpeg. GIF and BMP thumbnails are encoded as PNG (stb cannot write GIF). WebP sources cannot be decoded by stb, so `?thumb=` on a WebP falls back to the original file. Sources above 64 MP are refused (decompression-bomb guard; PocketBase has no such limit). Thumbnail bytes differ from Go's encoders although dimensions/headers match. | `docs/DECISIONS.md:32`, `src/nimbase/tools/thumbs.nim:16,69,268-276`, `src/nimbase/apis/files.nim:226-234` |
| **Regex options in fields** | Text/password `pattern` and `autogeneratePattern` (and `id` pattern) are compiled with the Nim `regex` package, not Go's RE2. Common invalid patterns return Go's exact error text, but some patterns Go accepts are rejected here (examples from `docs/DECISIONS.md:36`: `(?<name>...)`, `a{,}`, very large repeat counts such as `a{0,1000}`), answering `validation_invalid_regex` with `"Invalid regular expression."`. | `docs/DECISIONS.md:36`, `src/nimbase/core/fields.nim:419-650` |
| **`?fields=` on paginated results** | Applies the picker only to the `items` array inside the paginated envelope. PocketBase detects paginated results by Go type; NimBase detects the JSON shape (an object with exactly `page`, `perPage`, `totalItems`, `totalPages` integers and `items` array). | `docs/DECISIONS.md:34`, `src/nimbase/core/request.nim:16-36` |
| **`?fields=` applied in `request.json`** | Applied to every 2xx JSON response (like PocketBase's `Event.JSON`). `apis/records_crud.nim` also picks fields itself first, so picking is done twice in that module (idempotent, harmless). | `docs/DECISIONS.md:31`, `src/nimbase/core/request.nim:24-40`, `src/nimbase/apis/records_crud.nim:672-682` |
| **Password fields in filters (parity note)** | Like PocketBase, a non-hidden custom `password` field can be used in `filter` by anyone the list rule allows (e.g. `pin~'$2a$10$a%'`), which can leak the bcrypt hash character by character. Password values are never serialized by `recordToJson`. Mark password fields hidden, or consider a deliberate divergence if this matters. | `docs/DECISIONS.md:33`, `src/nimbase/core/resolver.nim` |
| **Batch sub-requests and middleware** | Batch sub-requests are dispatched through the router with a fresh `RequestEvent` sharing the parent auth state (per-request `Authorization` headers ignored, like PocketBase). Unlike Go PocketBase, which calls record handlers directly, NimBase's sub-requests also re-run the router middlewares. | `src/nimbase/apis/batch.nim:18-22` |
| **Batch timeout enforcement** | PocketBase aborts a batch from a goroutine after `settings.batch.timeout` seconds. Because NimBase is single-threaded, the deadline is checked around each sub-request (before start and after completion); an over-limit batch is rolled back the same way. | `src/nimbase/apis/batch.nim:23-27` |

## Differential e2e harness notes

The harness in `tests/e2e/run.mjs` runs each scenario against the reference PocketBase and the candidate server, normalizes tokens/dates/file names/ids/client ids and `execTime`, and compares the JSON. Relevant compatibility facts:

- The scenario list and normalizations assume PocketBase API equivalence; dynamic values are replaced with placeholders (see [Testing](testing.md#normalization-diff-and-exit-codes)).
- The only explicitly documented accepted diff is `logs_list_filter` (on `data.details`, described above). All other scenarios are expected to PASS in differential mode; `--self` runs reference against a second reference and must report zero diffs/errors.
- In normal differential mode the harness exits **0** even when scenarios report DIFF/ERROR; only fatal harness errors exit 1. Use `--self` for the strict exit-code check or inspect the summary/report.
- The e2e harness supplies `tmp/pocketbase-ref` externally; it is not committed. The NimBase binary defaults to `tmp/nimbase-dev` and can be overridden with `E2E_NB_BIN`.

## Admin UI differences and unimplemented UI pieces

The admin dashboard is a re-implementation, not a port of PocketBase's UI source. The following are verified differences in the current `ui/src` code:

| Difference | Details / source |
|---|---|
| **No verification or email-change confirmation pages** | `App.jsx` registers only login, installer, request-password-reset and confirm-password-reset routes (`ui/src/App.jsx:39-71`). The server's default email templates link to `/_/#/auth/confirm-verification/{TOKEN}` and `/_/#/auth/confirm-email-change/{TOKEN}` (`src/nimbase/core/collections.nim:19-53`), which hit the UI catch-all and redirect to `/` instead of a confirmation screen. |
| **`meta.hideControls` is not enforced for collections/records** | The Application settings toggle and help text say collection create/update controls and record editing are hidden or locked (`ui/src/pages/settings/SettingsApplication.jsx:416-429`), but no collections/records component reads `meta.hideControls`. Only the SQL console uses it (to require confirmation on the first query, `ui/src/pages/settings/SettingsSql.jsx:60-63`), and the server does not enforce it. |
| **SQL console is present but backend route is missing** | See the unimplemented features table above. |
| **No API preview modal** | `docs/UI-SPEC.md` lists `apiPreview/` as a nice-to-have; there is no `ui/src/apiPreview` directory or button in the collections page. |
| **No auth-providers tab or unlink UI in the record editor** | `docs/UI-SPEC.md` describes an "Auth providers" tab backed by `_externalAuths`; the implemented record editor has no tabs and no external-auth management UI (`ui/src/pages/collections/RecordEditor.jsx`). |
| **Swift/other SDK tabs limited** | Impersonation modal shows only a JS SDK snippet (`RecordImpersonateModal.jsx`); no Dart tab. |
| **Crons page copy** | `ui/src/pages/settings/SettingsCrons.jsx:49` says jobs are registered via "Go or JS hooks"; NimBase registers jobs with Nim (`app.cron.add`) and has no JS hooks VM. |
| **Storage info copy** | `ui/src/pages/settings/SettingsStorage.jsx:68` refers to local storage in `pb_data/storage`; NimBase's data directory is configurable (`--dir`, default `./data`), so the folder is `<data dir>/storage`. |
| **Dev server proxy default** | `docs/UI-SPEC.md` mentions `VITE_BACKEND_URL=http://127.0.0.1:8091`; the actual Vite proxy forwards `/api` to `http://127.0.0.1:8090` (`ui/vite.config.js`) and `pb.js` uses `VITE_BACKEND_URL || '../'`. See [Developing the dashboard](../admin-ui/development.md). |
| **Storage key differences** | The implemented UI uses `nbColorScheme`, `pbLastActiveCollection`, `pbPinnedCollections`, `pbColumns_<collectionId>`, `pbRecordsSearchHistory_<collectionId>`, `draft_<collectionId>_<recordId>`, `pbLogSuperuserRequests`, `pbLastTestEmail`, `pbSQLConsoleHistory`, and the SDK default `pocketbase_auth`; it does not persist `pbSettings` or the PocketBase-specific auth key. |

## Resolved items from `docs/DECISIONS.md`

These entries in the decisions log are marked resolved and are no longer gaps:

| Previously deferred work | Current implementation |
|---|---|
| Deferred after-success hooks in outer transactions | `DbConn.onTxComplete` with per-savepoint callback frames in `db/sqlite.nim`; record save/delete register after-success/error hooks and file cleanup through it (`core/records.nim:1084-1121,1257-1271`). See [Database layer](database.md) and [Hook system](hook-system.md). |
| SMTP connect/read/write timeouts | Implemented with `SmtpConfig.*TimeoutMs` (default 30 seconds) in `tools/mailer.nim`; background mail thread in `core/mails.nim`. |
| Logs chart timezone bucket labels | Fixed: bucket labels include minutes and treat stats dates as UTC (`ui/src/pages/logs/logUtils.js:86-100`). |
| CLI re-exec after backup restore | Implemented: `serve` binds an `onTerminate` handler that, on `isRestart`, waits 500 ms for the in-flight response and `execv`s the current binary with the same args (`apis/base.nim:108-126`). |
| Typed-collections DSL | Implemented in `src/nimbase/dsl.nim`, specs in `docs/DSL-SPEC.md`, tests in `tests/test_dsl.nim`. |

## Documentation inconsistencies found

The following docs are stale relative to the code and are listed here so readers know which source wins:

- `README.md:155-157` says under "Not implemented yet": "S3 storage, image thumbnails, and the JS hooks VM (`pb_hooks`)". S3 storage (`src/nimbase/tools/s3.nim`, `core/filesystem.nim` S3 implementation) and thumbnails (`src/nimbase/tools/thumbs.nim`, `apis/files.nim`) are implemented per `docs/DECISIONS.md`; only the JS hooks VM remains unimplemented. `docs/ARCHITECTURE.md:19-20` similarly still calls S3 storage "planned".
- `docs/API-SPEC.md:48` lists `POST /api/settings/apple/generate-client-secret` as an endpoint, but it is not registered in `src/nimbase/apis/settings.nim:289-299`.
- `ui/src/pages/settings/SettingsApplication.jsx:426-429` describes `meta.hideControls` as hiding/locking collection and record controls, which is not implemented in the collections or records pages (only the SQL console uses the setting).
- `docs/UI-SPEC.md` describes features/components not present in `ui/src` (confirmation routes, API preview, auth-provider tab, `VITE_BACKEND_URL` example port vs the actual proxy default).

## See also

- [Architecture](architecture.md)
- [Database layer](database.md)
- [Request pipeline](request-pipeline.md)
- [Hook system](hook-system.md)
- [Testing](testing.md)
- [Overview of the dashboard](../admin-ui/overview.md)
- [Developing the dashboard](../admin-ui/development.md)
- [Installation and building](../getting-started/installation.md)
