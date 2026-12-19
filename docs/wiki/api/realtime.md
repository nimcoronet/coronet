# Realtime

Source: `src/coronet/apis/realtime.nim`, `src/coronet/core/types.nim`, `src/coronet/apis/middlewares.nim`, `src/coronet/apis/base.nim`

Realtime is an SSE broker. `GET /api/realtime` opens a stream and sends a
`PB_CONNECT` event with a client id; `POST /api/realtime` replaces that
client's subscriptions and auth state. Record creates, updates and deletes are
broadcast to matching subscriptions after the record transaction commits.

Global middleware notes:

- `loadAuthToken` populates `e.auth` from the `Authorization` header (optional
  `Bearer ` prefix). An invalid `Authorization` header is rejected by the
  global `rejectUnknownToken` middleware with `401`
  `{"data":{},"message":"Missing or invalid authentication.","status":401}`
  for both realtime endpoints (neither has route auth middleware to stop the
  chain earlier).
- Global `superuserIPsWhitelist` (403
  `You are not allowed to perform this request.`), global body limit
  (32 MiB on POST), rate limiter and security headers apply.
- A bare `POST` without `Content-Length`/body gets the server-level `411
  Length Required` response before routing; send `-d ''` or a JSON body.

## GET /api/realtime

Open the SSE connection.

### Authentication

None. The request's `e.auth` is not copied to the realtime client; a new
client always starts with `auth = nil`. Auth is bound on `POST /api/realtime`.

### Request parameters

None. `Accept: text/event-stream` is conventional but not required.

### Response and SSE protocol

Status `200 OK` with headers:

```http
HTTP/1.1 200 OK
x-frame-options: SAMEORIGIN
connection: close
vary: Origin
cross-origin-opener-policy: same-origin
x-content-type-options: nosniff
content-type: text/event-stream
cache-control: no-store
x-xss-protection: 1; mode=block
x-accel-buffering: no
```

Every SSE frame is encoded exactly as:

```
id:<clientId>
event:<eventName>
data:<data>

```

(no spaces after `:`, LF line endings, terminating blank line). The `id:` is
always the client id (not a sequence number). The client id is 40 characters
from the alphanumeric alphabet (`A-Za-z0-9`, `security.randomString`).

Immediately after registering the client, a `PB_CONNECT` message is queued:

```
id:QqPvNw0ZWwHkQ4aeVzfAaTyqZljTOgYO0Snlt9WW
event:PB_CONNECT
data:{"clientId":"QqPvNw0ZWwHkQ4aeVzfAaTyqZljTOgYO0Snlt9WW"}
```

Record broadcasts emit one frame per matching subscription. The event name is
the raw subscription string as submitted (including any `?options=...` suffix),
and the data is compact JSON with `record` first, `action` second:

```
id:kblzqlkhh7e36tc
event:docs/*
data:{"record":{"collectionId":"pbc_1985629191","collectionName":"docs","id":"lcv85bk5a9641sg","title":"Realtime record","doc":""},"action":"create"}
```

### Connection lifecycle

1. A new `RealtimeClient` is created with the random 40-char id; its context
   stores `pbRealtimeClientIP` = `realIp(e)`.
2. `onRealtimeConnectRequest` fires with `client` and `idleTimeoutMs`
   (default `300000` ms = 5 minutes). The request is inherited on the event.
3. The client is registered in `app.realtimeClients` and `PB_CONNECT` is
   queued through `onRealtimeMessageSend`.
4. If `onRealtimeMessageSend` rejects `PB_CONNECT` (handler raises), the
   client is unregistered immediately; the HTTP response is still `200` with
   SSE headers, then the stream closes without sending `PB_CONNECT`.
5. Otherwise the stream sends queued frames. Every sent frame updates the
   client's `lastActive` time. The socket is polled for disconnect every
   20 ms.
6. The stream closes when the client disconnects, when more than the idle
   timeout has passed since the last sent frame (default 5 minutes), or when
   more than 30 minutes (`DefaultMaxTimeoutMs`) have elapsed since the
   connection started. `onRealtimeConnectRequest` may change `idleTimeoutMs`
   before `e.next()`; values `<= 0` fall back to 5 minutes. The 30-minute
   maximum is a compile-time constant and cannot be changed by the hook.
7. On exit the client is unregistered (`closed = true`, removed from
   `app.realtimeClients`).

Successful GET realtime requests are skipped by the activity logger via the
route middleware `pbSkipSuccessActivityLogRealtime`; error responses (for
example `401` from an invalid token) are still logged.

### Errors (GET)

| Status | Message | When |
|---|---|---|
| 401 | `Missing or invalid authentication.` | Invalid `Authorization` header (global `rejectUnknownToken`). |
| 403 | `You are not allowed to perform this request.` | Superuser auth from an IP not in `settings.superuserIPs` (global whitelist). |
| 429 | `Too Many Requests.` | Global rate limit matched. |
| 500 | `Something went wrong while processing your request.` | Unexpected exception from `onRealtimeConnectRequest` or connect setup (an `ApiError` raised by a hook keeps its own status/message). |

### Hooks (GET)

- `onRealtimeConnectRequest` (`RealtimeConnectRequestEvent`: inherited request
  fields plus `client`, `idleTimeoutMs`). It runs before registration; call
  `e.next()` to let the default registration/stream finalizer run.
- `onRealtimeMessageSend` (`RealtimeMessageEvent`: `app`, `client`, `name`,
  `data`) fires for `PB_CONNECT` and for every delivered record broadcast.
  Handlers may rewrite `name`/`data`; the finalizer queues the frame. If a
  handler raises, the message is dropped (for `PB_CONNECT` the connection is
  closed).

## POST /api/realtime

Replace a client's subscriptions and bind/update its auth state.

### Authentication

Optional. The client's stored auth is compared with the current request auth:

- If `client.auth` is `nil`, any request auth (guest, regular record, or
  superuser) is allowed; on success the client auth is set to the current
  `e.auth` (may stay `nil`).
- If `client.auth` is non-nil, `sameAuth(client.auth, e.auth)` must be true
  (same record `id` **and** same `collection.id`). Otherwise the request is
  rejected with `403` `The current and the previous request authorization don't match.`
  This means an authenticated client cannot be downgraded to guest or changed
  to a different record/collection; the same record token is allowed.
- An invalid `Authorization` header is rejected with `401`
  `Missing or invalid authentication.` before the handler.

### Request body

Parsed by `e.body` (JSON object; multipart/form-data and
`application/x-www-form-urlencoded` are also accepted, with repeated form
keys becoming string arrays). Non-object JSON, malformed JSON, or wrong field
types produce the generic validation failure described below.

| Field | Type | Default | Validation |
|---|---|---|---|
| `clientId` | string | required | Non-empty, length 1..255. Missing/null/empty → `validation_required` `Cannot be blank.`; >255 → `validation_length_out_of_range` `The length must be between 1 and 255.` with params `{"min":1,"max":255}`. |
| `subscriptions` | string[] | `[]` | Optional/null. At most 1000 entries (`validation_length_too_long`, message `The length must be no more than 1000.`, params `{"min":0,"max":1000}` on `subscriptions`). Each entry may be at most 2500 chars (`validation_length_too_long`, message `The length must be no more than 2500.`, params `{"min":0,"max":2500}` nested at `subscriptions.<index>`). Empty strings are accepted but ignored when stored. |

Validation errors are returned as `400` with message
`Something went wrong while processing your request.` and `data` containing
the field errors. Structural problems (invalid JSON, `clientId` not
string/null, `subscriptions` not array/null, array item not string) return
`400` with the same message and `data: {}`.

Captured examples:

```json
{"data":{"clientId":{"code":"validation_required","message":"Cannot be blank."}},"message":"Something went wrong while processing your request.","status":400}
```

```json
{"data":{"subscriptions":{"0":{"code":"validation_length_too_long","message":"The length must be no more than 2500.","params":{"min":0,"max":2500}}}},"message":"Something went wrong while processing your request.","status":400}
```

### Behaviour

1. Validate the form.
2. Look up the client in `app.realtimeClients`; missing → `404`
   `Missing or invalid client id.` with `data: {}`.
3. Check auth compatibility as described above; mismatch → `403` message with
   `data: {}`.
4. Fire `onRealtimeSubscribeRequest` (`RealtimeSubscribeRequestEvent`: `client`,
   `subscriptions`, inherited request fields). Handlers may replace
   `subscriptions`.
5. Finalizer: `client.auth = e.auth`; clear all previous subscriptions; add
   each non-empty subscription string with its parsed options; respond
   `204 No Content` with an empty body.

Captured success response:

```http
HTTP/1.1 204 No Content
x-frame-options: SAMEORIGIN
vary: Origin
cross-origin-opener-policy: same-origin
x-content-type-options: nosniff
x-xss-protection: 1; mode=block
Content-Length: 0
```

Captured errors:

```json
{"data":{},"message":"Missing or invalid client id.","status":404}
```

```json
{"data":{},"message":"The current and the previous request authorization don't match.","status":403}
```

### Errors (POST)

| Status | Message | When |
|---|---|---|
| 400 | `Something went wrong while processing your request.` | Invalid/malformed body, wrong field types, or validation errors (with `data` validation map). |
| 401 | `Missing or invalid authentication.` | Invalid `Authorization` header. |
| 403 | `The current and the previous request authorization don't match.` | Client already has auth that differs from the current request auth. |
| 403 | `You are not allowed to perform this request.` | Superuser auth from an IP not in `settings.superuserIPs`. |
| 404 | `Missing or invalid client id.` | `clientId` not found in the broker (closed/unknown connection). |
| 429 | `Too Many Requests.` | Global rate limit matched. |
| 413 | `Request entity too large.` | Body exceeds the global 32 MiB limit. |

### Hooks (POST)

- `onRealtimeSubscribeRequest`: fired once per accepted request; finalizer
  overwrites `client.auth` and replaces subscriptions after the hook chain.
- Activity logger logs successful and failed POST requests (unlike GET, POST is
  not marked skip-success).

## Subscription topic strings and `?options=`

Each subscription key is the exact raw string submitted (for example
`posts/*` or `posts/abc123`). Empty strings are skipped. Topics may carry a
query string with an `options` parameter containing URL-encoded JSON:

```
posts/*?options={"query":{"filter":"title = 'keep'","fields":"id,title"},"headers":{"X-Role":"admin"}}
```

Parsing (`parseRealtimeSubscriptionOptions`):

- Finds the first `?`, decodes the query string, and takes the first `options`
  value. Missing/empty/invalid JSON/non-object JSON → empty options.
- Result is always `{"query": {...}, "headers": {...}}` with **string values**:
  JSON string → itself; integer → decimal; float → decimal (integral floats
  become integer strings); boolean → `"true"`/`"false"`; null → `""`; arrays and
  objects → `""`.
- Header keys are converted with `inflector.snakecase` (for example
  `X-Token` → `x_token`, `X-Custom-Header` → `x_custom_header`). Query keys
  are kept as written.
- The parse result is stored in `client.subscriptions[rawSub]`.

SDK note: the official JS SDK builds this topic string for you when you pass
`{ query, headers }` to `subscribe()`.

## Subscription topics and rule checks

For each broadcast record, Coronet checks every client's every subscription
key. The base topic is the part before the first `?`. Only these forms match
(a collection may be referenced by `name` or `id`):

| Topic form | Rule used |
|---|---|
| `<collection.name>/<record.id>` or `<collection.id>/<record.id>` | `collection.viewRule` |
| `<collection.name>/*` or `<collection.id>/*` | `collection.listRule` |
| `<collection.name>` or `<collection.id>` (deprecated collection-wide form) | `collection.listRule` |

Any other topic never matches broadcast records. Duplicate identical
subscription strings overwrite each other in the map (they are deduplicated);
a client can still have multiple different matching subscription strings and
receives one message per matching key.

For each matching subscription the broker builds a `RequestInfo`:

| Field | Value |
|---|---|
| `httpMethod` | `"GET"` |
| `context` | `"realtime"` |
| `query` | options `query` object (strings) |
| `headers` | options `headers` object (snake_cased keys, strings) |
| `body` | `{}` |
| `auth` | `client.auth` (nil for guests) |

Rule evaluation (`canAccessWithInfo`):

- Superuser client auth always passes.
- `null` rule denies; empty string (`""`) allows; otherwise
  `recordMatchesRule(collection, record.id, rule, requestInfo)` runs a
  `SELECT (1) FROM <collection> WHERE id = ? AND <rule> LIMIT 1` using the
  realtime `RequestInfo` (so `@request.auth.*`, `@request.query.*`,
  `@request.headers.*`, `@request.context == 'realtime'` are usable). Any
  error denies access.

Additional option processing, in order, after the rule passes:

1. **filter** (`query.filter`): if non-empty, non-superusers are rejected when
   `query.filter` or `query.sort` contains `@collection.` or `@request.` (the
   superuser-only query check). Then `recordMatchesRule` is run using the
   filter as the expression against the collection row; false or error skips
   delivery for that subscription.
2. **fresh record**: a fresh record is built containing only the collection's
   declared fields from the record data (no `expand`, unknown fields, or
   custom data).
3. **enrich**: `onRecordEnrich` fires with the fresh record and the realtime
   `RequestInfo`. Its finalizer:
   - if `query.expand` is non-empty, splits by comma and expands via the local
     realtime expander (max depth 6; only relation fields; target collection
     must exist; hidden relation fields are skipped for non-superusers; each
     related record must pass the target collection's `viewRule` for
     non-superusers); results go under `record.expand`;
   - if the collection is auth and `sameAuth(client.auth, record)` or the
     `manageRule` passes for the client, sets `ignoreEmailVisibility` so
     `email` is serialized even when `emailVisibility` is false.
4. **hidden fields**: `recordToJson` includes hidden fields only for
   superuser client auth.
5. **fields** (`query.fields`): `pickFields` is applied to the record JSON;
   on error the full record is kept.
6. Payload `{"record": <recordJson>, "action": "create"|"update"|"delete"}` is
   queued as a message with event name = raw subscription string, through
   `onRealtimeMessageSend`.

### Delete events (pre-delete dry cache)

Like PocketBase, delete broadcasts are resolved **before** the row is removed
(`onRecordDelete`, priority 99) and sent **after** the delete transaction
commits (`onRecordAfterDeleteSuccess`). Matching clients are evaluated while
the record still exists, so rule checks (`viewRule`/`listRule`, including
record-specific `collection/<id>` topics with a non-empty `viewRule`) and
subscription `filter` expressions that query the collection table work for
non-superuser subscribers. The computed messages are stored per client in
`client.context["delete/<collectionName>/<recordId>"]` and flushed through
`queueRealtimeMessage` after success; `onRecordAfterDeleteError` (including a
rolled-back transaction) discards the cached messages without sending.

## Broadcast events and hooks

`bindRealtimeEvents` runs once per app (guarded by
`app.store["__coronetRealtimeEventsBound"]`):

| Hook | Priority | Action |
|---|---|---|
| `onRecordAfterCreateSuccess` | -99 | Broadcast `"create"` for every record (including auth/system records when their collection exists). |
| `onRecordAfterUpdateSuccess` | -99 | If auth collection, update matching clients' stored auth (see below); then broadcast `"update"`. |
| `onRecordDelete` | 99 | Resolve matching clients and cache `"delete"` messages on each client context while the row still exists. |
| `onRecordAfterDeleteSuccess` | -99 | If auth collection, unset matching clients' auth; then send the cached `"delete"` messages and clear the cache. |
| `onRecordAfterDeleteError` | -99 | Discard any cached `"delete"` messages for the record. |

Because Coronet defers after-success hooks to the outermost transaction
commit (`core/records.nim` / `db/sqlite.nim` `onTxComplete`), broadcasts from
a successful batch happen only after the batch commits; a rolled-back batch
fires after-error hooks instead and broadcasts nothing.

Client auth maintenance hooks (also priority -99):

- `onCollectionUpdate`: if the updated collection is an auth collection,
  compares the old `authOptions.authToken.secret` read from `_collections` in
  the database before the update with the new one; if changed, unsets auth on
  every client authenticated with that collection (matching collection name or
  id).
- `onCollectionAfterDeleteSuccess`: unsets auth for clients of a deleted auth
  collection.
- Record update of an auth collection: for clients whose auth has the same
  record id and collection id, if the record's `tokenKey` changed the client's
  auth is cleared; otherwise it is replaced with the updated record (so rules
  see fresh field values).
- Record delete of an auth collection: matching clients' auth is cleared.

Other hooks fired during broadcast: `onRecordEnrich` once per delivered
subscription (after rule and filter pass), and `onRealtimeMessageSend` for each
message (including `PB_CONNECT`).

## Examples

### curl: connect, subscribe, receive

Terminal 1:

```bash
curl -N http://127.0.0.1:8441/api/realtime
# id:<clientId>
# event:PB_CONNECT
# data:{"clientId":"<clientId>"}
```

Terminal 2 (replace `<clientId>`):

```bash
curl -s -D - -X POST http://127.0.0.1:8441/api/realtime \
  -H "Authorization: Bearer $USER_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"clientId":"<clientId>","subscriptions":["docs/*"]}'

curl -s -X POST http://127.0.0.1:8441/api/collections/docs/records \
  -H "Authorization: Bearer $SUPERUSER_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"title":"Realtime record"}'
```

Captured second SSE frame from that sequence:

```
id:QqPvNw0ZWwHkQ4aeVzfAaTyqZljTOgYO0Snlt9WW
event:docs/*
data:{"record":{"collectionId":"pbc_1985629191","collectionName":"docs","id":"lcv85bk5a9641sg","title":"Realtime record","doc":""},"action":"create"}
```

### JS SDK

```js
import PocketBase from 'pocketbase';
const pb = new PocketBase('http://127.0.0.1:8441');
pb.authStore.save(userToken, userRecord);

const unsubscribe = await pb.collection('docs').subscribe(
  '*',
  (event) => {
    console.log(event.action, event.record);
  },
  {
    query: { filter: "title = 'keep'", fields: 'id,title' },
    headers: { 'X-Role': 'admin' },
  },
);

await pb.collection('docs').create({ title: 'keep' });
await unsubscribe();
```

## See also

- [Realtime concepts](../concepts/realtime.md)
- [API overview](overview.md)
- [Records](records.md)
- [Authentication](auth.md)
- [API rules](../concepts/api-rules.md)
- [Hooks reference](../library/hooks.md)
- [Batch](batch.md)
- [Coronet wiki](../Home.md)
