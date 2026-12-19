# Anonymous auth

Source: `src/coronet/apis/records_anonymous.nim`, `src/coronet/core/types.nim` (`App.anonymousAuth`), `src/coronet/cli.nim`, `src/coronet/apis/records_auth.nim` (shared auth response pipeline)

**This is a Coronet extension — it does not exist in PocketBase.** The endpoints are
additive: every standard PocketBase endpoint behaves exactly as before, and the official
JS/Dart SDKs work unchanged against a Coronet server with or without this feature. Nothing
is stored in the collection JSON (that is PocketBase's format, which the SDKs, the admin UI
and PocketBase imports read), so enabling it never breaks imports or SDK collection
schemas.

Anonymous auth lets an app hand a client a **full auth record with a single call**: the
client posts to one endpoint, receives a normal `{token, record}` auth response (identical
in shape to `auth-with-password`), uses the app as an authenticated user, and can later
**upgrade the same record** to a real email/password account, keeping its `id` and data.

In PocketBase terms a "guest" is an *unauthenticated* request (rate-limit audience
`@guest`). That is why this feature is called **anonymous**, not "guest": an anonymous
user is authenticated (`@auth` audience) — with a record that has no credentials.

## Enabling

Opt-in per **auth collection**. The config lives on the `App` object
(`app.anonymousAuth`, keyed by collection name or id → retention days), never in the
collection JSON or settings.

**Library:**

```nim
import coronet   # also exports coronet/apis/records_anonymous

let app = newApp(AppConfig(dataDir: "data"))
app.enableAnonymousAuth("users")                # retentionDays = 30 (default)
app.enableAnonymousAuth("guests", retentionDays = 7)
app.enableAnonymousAuth("staging", retentionDays = 0)  # 0 = no cleanup
app.serve()   # or bootstrap() + your own server
```

`enableAnonymousAuth` can be called before or after `app.bootstrap()`/`serve()`; when the
app is already bootstrapped the setup runs immediately.

**CLI:**

```bash
coronet serve --anonymousAuth=users                  # default 30 days retention
coronet serve --anonymousAuth=users:7,guests:0      # per-entry :days, 0 disables cleanup
```

See [Command line](../getting-started/cli.md).

### What the setup does on bootstrap

For every enabled collection (validated after migrations, so the collection must already
exist — startup **fails with a clear error** otherwise):

- The collection must exist, be an `auth` collection, and **not** be a system collection
  (`_superusers` is refused; enabling anonymous auth there would let anyone create a
  superuser). Errors: `anonymous auth: collection "X" does not exist` / `... is not an
  auth collection` / `... is not allowed on the system collection "X"`.
- MFA must be disabled on it: with MFA enabled the auth response would answer
  `401 {"mfaId": ...}` and an anonymous user could never finish the challenge.
  Error: `anonymous auth cannot be enabled on collection "X" because MFA is enabled ...`.
- A regular (non-system) `bool` field named **`anonymous`** is added and the collection
  saved when missing (logged at info level). If a non-bool `anonymous` field already
  exists, startup fails.
- If the `email` field is `required` it is set to not required and the collection saved
  (logged at warn level), because anonymous records have no email. The unique email index
  is partial (`WHERE email != ''`), so any number of anonymous records can share the
  empty email — this is verified at setup; a full (non-partial) unique email index is a
  startup error.
- With retention days > 0 an `updated` field must exist on the collection (the default
  `users` and admin-UI-scaffolded collections have it).

When `retentionDays = 0` the cleanup cron skips that collection, but everything else works.

## Endpoints

Both routes exist on every auth collection; collections without the feature enabled
answer like a disabled auth method (see errors below).

| Method | Path | Auth | Rate-limit tags |
|---|---|---|---|
| `POST` | `/api/collections/{collection}/auth-anonymous` | none | `authAnonymous`, `auth` |
| `POST` | `/api/collections/{collection}/upgrade-anonymous` | valid auth token from the same collection | `upgradeAnonymous` |

### `POST /api/collections/{collection}/auth-anonymous`

No body required. Creates a record in the collection with:

- `anonymous = true`,
- an empty email and `verified = false`,
- a random 30-character password that is never communicated to the client,

saved through the normal `saveRecord` path, so all record hooks (`onRecordCreate`, ...)
run. The response is the standard auth response — byte-for-byte the same structure as
`auth-with-password` (same keys at every level, built by the same `recordAuthResponse`
pipeline) — with `authMethod = "anonymous"`:

```bash
curl -s -X POST http://127.0.0.1:8090/api/collections/users/auth-anonymous
```

```json
{
  "token": "eyJhbGciOiJIUzI1NiJ9...",
  "record": {
    "id": "rfli0ebei15o07i",
    "email": "",
    "emailVisibility": false,
    "verified": false,
    "name": "",
    "avatar": "",
    "created": "2026-12-19 08:53:57.322Z",
    "updated": "2026-12-19 08:53:57.322Z",
    "anonymous": true
  }
}
```

Notes:

- The collection's `authRule` applies like for any other auth method (the default `""`
  allows every record; a restrictive rule also filters anonymous records).
- The new-device login alert runs but never sends mail: anonymous records have an empty
  email (the alert is skipped for empty addresses), so enabling this feature never
  triggers mails by itself.
- `mfaId`/MFA is never answered because MFA-enabled collections are refused at startup.

### `POST /api/collections/{collection}/upgrade-anonymous`

Requires `Authorization` of an auth record **of the same collection** whose `anonymous`
is `true` (`requireSameCollectionContextAuth` — the same middleware as
`auth-refresh`/`request-email-change`), so:

- no/invalid token → `401 "The request requires valid record authorization token."`;
- token from another collection (including superusers) → `403 "The request requires auth
  record from <name> collection."`;
- a superuser token is additionally refused by the handler;
- a non-anonymous record of the collection → `403 "Only anonymous records can be upgraded."`.

Body (validated like PocketBase's record create form for those fields — **no
`oldPassword` is ever asked for**, the anonymous user does not know their random
password):

| Field | Validation |
|---|---|
| `email` | required, valid format, the field's domain options, unique in the collection → `validation_required` / `validation_is_email` / `validation_not_unique` ("Value must be unique") |
| `password` | required, min/max from the collection's password field options → `validation_required` / `validation_min_text_constraint` / `validation_max_text_constraint` (a `pattern` on the password field is enforced through the normal save) |
| `passwordConfirm` | required, must match → `validation_required` / `validation_values_mismatch` ("Values don't match.") |

On success the handler sets `email`, `password` and `anonymous = false` (leaves `verified`
as it was — `false` for records created by this feature) and saves through `saveRecord`.
Because the password and email changed, `saveRecord` **rotates the record's `tokenKey`**,
so the old anonymous token stops working everywhere. The response is the standard auth
response with `authMethod = "password"` and a **fresh token**:

```bash
curl -s -X POST http://127.0.0.1:8090/api/collections/users/upgrade-anonymous \
  -H "Authorization: Bearer $ANON_TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"email":"me@example.com","password":"secret123","passwordConfirm":"secret123"}'
```

The record keeps its `id` and all its data (files, relations, custom fields). The client
should then call the standard
`POST /api/collections/{collection}/request-verification` to verify the email (see
[Authentication](authentication.md#email-verification-password-reset-and-email-change)).

## Errors

| Situation | Status | Message |
|---|---|---|
| Missing collection (both routes) | 404 | `"Missing or invalid collection context."` |
| Not enabled on an auth collection | 403 | `"The collection is not configured to allow anonymous authentication."` — the same style PocketBase uses for disabled password/OTP/OAuth2 auth |
| Wrong upgrade auth context | 401 / 403 | see above |
| Body validation failure | 400 | `"An error occurred while validating the submitted data."` with per-field `data` |

## Keeping the session alive (token refresh)

An anonymous user has no credentials: their identity exists only as long as their auth
token is valid. **An anonymous session ends when its token expires.** Clients must refresh
before that happens — typically at app start and periodically after.

- The token duration is the collection's `authOptions.authToken.duration` (default
  432000 s = 5 days). Consider a shorter duration for anonymous-heavy collections.
- `POST /api/collections/{collection}/auth-refresh` with the anonymous token returns a
  fresh token (standard endpoint, no change).
- **`auth-refresh` counts as activity**: when the record's `updated` is older than 24
  hours, the refresh bumps it through `saveRecord` (record hooks run; the email/password
  are unchanged so the `tokenKey` is **not** rotated — refreshing keeps every issued
  token valid). This is what the retention cleanup below measures.

If the token expired before the user upgraded, the record is unrecoverable from the
client's perspective — it will be removed by the cleanup job (below), or a superuser can
still find it by `anonymous = true` and act on it.

## Retention cleanup

The hourly cron job **`__coronetAnonymousCleanup__**` (`0 * * * *`, registered like the
MFA/OTP cleanup jobs and visible in the [Crons API](../api/crons.md)) deletes, for every
enabled collection with `retentionDays > 0`, records with `anonymous = true` whose
`updated` is older than the retention days — at most **500 per run per collection**
(they accumulate and are eventually all removed). Deletion goes through `deleteRecord`,
so cascades, file cleanup and record hooks run; a summary is logged at info level.

`retentionDays = 0` disables cleanup for that collection (the job skips it entirely).

## Rules

`anonymous` is a normal bool field, so it works everywhere fields work — filters,
`?sort=`, and API rules via `@request.auth.`:

```
// deny anonymous users in a rule:
@request.auth.anonymous = false

// only anonymous users may see this collection:
@request.auth.anonymous = true
```

Like every list/create/update rule, an unsatisfied rule *filters* (rows hidden / change
refused) rather than answering 403 — see [API rules](api-rules.md).

**Clients can never set `anonymous` themselves.** Create/update requests on enabled
collections whose body contains `anonymous` are answered with:

```json
{
  "status": 400,
  "message": "An error occurred while validating the submitted data.",
  "data": {
    "anonymous": {"code": "validation_forbidden", "message": "The \"anonymous\" field cannot be set."}
  }
}
```

unless the request is authenticated as a **superuser** (superusers may set it, e.g. to
manually flag or unflag records).

## Rate limits

Both routes bind the collection rate-limit middleware (see
[Settings](settings.md#ratelimits)); the labels accepted in
`settings.rateLimits.rules` are `users:authAnonymous` / `*:authAnonymous` (plus the
shared `auth` tag) and `users:upgradeAnonymous` / `*:upgradeAnonymous`:

```json
{"label": "users:authAnonymous", "audience": "", "duration": 60, "maxRequests": 10}
```

Rate limits are disabled by default. Anonymous creation should be limited per IP in
production — it is the cheapest way to flood a database with records.

## Client integration

**Plain HTTP works from any client** (Kotlin with OkHttp, Swift, Python, shell, ...):
`POST` to `/api/collections/{collection}/auth-anonymous`, keep the `token`, send it as
`Authorization: Bearer <token>` (exactly like a password login), refresh it regularly,
and POST the three upgrade fields when the user provides credentials. Nothing else is
required — the response is ordinary JSON.

**JS SDK** (`pocketbase` npm package) — the SDK has no dedicated method for a custom
endpoint, so use `send` and save the result into the auth store (the same mechanism the
SDK's own auth methods use):

```js
import PocketBase from 'pocketbase';
const pb = new PocketBase('http://127.0.0.1:8090');

// anonymous sign-in
const res = await pb.send('/api/collections/users/auth-anonymous', { method: 'POST' });
pb.authStore.save(res.token, res.record);

// ... use pb as an authenticated client; refresh at app start:
await pb.collection('users').authRefresh();

// upgrade when the user provides credentials:
const up = await pb.send('/api/collections/users/upgrade-anonymous', {
  method: 'POST',
  body: { email, password, passwordConfirm: password },
});
pb.authStore.save(up.token, up.record);
```

After the upgrade the SDK behaves exactly as after `authWithPassword` (same store, same
record shape — the extra `anonymous` field is carried like any custom field).

**Dart SDK** (`pocketbase` pub package) — same pattern with `send` + `authStore.save`:

```dart
final pb = PocketBase('http://127.0.0.1:8090');

// anonymous sign-in
final res = await pb.send('/api/collections/users/auth-anonymous', method: 'POST');
pb.authStore.save(res['token'] as String, RecordModel.fromJson(res['record'] as Map<String, dynamic>));

// upgrade
final up = await pb.send('/api/collections/users/upgrade-anonymous', method: 'POST', body: {
  'email': email, 'password': password, 'passwordConfirm': password,
});
pb.authStore.save(up['token'] as String, RecordModel.fromJson(up['record'] as Map<String, dynamic>));
```

(Adapt the JSON casts to your SDK version's `send` return type.)

## See also

- [Authentication](authentication.md)
- [HTTP API: Record auth](../api/auth.md)
- [API rules](api-rules.md)
- [Command line](../getting-started/cli.md)
- [App lifecycle](../library/app-lifecycle.md) (`enableAnonymousAuth`)
- [Cron jobs](crons.md)
