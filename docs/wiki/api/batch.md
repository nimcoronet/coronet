# Batch

Source: `src/nimbase/apis/batch.nim`, `src/nimbase/apis/server.nim`, `src/nimbase/core/request.nim`, `src/nimbase/core/records.nim`, `src/nimbase/core/settings.nim`

`POST /api/batch` executes several record create/update/upsert/delete requests
sequentially inside one SQLite transaction. Any sub-request failure or a
timeout rolls back the whole transaction and returns
`400 Batch transaction failed.`; success returns an array of
`{"status": N, "body": <parsed JSON or null>}` results in request order.

Global notes:

- No route-level auth is required; sub-requests inherit the parent request's
  `auth` and `store` and run with the parent's headers (except per-request
  `Authorization` overrides, which are ignored). An invalid `Authorization`
  header on the batch request itself is rejected globally with `401`
  `Missing or invalid authentication.`.
- The route unbinds the global 32 MiB `pbBodyLimit` middleware and applies the
  batch body limit inline (below). The server's socket-level `DefaultMaxBody`
  (256 MiB) still caps request bodies.
- Global rate limiting, CORS and security headers apply to the batch request.
  Because sub-requests are dispatched through the full router (see below),
  global middlewares and the matched record route's middlewares run for each
  sub-request. The record CRUD route group unbinds the global rate limiter, so
  sub-requests are not rate-limited; activity logging still runs per
  sub-request.

## POST /api/batch

### Authentication

No route-level auth middleware; guest requests are allowed and sub-requests
run with the parent's auth state (or as guest if the parent is unauthenticated).
A superuser token enables superuser rule bypass in sub-requests; an ordinary
record token applies that record's auth to all sub-requests. Per-request
`headers.Authorization` values are ignored. An invalid `Authorization` header
on the batch request itself is rejected globally with `401 Missing or invalid
authentication.`. Superuser IP whitelist (`403 You are not allowed to perform
this request.`) and global rate limits (`429 Too Many Requests.`) still apply
to the outer request.

### Feature gate and limits

Configured under `settings.batch` (see [Settings](settings.md)):

| Setting | Type | Default | Effect in `/api/batch` |
|---|---|---|---|
| `enabled` | bool | `false` | Must be `true`; otherwise `403 Batch requests are not allowed.` |
| `maxRequests` | int | `50` | Maximum entries in `requests`. Values `<= 0` disable batch requests with the same `403`. Note the handler itself requires `maxRequests > 0`. |
| `timeout` | int (seconds) | `3` | Transaction deadline. `<= 0` falls back to `3` seconds. |
| `maxBodySize` | int (bytes) | `0` | Raw request body limit. `<= 0` falls back to 128 MiB (`134217728` bytes). Bodies larger than this return `413 Request entity too large.` |

The feature gate (`enabled` / `maxRequests`) is checked **before** reading the
body; `maxBodySize` is checked before form parsing.

The timeout is checked only before each sub-request starts and after it
completes (`elapsedMs() >= timeoutMs`). NimBase is single-threaded, so a single
long-running sub-request is not interrupted mid-flight; once it returns, the
timed-out batch is rolled back and returns `400 Batch transaction failed.`
with `data: {}` (no `408`, to avoid browser retries).

## Request format

### JSON

```json
{
  "requests": [
    {
      "method": "POST",
      "url": "/api/collections/docs/records",
      "headers": {"X-Custom": "value"},
      "body": {"title": "batch1"}
    }
  ]
}
```

The body is parsed by `e.body` (JSON object; multipart/form-data with
`@jsonPayload`; `application/x-www-form-urlencoded` is also parsed into string
values and will fail the array check below).

### Multipart/form-data

Regular fields must be serialized as JSON in the form field `@jsonPayload`
(`{"requests":[...]}`). Uploaded files are assigned to a sub-request using
these key prefixes:

- `requests.<N>.<field>`
- `requests[<N>].<field>`

where `<N>` is the zero-based request index and `<field>` is the file field
name. The prefix is stripped and the file is attached to that sub-request's
body files. File keys for indices outside `requests` or with other prefixes are
ignored.

```bash
curl -s -X POST http://127.0.0.1:8441/api/batch \
  -H "Authorization: Bearer $SUPERUSER_TOKEN" \
  -F '@jsonPayload={"requests":[{"method":"POST","url":"/api/collections/docs/records","body":{"title":"withfile"}}]};type=application/json' \
  -F 'requests.0.doc=@image.png;filename=image.png;type=image/png'
```

### `requests` entry schema

| Field | Type | Required | Validation / behaviour |
|---|---|---|---|
| `method` | string | yes | Missing/null/empty → `validation_required` (`Cannot be blank.`). Must be exactly one of `GET`, `POST`, `PUT`, `PATCH`, `DELETE` (uppercase; lowercase fails) → otherwise `validation_in_invalid` (`Must be a valid value.`). |
| `url` | string | yes | Missing/null/empty → `validation_required`. Length > 2000 → `validation_length_too_long` (`The length must be no more than 2000.`, params `{"max":2000,"min":0}`). |
| `headers` | object of strings | no | Each value must be a string (structural read error otherwise). A `headers.Authorization` key (case-insensitive) is ignored; other headers override a clone of the parent request headers. |
| `body` | object | no | Must be a JSON object or null (no arrays/scalars; structural read error otherwise). Passed as the sub-request's parsed body data. |

`requests` itself:

- Absent, `null`, or empty array → validation error at `requests`:
  `validation_required` / `Cannot be blank.`.
- More than `maxRequests` entries → `validation_length_too_long`,
  message `The length must be no more than <maxRequests>.`, params
  `{"max": <maxRequests>, "min": 0}` at `requests`.
- Must be a JSON array of JSON objects; structural problems produce the
  read error below.

Structural read errors (malformed JSON, non-object root, `requests` not an
array, array element not an object, `method`/`url` not string/null, `headers`
not object/null or non-string values, `body` not object/null) all return:

```json
{"data":{},"message":"Failed to read the submitted batch data.","status":400}
```

Validation errors aggregate and return `400 Invalid batch request data.` with
`data.requests` keyed by the failing request index (only failing items appear;
`method`/`url` keys sorted alphabetically inside each item):

```json
{"data":{"requests":{"0":{"method":{"code":"validation_required","message":"Cannot be blank."},"url":{"code":"validation_required","message":"Cannot be blank."}},"2":{"method":{"code":"validation_in_invalid","message":"Must be a valid value."}}}},"message":"Invalid batch request data.","status":400}
```

```json
{"data":{"requests":{"code":"validation_length_too_long","message":"The length must be no more than 2.","params":{"max":2,"min":0}}},"message":"Invalid batch request data.","status":400}
```

## Allowed actions

`matchBatchRoute` accepts only these record routes (the URL query string is
retained):

| Method + URL pattern | Action |
|---|---|
| `POST /api/collections/<collection>/records` | create |
| `PUT /api/collections/<collection>/records` | upsert |
| `PATCH /api/collections/<collection>/records/<id>` | update |
| `DELETE /api/collections/<collection>/records/<id>` | delete |

`<collection>` and `<id>` must be non-empty path segments. A URI query string
is allowed on all patterns.

**Upsert** (`PUT /api/collections/<collection>/records[?query]`): if `body.id`
casts to a non-empty string and `findRecordById(app, collection, id)` finds an
existing record, the sub-request is rewritten to
`PATCH /api/collections/<collection>/records/<id><query>`; otherwise it is
rewritten to `POST /api/collections/<collection>/records<query>`. Missing or
null body behaves as an empty object.

Any other method/URL combination (for example `GET /api/health`, `POST` to a
record id, `DELETE` on the collection path) is an "unknown batch request
action". Its sub-result is the generic error object (status 400, message
`Something went wrong while processing your request.`, `data: {}`), which
becomes the failed sub-request response wrapped by the outer batch error.

## Sub-request execution

For each entry (sequentially, inside the transaction):

1. Extract uploaded files whose key prefixes match `requests.<N>.` or
   `requests[<N>].`, stripping the prefix to leave the file field name.
2. Build a fresh `RequestEvent`:
   - headers: clone of parent request headers; apply entry `headers` except any
     `authorization` key; set `Content-Type: multipart/form-data; boundary=nimbasebatch`;
   - method/URL from the (possibly upsert-rewritten) entry; query preserved;
     body string is empty; remote IP, host and scheme copied from parent;
   - `auth = parent.auth`; `store = parent.store`;
     `store["infoContext"] = "batch"`;
   - `bodyData` = entry `body` if it is an object, else `{}`; `bodyFiles` =
     extracted files; body parsing marked already done.
3. Call `app.dispatch(sub)` — this re-runs the **entire router middleware
   chain** (globals + matched route middlewares) and then the record handler.
   Consequences: activity logger writes one request-log row per sub-request and
   the record route middlewares (such as the dynamic collection body limit,
   which sees an empty raw body here) run; the record CRUD group unbinds the
   global rate limiter, so sub-requests do not consume rate-limit tokens.
   Nested record request hooks fire normally. (PocketBase calls record handlers
   directly instead; this middleware re-run is a NimBase divergence.)
4. Capture the sub-response: status defaults to `204` if unset; body is parsed
   as JSON (empty body → `null`; non-JSON body → `null`).
5. If status is `>= 400`, record `failedIndex` and the parsed response body and
   abort the batch (rolls back the transaction). Otherwise append
   `{"body": <body>, "status": <status>}` to results.
6. Timeout checks run before and after each sub-request as described above.

Because the whole loop runs inside `app.db.transaction` (`BEGIN IMMEDIATE`),
any abort rolls back all earlier writes, cascades and file uploads. Record
deferred hooks follow the transaction: on commit, `onRecordAfter*Success`
hooks run (including realtime broadcasts and storage cleanup for replaced
files); on rollback, `onRecordAfterCreateError` / `onRecordAfterUpdateError` /
`onRecordAfterDeleteError` fire for affected records (for example, in a
3-create batch where the third fails, all three fire the create-error hook and
records created earlier are rolled back). `onBatchRequest` fires once, before
the transaction runs.

## Response

Success `200 OK`, `Content-Type: application/json`: an array with one entry per
request, in request order:

```json
[{"body":{"collectionId":"pbc_1985629191","collectionName":"docs","id":"32u0ljzmt4jr3mm","title":"B1","doc":""},"status":200},{"body":{"id":"8gm7msghkt17zbw","title":"B2"},"status":200}]
```

A `204` sub-response (for example `DELETE`) has `"body": null`. Captured batch
multipart response:

```json
[{"body":{"collectionId":"pbc_1985629191","collectionName":"docs","id":"2s6iavz04lww1vx","title":"withfile","doc":"img_i9h5d78c6l.png"},"status":200}]
```

Failure on a sub-request returns `400` with message
`Batch transaction failed.` and the failing entry nested under
`data.requests.<index>`:

```json
{"data":{"requests":{"2":{"code":"batch_request_failed","message":"Batch request failed.","response":{"data":{"title":{"code":"validation_required","message":"Cannot be blank."}},"message":"Failed to create record.","status":400}}}},"message":"Batch transaction failed.","status":400}
```

Captured unknown action:

```json
{"data":{"requests":{"0":{"code":"batch_request_failed","message":"Batch request failed.","response":{"data":{},"message":"Something went wrong while processing your request.","status":400}}}},"message":"Batch transaction failed.","status":400}
```

Captured missing collection sub-request:

```json
{"data":{"requests":{"0":{"code":"batch_request_failed","message":"Batch request failed.","response":{"data":{},"message":"Missing collection context.","status":404}}}},"message":"Batch transaction failed.","status":400}
```

Captured missing record on delete:

```json
{"data":{"requests":{"1":{"code":"batch_request_failed","message":"Batch request failed.","response":{"data":{},"message":"The requested resource wasn't found.","status":404}}}},"message":"Batch transaction failed.","status":400}
```

Timeout / interrupted / unexpected internal error returns `400` with
`data: {}` only:

```json
{"data":{},"message":"Batch transaction failed.","status":400}
```

## Errors

| Status | Message | When |
|---|---|---|
| 400 | `Failed to read the submitted batch data.` | Body/form could not be parsed or has structural type errors (`data: {}`). |
| 400 | `Invalid batch request data.` | `requests` missing/empty/too many or per-item `method`/`url` validation failed; `data` contains `requests` validation map. |
| 400 | `Batch transaction failed.` | A sub-request returned status `>= 400` (`data.requests.<index>` with `code:"batch_request_failed"`, `message:"Batch request failed."`, `response` = sub-response JSON), or timeout/internal failure (`data: {}`). |
| 401 | `Missing or invalid authentication.` | Invalid `Authorization` header on the batch request. |
| 403 | `Batch requests are not allowed.` | `settings.batch.enabled` is false or `settings.batch.maxRequests <= 0`. |
| 403 | `You are not allowed to perform this request.` | Superuser auth from an IP outside `settings.superuserIPs`. |
| 413 | `Request entity too large.` | Raw request body length exceeds `settings.batch.maxBodySize` (or fallback 128 MiB), or the server-level 256 MiB cap. |
| 429 | `Too Many Requests.` | Global rate limit matched. |

## Hooks

- `onBatchRequest` (`BatchRequestEvent`: inherited request fields plus
  `batch` JArray) fires once after validation and before the transaction. A
  handler may replace `e.batch`; if it is not an array at the finalizer, an
  empty array is executed. Call `e.next()` to execute the batch.
- For each sub-request, the normal record HTTP request hooks fire, e.g.
  `onRecordCreateRequest`, `onRecordUpdateRequest`, `onRecordDeleteRequest`,
  plus the model hooks `onRecordCreate` / `onRecordCreateExecute` etc. and
  validation hooks.
- Record after-success hooks (`onRecordAfterCreateSuccess`,
  `onRecordAfterUpdateSuccess`, `onRecordAfterDeleteSuccess`) run after the
  outermost batch transaction commits; after-error hooks run if the batch
  rolls back. Realtime broadcasts therefore only happen for committed batches.
- Activity logger creates a distinct request log entry for every sub-request
  (and one for the outer `/api/batch` request).

## JS SDK example

```js
import PocketBase from 'pocketbase';
const pb = new PocketBase('http://127.0.0.1:8441');
pb.authStore.save(superuserToken, superuserRecord);

const batch = pb.createBatch();
batch.collection('docs').create({ title: 'batch1' });
batch.collection('docs').upsert({ id: existingId, title: 'batch2' });
batch.collection('docs').update(recordId, { title: 'batch3' });
batch.collection('docs').delete(deleteId);
const results = await batch.send(); // [{ status, body }, ...]
```

The JS SDK sends the batch as `multipart/form-data` with `@jsonPayload` and
`requests.<N>.<field>` file parts, which matches the NimBase multipart format.

## See also

- [API overview](overview.md)
- [Records](records.md)
- [Settings](settings.md)
- [Realtime](realtime.md)
- [Hooks reference](../library/hooks.md)
- [Database layer](../internals/database.md)
- [Compatibility with PocketBase](../internals/compatibility.md)
- [NimBase wiki](../Home.md)
