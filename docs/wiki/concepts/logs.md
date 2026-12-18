# Logs

Source: `src/nimbase/core/logs.nim`, `src/nimbase/apis/logs.nim`, `src/nimbase/apis/middlewares.nim`, `src/nimbase/core/app.nim`, `src/nimbase/core/settings.nim`, `src/nimbase/apis/base.nim`, `docs/DECISIONS.md`

NimBase stores application and HTTP request logs in the `_logs` table of `auxiliary.db` (separate from `data.db`). Request logging is handled by the global `activityLogger` middleware; buffered entries are flushed to SQLite in batches. `GET/DELETE /api/logs`, `GET /api/logs/stats`, and `GET /api/logs/{id}` expose logs to superusers.

## Storage and schema

`_logs` is created during system migrations in `auxiliary.db`:

```sql
CREATE TABLE IF NOT EXISTS `_logs` (
  `id`      TEXT PRIMARY KEY DEFAULT ('r'||lower(hex(randomblob(7)))) NOT NULL,
  `level`   INTEGER DEFAULT 0 NOT NULL,
  `message` TEXT DEFAULT "" NOT NULL,
  `data`    JSON DEFAULT "{}" NOT NULL,
  `created` TEXT DEFAULT (strftime('%Y-%m-%d %H:%M:%fZ')) NOT NULL
);
CREATE INDEX idx_logs_level ON `_logs` (`level`);
CREATE INDEX idx_logs_message ON `_logs` (`message`);
CREATE INDEX idx_logs_created_hour ON `_logs` (strftime('%Y-%m-%d %H:00:00', `created`));
```

Log levels (`core/logs.nim`):

| Constant | Value | Name |
|---|---|---|
| `LogLevelDebug` | `-4` | debug |
| `LogLevelInfo` | `0` | info |
| `LogLevelWarn` | `4` | warn |
| `LogLevelError` | `8` | error |

`app.log(level, message, data)`, `logDebug`, `logInfo`, `logWarn`, `logError`:

- If `settings.logs.maxDays <= 0`, the entry is dropped immediately.
- If `level < settings.logs.minLevel` (default `0`), the entry is dropped. **With the default `minLevel: 0`, debug logs (`-4`) are not stored.**
- In dev mode (`--dev` / `config.isDev`), accepted entries are echoed to stderr as `[DEBUG|INFO|WARN|ERROR] <message> <data>`.
- Entries are appended to `app.pendingLogs` in memory (data copied, with an internal `__created` timestamp added).
- When `pendingLogs.len >= 200` (`LogsBatchSize`), `flushLogs` runs immediately.

`flushLogs(app)` writes all pending entries in one transaction to `_logs`, generating a 15-character lowercase alphanumeric id per row and moving `data.__created` into the `created` column (deleting `__created` from the stored data JSON). Before insertion it applies PocketBase's truncation rules: `message` is cut to the first 8000 bytes, and `data` is limited to `settings.logs.maxDataSize` bytes (default 16384 when the setting is 0). If the serialized data exceeds the limit, it keeps as many complete top-level JSON members as fit in the limit, adds `"__pb_truncated__": true`, and stores that marker object. Errors are written to stderr (`[nimbase] failed to write logs: ...`) and the entries are already cleared from the buffer.

Flush triggers:

- every 200 pending entries,
- every 2 seconds while `serve` is running (periodic async loop),
- before any logs API read/delete (`logsList`, `logsStats`, `logsView`, `logsTruncate`),
- on `app.close()` (called by `terminate`/CLI exit).

## Settings that affect logs

See [Settings](settings.md) for the full settings model and validation:

| Setting | Default | Effect |
|---|---|---|
| `logs.maxDays` | `5` | Retention days. `0` disables request logging (activity logger skips when `maxDays == 0`), drops `log()` entries, and makes cleanup delete every log. Cleanup deletes rows with `created <= now - maxDays * 86400`. |
| `logs.minLevel` | `0` | Drops buffered entries with numeric level below this value. Must be <= `MaxSafeJSONInt`; negative values are allowed. |
| `logs.logIP` | `true` | When true, request log data includes `userIP` (`realIp`) and `remoteIP` (socket peer normalized). |
| `logs.logAuthId` | `false` | When true and the request has an authenticated record, request log data includes `authId`. |
| `logs.maxDataSize` | `0` | Maximum serialized `data` bytes per stored log row (`0` selects the PocketBase default of 16 KiB / 16384 bytes). When exceeded on flush, the data is reduced to complete top-level members that fit, plus `"__pb_truncated__": true`. This applies to all buffered logs (including request logs); it does not filter or drop entries. |

## Request logging (`activityLogger`)

The global middleware chain (`apis/base.nim`) binds `activityLogger` with priority `-1040` (it wraps the rest of the request). It stores start time in `e.store["__execStart"]`, calls `e.next()`, catches errors (re-raising after logging), then calls `logRequest`:

1. Returns without logging if the app/settings are missing or `settings.logs.maxDays == 0`.
2. Computes `status`: response status if non-zero; otherwise error status (ApiError status, or 500 for other errors) or 200.
3. `isOKState` is `status in 200..399` and the error (if any) is not a benign/ignored error (benign messages containing `"http2: request body closed due to handler exiting"`, `"http2: stream closed"`, `"write: broken pipe"`, `"write error: client disconnected"`). If OK and the handler/middleware set `e.store["__skipSuccessActivityLogger"] = true`, the log is skipped entirely.
   - `GET /api/realtime` sets the skip flag as a route middleware.
   - `GET`/`POST /api/oauth2-redirect` set it.
   - The whole `/api/logs*` route group binds `SkipSuccessActivityLog`, so successful `GET /api/logs`, `GET /api/logs/stats`, `GET /api/logs/{id}` and `DELETE /api/logs` requests are not logged (errors from `/api/logs*`, e.g. 401/403/400/404, are still logged).
   - Other routes (including crons/settings/backups management requests) do not set it, so successful requests to those routes are logged as well.
4. Builds `data` object:

| Field | Value |
|---|---|
| `type` | `"request"` |
| `url` | `path` + `?` + `rawQuery`, truncated to 3000 chars + `"..."` |
| `method` | uppercase HTTP method, truncated to 50 chars + `"..."` |
| `referer` | `Referer` header, truncated to 2000 chars + `"..."` |
| `userAgent` | `User-Agent` header, truncated to 2000 chars + `"..."` |
| `error` | Present when request had an error: error message; if `isOKState`, `" (often benign, see #8361)"` is appended |
| `details` | Only when the error is an `ApiError`: copy of `ApiError.data`, or `null` when data is nil/empty object. **Accepted divergence:** PocketBase stores wrapped Go error text; NimBase stores the ApiError data or null (`docs/DECISIONS.md`). |
| `status` | Numeric HTTP status |
| `execTime` | Milliseconds as float (elapsed since `started`) |
| `meta` | Value stored by handlers at `e.store["pbLogMeta"]` when present |
| `auth` | Authenticated record's collection name, or `""` when guest/unresolved |
| `authId` | Only when `settings.logs.logAuthId` is true and request has auth: authenticated record id |
| `userIP` | `realIp(e)` — only when `settings.logs.logIP` is true |
| `remoteIP` | `remoteIp(e)` — only when `settings.logs.logIP` is true |

5. Message is `METHOD <URL>` where `<URL>` is decoded (`decodeUrl` of the truncated request URI; if decoding fails the raw URI is used).
6. Level is `0` (info) for `isOKState`, otherwise `8` (error); it is passed to `coreLogs.log` (so `minLevel` still filters it). Note that warn-level (`4`) capabilities are used by app code through `logWarn` (e.g. thumbnail fallback, mail/hook warnings), while HTTP request logs are info/error.

Because logging happens after the response is generated, a request that lists logs does not include its own log entry in that response; it is buffered and flushed later or on the next request.

### Request log example

```json
{
  "id": "a1b2c3d4e5f6g7h",
  "created": "2026-12-18 18:05:09.251Z",
  "data": {
    "type": "request",
    "url": "/api/health",
    "method": "GET",
    "referer": "",
    "userAgent": "curl/8.14.1",
    "status": 200,
    "execTime": 0.03695487976074219,
    "auth": "",
    "userIP": "127.0.0.1",
    "remoteIP": "127.0.0.1"
  },
  "message": "GET /api/health",
  "level": 0
}
```

## Logs REST API

All routes require a superuser auth record: missing token -> `401 "The request requires valid record authorization token."`; non-superuser -> `403 "The authorized record is not allowed to perform this action."`.

| Method | Path | Description |
|---|---|---|
| GET | `/api/logs` | Paginated, filterable, sortable list of logs. |
| DELETE | `/api/logs` | Truncate all logs (`DELETE FROM _logs`, then `VACUUM`). |
| GET | `/api/logs/stats` | Log counts grouped by UTC hour, optionally filtered. |
| GET | `/api/logs/{id}` | Single log by id. |

### `GET /api/logs`

- Flushes pending logs first.
- Runs the generic search provider over `_logs` using the allowed resolver fields: `id`, `created`, `level`, `message`, `data`, and dynamic keys matching `^data\.[\w\.\:]*\w+$` (for example `data.status`, `data.type`, `data.userIP`).
- Query parameters follow the standard search provider (see [HTTP API: Overview](../api/overview.md)): `page` (default 1), `perPage` (default 30, max 1000), `sort` (optional; no `ORDER BY` is added when omitted, so specify a sort for deterministic ordering), `filter`, `skipTotal`, and `?fields=` (applied by `e.json` to the response).
- Any search/parse/filter error returns `400 "Something went wrong while processing your request."` with empty `data` (including invalid filter fields).
- Response shape: `{"items": [...], "page": N, "perPage": N, "totalItems": N, "totalPages": N}`.
- Each item has keys: `id`, `created`, `data` (parsed JSON object; `{}` if stored data is invalid/non-object), `message`, `level` (integer).

Example:

```bash
curl -s "http://127.0.0.1:8090/api/logs?filter=data.status%3E=400&sort=-created&perPage=10" \
  -H "Authorization: Bearer $SUPERUSER_TOKEN"
```

```js
const result = await pb.logs.getList(1, 30, {
  filter: 'data.status >= 400',
  sort: '-created',
});
```

### `GET /api/logs/{id}`

- Flushes pending logs first.
- Empty or missing id -> `404` default `"The requested resource wasn't found."`.
- Returns the same log object (`id`, `created`, `data`, `message`, `level`) or `404` when not found.

### `DELETE /api/logs`

- Flushes pending logs, then deletes all rows from `_logs`; errors answer `500 "Failed to truncate all logs."`; `VACUUM` is executed afterward (errors ignored).
- Success returns `204` empty body. There is no per-log delete endpoint.

```bash
curl -s -X DELETE http://127.0.0.1:8090/api/logs \
  -H "Authorization: Bearer $SUPERUSER_TOKEN"
```

### `GET /api/logs/stats`

- Flushes pending logs.
- Optional `filter` query parameter is compiled with the same `LogFilterFields` resolver. Invalid filter syntax/fields -> `400 "Invalid filter format."` (empty `data`).
- SQL: `SELECT count(id) AS total, strftime('%Y-%m-%d %H:00:00', created) AS date FROM _logs [WHERE <expr>] GROUP BY date`. SQLite groups by the UTC hour of the stored `created` string; each `date` is then parsed as a PocketBase datetime and formatted back (e.g. `"2022-05-01 10:00:00.000Z"`). SQL query failure -> `400 "Failed to generate logs stats."`.
- Returns a JSON array `[{"date": "...", "total": N}, ...]` (one entry per non-empty hour bucket; empty array when no logs). No pagination.

```bash
curl -s "http://127.0.0.1:8090/api/logs/stats?filter=data.status%3E200" \
  -H "Authorization: Bearer $SUPERUSER_TOKEN"
```

## Log cleanup cron

A system cron job `__pbLogsCleanup__` runs `0 */6 * * *` (every 6 hours, starting at 00:00 UTC) and calls `logsCleanup(app)`:

- Flushes pending logs.
- Computes cutoff: `maxDays <= 0` -> now (deletes all logs); otherwise `now - maxDays * 86400` seconds.
- Deletes `_logs` rows where `created <= cutoff`.

Cleaning can also be triggered immediately through `POST /api/crons/__pbLogsCleanup__`. See [Cron jobs](crons.md).

## Known gaps

- The logs API returns the full stored `data` object (possibly truncated with `__pb_truncated__`); there is no per-log `code` field or retention setting beyond `maxDays`.
- Request log `data.details` on errors intentionally differs from PocketBase (`docs/DECISIONS.md`).
- Logs are written asynchronously in memory batches; a crash before a flush loses up to the pending buffer (flushed every 2 s in `serve`, every 200 entries, and on `close`).

## See also

- [Settings](settings.md) — `logs.*` settings
- [Cron jobs](crons.md) — `__pbLogsCleanup__`
- [HTTP API: Logs](../api/logs.md)
- [HTTP API: Overview](../api/overview.md)
- [Request pipeline](../internals/request-pipeline.md)
- [Authentication](authentication.md)
