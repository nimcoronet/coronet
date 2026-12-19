# Coronet HTTP API layer — Phase 3 module contracts

Goal: byte-for-byte behavioural compatibility with the PocketBase REST API as described
in `docs/pocketbase-ref/01,02,03,05` (routes, params, JSON shapes, status codes, error
messages). Reference server for comparison: `tmp/pocketbase-ref serve --http 127.0.0.1:8091`.

Infrastructure already present (read before writing handlers):

* `src/coronet/apis/server.nim` — `dispatch`, `testRequest(app, method, url, body, headers)`
  (in-process requests; use it in tests), `listenAndServe`, error conversion:
  `ApiError` → `{"data":{},"message":"...","status":N}`; `ValidationError` → 400.
* `src/coronet/core/request.nim` — `e.json(status, node)`, `e.str`, `e.noContent`,
  `e.redirect`, `e.stream`, `e.pathParam`, `e.queryParam`, `e.header`, `e.body` (parsed
  JSON/multipart/urlencoded JObject), `e.files`, `e.filesFor(field)`, `e.requestInfo`,
  `e.bearerToken`, `e.isSuperuserAuth`.
* Router: `app.router.group("/api").get("/path/{param}", handler)`;
  middlewares `Middleware[RequestEvent](id:, priority:, fn:)` and `e.next()`.
* Hooks: `app.onRecordViewRequest.trigger(event, final)`; request events from types.nim.

Handler pattern (mirror of Go `apis/*.go`):

```nim
proc recordView(e: RequestEvent) =
  let c = e.app.findCollection(e.pathParam("collection"))
  if c.isNil: raise notFoundError("Missing collection context.")
  ...
  let ev = RecordRequestEvent(app: e.app, request: e.request, response: e.response, auth: e.auth,
                              collection: c, record: rec)
  e.app.onRecordViewRequest.trigger(ev, proc (ev: RecordRequestEvent) =
    ev.json(200, ...))
```
(Copy the base RequestEvent fields into the derived event with a helper
`proc inherit*[T: RequestEvent](e: RequestEvent, ev: T): T` in apis/helpers.nim that copies
app/request/response/auth/bodyData/bodyFiles/store and the parsed flag.)

## Modules

| Module | Routes / content | Ref |
|---|---|---|
| `apis/helpers.nim` | `inherit`, `enrichRecords(e, records, expand)` (expand + email visibility + onRecordEnrich + `fields` picker), `recordsResponse`, `requireCollection`, `checkRateLimitLabel`, `realIp` | 01 §2, §9 |
| `apis/middlewares.nim` | `loadAuthToken` (priority -1020, Authorization header -> `findRecordByToken(auth)` -> `e.auth`), `cors` (default `*`, preflight OPTIONS 204), `bodyLimit(bytes)` (413 `"Request entity too large"`), `rateLimit` (settings.rateLimits rules, labels like `*:auth`, `/api/`, audience @guest/@auth), `activityLogger` (logs every request to `_logs` with data {type:"request", method, url, status, execTime, auth, authId, userIP, remoteIP, referer, userAgent} following settings.logs), `requireSuperuserAuth()`, `requireAuth(collections: varargs[string])`, `requireGuestOnly()`, `requireSuperuserOrOwnerAuth(param)`, `requireSameCollectionContextAuth(param)` with PB messages | 05 middlewares, 06 router |
| `core/expand.nim` | `expandRecords(app, records, expands: seq[string], fetchFn)` — direct + back-relations (`coll_via_field`), nested dot paths, max depth 6, rule-checked fetch for API | 01 §11 |
| `apis/records_crud.nim` | GET/POST `/api/collections/{collection}/records`, GET/PATCH/DELETE `/api/collections/{collection}/records/{id}` | 01 |
| `apis/records_auth.nim` | `/api/collections/{collection}/auth-methods`, `auth-refresh`, `auth-with-password`, `auth-with-otp`, `request-otp`, `request-password-reset`, `confirm-password-reset`, `request-verification`, `confirm-verification`, `request-email-change`, `confirm-email-change`, `impersonate/{id}`, `auth-with-oauth2`, `/api/oauth2-redirect` (GET+POST) + MFA flow + auth origins/alerts | 02 |
| `apis/collections.nim` | `/api/collections` CRUD, `/truncate`, `/import`, `/meta/scaffolds`, `/meta/oauth2-providers` | 03 |
| `apis/realtime.nim` | GET/POST `/api/realtime`, broker, record change broadcasting via record after-success hooks, per-client rule checks | 05 realtime |
| `apis/files.nim` | GET `/api/files/{collection}/{recordId}/{filename}` (+thumb, download, token), POST `/api/files/token` | 05 files |
| `apis/settings.nim` | GET/PATCH `/api/settings`, POST `/api/settings/test/s3`, `/test/email`, `/apple/generate-client-secret` (ES256 in pure Nim via `tools/ecdsa`) | 05 |
| `apis/logs.nim` | GET `/api/logs`, `/api/logs/stats`, `/api/logs/{id}` | 05 |
| `apis/health.nim` | GET/HEAD `/api/health` | 05 |
| `apis/sql.nim` | POST `/api/sql` (superuser SQL console) | 05 |
| `apis/backups.nim` | `/api/backups` list/create/upload/download/restore/delete | 05 |
| `apis/crons.nim` | GET `/api/crons`, POST `/api/crons/{id}` | 05 |
| `apis/batch.nim` | POST `/api/batch` | 05 |
| `apis/admin_ui.nim` | GET `/_/{path...}` serves embedded `src/coronet/ui_dist/` (index.html fallback), installer redirect when no superuser exists | 05 installer |
| `apis/base.nim` | `registerApiRoutes(app)`: binds global middlewares + all route groups; `serve(app, address)` | 05 route table |
| `core/mails.nim` | template rendering ({APP_NAME}, {APP_URL}, {TOKEN}, {RECORD:*}, {OTP} ...), `sendRecordVerification/PasswordReset/EmailChange/OTP/AuthAlert`, mailer hooks, background SMTP sending | 02 templates, 06 mailer |

Tests: `tests/test_api_<area>.nim` using `newApp(AppConfig(dataDir: "tmp/test_<area>"))`,
`bootstrap`, `registerApiRoutes`, and `testRequest`. Port the important scenarios from
`tmp/pocketbase/apis/*_test.go` (status codes + key JSON fields).
