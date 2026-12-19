# Cron jobs

Source: `src/coronet/tools/cron.nim`, `src/coronet/core/app.nim`, `src/coronet/apis/crons.nim`, `src/coronet/apis/base.nim`, `src/coronet/core/settings.nim`, `src/coronet/core/logs.nim`, `src/coronet/apis/records_auth.nim`

Coronet has an in-process cron parser and scheduler (`tools/cron.nim`) used for system maintenance jobs, plus a superuser API to list and manually run registered jobs. Jobs execute on the single event loop in UTC; expressions support standard 5-field cron syntax and a small set of macros. There is no persistent user-facing cron API for adding or deleting jobs — jobs are registered in code via `app.cron.add(...)`.

## Cron expression syntax

`parseCron(expr)` accepts either a macro or exactly five space-separated fields:

| Field | Min | Max | Meaning |
|---|---|---|---|
| 1 | 0 | 59 | Minute |
| 2 | 0 | 23 | Hour |
| 3 | 1 | 31 | Day of month |
| 4 | 1 | 12 | Month |
| 5 | 0 | 6 | Day of week (0 = Sunday, 1 = Monday, ..., 6 = Saturday) |

Supported macros (expanded to 5-field expressions; the expanded expression is stored as `rawExpr` and returned by the API):

| Macro | Expansion |
|---|---|
| `@yearly`, `@annually` | `0 0 1 1 *` |
| `@monthly` | `0 0 1 * *` |
| `@weekly` | `0 0 * * 0` |
| `@daily`, `@midnight` | `0 0 * * *` |
| `@hourly` | `0 * * * *` |

Each field is a comma-separated list of segments; each segment is one of:

- `*` — every value in the field's range;
- `N` — a single value in range;
- `N-M` — inclusive range;
- `*/S` — every `S`th value across the full range;
- `N-M/S` — every `S`th value across a range.

Steps must be between 1 and the field's maximum (`S` > 1 is rejected with single values or non-range formats). Month/day names (JAN/MON) and 6/7-field expressions are not supported. Field splitting is on literal single spaces; extra spaces produce empty segments and fail the 5-field check.

Parser errors are `ValueError` with messages such as:

| Condition | Message |
|---|---|
| Not a macro or != 5 segments | `invalid cron expression - must be a valid macro or to have exactly 5 space separated segments` |
| Step not an integer | `invalid segment step` |
| Step out of range | `invalid segment step boundary - the step must be between 1 and <max>` |
| Bad step format | `invalid segment step format - must be in the format */n or 1-30/n` |
| Step > 1 with single value | `invalid segment step - step > 1 could be used only with the wildcard or range format` |
| Value out of range | `invalid segment value - must be between the min and max of the segment` |
| Bad range count | `invalid segment range format - the range must have 1 or 2 parts` |
| Bad range bounds | `invalid segment range minimum - must be between <min> and <max>`, `invalid segment range maximum - must be between <rangeMin> and <max>` |

### Matching and scheduling

- `isDue(schedule, t)` converts `t` to UTC and requires **all** selected fields to match: minute, hour, day of month, month, and day of week. Day-of-month and day-of-week are combined with AND (both must contain the date's values), not the traditional cron OR behavior.
- `start()` (re)aligns a timer to the next minute boundary (`60 - seconds_into_minute` ms) using a generation counter to invalidate old timers when `start()`/`stop()` is called again. Each tick runs all due jobs synchronously.
- Jobs are snapshotted before a tick; exceptions raised by a job are caught and printed with `echo "cron job '<id>' failed: <msg>"`. Scheduler callbacks cast away gcsafe.
- `tick(c, t)` is exported for tests/library use and takes a `DateTime` (converted to UTC).
- `newApp` creates an empty `Cron` at `app.cron`. `bootstrap` registers the system jobs below. The scheduler timer is started by the `serve` entry point (`app.cron.start()`); embedded library apps must call `app.cron.start()` themselves to run scheduled ticks (manual `run` still works without starting the timer).

### Library API (`tools/cron.nim`)

| Proc | Behavior |
|---|---|
| `newCron()` | Creates an empty scheduler with generation 0. |
| `add(c, id, expr, fn)` | Validates `fn` non-nil (`ValueError("failed to add new cron job: fn must be non-nil function")`) and parses `expr` (`ValueError("failed to add new cron job: " & parserMessage)`). Replaces any existing job with the same `id` (old job removed, new appended). Stores the normalized/expanded expression. |
| `remove(c, id)` | Removes all jobs with the given id (no-op if missing). |
| `removeAll(c)` | Clears all jobs. |
| `jobs(c)` | Returns `seq[(id, expression)]` sorted by id ascending. |
| `run(c, id)` | Runs the job function immediately synchronously; raises `KeyError("cron job not found: <id>")` if missing. Job exceptions propagate to the caller (the HTTP handler catches them). |
| `tick(c, t)` | Runs all due jobs at `t`; catches `CatchableError` per job and echoes failures. |
| `start(c)` / `stop(c)` | Starts/restarts or stops the minute-aligned timer via generation increments. |

## System cron jobs

Registered during `app.bootstrap()`:

| Job id | Expression | Action |
|---|---|---|
| `__pbMFACleanup__` | `0 * * * *` | `deleteExpiredAuthRecords(app, "_mfas", "mfa", 1800)`: for every auth collection, deletes `_mfas` rows whose `created` is older than the collection's `authOptions.mfa.duration` (if a positive int) or fallback 1800 s, using `deleteRecord` so hooks run. |
| `__pbOTPCleanup__` | `0 * * * *` | `deleteExpiredAuthRecords(app, "_otps", "otp", 180)`: same for `_otps` with the collection's `otp.duration` or fallback 180 s. |
| `__pbLogsCleanup__` | `0 */6 * * *` | `logsCleanup(app)`: flushes pending logs and deletes rows older than `settings.logs.maxDays` (all logs when `maxDays <= 0`). |
| `__pbDBOptimize__` | `0 0 * * *` | Runs `PRAGMA wal_checkpoint(TRUNCATE); PRAGMA optimize;` on both `data.db` and `auxiliary.db`; failures are logged with `logError("DB optimize failed", ...)`. |
| `__pbAutoBackup__` | `settings.backups.cron` | Only present when `settings.backups.cron` is non-empty. Creates an auto backup named `@auto_pb_backup_<snakecase(appName≤50)>_<UTC timestamp>.zip` through `createBackup` (local or S3) and prunes older `@auto_pb_backup_*` files to the newest `settings.backups.cronMaxKeep` (when non-zero). Failures are logged via `app.logError("[Backup cron] ...", ...)`. Registered/replaced on bootstrap and on every settings reload; removed when `cron` is cleared. See [Backups](backups.md#automatic-backups). |

System cleanup jobs log warnings with `app.logWarn` if they throw; backup cron failures use `logError`.

## Cron REST API

All `/api/crons` routes require a superuser auth record: missing token -> `401 "The request requires valid record authorization token."`; non-superuser -> `403 "The authorized record is not allowed to perform this action."`.

| Method | Path | Description |
|---|---|---|
| GET | `/api/crons` | List jobs as `[{"id": "...", "expression": "..."}]`. |
| POST | `/api/crons/{id}` | Run the job with the given id immediately and return `204`. |

### List sorting

`GET /api/crons` returns all jobs sorted as follows:

1. Non-`__pb` ids first, alphabetically (ascending).
2. `__pb`-prefixed jobs after them, ordered by fixed rank:
   `__pbDBOptimize__` (0), `__pbMFACleanup__` (1), `__pbOTPCleanup__` (2), `__pbLogsCleanup__` (3), then other `__pb*` ids alphabetically (rank 100, which includes `__pbAutoBackup__` when configured).
3. Expression is the normalized/expanded expression (for macros, the 5-field expansion).

No pagination; empty list when all jobs were removed (`[]`).

Example response after bootstrapping:

```json
[
  {"id":"__pbDBOptimize__","expression":"0 0 * * *"},
  {"id":"__pbMFACleanup__","expression":"0 * * * *"},
  {"id":"__pbOTPCleanup__","expression":"0 * * * *"},
  {"id":"__pbLogsCleanup__","expression":"0 */6 * * *"}
]
```

### Run a job

`POST /api/crons/{id}`:

- If no registered job has that id -> `404 "Missing or invalid cron job."` with empty `data`.
- Otherwise the response is `204` empty body immediately and the job is scheduled after the request via `asyncdispatch.callSoon` (PocketBase runs it fire-and-forget in a goroutine). Exceptions (`CatchableError`/`Defect`) from the job are caught and logged with `app.logError("Cron job \"<id>\" failed", {id, error})`.
- The request body is ignored (empty body or any JSON `{}` work).

```bash
curl -s http://127.0.0.1:8090/api/crons \
  -H "Authorization: Bearer $SUPERUSER_TOKEN"

curl -s -X POST http://127.0.0.1:8090/api/crons/__pbLogsCleanup__ \
  -H "Authorization: Bearer $SUPERUSER_TOKEN"
```

```js
const jobs = await pb.crons.getFullList();
await pb.crons.run('__pbLogsCleanup__');
```

### Registering extra jobs in library code

```nim
import coronet/core/types
from coronet/core/app import newApp, bootstrap
import coronet/tools/cron

let application = newApp()
# after bootstrap:
application.bootstrap()
application.cron.add("cleanup_temp", "*/5 * * * *", proc () =
  discard # ...
)
application.cron.start() # serve does this automatically; embedded apps call it explicitly
```

Invalid expressions raise `ValueError("failed to add new cron job: ...")`; adding an id that already exists replaces the previous job.

## See also

- [Logs](logs.md) — log cleanup job
- [Backups](backups.md) — `backups.cron` schedules `__pbAutoBackup__`
- [Settings](settings.md) — backup cron settings validation
- [HTTP API: Crons](../api/crons.md)
- [Tools (security, cron, datetime, ...)](../library/tools.md)
- [App lifecycle](../library/app-lifecycle.md)
- [Authentication](authentication.md) — MFA/OTP cleanup jobs
