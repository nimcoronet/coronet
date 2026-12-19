# SQL console

Source: `src/coronet/apis/sql.nim`, `src/coronet/db/sqlite.nim`, `src/coronet/apis/middlewares.nim`

`POST /api/sql` runs a raw SQLite query against the application database
(`data.db`) for a superuser. It is the backend of the admin UI SQL console
(Settings → SQL console, `#/settings/sql`) and mirrors PocketBase's
`apis/sql.go`.

Global notes:

- Route group middleware is `requireSuperuserAuth`:
  - missing/invalid auth → `401`
    `The request requires valid record authorization token.`;
  - authenticated non-superuser → `403`
    `The authorized record is not allowed to perform this action.`
- The global `superuserIPsWhitelist` can return `403 You are not allowed to perform this request.`;
  the global rate limiter can return `429 Too Many Requests.`; global security
  headers and CORS apply.
- Statements run directly on `app.db`. Record/collection hooks are **not**
  fired and the collections cache is neither read nor invalidated; changes are
  visible to subsequent API requests immediately (and raw schema changes are
  not reflected in `app.collectionsByName` until collections are reloaded).
  Like PocketBase, the endpoint only treats the query as a write from its
  text prefix, so e.g. a `CREATE TABLE` hidden behind a leading comment or a
  `SELECT` prefix executes as the read path.
- The whole request runs synchronously in the event loop, like every other
  handler.

## Request

### Body

| Content-Type | Behaviour |
|---|---|
| `application/json` | Decoded into the form object. Only the first JSON value is read (trailing bytes are ignored as in Go's `json.Decoder.Decode`). `null` or an empty body yields the zero form. Any non-object value, malformed JSON, or a non-string/non-null `query` is a load error. |
| `application/x-www-form-urlencoded` | First `query` form value is used. |
| `multipart/form-data` | First `query` form value is used. |
| `text/xml`, `application/xml` | Accepted numerically but binds no fields (`runSQLForm` has no XML tags in PocketBase), so `query` is empty. |
| Any other Content-Type with a non-empty body | `400 Unsupported Content-Type.` |

An empty body has no Content-Type requirements and is treated as `query: ""`.

`query` is required and at most 5000 **bytes** long (ozzo `Length(0, 5000)`
counts bytes; e.g. 2500 `é` characters are 5000 bytes plus the SQL text and are
rejected):

- missing, `null` or `""` → `400`, message
  `An error occurred while validating the submitted data.`, `data`:
  ```json
  {"query":{"code":"validation_required","message":"Cannot be blank."}}
  ```
- longer than 5000 bytes → same `400` message, `data`:
  ```json
  {"query":{"code":"validation_length_too_long","message":"The length must be no more than 5000.","params":{"max":5000,"min":0}}}
  ```
- load/decoding errors → `400`, message
  `An error occurred while loading the submitted data.`, `data: {}`.

Whitespace-only queries pass validation and fail during execution with
`empty query` (below).

## Execution

The query is trimmed; an empty result is the execution error `empty query`.
Classification is textual on the trimmed, upper-cased query (Go
`strings.ToUpper`):

- **Write** when it either does not start with `SELECT` and starts with one of
  `INSERT`, `CREATE`, `UPDATE`, `DELETE`, `DROP`, `DETACH`, `ALTER`,
  `REPLACE`. (Anything starting with `SELECT` is always row-returning, and
  anything starting with another keyword — e.g. `WITH`, `PRAGMA`, `EXPLAIN`,
  `VACUUM` — is treated as row-returning.)
- **Row-returning** for everything else.

Execution has a 3-minute timeout enforced with SQLite's progress handler (the
previous per-query timeout is restored afterwards).

### Write queries

Runs all `;`-separated statements with `sqlite3_exec` inside one transaction
(`BEGIN IMMEDIATE` … `COMMIT`); if any statement fails, the transaction is
rolled back and the error returned. `columns` and `rows` are always `[]`.
`affectedRows` is the connection's SQLite change count after the final
statement (`sqlite3_changes64`, the same value PocketBase's driver reports as
`RowsAffected`): it is the row count of the last `INSERT`/`UPDATE`/`DELETE`,
which is also what a DDL-only script leaves unchanged (so a `CREATE TABLE`
reports the previous connection change count, often `1` after bootstrap,
rather than `0` in general).

### Row-returning queries

All statements are prepared and executed in order; the response reports the
result of the **last** statement that had result columns (earlier results are
discarded, but errors in any statement fail the request). If the last
statement yields no columns (for example `SELECT 1; CREATE TABLE t(x)`),
`columns` and `rows` are empty.

- `columns` is `[{"name": <column name>, "type": <declared type>, "nullable": true}]`.
  `type` is SQLite's declared column type upper-cased (expressions and view
  expressions without a declared type are `""`; a view column over a table
  column keeps its declared type). `nullable` is always `true` (the modernc
  driver reports `(true, true)` for every column).
- Every value is scanned into a Go `*string`, so cells are JSON strings or
  `null`:
  - `NULL` → `null`;
  - integers → decimal string;
  - reals → Go `strconv.FormatFloat(f, 'g', -1, 64)` formatting (shortest
    digits, scientific notation when the decimal exponent is `< -4` or `>= 6`;
    e.g. `"1"`, `"0.1"`, `"1.2345678912345679e+08"`, `"-0"`);
  - text and blobs → raw bytes as a string (invalid UTF-8 bytes are replaced
    with U+FFFD when JSON-encoded, as Go's `encoding/json` does).
- At most 1000 rows are returned; there is no truncation marker.
- `affectedRows` is always `0`.

## Response

`200 OK`, `Content-Type: application/json`:

```json
{
  "execTime": 0,
  "affectedRows": 0,
  "columns": [{"name": "1", "type": "", "nullable": true}],
  "rows": [["1"]]
}
```

- `execTime`: whole milliseconds elapsed since just before execution.
- `columns` / `rows`: always arrays (`[]`, never `null`).
- Write example (`CREATE TABLE` / `INSERT` / `UPDATE` / `DELETE`):

```json
{"execTime":0,"affectedRows":1,"columns":[],"rows":[]}
```

- The global `?fields=` response picker applies to `2xx` JSON responses
  through `e.json`, like all other API endpoints.

### Execution errors

`400 Bad Request`, `data: {}`, message:

```
Failed to execute query. Raw error:
<raw driver error>
```

The raw error uses modernc.org/sqlite's format
`<sqlite3_errstr(extended code)>: <sqlite3_errmsg> (<extended code>)`, with
PocketBase's sentence normalization adding the final period:

| Case | Message |
|---|---|
| whitespace-only query | `Failed to execute query. Raw error:\nempty query.` |
| syntax error | `Failed to execute query. Raw error:\nSQL logic error: near "SELEC": syntax error (1).` |
| missing table | `Failed to execute query. Raw error:\nSQL logic error: no such table: nope (1).` |
| NOT NULL constraint | `Failed to execute query. Raw error:\nconstraint failed: NOT NULL constraint failed: t.name (1299).` |

The same message format is used for errors raised during write execution; the
write transaction is rolled back first.

### Errors summary

| Status | Message | When |
|---|---|---|
| 400 | `An error occurred while loading the submitted data.` | Malformed or wrong-shape body (`data: {}`). |
| 400 | `Unsupported Content-Type.` | Non-empty body with another Content-Type (`data: {}`). |
| 400 | `An error occurred while validating the submitted data.` | Blank/too-long `query` (`data.query` details). |
| 400 | `Failed to execute query. Raw error:\n...` | Empty query, SQL/prepare/step/constraint error. |
| 401 | `The request requires valid record authorization token.` | Missing/invalid auth. |
| 403 | `The authorized record is not allowed to perform this action.` | Non-superuser auth. |
| 403 | `You are not allowed to perform this request.` | Superuser IP whitelist rejection. |
| 429 | `Too Many Requests.` | Global rate limit matched. |

## Examples

```bash
TOKEN='<superuser auth token>'

# read
curl -s -X POST http://127.0.0.1:2040/api/sql \
  -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"query":"SELECT 1"}'
# {"execTime":0,"affectedRows":0,"columns":[{"name":"1","type":"","nullable":true}],"rows":[["1"]]}

# write transaction (all-or-nothing across semicolon-separated statements)
curl -s -X POST http://127.0.0.1:2040/api/sql \
  -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"query":"CREATE TABLE demo (id INTEGER PRIMARY KEY, name TEXT); INSERT INTO demo (id, name) VALUES (1, '\''a'\'')"}'
# {"execTime":0,"affectedRows":1,"columns":[],"rows":[]}

# query
curl -s -X POST http://127.0.0.1:2040/api/sql \
  -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"query":"SELECT * FROM demo"}'
```

The admin UI sends `pb.send('/api/sql', { method: 'POST', body: { query }, requestKey: 'sql_console' })`.

## Differences from PocketBase

- The 3-minute timeout is implemented with the SQLite progress handler, so a
  timed-out query reports the raw SQLite interrupt error (e.g.
  `interrupted: interrupted (9)` / `SQL logic error: interrupted (9)`) instead
  of Go's `context deadline exceeded`. Normal requests and errors match.
- Otherwise the endpoint matches PocketBase's `POST /api/sql` (status codes,
  validation codes/messages, column metadata, stringified cell values,
  1000-row cap, transaction rollback and raw error format).

## See also

- [API overview](overview.md)
- [Settings pages: SQL console](../admin-ui/settings.md#sql-console-settingssql)
- [Database layer](../internals/database.md)
- [Compatibility with PocketBase](../internals/compatibility.md)
- [Coronet wiki](../Home.md)
