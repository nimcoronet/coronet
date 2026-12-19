# Realtime

Source: `src/coronet/apis/realtime.nim`, `src/coronet/core/types.nim`, `src/coronet/apis/base.nim`, `src/coronet/apis/records_auth.nim`

Coronet implements the PocketBase realtime API: clients open a Server-Sent Events (SSE) stream at `GET /api/realtime`, receive a `PB_CONNECT` event carrying their client id, then register subscriptions with `POST /api/realtime`. Record create/update/delete events are broadcast to matching subscriptions after successful commits. OAuth2 redirect notifications also use an `@oauth2` realtime subscription (see [Authentication](authentication.md)).

## Endpoints

| Method | Path | Middleware | Description |
|---|---|---|---|
| GET | `/api/realtime` | Skip success activity log | Opens an SSE stream, creates a client, emits `PB_CONNECT`. |
| POST | `/api/realtime` | none | Replaces the client's subscriptions and binds its auth state. |

### `GET /api/realtime`

- Creates a new client with a random 40-character alphanumeric `id` (`randomString(40)`), `auth = nil`, `context["pbRealtimeClientIP"] = realIp(e)`, and empty subscriptions/pending queue.
- Fires `onRealtimeConnectRequest` with a `RealtimeConnectRequestEvent` containing the client and `idleTimeoutMs = 300000` (5 minutes). A hook may change the client, the idle timeout, or write its own response.
- Registers the client in `app.realtimeClients` and queues the connect message via `onRealtimeMessageSend`:
  - SSE `event:PB_CONNECT`
  - SSE `data:{"clientId":"<id>"}`
  - SSE frame format is exactly `id:<clientId>\nevent:<name>\ndata:<data>\n\n` (no spaces after colons).
- If queueing `PB_CONNECT` fails (a message-send hook raised), the client is unregistered and the stream closes without sending frames. A hook that does not call `e.next()` (or replaces the data) suppresses the frame if it swallows the hook.
- Response headers: `Content-Type: text/event-stream`, `Cache-Control: no-store`, `X-Accel-Buffering: no`; status `200`.
- The stream loop flushes pending frames in FIFO order, detects client disconnects by polling a 1-byte `recv` every 20 ms, and closes the connection when:
  - the client disconnects, or
  - `idleTimeoutMs` (default 5 minutes) elapses without any frame being sent to the client (the stream tracks the time of the last sent frame, initialized at connect), or
  - 30 minutes (`DefaultMaxTimeoutMs = 30 * 60 * 1000`) have elapsed since the connection opened, regardless of activity.
- On close, the client is unregistered and its socket reference cleared.
- No heartbeat/comment frames are emitted; `id:*` on every frame is the client id.
- Successful SSE connections are not written to request logs (middleware sets `__skipSuccessActivityLogger`).

Example with curl:

```bash
curl -N http://127.0.0.1:8090/api/realtime
# id:<clientId>
# event:PB_CONNECT
# data:{"clientId":"<clientId>"}
```

### `POST /api/realtime`

Body is a JSON object (also accepted via multipart `@jsonPayload` because the standard request body parser is used):

```json
{
  "clientId": "<id from PB_CONNECT>",
  "subscriptions": ["posts/*", "posts/<recordId>", "authors/*?options={\"query\":{\"filter\":\"verified = true\"}}"]
}
```

- Malformed/invalid JSON or non-object body, non-string `clientId`, non-array `subscriptions`, or non-string elements return `400` with the default message `"Something went wrong while processing your request."` and empty `data`.
- Validation errors return `400` `"Something went wrong while processing your request."` with field errors:
  - `clientId` required (`validation_required`, "Cannot be blank."); max 255 chars (`validation_length_out_of_range`, min 1 max 255).
  - `subscriptions` max 1000 entries (`validation_length_too_long`, "The length must be no more than 1000."); each string max 2500 chars (error keyed by index under `subscriptions`).
- Unknown/missing client id returns `404 "Missing or invalid client id."`.
- Auth binding: if the client already has a non-nil auth record, the POST's auth record (loaded from the `Authorization` header by the global auth middleware) must be the same record id and collection id; otherwise `403 "The current and the previous request authorization don't match."`. A guest client can be upgraded to an authenticated client by POSTing with an auth token; an authenticated client cannot be downgraded by a guest request.
- Fires `onRealtimeSubscribeRequest` with the client and new subscriptions. In the finalizer the client's auth is set to the request auth record and subscriptions are **replaced** (not merged) by the submitted list; empty/omitted `subscriptions` clears them.
- Returns `204` with an empty body.

```js
import PocketBase from 'pocketbase';
const pb = new PocketBase('http://127.0.0.1:8090');
await pb.collection('posts').subscribe('*', (e) => {
  console.log(e.action, e.record);
});
```

## Subscriptions and topics

A subscription string is a topic optionally followed by `?options=<JSON>`.

Supported topic forms (comparing both collection name and collection id):

| Topic | Rule used | Notes |
|---|---|---|
| `<collection>/<recordId>` or `<collectionId>/<recordId>` | `viewRule` | Only events for that exact record id. |
| `<collection>/*` or `<collectionId>/*` | `listRule` | All records of that collection. |
| `<collection>` or `<collectionId>` | `listRule` | Deprecated collection-wide form. |

Any other topic never matches record broadcasts (it remains stored and can be used by custom features/hooks, for example `@oauth2`). The rule is evaluated against the changed record with `recordMatchesRule` (and `canAccessRecord`-style checks); an unset (`null`) rule denies non-superusers, an empty string rule allows everyone.

### Subscription options

`?options=<JSON>` is parsed by `parseRealtimeSubscriptionOptions`:

- The first `options` query parameter is JSON-decoded; invalid JSON/non-object JSON is ignored (empty options).
- `options.query` (JSON object): converted to string values (strings as-is; integers; floats compact/without `.0` if integral; booleans `"true"`/`"false"`; null -> `""`; arrays/objects -> `""`).
- `options.headers` (JSON object): values stringified like query; header keys are converted to snake_case (`X-Token` -> `x_token`).

The subscription options are exposed to `@request.*` in rule/filter evaluation as the request query/headers (with `httpMethod = "GET"`, `context = "realtime"`, empty body, `auth = client.auth`).

For each matching subscription during a broadcast, Coronet applies:

| Option | Behavior |
|---|---|
| `filter` | Evaluated against the record with the subscription request info; non-matching records are skipped. If a non-superuser's `filter` or `sort` contains `@collection.` or `@request.`, the subscription is skipped (superuser-only rule fields). |
| `fields` | The serialized record JSON is passed through the field picker (`pickFields`); invalid picker expressions are ignored and the full record is sent. |
| `expand` | Comma-separated relation paths expanded with the realtime expander: max depth 6, relation fields only; hidden relation fields are skipped for non-superusers; related records must satisfy their collection's `viewRule` unless the subscriber is a superuser. Nested `expand` is attached only when non-empty. |
| `sort` | Parsed only for the superuser-only field check; it does not reorder anything (each event contains one record). |

## Broadcasting

`bindRealtimeApi` registers record/collection hooks (once per app, guarded by `app.store["__coronetRealtimeEventsBound"]`):

| Hook | Priority | Action |
|---|---|---|
| `onRecordAfterCreateSuccess` | -99 | `broadcastRecord(app, "create", record)` |
| `onRecordAfterUpdateSuccess` | -99 | Updates auth state of realtime clients for auth records, then `broadcastRecord(app, "update", record)` |
| `onRecordDelete` | 99 | Evaluates matching subscriptions while the row still exists and stores the `"delete"` messages in each client context (`delete/<collectionName>/<recordId>`). This lets non-empty `viewRule`/`listRule` and subscription filters query the record successfully. |
| `onRecordAfterDeleteSuccess` | -99 | Unsets auth of clients bound to an auth record, then sends and clears the cached `"delete"` messages. |
| `onRecordAfterDeleteError` | -99 | Clears cached `"delete"` messages without sending (also used when the transaction rolls back). |
| `onCollectionUpdate` | -99 | If an auth collection's `authToken` secret changed (old value read from `_collections` in DB), unsets auth for all clients of that collection. |
| `onCollectionAfterDeleteSuccess` | -99 | If an auth collection was deleted, unsets auth for all clients of that collection. |

Because record after-success hooks run when the outermost transaction commits, rolled-back transactions (for example a failed `/api/batch`) do not broadcast. Broadcast errors are swallowed and never fail the record operation.

For each registered, non-closed client (clients iterated by sorted id, subscriptions by sorted string):

1. Match the topic against the record's collection and record id; resolve the rule (see table above).
2. Skip if the rule is not satisfied for `client.auth`.
3. Build `RequestInfo` from subscription options and client auth; apply `filter` if present.
4. Make a copy of the record containing only the collection's declared fields (`newRecord`-style copy; custom data and existing expand are dropped).
5. Fire `onRecordEnrich` with that record and request info. In the default finalizer it applies `expand` from options and, for auth collections, sets `ignoreEmailVisibility = true` when the client auth is the same record or when the record matches `manageRule`; hooks may modify the record.
6. Serialize with `recordToJson(record, showHidden)` where `showHidden` is true only for superuser client auth. Password/tokenKey are always excluded; hidden fields and email visibility follow record serialization rules.
7. Apply `fields` option if present.
8. Queue a message with name = the **exact subscription string** (including a `?options=...` suffix if present) and data = `{"record": {...}, "action": "create"|"update"|"delete"}`. For deletes the messages are computed before the row is deleted and queued after the delete transaction commits.

`queueRealtimeMessage` triggers `onRealtimeMessageSend`, whose finalizer appends the SSE frame to the client queue and updates `lastActive`. Hooks can rewrite `ev.name`/`ev.data`, skip delivery by not calling `e.next()`, or raise; a raised error makes `queueRealtimeMessage` return `false` and drops that delivery without affecting other clients or the record save.

## Auth state maintenance

- On an auth record update: each client whose `auth` is that record (same id and collection id) gets the updated record as `client.auth` unless the record's `tokenKey` changed, in which case `client.auth` is cleared. (So verified/email updates refresh the client auth model, while password/email/token rotations log realtime clients out.)
- On an auth record delete: clients authenticated as that record are cleared (`collection` matched by name or id).
- On an auth collection update with an `authToken` secret change or auth collection deletion: all clients authenticated against that collection are cleared.
- Clients with `auth = nil` are unaffected by these hooks.

## See also

- [Authentication](authentication.md) — OAuth2 redirect and `@oauth2` subscription
- [Collections](collections.md)
- [Records](records.md)
- [API rules](api-rules.md)
- [HTTP API: Realtime](../api/realtime.md)
- [Hooks reference](../library/hooks.md)
- [Settings](settings.md) — `trustedProxy` affects `realIp`
