# Calling Coronet / PocketBase from Kotlin (no SDK)

!!! tip "Prefer the Coronet Kotlin SDK"
    For Kotlin/JVM and Android apps, use the **[Coronet Kotlin SDK](https://github.com/nimcoronet/kotlin-sdk)** (`com.github.nimcoronet:kotlin-sdk` on
    JitPack; docs: [https://nimcoronet.github.io/kotlin-sdk/](https://nimcoronet.github.io/kotlin-sdk/)). It covers records, auth (including anonymous auth), realtime, files, batch and
    the admin APIs, and is tested against both Coronet and PocketBase. This page describes calling the REST API
    directly without any library.

There is no official PocketBase Kotlin SDK, but the REST API is plain JSON over HTTP, so a Kotlin or Android app can call Coronet (or PocketBase) directly with the JDK's `java.net.http.HttpClient` and a small JSON parser (or any JSON library your app already uses). No special client library is required: the same requests work against both servers.

A complete, dependency-free working reference is [`tests/kotlin/CoronetSmoke.kt`](https://github.com/nimcoronet/coronet/blob/main/tests/kotlin/CoronetSmoke.kt). It uses only `java.net.http.HttpClient` plus a tiny hand-written JSON parser/serializer, and exercises superuser auth, collection/user/record CRUD, filters and pagination, multipart file uploads, protected file tokens, realtime SSE, batch requests and (on Coronet) anonymous auth. Run it with `tests/kotlin/run.sh` (it builds Coronet and starts both servers on free ports); see [Testing](../internals/testing.md#kotlin-client-smoke-test).

## Base URL and JSON

Every endpoint lives under `/api`. Send `Content-Type: application/json` for JSON bodies and parse responses with your JSON library (`kotlinx.serialization`, Moshi, Gson, ...) or a minimal parser like the one in the smoke test. Errors use the standard envelope `{"status": 400, "message": "...", "data": {...}}`; check the HTTP status and surface `message` / `data` to the user.

## Authentication and the `Authorization` header

Superusers log in against the `_superusers` collection, regular app users against an auth collection such as `users`:

```kotlin
// POST /api/collections/users/auth-with-password
// body: {"identity":"user@example.com","password":"secret123"}
// 200 -> {"token":"eyJ...","record":{...}}
```

Send the token on every authenticated request in the `Authorization` header. Both `Bearer <token>` and the raw `<token>` are accepted:

```http
Authorization: Bearer eyJhbGciOiJIUzI1NiIs...
```

```kotlin
val request = HttpRequest.newBuilder(URI.create("$baseUrl/api/collections/posts/records"))
    .header("Authorization", "Bearer $token")
    .header("Accept", "application/json")
    .GET()
    .build()
```

Superuser requests use the same header; the token from `/api/collections/_superusers/auth-with-password` is valid for the collections, settings, logs and other admin APIs.

## Token storage and refresh

Store the auth record and token in app-private storage. On Android, prefer `EncryptedSharedPreferences` (AndroidX Security) or DataStore backed by the Android Keystore rather than plain `SharedPreferences`; never hardcode credentials in the APK or log tokens. Restore the session at app start and call `auth-refresh` before/while the token is near expiry:

```http
POST /api/collections/users/auth-refresh
Authorization: Bearer <old token>
```

A successful refresh returns a new `{"token": ..., "record": ...}`. Replace the stored token; `auth-refresh` also works for anonymous sessions (see below). Note that changing a user's password/email or upgrading an anonymous account rotates the record's `tokenKey`, so all older tokens for that record are rejected with `401` — save the new token returned by the call.

## Records, filters, sort, expand, fields and pagination

```http
GET /api/collections/posts/records
    ?page=1&perPage=20
    &filter=published = true && created >= "2026-01-01 00:00:00.000Z"
    &sort=-created
    &expand=author
    &fields=id,title,created,expand.author.name
```

URL-encode query values (spaces, quotes, `&`). CRUD uses `POST /api/collections/{collection}/records`, `GET .../records/{id}`, `PATCH .../records/{id}` and `DELETE .../records/{id}` (returns `204` with an empty body). See [Records API](../api/records.md) for field modifiers and rules.

## File upload and protected files

Upload files with `multipart/form-data`: one part per field (plain fields as text parts, file fields with `filename` and `Content-Type`), in a `POST`/`PATCH` to `/api/collections/{collection}/records[/{id}]`. The response record contains the stored filename:

```kotlin
val body = buildMultipart(
    textPart("title", "Hello"),
    Part("doc", bytes, filename = "hello.txt", contentType = "text/plain"),
)
val req = HttpRequest.newBuilder(URI.create("$baseUrl/api/collections/posts/records"))
    .header("Authorization", "Bearer $token")
    .header("Content-Type", "multipart/form-data; boundary=$boundary")
    .POST(HttpRequest.BodyPublishers.ofByteArray(body))
    .build()
```

Download with `GET /api/files/{collection}/{recordId}/{filename}`. For a file field marked `protected: true`, also obtain a short-lived file token (any authenticated user):

```http
POST /api/files/token
Authorization: Bearer <token>
```

and append it as `?token=<fileToken>` to the download URL; without a valid token the download is masked as `404`. See [Files API](../api/files.md).

## Realtime (SSE)

Open a streaming `GET /api/realtime` with `Accept: text/event-stream`. The server immediately sends a `PB_CONNECT` SSE frame whose `data` JSON contains the `clientId`:

```text
id:<clientId>
event:PB_CONNECT
data:{"clientId":"<clientId>"}
```

Then `POST /api/realtime` with the `clientId` and the subscription topics (and your `Authorization` header if the subscription needs auth):

```json
{"clientId":"<clientId>","subscriptions":["posts/*"]}
```

Read frames from the response `InputStream` on a background thread/Flow. A record create/update/delete produces a frame whose `event` is the raw subscription string and whose `data` is `{"record": {...}, "action": "create"|"update"|"delete"}`. Close the stream to disconnect. On Android use a foreground service or lifecycle-aware coroutine so the connection is closed when the UI goes away. See [Realtime API](../api/realtime.md).

## Batch requests

Batch creates/updates/deletes in one transaction through `POST /api/batch`. Enable it first with a superuser `PATCH /api/settings` setting `{"batch":{"enabled":true}}` (disabled by default), then send:

```json
{
  "requests": [
    {"method": "POST", "url": "/api/collections/posts/records", "body": {"title": "one"}},
    {"method": "PATCH", "url": "/api/collections/posts/records/<id>", "body": {"title": "two"}}
  ]
}
```

The response is a JSON array of `{"status": N, "body": ...}` entries; any failed sub-request rolls back the whole batch with `400 Batch transaction failed.`. See [Batch API](../api/batch.md).

## Anonymous auth (Coronet extension)

Coronet adds anonymous sign-in/upgrade endpoints that PocketBase does not have. When the server is started with `--anonymousAuth=users` (or enabled via the library), a client can obtain a full auth record without credentials:

```http
POST /api/collections/users/auth-anonymous
```

The response has the same `{token, record}` shape as password auth, with `record.anonymous = true`. Use the token like any other auth token and refresh it with `auth-refresh`. When the user is ready to create an account, upgrade the same record (keeping its `id` and data):

```http
POST /api/collections/users/upgrade-anonymous
Authorization: Bearer <anonymous token>
Content-Type: application/json

{"email":"user@example.com","password":"secret123","passwordConfirm":"secret123"}
```

The response contains a fresh token and record with `anonymous = false`; the old anonymous token is rejected (the record's `tokenKey` rotated), and normal `auth-with-password` login works from then on. See [Anonymous auth](../concepts/anonymous-auth.md) for server setup, retention cleanup and rules.

## See also

- [CoronetSmoke.kt](https://github.com/nimcoronet/coronet/blob/main/tests/kotlin/CoronetSmoke.kt) — working direct-HTTP Kotlin client
- [Authentication](../concepts/authentication.md)
- [Record auth API](../api/auth.md)
- [Realtime](../concepts/realtime.md)
- [Files and thumbnails](../concepts/files-and-thumbnails.md)
- [Anonymous auth](../concepts/anonymous-auth.md)
- [Testing](../internals/testing.md)
