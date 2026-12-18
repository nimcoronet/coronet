# Decisions log & known gaps

Running log of design decisions and deliberately deferred work. **Read this before
continuing work in a new session.** Newest entries at the bottom of each section.

## Decisions

| Date | Decision | Why |
|---|---|---|
| 2026-12-18 | Target REST/realtime API compatibility with PocketBase (v0.23+ API, source snapshot v0.43.1) so the official JS SDK works unchanged. | Lets us reuse the SDK in the admin UI and for e2e tests; clear spec. |
| 2026-12-18 | Single-threaded `asyncdispatch` + `asynchttpserver`; handlers, hooks and DB are **synchronous**; only SSE/file streaming is async. | Simpler core and library API; SQLite writes are serialised anyway. |
| 2026-12-18 | SQLite 3.55 amalgamation vendored in `vendor/sqlite` and compiled in (FTS5, RTREE, math funcs). | Single self-contained binary, no system lib dependency. |
| 2026-12-18 | Fields are an inheritance hierarchy (`Field` + per-type subclasses) with methods, not a variant object. | Same field option names across types; extensible like Go's interface. |
| 2026-12-18 | `Record.data` is a JObject of canonical JSON values; auth options stored as `Collection.authOptions` JsonNode. | Direct JSON compatibility, less (de)serialization code. |
| 2026-12-18 | No `OnModel*` hooks; only `OnRecord*` / `OnCollection*` (Nim has no generic Model). | Covers the practical use cases. |
| 2026-12-18 | Settings defaults verified key-for-key against the reference server's `GET /api/settings`. | Compatibility. |
| 2026-12-18 | Reference PocketBase built from `tmp/pocketbase/examples/base` into `tmp/pocketbase-ref` (uncommitted) for differential testing. Run: `tmp/pocketbase-ref serve --http 127.0.0.1:8091 --dir tmp/pb_ref_data` (superuser admin@example.com / 1234567890). | Ground truth for API behaviour. |
| 2026-12-18 | Agents: Claude leads/reviews; DeepSeek v4.1 flash minions do most implementation; one GLM 5.3 minion was trialled on the mailer (result: high quality, 48 tests, ~34 min, more reasoning-heavy than DeepSeek). | User request. |

## Known gaps / deferred work (must be resolved)

| Date | Gap | Where | Plan |
|---|---|---|---|
| ~~2026-12-18~~ RESOLVED 2026-12-18 (GLM, `DbConn.onTxComplete` with per-savepoint frames; records after-hooks + file deletions go through it) | **Deferred after-success hooks in outer transactions.** PocketBase defers `OnRecordAfterCreate/Update/DeleteSuccess` (and the error variants) until the *outermost* transaction commits (and fires the error variant if it rolls back). `core/records.nim` currently fires them immediately after its own (possibly nested/savepoint) write. Matters for the batch API (`POST /api/batch`), realtime broadcasts and any user code running several saves in one `app.db.transaction`. | `core/records.nim` (`saveRecord`, `deleteRecord`), `db/sqlite.nim` (`transaction`) | When building `apis/batch.nim`: add an "on complete" callback queue to the transaction (e.g. `DbConn.onCommit/onRollback` lists or an app-level `txCallbacks` stack), have records.nim enqueue after-hooks when `app.db.inTransaction` and run them after the outermost COMMIT (or the error hooks after ROLLBACK). Add a test. |
| 2026-12-18 | JS hooks VM (jsvm) not implemented. S3 storage in progress (spec: `docs/S3-SPEC.md`; phase A client by GLM, phase B integration after). Thumbnails in progress on vendored stb. OAuth2 providers implemented (not yet tried against a live provider). | — | jsvm: undecided. |
| ~~2026-12-18~~ RESOLVED 2026-12-18 (GLM: connect/read/write timeouts, default 30s, `SmtpConfig.*TimeoutMs`) | `tools/mailer.sendSmtp` has no connect/read timeouts (a hung SMTP server blocks the caller). | `tools/mailer.nim` | Mail is sent from a background thread (planned in core/mails.nim); still add timeouts (`connect(..., timeout)`, `recvLine(timeout=)`) when wiring it. |
| ~~2026-12-18~~ RESOLVED 2026-12-18 (not a data bug: stats are correct UTC hour buckets, which start at :30 local in +5:30 zones; labels now include minutes) | Admin UI logs chart buckets appear shifted by the local timezone offset (13:16 local entries shown under '12h'). | `ui/src/pages/logs/LogsChart.jsx` | Treat stats `date` as UTC when bucketing/labelling. |
| ~~2026-12-18~~ RESOLVED 2026-12-18 (`serve` binds onTerminate: on `isRestart` it waits 500ms for the in-flight response, then `execv`s itself with the same args; verified create→backup→delete→restore→record back) | Backup restore swaps the data dir and calls `terminate` with `store["__restartRequested"]`; PocketBase instead re-execs the process. Our CLI does not yet re-exec after a restore. | `apis/backups.nim`, `cli.nim` | Make `serve` re-exec (`execv` of `getAppFilename()` with the same args) when `__restartRequested` is set. |
| 2026-12-18 | `std/asynchttpserver` answers `411 Content-Length required.` to a POST with neither Content-Length nor chunked body, before our handler runs (PocketBase accepts it). Browsers, Node fetch and the JS SDK always send `Content-Length: 0`, so only bare `curl -X POST` is affected. | `apis/server.nim` | Vendor a patched copy of asynchttpserver (or our own HTTP/1.1 parser) that treats a missing length as 0. |
| 2026-12-18 | Accepted divergence: request logs' `data.details` for errors. PocketBase stores the wrapped Go error text (e.g. `sql: no rows in result set`); NimBase stores the ApiError data or null. The e2e scenario `logs_list_filter` diffs only on this. | `apis/middlewares.nim` | None planned. |
| 2026-12-18 | `?fields=` is now applied in `request.json` to every 2xx JSON response (as PocketBase's `Event.JSON`). `apis/records_crud.nim` still picks fields itself first; harmless (idempotent) but redundant. | `apis/records_crud.nim` | Make its `jsonResponse` call `e.json` directly. |
| 2026-12-18 | Thumbnails use vendored stb (decode: png/jpeg/gif/bmp; encode: png/jpeg). Divergences from PocketBase: GIF and BMP thumbs are encoded as PNG (stb cannot write GIF); WebP sources cannot be decoded by stb, so `?thumb=` on a WebP falls back to the original file. Sources above 64 MP are refused (decompression-bomb guard; PocketBase has no limit). Thumb bytes differ from Go's encoders (dimensions/headers match). | `tools/thumbs.nim` | WebP decode would need libwebp; not planned. |
