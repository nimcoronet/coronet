# Crons

Source: `src/nimbase/apis/crons.nim`, `src/nimbase/tools/cron.nim`, `src/nimbase/core/app.nim`

The Crons API lists registered cron jobs and runs a job immediately. All
`/api/crons` routes require a superuser auth record.

Global notes:

- Group middleware `nimbaseRequireSuperuserAuthCrons`:
  - missing/invalid auth → `401`
    `The request requires valid record authorization token.`;
  - authenticated non-superuser → `403`
    `The authorized record is not allowed to perform this action.`
- Global `superuserIPsWhitelist` can return `403 You are not allowed to perform this request.`;
  global rate limiter can return `429 Too Many Requests.`; global security
  headers apply.
- A `POST` with neither `Content-Length` nor a body gets the server-level `411
  Length Required` response before routing; send `-d ''`.

## Cron engine

Cron expressions use 5 space-separated fields:

```
minute hour day-of-month month day-of-week
```

| Field | Allowed range |
|---|---|
| minute | `0..59` |
| hour | `0..23` |
| day-of-month | `1..31` |
| month | `1..12` |
| day-of-week | `0..6` (`0` = Sunday, through `6` = Saturday) |

Supported syntax per field: `*`, a single number, ranges `a-b`, steps
`*/n` and `a-b/n`, and comma-separated lists. Step values must be between `1`
and the field's maximum; a single value cannot carry a step (`5/2` is
invalid). Macros are expanded when the job is added:

| Macro | Expanded expression |
|---|---|
| `@yearly`, `@annually` | `0 0 1 1 *` |
| `@monthly` | `0 0 1 * *` |
| `@weekly` | `0 0 * * 0` |
| `@daily`, `@midnight` | `0 0 * * *` |
| `@hourly` | `0 * * * *` |

The expression returned by `GET /api/crons` is the expanded expression
(`rawExpr`). There is no timezone setting: the scheduler ticks aligned to the
next minute boundary and evaluates due jobs in UTC (`isDue` converts the tick
time to UTC). Only `tick` comparisons at exact minutes are supported; there is
no seconds field, `@every`, or year field.

Library API (`app.cron`, type `Cron` in `tools/cron.nim`):

| Proc | Description |
|---|---|
| `add(c, id, expr, fn)` | Registers a job; replacing an existing job with the same `id`. Non-nil `fn` required. Parse errors raise `ValueError` with prefix `failed to add new cron job: `. |
| `remove(c, id)` | Removes a job by id (no-op if missing). |
| `removeAll(c)` | Removes all jobs. |
| `jobs(c)` | Returns `(id, expression)` pairs sorted by id. |
| `run(c, id)` | Runs a job synchronously; raises `KeyError` if missing. |
| `start(c)` / `stop(c)` | Starts/restarts (increments generation) or stops the minute-aligned timer. |
| `tick(c, t)` | Runs all jobs due at `t`; catches `CatchableError` per job and prints `cron job '<id>' failed: <msg>` with `echo`. |

## Built-in jobs

`registerSystemCrons` runs during `app.bootstrap()` and registers:

| Id | Expression | Action |
|---|---|---|
| `__pbDBOptimize__` | `0 0 * * *` | Runs `PRAGMA wal_checkpoint(TRUNCATE); PRAGMA optimize;` on `data.db` and `auxiliary.db`; failure logs an error via `app.logError("DB optimize failed", {"error": ...})`. |
| `__pbMFACleanup__` | `0 * * * *` | `deleteExpiredAuthRecords(app, "_mfas", "mfa", 1800)`: deletes expired `_mfas` records through `deleteRecord` using each auth collection's `mfa.duration` (default 1800 s). |
| `__pbOTPCleanup__` | `0 * * * *` | `deleteExpiredAuthRecords(app, "_otps", "otp", 180)`: deletes expired `_otps` records through `deleteRecord` using each auth collection's `otp.duration` (default 180 s). |
| `__pbLogsCleanup__` | `0 */6 * * *` | `logsCleanup`: flushes pending logs and deletes rows older than `settings.logs.maxDays` days (all rows if `maxDays <= 0`). Does not VACUUM. |
| `__pbAutoBackup__` | `settings.backups.cron` | Present only when `settings.backups.cron` is non-empty (registered on bootstrap and re-registered through `onSettingsReload`; removed when the setting is cleared). Creates `@auto_pb_backup_<snakecase(appName≤50)>_<UTC timestamp>.zip` via `createBackup` (local/S3), logs failures, and prunes older `@auto_pb_backup_*` backups to `settings.backups.cronMaxKeep` by modification time. |

**Not registered in NimBase:** PocketBase's `__pbRateLimitersCleanup__`.
With the default empty `backups.cron` only the four jobs above exist; setting
`backups.cron` adds `__pbAutoBackup__`. Custom jobs can be added from library
code with `app.cron.add`.

## GET /api/crons

List registered cron jobs.

### Authentication

Superuser required.

### Parameters

None.

### Response

`200 OK`, JSON array of `{"id": "<id>", "expression": "<expanded expr>"}`,
sorted deterministically by the handler:

1. non-`__pb` ids first, sorted lexicographically;
2. `__pb` jobs after, ordered by exact-id rank
   `__pbDBOptimize__` (0), `__pbMFACleanup__` (1), `__pbOTPCleanup__` (2),
   `__pbLogsCleanup__` (3), all other `__pb` ids (100, including
   `__pbAutoBackup__`) — ties broken by id.

Default captured response (on a fresh server):

```json
[{"id":"__pbDBOptimize__","expression":"0 0 * * *"},{"id":"__pbMFACleanup__","expression":"0 * * * *"},{"id":"__pbOTPCleanup__","expression":"0 * * * *"},{"id":"__pbLogsCleanup__","expression":"0 */6 * * *"}]
```

An empty job list returns `[]`.

### Errors

| Status | Message | When |
|---|---|---|
| 401 | `The request requires valid record authorization token.` | Missing/invalid auth. |
| 403 | `The authorized record is not allowed to perform this action.` | Non-superuser auth. |
| 403 | `You are not allowed to perform this request.` | Superuser IP whitelist rejection. |
| 429 | `Too Many Requests.` | Global rate limit matched. |

### Hooks

None.

## POST /api/crons/{id}

Run a cron job immediately.

### Authentication

Superuser required.

### Path parameters

| Name | Type | Description |
|---|---|---|
| `id` | string | Exact job id (case-sensitive). |

### Request body

Ignored (a body may be sent or empty with `Content-Length: 0`).

### Behaviour and response

- Scans `app.cron.jobs()` for an exact `id` match. Not found → `404 Missing or
  invalid cron job.` (`data: {}`).
- Success → `204 No Content` with empty body immediately (captured running
  `__pbDBOptimize__`):

```http
HTTP/1.1 204 No Content
x-frame-options: SAMEORIGIN
vary: Origin
cross-origin-opener-policy: same-origin
x-content-type-options: nosniff
x-xss-protection: 1; mode=block
Content-Length: 0
```

The job is scheduled after the response is produced using
`asyncdispatch.callSoon` (the single-threaded analogue of PocketBase's
fire-and-forget goroutine). Job exceptions (`CatchableError` or `Defect`) are
caught and logged via `app.logError("Cron job \"<id>\" failed", ...)`; they do
not change the already-sent `204` response.

### Errors

| Status | Message | When |
|---|---|---|
| 404 | `Missing or invalid cron job.` | No job with that exact id. |
| 401 | `The request requires valid record authorization token.` | Missing/invalid auth. |
| 403 | `The authorized record is not allowed to perform this action.` | Non-superuser auth. |
| 403 | `You are not allowed to perform this request.` | Superuser IP whitelist rejection. |
| 429 | `Too Many Requests.` | Global rate limit matched. |

Captured missing job:

```json
{"data":{},"message":"Missing or invalid cron job.","status":404}
```

### Hooks

No HTTP-layer hooks are fired by the crons endpoints. Running a built-in job
may trigger internal hooks as a side effect (for example `__pbMFACleanup__` /
`__pbOTPCleanup__` delete records through `deleteRecord`, firing record delete
hooks). Running jobs from the API is logged by the activity logger like any
other request.

## Examples

```bash
# list jobs
curl -s http://127.0.0.1:8441/api/crons \
  -H "Authorization: Bearer $SUPERUSER_TOKEN"

# run a job immediately
curl -s -X POST http://127.0.0.1:8441/api/crons/__pbLogsCleanup__ \
  -H "Authorization: Bearer $SUPERUSER_TOKEN" -d ''
```

```js
import PocketBase from 'pocketbase';
const pb = new PocketBase('http://127.0.0.1:8441');
pb.authStore.save(superuserToken, superuserRecord);

const jobs = await pb.crons.getFullList();
await pb.crons.run('__pbLogsCleanup__'); // true on 204
```

## See also

- [Cron jobs concepts](../concepts/crons.md)
- [API overview](overview.md)
- [Logs](logs.md)
- [Backups](backups.md)
- [Tools (cron, ...)](../library/tools.md)
- [App lifecycle](../library/app-lifecycle.md)
- [NimBase wiki](../Home.md)
