# Logs

Source: `src/nimbase/apis/logs.nim`, `src/nimbase/core/logs.nim`, `src/nimbase/apis/middlewares.nim`, `src/nimbase/tools/search.nim`, `src/nimbase/tools/datetime.nim`

Logs are stored in the auxiliary database `auxiliary.db` in the `_logs`
table (`id`, `level`, `message`, `data` JSON, `created` UTC timestamp). All
`/api/logs` endpoints require a superuser auth record.

Global notes:

- Group middleware `nimbaseRequireSuperuserAuthLogs`:
  - missing/invalid/expired auth → `401`
    `The request requires valid record authorization token.`;
  - authenticated non-superuser → `403`
    `The authorized record is not allowed to perform this action.`
- Global `superuserIPsWhitelist` can return `403 You are not allowed to perform this request.`
  for a superuser whose IP is not whitelisted; global rate limiter can return
  `429 Too Many Requests.`.
- Every logs endpoint calls `flushLogs(app)` before reading/changing data, so
  buffered entries (including ones queued by the current request chain before
  the handler) are written first.
- **Divergence from PocketBase:** NimBase does not bind
  `SkipSuccessActivityLog` to the logs route group. Successful requests to
  `/api/logs*` are themselves logged after their response is produced. For
  example, after `DELETE /api/logs` returns `204` and truncates the table, the
  activity logger inserts a request log for that `DELETE`; a subsequent list
  shows it. (A log API response does not include the entry for the request
  currently being answered because logging happens after the handler returns.)

## Log model and buffering

Log levels (`core/logs.nim`):

| Value | Name |
|---|---|
| `-4` | debug |
| `0` | info |
| `4` | warn |
| `8` | error |

Writing (`core/logs.nim`):

- `log(app, level, message, data)` drops the entry if
  `settings.logs.maxDays <= 0` or `level < settings.logs.minLevel`;
  otherwise buffers it in `app.pendingLogs`. In dev mode it also prints to
  stderr.
- A log row has `id` (15 random lowercase alphanumeric chars,
  `[a-z0-9]`), `level` int, `message`, `data` JSON object (default `{}`),
  `created` `YYYY-MM-DD HH:MM:SS.mmmZ` UTC (`$nowPb`).
- Buffered entries flush in one transaction when the buffer reaches
  `LogsBatchSize` = 200 entries, every 2 seconds in the `serve` loop, on
  `app.close`/`terminate`, and before any Logs API read/stats/view/truncate.
- `maxDataSize` is validated and stored in settings but **not applied** when
  writing rows; messages are not truncated to 8000 bytes and no
  `__pb_truncated__` marker is added (unlike PocketBase).
- Built-in cron `__pbLogsCleanup__` (`0 */6 * * *`) calls `logsCleanup`:
  flushes and runs `DELETE FROM _logs WHERE created <= cutoff` where cutoff is
  `maxDays` days ago (or `now` when `maxDays <= 0`, deleting everything). It
  does not run `VACUUM`.

Request logging (`activityLogger` in `apis/middlewares.nim`) adds an entry for
each request unless `settings.logs.maxDays == 0` or level filtered by
`minLevel`. For successful `2xx`/`3xx` states the level is info; otherwise error.
Success is skipped when the request store has
`__skipSuccessActivityLogger` (set by the realtime GET route middleware; not
by any logs route). Its `data` object contains:

| Key | Type | Present | Description |
|---|---|---|---|
| `type` | string | always | `"request"` |
| `url` | string | always | Raw path + `?query`, truncated to 3000 chars (`...` suffix when cut). |
| `method` | string | always | Upper-case HTTP method, truncated to 50 chars. |
| `referer` | string | always | `Referer` header, truncated to 2000 chars. |
| `userAgent` | string | always | `User-Agent` header, truncated to 2000 chars. |
| `error` | string | error only | Exception message; benign transport errors get ` (often benign, see #8361)` appended. |
| `details` | object or null | ApiError only | `ApiError.data` copy if non-empty, otherwise `null`. (Accepted divergence: PocketBase stores the raw error text.) |
| `status` | int | always | Response status (or error status / 200). |
| `execTime` | float | always after start | Execution time in milliseconds (`epochTime` delta). |
| `meta` | any | if store has `pbLogMeta` | Value stored under request store key `"pbLogMeta"`. |
| `auth` | string | always | Authenticated collection name, or `""` for guests. |
| `authId` | string | if `settings.logs.logAuthId` | Auth record id. |
| `userIP` | string | if `settings.logs.logIP` (default true) | `realIp(e)` (honours `trustedProxy`). |
| `remoteIP` | string | if `settings.logs.logIP` | Direct peer IP (`remoteIp(e)`). |

The log `message` is `<METHOD> <decoded URL>` (method upper-cased, URL
truncated to 3000 chars then URL-decoded when possible). Benign errors list:
`http2: request body closed due to handler exiting`, `http2: stream closed`,
`write: broken pipe`, `write error: client disconnected`.

## GET /api/logs

Paginated logs list using the search provider.

### Authentication

Superuser required.

### Query parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `page` | int | `1` | Page number; values `<= 0` normalize to `1`. Non-integer → `400 Something went wrong while processing your request.`. |
| `perPage` | int | `30` | Page size; values `<= 0` normalize to `30`; values `> 1000` clamp to `1000`. Non-integer → `400`. |
| `sort` | string | `""` | Comma-separated sort fields; `-field` descending, `+field`/`field` ascending. Max 8 sort expressions; each field name max 255 chars. Allowed fields follow the same resolver as `filter`; special `@random` and `@rowid` are also supported by the search compiler. Invalid field/limit → `400` generic. |
| `filter` | string | `""` | PocketBase filter expression (see [Filter syntax](../concepts/filter-syntax.md)). Max length 3500 chars; max 200 filter expressions. Allowed fields: `id`, `created`, `level`, `message`, `data`, and nested paths matching `^data\.[\w\.\:]*\w+$` (for example `data.status`, `data.userIP`). Invalid syntax/unknown field → `400` generic. |
| `skipTotal` | bool | `false` | Go bool parsing (`1`, `t`, `T`, `TRUE`, `true`, `True` true; `0`, `f`, `F`, `FALSE`, `false`, `False` false; anything else → `400`). When true returns `totalItems: -1`, `totalPages: -1`. |
| `fields` | string | — | Global response picker; applied to each item in `items` (paginated result shape). |
| Unknown params | — | — | Ignored. A raw query containing `;` is rejected with `400`. |

### Response

`200 OK`, JSON with pagination envelope and log rows:

```json
{"items":[{"id":"3po9n8n6ghojjjj","created":"2026-12-18 18:00:58.606Z","data":{"type":"request","url":"/api/backups","method":"GET","referer":"","userAgent":"curl/8.14.1","status":200,"execTime":0.3101825714111328,"auth":"_superusers","userIP":"127.0.0.1","remoteIP":"127.0.0.1"},"message":"GET /api/backups","level":0},{"id":"db2nj969mdi1av0","created":"2026-12-18 18:00:58.600Z","data":{"type":"request","url":"/api/crons","method":"GET","referer":"","userAgent":"curl/8.14.1","status":200,"execTime":0.23102760314941406,"auth":"_superusers","userIP":"127.0.0.1","remoteIP":"127.0.0.1"},"message":"GET /api/crons","level":0}],"page":1,"perPage":2,"totalItems":6,"totalPages":3}
```

Each item has keys `id`, `created` (UTC string), `data` (JSON object; `{}`
when the stored text is empty, invalid JSON or not an object), `message`,
`level`. There is no `updated` field. `totalPages` is `0` when
`totalItems == 0`; with `skipTotal=true`, both totals are `-1`.

### Errors

| Status | Message | When |
|---|---|---|
| 400 | `Something went wrong while processing your request.` | Invalid `page`/`perPage`/`skipTotal`/`sort`/`filter` or database/query error (`data: {}`). |
| 401 | `The request requires valid record authorization token.` | Missing/invalid auth. |
| 403 | `The authorized record is not allowed to perform this action.` | Non-superuser auth. |
| 403 | `You are not allowed to perform this request.` | Superuser IP whitelist rejection. |
| 429 | `Too Many Requests.` | Global rate limit. |

### Hooks

None specific to logs. The request itself is logged by `activityLogger` after
the response (success included, see divergence note above).

## GET /api/logs/{id}

### Authentication

Superuser required.

### Path parameters

| Name | Type | Description |
|---|---|---|
| `id` | string | Log row id. |

### Response

`200 OK` single log object:

```json
{"id":"1exy3iwu0ydh13f","created":"2026-12-18 18:01:53.092Z","data":{"type":"request","url":"/api/settings","method":"PATCH","referer":"","userAgent":"curl/8.14.1","status":200,"execTime":1.0967254638671875,"auth":"_superusers","userIP":"127.0.0.1","remoteIP":"127.0.0.1"},"message":"PATCH /api/settings","level":0}
```

### Errors

| Status | Message | When |
|---|---|---|
| 404 | `The requested resource wasn't found.` | Log id empty/missing or not found, or auxiliary DB query error. |
| 401/403/429 | See common auth errors | — |

### Hooks

None.

## GET /api/logs/stats

Hourly log counts grouped by UTC hour.

### Authentication

Superuser required.

### Query parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `filter` | string | `""` | Optional filter using the same field resolver/expressions as the list endpoint. Invalid filter → `400 Invalid filter format.`. |

### Response

`200 OK` JSON array of `{"date": "<YYYY-MM-DD HH:00:00.000Z>", "total": <int>}`
in UTC hour buckets. No explicit `ORDER BY` is used; output order is SQLite's
natural GROUP BY order. Empty table → `[]`.

SQL executed (after `flushLogs`):

```sql
SELECT count(id) as total,
       strftime('%Y-%m-%d %H:00:00', created) as date
FROM `_logs`
[WHERE <filter expr>]
GROUP BY date
```

Captured on a fresh server:

```json
[{"date":"2026-12-18 18:00:00.000Z","total":40}]
```

The date string is parsed with `parsePbDate` and reformatted with the standard
PB date layout (`YYYY-MM-DD HH:MM:SS.mmmZ`); if parsing fails the raw DB string
is returned.

### Errors

| Status | Message | When |
|---|---|---|
| 400 | `Invalid filter format.` | `filter` could not be compiled against the log fields (`data: {}`). |
| 400 | `Failed to generate logs stats.` | SQL query failed (`data: {}`). |
| 401/403/429 | See common auth errors | — |

### Hooks

None.

## DELETE /api/logs

Truncate all logs.

### Authentication

Superuser required.

### Parameters

None. Body is ignored.

### Behaviour and response

1. `flushLogs(app)`.
2. `DELETE FROM _logs`.
3. Attempts `VACUUM` on the auxiliary database; VACUUM errors are ignored.
4. Returns `204 No Content` with an empty body:

```http
HTTP/1.1 204 No Content
x-frame-options: SAMEORIGIN
vary: Origin
cross-origin-opener-policy: same-origin
x-content-type-options: nosniff
x-xss-protection: 1; mode=block
Content-Length: 0
```

**Note:** because the activity logger does not skip successful log requests,
the `DELETE /api/logs` request is logged after the response. Captured
immediately afterwards, `GET /api/logs` returns one entry (the DELETE itself):

```json
{"items":[{"id":"j2442v1av8iirx9","created":"2026-12-18 18:02:09.858Z","data":{"type":"request","url":"/api/logs","method":"DELETE","referer":"","userAgent":"curl/8.14.1","status":204,"execTime":0.8838176727294922,"auth":"_superusers","userIP":"127.0.0.1","remoteIP":"127.0.0.1"},"message":"DELETE /api/logs","level":0}],"page":1,"perPage":30,"totalItems":1,"totalPages":1}
```

### Errors

| Status | Message | When |
|---|---|---|
| 500 | `Failed to truncate all logs.` | `DELETE FROM _logs` failed (`data: {}`). |
| 401/403/429 | See common auth errors | — |

### Hooks

None (no record/model hooks; direct SQL delete on auxiliary DB).

## Examples

```bash
# list newest 20 error logs
curl -s "http://127.0.0.1:8441/api/logs?filter=level%3E%3D4&sort=-created&perPage=20" \
  -H "Authorization: Bearer $SUPERUSER_TOKEN"

# filter by nested log data
curl -s "http://127.0.0.1:8441/api/logs?filter=data.status%3E200&perPage=1" \
  -H "Authorization: Bearer $SUPERUSER_TOKEN"

# one log
curl -s http://127.0.0.1:8441/api/logs/LOG_ID \
  -H "Authorization: Bearer $SUPERUSER_TOKEN"

# hourly stats
curl -s "http://127.0.0.1:8441/api/logs/stats?filter=level%3E%3D8" \
  -H "Authorization: Bearer $SUPERUSER_TOKEN"

# truncate
curl -s -X DELETE http://127.0.0.1:8441/api/logs \
  -H "Authorization: Bearer $SUPERUSER_TOKEN"
```

```js
import PocketBase from 'pocketbase';
const pb = new PocketBase('http://127.0.0.1:8441');
pb.authStore.save(superuserToken, superuserRecord);

const logs = await pb.logs.getList(1, 20, { filter: 'level >= 4', sort: '-created' });
const one = await pb.logs.getOne('LOG_ID');
const stats = await pb.logs.getStats({ filter: 'data.status > 200' });
// DELETE /api/logs has no dedicated JS SDK method in pocketbase 0.26.x;
// use pb.send('/api/logs', { method: 'DELETE' }).
```

## Error captures

Captured errors:

```json
{"data":{},"message":"Invalid filter format.","status":400}
```

```json
{"data":{},"message":"Something went wrong while processing your request.","status":400}
```

```json
{"data":{},"message":"The requested resource wasn't found.","status":404}
```

```json
{"data":{},"message":"The request requires valid record authorization token.","status":401}
```

```json
{"data":{},"message":"The authorized record is not allowed to perform this action.","status":403}
```

## See also

- [Logs concepts](../concepts/logs.md)
- [API overview](overview.md)
- [Settings](settings.md)
- [Crons](crons.md)
- [Configuration and the data directory](../getting-started/configuration.md)
- [Admin UI logs](../admin-ui/logs.md)
- [NimBase wiki](../Home.md)
