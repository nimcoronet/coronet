# 05 — PocketBase Non-Record / Non-Collection REST APIs

Reference implementation target: PocketBase Go source under `tmp/pocketbase` (latest checked in this repo),
with query builder `tmp/dbx`.

Conventions used below:
- `source:line` paths are relative to the repo root (`tmp/pocketbase/...`).
- "Default message" refers to the defaults produced by `router.New*Error` (see §2.1).
- Exact JSON key order is not part of the contract unless explicitly shown. Tests match substrings.
- Where something could not be confirmed from source/tests it is marked **UNVERIFIED**.

---

## 1. Router, route registration, and middleware pipeline

### 1.1 Default router construction

`apis.NewRouter(app)` creates a `router.NewRouter[*core.RequestEvent]` and binds the global middlewares
in this order (`tmp/pocketbase/apis/base.go:18-58`):

```go
pbRouter.Bind(activityLogger())
pbRouter.Bind(panicRecover())
pbRouter.Bind(rateLimit())
pbRouter.Bind(loadAuthToken())
pbRouter.Bind(rejectUnknownToken())
pbRouter.Bind(superuserIPsWhitelist())
pbRouter.Bind(securityHeaders())
pbRouter.Bind(BodyLimit(DefaultMaxBodySize))
```

`hook.Hook.Trigger` sorts handlers by `Priority` ascending (stable for equal priorities)
(`tmp/pocketbase/tools/hook/hook.go:94-103`), so the effective execution order is:

| Order | Middleware | Id | Priority | Source |
|---|---|---|---|---|
| 1 | `wwwRedirect` (only `Serve`, if implicit `www.` hosts exist) | `pbWWWRedirect` | `-99999` | `apis/middlewares.go:30-33,246-269`; `apis/serve.go:109-132` |
| 2 | `CORS(...)` (only `Serve`, bound after `NewRouter`) | `pbCors` | `-1041` (`ActivityLogger - 1`) | `apis/serve.go:77-80`; `apis/middlewares_cors.go:26-29` |
| 3 | `activityLogger` | `pbActivityLogger` | `-1040` | `apis/middlewares.go:34-37,369-383` |
| 4 | `panicRecover` | `pbPanicRecover` | `-1030` | `apis/middlewares.go:38-40,272-302` |
| 5 | `loadAuthToken` | `pbLoadAuthToken` | `-1020` | `apis/middlewares.go:41-43,198-223` |
| 6 | `superuserIPsWhitelist` | `pbSuperuserIPsWhitelist` | `-1015` (`LoadAuthToken + 5`) | `apis/middlewares.go:44-46,329-345` |
| 7 | `securityHeaders` | `pbSecurityHeaders` | `-1010` | `apis/middlewares.go:47-49,307-323` |
| 8 | `rateLimit` | `pbRateLimit` | `-1000` | `apis/middlewares_rate_limit.go:14-17,28-51` |
| 9 | `BodyLimit(DefaultMaxBodySize)` | `pbBodyLimit` | `-990` (`RateLimit + 10`) | `apis/base.go:37`; `apis/middlewares_body_limit.go:14-19,27-40` |
| 10 | group/route middlewares (anonymous/priority `0`) | varies | `0` | router |
| 11 | `rejectUnknownToken` | `pbRejectUnknownToken` | `9999` | `apis/middlewares.go:50-52,225-240` |
| 12 | route handler (`v.Action`) | — | appended after middlewares | `tools/router/router.go:108-155` |

Important consequences:
- Route/group middlewares with the same `Id` as a parent middleware **replace** the earlier one when bound into the
  same hook chain (`hook.Hook.Bind` replaces by Id: `tmp/pocketbase/tools/hook/hook.go:62-99`). This is how
  `POST /api/backups/upload` with `BodyLimit(0)` disables the global 32MB limit, while
  `POST /api/batch` calls `.Unbind(DefaultBodyLimitMiddlewareId)` and applies its own limit inline.
- `GET` route patterns also match `HEAD` in Go's `http.ServeMux` (tests rely on this, e.g.
  `apis/health_test.go:16`, `apis/file_test.go:527-535`).
- `BuildMux` registers a catch-all `"/"` route returning a 404 `ApiError` (through the global middleware chain) if
  no root route exists (`tools/router/router.go:76-86`).
- All routes have a global request body limit of 32 MiB (see §4.2), applied after rate limiting.

### 1.2 Complete route table (all routes registered by `NewRouter` + `Serve`)

All `/api` routes are under the `apiGroup := pbRouter.Group("/api")` (`apis/base.go:40-52`).
"Global" below means the pipeline in §1.1; explicit route/group middlewares are additive (sorted by priority, then
registration order). Auth middleware descriptions: `RequireAuth` = any auth-collection record token; `RequireSuperuserAuth`
= `_superusers` token; `RequireSameCollectionContextAuth` = auth record collection must match path `{collection}`.

| Method | Path | Group / route middlewares (beyond global) | Handler / source |
|---|---|---|---|
| GET | `/api/settings` | group `RequireSuperuserAuth` | `settingsList` — `apis/settings.go:13-16` |
| PATCH | `/api/settings` | group `RequireSuperuserAuth` | `settingsSet` — `apis/settings.go:16` |
| POST | `/api/settings/test/s3` | group `RequireSuperuserAuth` | `settingsTestS3` — `apis/settings.go:17` |
| POST | `/api/settings/test/email` | group `RequireSuperuserAuth` | `settingsTestEmail` — `apis/settings.go:18` |
| POST | `/api/settings/apple/generate-client-secret` | group `RequireSuperuserAuth` | `settingsGenerateAppleClientSecret` — `apis/settings.go:21` |
| GET | `/api/collections` | group `RequireSuperuserAuth` | `collectionsList` — `apis/collection.go:18-20` |
| POST | `/api/collections` | group `RequireSuperuserAuth` | `collectionCreate` — `apis/collection.go:21` |
| GET | `/api/collections/{collection}` | group `RequireSuperuserAuth` | `collectionView` — `apis/collection.go:22` |
| PATCH | `/api/collections/{collection}` | group `RequireSuperuserAuth` | `collectionUpdate` — `apis/collection.go:23` |
| DELETE | `/api/collections/{collection}` | group `RequireSuperuserAuth` | `collectionDelete` — `apis/collection.go:24` |
| DELETE | `/api/collections/{collection}/truncate` | group `RequireSuperuserAuth` | `collectionTruncate` — `apis/collection.go:25` |
| PUT | `/api/collections/import` | group `RequireSuperuserAuth` | `collectionsImport` — `apis/collection.go:26`; `apis/collection_import.go` |
| GET | `/api/collections/meta/scaffolds` | group `RequireSuperuserAuth` | `collectionScaffolds` — `apis/collection.go:27` |
| GET | `/api/collections/meta/oauth2-providers` | group `RequireSuperuserAuth` | `collectionListOAuth2Providers` — `apis/collection.go:30` |
| POST | `/api/collections/meta/dry-run-view` | group `RequireSuperuserAuth` | `collectionDryRunView` — `apis/collection.go:31` |
| GET | `/api/collections/{collection}/records` | group unbinds `pbRateLimit`; inline collection rate-limit tag `list` | `recordsList` — `apis/record_crud.go:27-29,42` |
| GET | `/api/collections/{collection}/records/{id}` | group unbinds `pbRateLimit`; inline tag `view` | `recordView` — `apis/record_crud.go:30,150` |
| POST | `/api/collections/{collection}/records` | group unbinds `pbRateLimit`; `dynamicCollectionBodyLimit("")`; inline tag `create` | `recordCreate(true,nil)` — `apis/record_crud.go:31,220` |
| PATCH | `/api/collections/{collection}/records/{id}` | group unbinds `pbRateLimit`; `dynamicCollectionBodyLimit("")`; inline tag `update` | `recordUpdate(true,nil)` — `apis/record_crud.go:32,403` |
| DELETE | `/api/collections/{collection}/records/{id}` | group unbinds `pbRateLimit`; inline tag `delete` | `recordDelete(true,nil)` — `apis/record_crud.go:33,542` |
| GET | `/api/oauth2-redirect` | `SkipSuccessActivityLog` | `oauth2RedirectHandler` — `apis/record_auth.go:12-15` |
| POST | `/api/oauth2-redirect` | `SkipSuccessActivityLog` | `oauth2RedirectHandler` — `apis/record_auth.go:16-18` |
| POST | `/api/oauth2-redirect/confirm` | — | `oauth2RedirectConfirmHandler` — `apis/record_auth.go:19` |
| GET | `/api/collections/{collection}/auth-methods` | `collectionPathRateLimit("", "listAuthMethods")` | `recordAuthMethods` — `apis/record_auth.go:23-25` |
| POST | `/api/collections/{collection}/auth-refresh` | `collectionPathRateLimit("", "authRefresh")`, `RequireSameCollectionContextAuth("")` | `recordAuthRefresh` — `apis/record_auth.go:27-30` |
| POST | `/api/collections/{collection}/auth-with-password` | `collectionPathRateLimit("", "authWithPassword", "auth")` | `recordAuthWithPassword` — `apis/record_auth.go:32-34` |
| POST | `/api/collections/{collection}/auth-with-oauth2` | `collectionPathRateLimit("", "authWithOAuth2", "auth")` | `recordAuthWithOAuth2` — `apis/record_auth.go:36-38` |
| POST | `/api/collections/{collection}/request-otp` | `collectionPathRateLimit("", "requestOTP")` | `recordRequestOTP` — `apis/record_auth.go:40-42` |
| POST | `/api/collections/{collection}/auth-with-otp` | `collectionPathRateLimit("", "authWithOTP", "auth")` | `recordAuthWithOTP` — `apis/record_auth.go:43-45` |
| POST | `/api/collections/{collection}/request-password-reset` | `collectionPathRateLimit("", "requestPasswordReset")` | `recordRequestPasswordReset` — `apis/record_auth.go:47-49` |
| POST | `/api/collections/{collection}/confirm-password-reset` | `collectionPathRateLimit("", "confirmPasswordReset")` | `recordConfirmPasswordReset` — `apis/record_auth.go:50-52` |
| POST | `/api/collections/{collection}/request-verification` | `collectionPathRateLimit("", "requestVerification")` | `recordRequestVerification` — `apis/record_auth.go:54-56` |
| POST | `/api/collections/{collection}/confirm-verification` | `collectionPathRateLimit("", "confirmVerification")` | `recordConfirmVerification` — `apis/record_auth.go:57-59` |
| POST | `/api/collections/{collection}/request-email-change` | `collectionPathRateLimit("", "requestEmailChange")`, `RequireSameCollectionContextAuth("")` | `recordRequestEmailChange` — `apis/record_auth.go:61-64` |
| POST | `/api/collections/{collection}/confirm-email-change` | `collectionPathRateLimit("", "confirmEmailChange")` | `recordConfirmEmailChange` — `apis/record_auth.go:65-67` |
| POST | `/api/collections/{collection}/impersonate/{id}` | `RequireSuperuserAuth` | `recordAuthImpersonate` — `apis/record_auth.go:69` |
| GET | `/api/logs` | group `RequireSuperuserAuth`, `SkipSuccessActivityLog` | `logsList` — `apis/logs.go:13-20` |
| DELETE | `/api/logs` | group `RequireSuperuserAuth`, `SkipSuccessActivityLog` | `logsTruncate` — `apis/logs.go:20` |
| GET | `/api/logs/stats` | group `RequireSuperuserAuth`, `SkipSuccessActivityLog` | `logsStats` — `apis/logs.go:21` |
| GET | `/api/logs/{id}` | group `RequireSuperuserAuth`, `SkipSuccessActivityLog` | `logsView` — `apis/logs.go:22` |
| GET | `/api/backups` | `RequireSuperuserAuth` | `backupsList` — `apis/backup.go:19` |
| POST | `/api/backups` | `RequireSuperuserAuth` | `backupCreate` — `apis/backup.go:20` |
| POST | `/api/backups/upload` | `BodyLimit(0)` (replaces global by Id), `RequireSuperuserAuth` | `backupUpload` — `apis/backup.go:21` |
| GET | `/api/backups/{key}` | none (superuser file token in `?token=`) | `backupDownload` — `apis/backup.go:22` |
| DELETE | `/api/backups/{key}` | `RequireSuperuserAuth` | `backupDelete` — `apis/backup.go:23` |
| POST | `/api/backups/{key}/restore` | `RequireSuperuserAuth` | `backupRestore` — `apis/backup.go:24` |
| GET | `/api/crons` | group `RequireSuperuserAuth` | `cronsList` — `apis/cron.go:15-17` |
| POST | `/api/crons/{id}` | group `RequireSuperuserAuth` | `cronRun` — `apis/cron.go:18` |
| POST | `/api/files/token` | `RequireAuth()` | `fileApi.fileToken` — `apis/file.go:44` |
| GET | `/api/files/{collection}/{recordId}/{filename}` | `collectionPathRateLimit("", "file")` | `fileApi.download` — `apis/file.go:45` |
| POST | `/api/batch` | route unbinds `pbBodyLimit`; inline batch body limit | `batchTransaction` — `apis/batch.go:26-29` |
| GET | `/api/realtime` | `SkipSuccessActivityLog` | `realtimeConnect` — `apis/realtime.go:36-38` |
| POST | `/api/realtime` | — | `realtimeSetSubscriptions` — `apis/realtime.go:39` |
| GET | `/api/health` | — | `healthCheck` — `apis/health.go:12-15` |
| POST | `/api/sql` | group `RequireSuperuserAuth` | `runSQL` — `apis/sql.go:22-25` |
| GET | `/_/{path...}` | `Static(ui.DistDirFS,false)` + Cache-Control/CSP BindFunc + `Gzip()` (only if UI dist bundled) | `apis/serve.go:83-100` |
| GET | `/_/extensions/{name}/{path...}` | group `/_` cache/CSP + `Gzip()`; `Static(ext.FS,false)` (registered on `OnServe` priority 9999) | `apis/extensions.go:19-50` |
| GET | `/_/extensions.js` | group `/_` cache/CSP + `Gzip()`; `SkipSuccessActivityLog` | `apis/extensions.go:55-66` |

Note: if the superuser UI is not bundled (`ui.DistDirFS == nil`), none of the `/_` routes are registered
(`apis/extensions.go:20-22`, `apis/serve.go:83`).

### 1.3 `Serve()` setup (`apis/serve.go`)

| Item | Detail | Source |
|---|---|---|
| `AllowedOrigins` | defaults to `[]string{"*"}` if empty | `apis/serve.go:61-64` |
| Migrations | `app.RunAllMigrations()` before router creation | `apis/serve.go:66-70` |
| CORS config | `AllowOrigins: config.AllowedOrigins`, `AllowMethods: GET,HEAD,PUT,PATCH,POST,DELETE` | `apis/serve.go:77-80` |
| HTTP server timeouts | `WriteTimeout=5m`, `ReadTimeout=5m`, `ReadHeaderTimeout=1m`; TLS min 1.2 | `apis/serve.go:145-155` |
| Autocert cache | `pb_data/.autocert_cache` | `apis/serve.go:134-138`; `core/base.go:42` |
| Implicit www hosts | for each non-`www.` domain in `CertificateDomains` (or bound host), adds `www.<host>` and redirects with 307 | `apis/serve.go:109-132`; `apis/middlewares.go:242-269` |
| `OnServe` event | fires with `App`, `Router`, `Server`, `CertManager`, `InstallerFunc=DefaultInstallerFunc`, optional `StartBannerFunc` | `apis/serve.go:209-272` |
| Graceful shutdown | `OnTerminate` cancels base context (closes SSE), `server.Shutdown` with 1s timeout | `apis/serve.go:140-205` |
| UI routes CSP | `default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' http://127.0.0.1:* https://tile.openstreetmap.org data: blob:; connect-src 'self' http://127.0.0.1:* https://nominatim.openstreetmap.org; script-src 'self' http://127.0.0.1:*; frame-ancestors 'none'` | `apis/serve.go:25,93-95` |
| UI cache header | non-dev, non-empty path, if `Cache-Control` absent: `max-age=1209600, stale-while-revalidate=86400` | `apis/serve.go:86-91` |

---

## 2. Shared HTTP conventions

### 2.1 Error response format

All handler errors go through `router.ErrorHandler` (`tmp/pocketbase/tools/router/router.go:157-186`). If the response
has not been written yet, it writes a JSON `ApiError`:

```json
{
  "status": 400,
  "message": "Something went wrong while processing your request.",
  "data": {}
}
```

`ApiError` fields: `data` (always object; never `null`), `message` (sentenized: trimmed, first letter upper-cased,
`.` appended unless ending in `.`/`?`/`!`), `status` (`tmp/pocketbase/tools/router/error.go:35-131`;
`tools/inflector/inflector.go:29-43`).

Default messages when a handler passes `""`:
- 404: `The requested resource wasn't found.` (`error.go:67-73`)
- 400: `Something went wrong while processing your request.` (`error.go:76-82`)
- 403: `You are not allowed to perform this request.` (`error.go:85-91`)
- 401: `Missing or invalid authentication.` (`error.go:94-100`)
- 500: `Something went wrong while processing your request.` (`error.go:103-109`)
- 429: `Too Many Requests.` (`error.go:111-117`)
- Other status with empty message: `http.StatusText(status)` sentenized (`error.go:120-131`).

`data` generation (`error.go:151-231`):
- `validation.Errors`, `map[string]validation.Error|error|string|any` are recursively resolved.
- Validation leaves become `{"code": "...", "message": "..."}` plus `"params": {...}` if the rule has params.
- Non-validation raw errors/values produce `{}` (ensures JSON object).
- A leaf without a `SafeErrorItem` becomes `{"code":"validation_invalid_value","message":"Invalid value."}`.
- Array fields in validation errors are keyed by decimal index strings (`"0"`, `"1"`, ...).

Common validation error codes (from bundled ozzo-validation v4.4.1 / PocketBase validators):
`validation_required` (`cannot be blank`), `validation_length_invalid` (`the length must be exactly {{.min}}`),
`validation_length_too_long` (`the length must be no more than {{.max}}`), `validation_length_out_of_range`
(`the length must be between {{.min}} and {{.max}}`), `validation_min_greater_equal_than_required`
(`must be no less than {{.threshold}}`), `validation_max_less_equal_than_required`, `validation_in_invalid`
(`must be a valid value`), `validation_match_invalid` (`must be in a valid format`),
`validation_is_email`, `validation_is_url`, `validation_is_hex_color`, `validation_not_unique`,
`validation_invalid_mime_type`, `validation_file_size_limit`, `validation_invlaid_ip_or_subnet` (note typo in source),
plus endpoint-specific codes noted below.

When a response has already been written, `ErrorHandler` does nothing (`router.go:157-166`). `HEAD` requests get the
same status/headers without a body (`router.go:176-177`).

### 2.2 Request body binding (`e.BindBody`)

`BindBody` (`tmp/pocketbase/tools/router/event.go:337-423`):
- If `Content-Length == 0` (including no body), returns `nil` without touching target.
- `Content-Type` prefix `application/json`: jsonv2 decode with case-insensitive field matching, then `Reread()` if the
  body is rereadable.
- `multipart/form-data`: `ParseMultipartForm(16 MiB)` + `UnmarshalRequestData` on form values.
- `application/x-www-form-urlencoded`: `ParseForm()` + `UnmarshalRequestData`.
- `text/xml` / `application/xml`: XML decode.
- Anything else: returns `400 Unsupported Content-Type.` (`ErrUnsupportedContentType`, `event.go:22`).

Multipart helpers: uploaded files are read with `FindUploadedFiles(key)` / `ParseMultipartForm(16 MiB)`
(`event.go:100-126`). `router.JSONPayloadKey` is `"@jsonPayload"`: a form field containing a serialized JSON object
that is unmarshaled into the target after regular form fields (`unmarshal_request_data.go:14-16,106-112`).

### 2.3 Success JSON responses and `?fields`

`e.JSON(status, data)` (`tmp/pocketbase/tools/router/event.go:181-217`):
- Sets `Content-Type: application/json` if absent, writes status, marshals JSON (invalid UTF-8 allowed; duplicate
  names allowed).
- For any `2xx` response, if query param `fields` is non-empty, applies `picker.Pick(data, fields)` (comma-separated
  fields, dot notation, optional `:modifier(...)`). Search results apply picking to each item in `items`
  (`tools/picker/pick.go:17-99`). Invalid modifier data is ignored; other picker errors are returned as an error.

### 2.4 Request authentication pipeline & security headers

- `Authorization` header: optional case-insensitive `Bearer ` prefix is stripped (`apis/middlewares.go:176-186`).
- `loadAuthToken` tries `FindAuthRecordByToken(token, "auth")`; invalid/expired token is ignored here (logs debug)
  (`middlewares.go:198-223`). It does not run if `e.Auth` already set.
- `rejectUnknownToken` (priority 9999) returns `401` with default message and `data:{}` if an `Authorization` header was
  present but `e.Auth == nil` (e.g. invalid/expired/wrong-type token), including on otherwise public routes
  (`middlewares.go:225-240`).
- `superuserIPsWhitelist`: if `Auth` is a superuser and `Settings.SuperuserIPs` non-empty and `RealIP()` is not an
  exact IP / CIDR match, returns `403` default message `data:{}` (`middlewares.go:329-345`; `isIPInList` in
  `middlewares_rate_limit.go:110-143`).
- `securityHeaders` sets on every response: `X-XSS-Protection: 1; mode=block`,
  `X-Content-Type-Options: nosniff`, `X-Frame-Options: SAMEORIGIN`,
  `Cross-Origin-Opener-Policy: same-origin` (`middlewares.go:307-323`).
- `RealIP()`: iterates `Settings.TrustedProxy.Headers` in order; uses the last header value, splits by comma,
  takes leftmost valid IP if `UseLeftmostIP` else rightmost valid IP; returns expanded IP form
  (`netip.Addr.StringExpanded()`), falling back to `RemoteIP()` (expanded socket IP)
  (`core/event_request.go:33-75,87-98`). `RequestInfo.Query`/`Headers` keep only the first value per key; header keys
  are snake_cased (`core/event_request.go:109-140`).

### 2.5 Activity logger (request logs)

`activityLogger` (`apis/middlewares.go:369-493`):
- Records `execStart` and calls `e.Next()`, then `logRequest(e, err)`.
- If `Settings.Logs.MaxDays == 0` -> logging disabled entirely.
- Status 200..399 with nil/benign error (`benignErrors`: `http2: request body closed due to handler exiting`,
  `http2: stream closed`, `write: broken pipe`, `write error: client disconnected`) is logged at Info, else Error.
- Success logging is skipped if handler/middleware set the skip key (used by `SkipSuccessActivityLog`, `Static`,
  realtime GET, logs group, oauth2 redirects, extensions.js).
- Log message: `<METHOD> <unescaped RequestURI>` (method upper-cased, truncated 50; URI truncated 3000 + `...`).
- `data` attributes added: `type:"request"`, `url` (trunc 3000), `method` (trunc 50), `referer` (trunc 2000),
  `userAgent` (trunc 2000), `error` (API error message, or wrapped error string, with suffix
  ` (often benign, see #8361)` when benign), `details` (`apiErr.RawData()`), `status` int, `execTime` float ms,
  optional `meta` (`RequestEventKeyLogMeta` store key `"pbLogMeta"`), `auth` (auth collection name or `""`),
  `authId` (only if `Settings.Logs.LogAuthId`), `userIP` + `remoteIP` (only if `Settings.Logs.LogIP`).
- Writes are fire-and-forget (`routine.FireAndForget`).

Log persistence (`core/base.go:1584-1650`; `tools/logger/batch_handler.go`):
- `BatchHandler` batch size 200; flush interval 3 seconds; also flush on bootstrap clear with blocking context key.
- `BeforeAddFunc` filters `level < Settings.Logs.MinLevel` in DB writes; in dev also prints colored logs to stdout
  (`core/log_printer.go:28-67`).
- Each log row: `id` = random default id, `level` int (`slog`: Debug `-4`, Info `0`, Warn `4`, Error `8`),
  `message`, `data` JSON map, `created` DateTime (`core/base.go:1584-1601`; `tools/logger/batch_handler.go:167-196`).
- Truncation on DB export (`core/log_model.go:38-88`): message truncated to 8000 bytes; data serialized and if
  `len > Settings.Logs.MaxDataSize` (default `16 << 10` = 16384 when 0), truncated to that many bytes, decoded best
  effort, and `"__pb_truncated__": true` added.
- Settings reload deletes logs where `created <= now - MaxDays days OR level < MinLevel`; if `MaxDays == 0` runs aux
  VACUUM (`core/base.go:1698-1719`). Built-in cron `__pbLogsCleanup__` (`0 */6 * * *`) deletes old logs and vacuums
  every 50000 deleted rows (`core/base.go:1732-1766`).

---

## 3. Middleware details

### 3.1 CORS (`apis/middlewares_cors.go`)

Defaults (`DefaultCORSConfig`, lines 124-128):
- `AllowOrigins: ["*"]`
- `AllowMethods: GET,HEAD,PUT,PATCH,POST,DELETE`
- `AllowHeaders: []`, `ExposeHeaders: []`, `AllowCredentials: false`, `MaxAge: 0`,
  `AllowOriginFunc: nil`, `UnsafeWildcardOriginWithAllowCredentials: false`.

`Serve()` passes `AllowOrigins` from `ServeConfig.AllowedOrigins` (default `["*"]`) and the methods above
(`apis/serve.go:61-64,77-80`). Behavior (`middlewares_cors.go:131-278`):
- Always adds `Vary: Origin`.
- `Origin` header empty:
  - non-`OPTIONS` -> `e.Next()`;
  - `OPTIONS` (any OPTIONS considered preflight) -> `204 No Content`.
- Origin present:
  - If `AllowOriginFunc` set, use it; else match each allowed origin:
    - origin `"*"`: if `AllowCredentials && UnsafeWildcardOriginWithAllowCredentials` -> echo request origin;
      otherwise `Access-Control-Allow-Origin: *`.
    - exact string match -> echo origin.
    - wildcard segment match via `exactWildcardMatch` (per-scheme, dot-separated segments, `*` matches exactly one
      segment; tests in `apis/middlewares_cors_test.go:7-39`).
    - if no match and origin length <= 261 and contains `://`, regex patterns compiled from each allow origin
      (quote meta, `\*` -> `.*`, `\?` -> `.`, anchored `^...$`) are tested.
  - Not allowed: non-preflight continues without CORS header; preflight returns `204` without CORS headers.
  - Allowed: sets `Access-Control-Allow-Origin: <value>`; if `AllowCredentials` sets
    `Access-Control-Allow-Credentials: true`.
  - Simple request: if `ExposeHeaders` non-empty sets `Access-Control-Expose-Headers` (comma joined), then `Next()`.
  - Preflight (`OPTIONS`): adds `Vary: Access-Control-Request-Method` and
    `Vary: Access-Control-Request-Headers`;
    `Access-Control-Allow-Methods: <comma joined>`; sets `Access-Control-Allow-Headers` from config if non-empty,
    else echoes `Access-Control-Request-Headers` if present; sets `Access-Control-Max-Age` only when `MaxAge != 0`
    (`>0` decimal, else `"0"`); replies `204`.
- Invalid allow-origin regex patterns are logged and skipped (preserves old behavior) (`lines 153-158`).

### 3.2 Body limit (`apis/middlewares_body_limit.go`)

- `DefaultMaxBodySize = 32 << 20` = `33,554,432` bytes (32 MiB) (`line 14`).
- `BodyLimit(limitBytes)`: if `limitBytes <= 0`, no limit (`lines 21-40,75-79`).
- Checks `Request.ContentLength > limitBytes` eagerly; otherwise wraps body in `maxBytesReader` supporting `Reread()`
  (so multiple `BindBody` reads restart with full remaining quota) (`lines 81-156`).
- Exceeded -> `413` error `ErrRequestEntityTooLarge = NewApiError(413, "Request entity too large", nil)` ->
  `{"status":413,"message":"Request entity too large.","data":{}}` (`line 12`).
- Error is returned during read; `BindBody` returns it and the handler wraps/propagates it.
- `dynamicCollectionBodyLimit(collectionPathParam)` (used on record create/update): resolves collection (404
  `Missing or invalid collection context.` if missing); `limit = DefaultMaxBodySize` + sum of each field implementing
  `MaxBodySizeCalculator` (only file fields; `CalculateMaxBodySize = maxSize * maxSelect`, default maxSize 5 MiB,
  default maxSelect 1; skipped for view collections) (`lines 42-73`; `core/field_file.go:28,310-328`).
- Tests: `apis/middlewares_body_limit_test.go:15-130` (eager + lazy checks, custom limit, rereads, `io.ReadAll`).

### 3.3 Rate limiter (`apis/middlewares_rate_limit.go`, `core/settings_model.go:588-741`)

Config in settings: `rateLimits: {enabled, excludedIPs, rules}`.

Rule fields (`core/settings_model.go:688-714`):

| Field | Type | Validation |
|---|---|---|
| `label` | string | required, matches `^(\w+\ \/[\w\/-]*|\/[\w\/-]*|^\w+\:\w+|\*\:\w+|\w+)$` (lines 679,719) |
| `audience` | string | one of `""` (all), `"@guest"`, `"@auth"` (lines 683-686,722-724) |
| `duration` | int64 seconds | required, `>= 1` (line 721) |
| `maxRequests` | int | required, `>= 1` (line 720) |

Label syntax examples from comments: plain tag `test_a`; `collection:action` e.g. `users:create`;
`*:create`; `/api/`; `/api/batch`; `POST /api/batch` (`core/settings_model.go:693-700`).

Config validation (`core/settings_model.go:631-677`):
- `rules` required when `enabled == true`.
- Unique/conflict check: builds `fullKey = label + "@@" + audience`; error
  `validation_conflicting_rate_limit_rule` with message
  `Rate limit rule configuration with label {{.label}} already exists or conflicts with another rule.` nested at
  `rules.<index>.label` when any existing key and new key are prefixes of each other (so same label with one
  audience `""` conflicts with same label `"@guest"`/`"@auth"`; `@auth` + `@guest` do not conflict).
- `excludedIPs` Each required + `IPOrSubnet` validator (`validation_invlaid_ip_or_subnet`, message
  `invalid IP or CIDR subnet`; also accepts individual IPv4/IPv6 and CIDR; `core/validators/string.go:32-52`).
- Defaults (`core/settings_model.go:144-186`): `enabled:false`, `excludedIPs:[]`, `rules`:
  ```json
  [
    {"label":"*:auth","audience":"","duration":3,"maxRequests":2},
    {"label":"*:create","audience":"","duration":5,"maxRequests":20},
    {"label":"/api/batch","audience":"","duration":1,"maxRequests":3},
    {"label":"/api/","audience":"","duration":10,"maxRequests":300}
  ]
  ```

Rule lookup `FindRateLimitRule(searchLabels, optOnlyAudience...)` (`settings_model.go:600-628`):
- Iterates `searchLabels` in order.
- For each label, direct matches against every rule (label equal and audience allowed if `optOnlyAudience` provided).
- Prefix rules are collected **only when `i == 0`** for rules whose label ends with `/`; after direct match check,
  prefix match succeeds if `strings.HasPrefix(label+"/", rule.Label)`.
- Prefix rules are only checked against the first search label (plus audience constraint). Thus `/api/health` matches
  rule `/api/` because `"/api/health/"` starts with `"/api/"`.

Global middleware `rateLimit()`:
- Skips if `!Enabled`, `HasSuperuserAuth()`, or `RealIP()` in `ExcludedIPs` (`lines 191-195`).
- Search labels: `["<METHOD> <URL path>", "<URL path>"]` (`lines 208-210`), e.g. `GET /api/health`, `/api/health`.
- Audience filter list: if `e.Auth != nil` -> `["", "@auth"]`; else `["", "@guest"]` (`lines 197-206`).
- On match, limiter key `rtId = rule.Label + rule.Audience` (`line 42`).

Collection-aware limiter (`collectionPathRateLimit` / `checkCollectionRateLimit`, lines 53-108):
- Used on `/api/files/{collection}/{recordId}/{filename}` (tag `file`) and all record-auth endpoints
  (tags `listAuthMethods`, `authRefresh`, `authWithPassword`+`auth`, `authWithOAuth2`+`auth`, `requestOTP`,
  `authWithOTP`+`auth`, `requestPasswordReset`, `confirmPasswordReset`, `requestVerification`,
  `confirmVerification`, `requestEmailChange`, `confirmEmailChange`).
- Record CRUD group unbound global rate limiter and calls `checkCollectionRateLimit` inline with tags `list`, `view`,
  `create`, `update`, `delete` (`apis/record_crud.go:42,150,220,403,542`).
- If collection path cannot be resolved: `404 Missing or invalid collection context.` (`middlewares_rate_limit.go:63-66`).
- Search labels constructed in order (`lines 86-100`):
  1. for each baseTag: `<collection.Name>:<baseTag>`
  2. for each baseTag: `*:<baseTag>`
  3. `defaultRateLimitLabels`: `<METHOD> <path>`, `<path>`
- Limiter key: `collection.Id + request.Pattern + <baseTag>... + rule.Audience` (`lines 88-104`).
  (So collection-tagged limiter buckets are per collection + route pattern + action tag; a matched global-like rule
  from default labels is still keyed by collection/pattern/tag.)

Counting semantics (`lines 148-189,248-375`):
- Audience mismatch inside `checkRateLimit` is a no-op (guard in addition to lookup filter).
- Limiter registry lazily initialized in app store under `"__pbRateLimiters__"`.
- Per limiter (`maxAllowed = rule.MaxRequests`, `interval = rule.Duration` seconds), keyed by client IP
  (`e.RealIP()`; empty IP logs warning and skips).
- Fixed-window: on `consume()`, `nowUnix - start >= interval` resets `available = maxAllowed` and `start = nowUnix`;
  if `available > 0` decrement and allow, else deny.
- Deny -> `TooManyRequestsError("", errors.New("triggered rate limit rule: "+rule.String()))`:
  HTTP 429 body `{"status":429,"message":"Too Many Requests.","data":{}}` (raw rule JSON not exposed in `data`).
- Cleanup cron job id `__pbRateLimitersCleanup__`, expression `"2 * * * *"`, removes clients whose window finished
  more than 1800s ago; shrinks map if `totalDeleted >= 300` (`lines 218-246,297-321`). On `OnSettingsReload` the
  limiter store is destroyed and cron job removed (`lines 212-216,230-243`).
- Rule `String()` is `json.Marshal(rule)` (`core/settings_model.go:733-741`).

### 3.4 Gzip (`apis/middlewares_gzip.go`)

- Defaults: `Level = -1` (Go default), `MinLength = 0` (`lines 34-51,59-68`).
- **Only bound on UI routes** (`/_/...` in Serve and `/_` extensions group), NOT on `/api/*` routes
  (`apis/serve.go:99`; `apis/extensions.go:40`).
- Adds `Vary: Accept-Encoding`; compresses iff request `Accept-Encoding` contains `"gzip"`.
- Buffers until `MinLength` exceeded (with 0, first write triggers compression); sets `Content-Encoding: gzip`,
  deletes `Content-Length`; keeps uncompressed if below threshold; flushes compressed on `Flush()`.

---

## 4. Files API

Routes registered in `bindFileApi` (`tmp/pocketbase/apis/file.go:25-46`):
- `POST /api/files/token` with `RequireAuth()`
- `GET /api/files/{collection}/{recordId}/{filename}` with `collectionPathRateLimit("", "file")`

### 4.1 `POST /api/files/token`

- Auth: any auth-collection record token or superuser token via `RequireAuth()`; otherwise `401` default message
  (`apis/middlewares.go:93-106`). Extra guard in handler: `e.Auth == nil` -> `401 Missing auth context.`
  (`apis/file.go:62-66`).
- Generates token: `e.Auth.NewFileToken()` (`apis/file.go:68-71`). JWT HS256 with claims
  `{type:"file", id:<recordId>, collectionId:<collectionId>, exp:<now + FileToken.Duration>}`, signed with
  `record.TokenKey() + collection.FileToken.Secret` (`core/record_tokens.go:145-166`; `tools/security/jwt.go:46-58`).
  Default `FileToken.Duration = 180` seconds (3 minutes) for new auth collections (`core/collection_model_auth_options.go:89-92`),
  configurable via collection `fileToken` options (`TokenConfig`, duration 10..94670856 s).
- Fires `OnFileTokenRequest` event (`FileTokenRequestEvent{RequestEvent, Token, Record}`) which may override
  `event.Token` (`apis/file.go:73-82`; `core/events.go:406-412`).
- Response `200 OK`: `Content-Type: application/json`
  ```json
  {"token":"eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpZCI6IjRxMXhsY2xtZmxva3UzMyIsImV4cCI6MTY4MDAwMDAwMCwidHlwZSI6ImZpbGUiLCJjb2xsZWN0aW9uSWQiOiJfcGJfdXNlcnNfYXV0aF8ifQ.sig"}
  ```
- Token generation failure: `500 Failed to generate file token` (`data:{}`).
- Response is written via `execAfterSuccessTx(true, ...)` so hook transactions complete first (`apis/file.go:79`).
- Tests: `apis/file_test.go:19-90` (401 guest; 200 regular user; 200 superuser; hook token override).

### 4.2 `GET /api/files/{collection}/{recordId}/{filename}`

Order of operations (`apis/file.go:85-217`):

1. Middleware `collectionPathRateLimit("", "file")` resolves collection (404 `Missing or invalid collection context.`)
   and checks rate limit labels described in §3.3.
2. Handler resolves collection by name or id (`FindCachedCollectionByNameOrId`); missing -> `404` default message.
3. Empty `recordId` -> `404` default message.
4. Find record by id in collection -> missing -> `404` default message.
5. `record.FindFileFieldByFile(filename)`: returns first file field whose stored value list contains the exact
   filename (`core/record_model.go:1067-1087`); nil -> `404` default message.
6. If `fileField.Protected == true`: permission check (see §4.4).
7. Base storage path: `record.BaseFilesPath()` = `<collectionId>/<recordId>` where record id is `LastSavedPK` if
   non-empty else `Id` (`core/record_model.go:590-598`; `core/collection_model.go:470-472`).
8. If collection is a view (`collection.IsView()`): resolve underlying record via
   `FindRecordByViewFile(collection.Id, fileField.Name, filename)` to get its `BaseFilesPath()`; failure ->
   `404` (raw error `failed to fetch view file field record: ...`, `data:{}`) (`apis/file.go:139-146`;
   `core/view.go:201-263`).
9. Create filesystem: S3 if `Settings.S3.Enabled`, else local `<dataDir>/storage`; init error ->
   `500 Filesystem initialization failure.` (`apis/file.go:148-152`; `core/base.go:812-831`).
10. Original path: `<baseFilesPath>/<filename>`. Build `FileDownloadRequestEvent` with `Collection`, `Record`,
    `FileField`, `ServedPath=originalPath`, `ServedName=filename`, `ThumbError=nil` (`apis/file.go:154-162`).
11. Thumbnail resolution (see §4.3).
12. Remove `X-Frame-Options` response header (allows embedding files) (`apis/file.go:202-205`).
13. Trigger `OnFileDownloadRequest` (tagged hook; the handler does not pass any tags; `OnFileDownloadRequest(tags...)`
    wrapper binds all) wrapping
    `execAfterSuccessTx(true, e.App, func() error { return fsys.Serve(res, req, ServedPath, ServedName) })`; any error
    is converted to `404` default message `data:{}` (`apis/file.go:207-216`; `core/base.go:1209-1211`).

File serving (`tools/filesystem/filesystem.go:521-606`):
- Reads stored blob (`GetReader`); missing -> error (404 through download handler / router error mapping).
- `?download=<bool>`: parsed with `strconv.ParseBool`; non-empty and true forces attachment. Invalid value -> false.
- `Content-Disposition`:
  - disposition = `inline` iff not forced download AND stored content type is in `inlineServeContentTypes`:
    images `image/png, image/jpg, image/jpeg, image/jxl, image/gif, image/webp, image/x-icon, image/bmp`;
    video `video/webm, video/mp4, video/3gpp, video/quicktime, video/x-ms-wmv`;
    audio `audio/basic, audio/aiff, audio/mpeg, audio/midi, audio/mp3, audio/wave, audio/wav, audio/x-wav, audio/x-mpeg, audio/x-m4a, audio/aac`;
    document `application/pdf, application/x-pdf`.
  - otherwise `attachment`.
  - Header value: `disposition + "; filename=" + strconv.Quote(servedName)` (Go-quoted, e.g.
    `attachment; filename="report_kfd2wYLxkz.txt"`).
- `Content-Type`: stored blob content type, except manual overrides by file extension of the storage key:
  `.svg` -> `image/svg+xml`, `.css` -> `text/css`, `.js`/`.mjs` -> `text/javascript`,
  `.xlsx` -> `application/vnd.openxmlformats-officedocument.spreadsheetml.sheet`,
  `.docx` -> `application/vnd.openxmlformats-officedocument.wordprocessingml.document`,
  `.pptx` -> `application/vnd.openxmlformats-officedocument.presentationml.presentation`
  (`filesystem.go:534-549`).
- Set only if missing (`setHeaderIfMissing`):
  - `Content-Disposition`
  - `Content-Type`
  - `Content-Security-Policy: default-src 'none'; media-src 'self'; style-src 'unsafe-inline'; sandbox`
  - `Cache-Control: max-age=2592000, stale-while-revalidate=86400` (30 days + 1 day stale-while-revalidate)
- Then calls Go `http.ServeContent(res, req, servedName, modTime, reader)` (`filesystem.go:596`) which handles
  `HEAD`, `Range`/`206`, `If-Modified-Since`/`Last-Modified`, `If-None-Match`, `Accept-Ranges`, etc.
- Serving a missing file with `?thumb=` present: original file attributes check returns 404 before fallback
  (`apis/file.go:166-171`).
- Tests: `apis/file_test.go:147-537` cover missing collection/record/file (404), original image, fallback on invalid
  thumb (200 original with `ThumbError` set), all thumb modes, zero dimension, non-image thumb ignored/fallback,
  protected files, view collection files, rate limit `users:file` / `*:file`, and HEAD variants.

### 4.3 Thumbnails (`?thumb=...`)

Allowed thumb values (`apis/file.go:22-23,164-200`):
- Accepted if `thumbSize` is in hard-coded `defaultThumbSizes = ["100x100"]` **or** in the field's `thumbs` list.
  So `?thumb=100x100` is always accepted for eligible image files even if the field `thumbs` is empty.
- If not accepted, no generation is attempted; if `thumbSize != ""` and served path remains original and
  `ThumbError` nil, handler sets
  `ThumbError = fmt.Errorf("the thumb size %q or the original file format are not supported", thumbSize)`
  (`apis/file.go:198-200`) and serves the original with `200`.

Generation rules (`apis/file.go:164-196`):
1. Read original attributes via `fsys.Attributes(originalPath)`; missing -> `404` (raw error may be nil, `data:{}`).
2. Only if stored content type is in `imageContentTypes = ["image/png","image/jpg","image/jpeg","image/gif","image/webp"]`.
3. `ServedName = thumbSize + "_" + filename`;
   `ServedPath = baseFilesPath + "/thumbs_" + filename + "/" + ServedName`.
4. If thumb blob does not exist, call `createThumb`:
   - Deduplicated per thumb path with `singleflight` (`DoChan`), bounded by semaphore with
     `maxWorkers = env PB_THUMBS_MAX_WORKERS` or `runtime.NumCPU()+2`; acquire timeout
     `maxWait = env PB_THUMBS_MAX_WAIT` seconds or `60`; context derived from request context (`apis/file.go:27-41,219-243`).
   - On error: log warning, set `event.ThumbError`, fall back to original (`ServedName=filename`,
     `ServedPath=originalPath`), still respond `200`.
5. If `thumbSize != ""` and no thumb was produced (e.g. non-image content type), `ThumbError` set and original served.

Thumb size grammar (`tools/filesystem/filesystem.go:608,613-619`; `core/field_file.go:116-126,233-236`):
`^(\d+)x(\d+)(t|b|f)?$`.

| Format | Meaning | Imaging call |
|---|---|---|
| `WxH` (no suffix) | resize and crop/fill to WxH viewbox from center | `imaging.Fill(img,W,H,Center,Linear)` |
| `WxHt` | fill/crop from top | `imaging.Fill(...,Top,Linear)` |
| `WxHb` | fill/crop from bottom | `imaging.Fill(...,Bottom,Linear)` |
| `WxHf` | fit inside WxH without cropping | `imaging.Fit(img,W,H,Linear)` |
| `0xH` | resize to height H preserving aspect ratio | `imaging.Resize(img,0,H,Linear)` |
| `Wx0` | resize to width W preserving aspect ratio | `imaging.Resize(img,W,0,Linear)` |
| `0x0` (any suffix) | invalid; rejected by field setting validation `NotIn("0x0","0x0t","0x0b","0x0f")`; runtime error is `thumb width and height cannot be zero at the same time` | — |

Additional generation behavior (`filesystem.go:628-738`):
- Auto-orientation enabled (`imaging.AutoOrientation(true)`); only first frame of animated images.
- Source pixel limit: env `PB_THUMBS_MAX_SOURCE_PIXELS` or default `100 << 20` = 104,857,600 pixels; larger source
  returns an error mentioning the limit and falls back to original.
- Output format/Content-Type:
  - stored content type `image/jpeg` -> JPEG; `image/gif` -> GIF; `image/tiff` -> TIFF; `image/bmp` -> BMP;
  - everything else (including `image/webp`) -> PNG with stored content type `image/png`.
- Stored thumb key is `<collectionId>/<recordId>/thumbs_<filename>/<thumbSize>_<filename>`.
- Deleting a file also deletes its thumb prefix (`core/field_file.go:607-615`); deleting the record triggers global
  filesystem prefix deletion in background (`core/base.go:1447-1506`).
- Thumbs are generated lazily; if generation fails, server content type/filename revert to original.

### 4.4 Protected files

When `fileField.Protected == true` (`apis/file.go:109-135`):
- `requestInfo := *e.RequestInfo()`; override `Context = "protectedFile"` (`core/event_request.go:159`) and
  `Auth = authRecord` resolved from query param `?token=<fileToken>`:
  `FindAuthRecordByToken(token, "file")`. The normal `Authorization` header auth is NOT used for the rule (it is
  replaced by token auth).
- If token record is a superuser and `Settings.SuperuserIPs` non-empty and `RealIP()` not in whitelist ->
  `authRecord = nil` (token treated as unauthenticated).
- Access check: `CanAccessRecord(record, &requestInfo, record.Collection().ViewRule)`. Failure ->
  `404` with default message and `data:{}` (raw error "insufficient permissions to access the file resource" is not
  exposed in response). Tests: `apis/file_test.go:336-489`.
- File token claims/validation: see §4.1. A token for a different record/collection still must pass ViewRule with
  that authenticated record's `@request.auth`; token lacks collection/record containment beyond `@request.auth`.
- A protected file in a view collection uses the view's `ViewRule` (collection is looked up from path) and then
  resolves underlying file path after access checks.
- Public (non-protected) files require no auth and ignore invalid view rules.

### 4.5 File field storage & naming details

`core/field_file.go`:
- `DefaultFileFieldMaxSize = 5 << 20` (5 MiB) (`line 28`); `maxSize()` returns `DefaultFileFieldMaxSize` if
  `MaxSize <= 0` (`lines 310-315`).
- `maxSelect()` returns 1 if `MaxSelect <= 1` (`lines 317-323`). Single-value fields store a string; multiple
  (`MaxSelect > 1`) store JSON array of strings (`lines 204-219`).
- `MaxBodySizeCalculator`: `maxSize() * maxSelect()` (`lines 325-328`).
- Field settings validation (`lines 225-240`): `MaxSelect/Min(... maxSafeJSONInt)`, `MaxSize` same, `Thumbs` Each
  `NotIn(0x0...)` and `Match(ThumbSizeRegex)`.
- Value validation (`lines 244-305`):
  - required file if `Required` and empty -> `validation_required` (`validation_required` from `validation.ErrRequired`).
  - plain new string filenames not previously present -> `validation_invalid_file` with params `invalidFiles`
    message `Invalid new files: {{.invalidFiles}}.`; existing old string names allowed to remain/remove.
  - more than `maxSelect` -> `validation_too_many_files` message
    `The maximum allowed files is {{.maxSelect}}`.
  - each upload: name length 1..150, match `^[^\./\\][^/\\]+$` (loose filename), size <= maxSize
    (`validation_file_size_limit`: `Failed to upload {{.file}} - the maximum allowed file size is {{.maxSize}} bytes.`),
    and if `MimeTypes` non-empty, uploaded mime allowed (`validation_invalid_mime_type`:
    `Failed to upload "<orig>" due to unsupported file type.` or `"<name>" mime type must be one of: ...`).
- Uploaded file name normalization (`tools/filesystem/file.go:195-236`):
  - basename snake_cased (non-word removed), trimmed leading/trailing dots; if length < 3 append 10 random chars;
    if > 100 keep first 100.
  - extension extracted preserving double extension (`.tar.gz`), invalid chars removed, if missing detect from MIME;
    max 20 chars.
  - final stored name: `<cleanName>_<10 random alphanumeric><cleanExt>`, e.g. `test_kfd2wYLxkz.txt`,
    `300_1SEi6Q6U72.png`. Random alphabet `A-Za-z0-9` (`tools/security/random.go:9`).
- Files stored under `<collectionId>/<recordId>/<filename>`; record field value is the filename string(s).
- On record create/update, interceptor uploads files before DB write and cleans up on failure; deletion of record
  deletes storage prefix asynchronously.

---

## 5. Realtime SSE API

Sources: `tmp/pocketbase/apis/realtime.go`, `tmp/pocketbase/tools/subscriptions/*`, tests
`tmp/pocketbase/apis/realtime_test.go`.

### 5.1 `GET /api/realtime` (SSE connect)

Middleware: `SkipSuccessActivityLog` only (no auth required; global `loadAuthToken` still populates `e.Auth` but it is
NOT bound to the client here) (`apis/realtime.go:36-39`).

Headers set before streaming (`realtime.go:62-66`):
- `Content-Type: text/event-stream`
- `Cache-Control: no-store`
- `X-Accel-Buffering: no`

Setup/behavior (`realtime.go:44-167`):
1. `http.NewResponseController(e.Response).SetWriteDeadline(time.Time{})` disables write deadline. `ErrNotSupported`
   logs warning and continues; other errors -> `500 Failed to initialize SSE connection.` (`lines 44-55`).
2. Clones request with a cancelable context (`lines 57-60`).
3. Creates `RealtimeConnectRequestEvent`:
   - `IdleTimeout = 5 * time.Minute`
   - `MaxTimeout = 30 * time.Minute`
   - `Client = subscriptions.NewDefaultClient()` -> id `security.RandomString(40)` (crypto-random `[A-Za-z0-9]{40}`),
     unbuffered `chan Message`, subscription store map, context store map (`tools/subscriptions/client.go:91-99`;
     `tools/security/random.go:9-20`).
   - `Client.Set("pbRealtimeClientIP", e.RealIP())` (`RealtimeClientIPKey = "pbRealtimeClientIP"`, `lines 29-33,75`).
4. Triggers `OnRealtimeConnectRequest` hook; default handler registers client in `SubscriptionsBroker` and defers
   `Unregister(client.Id())` (which calls `client.Discard()` closing channel and removes from broker)
   (`lines 77-82`; `tools/subscriptions/broker.go:50-65`).
5. Sends connect message via `OnRealtimeMessageSend` hook:
   - `Message{Name:"PB_CONNECT", Data: []byte("{\"clientId\":\"<clientId>\"}")}` (`lines 86-100`).
   - Wire format is exactly (`tools/subscriptions/message.go:20-37`):
     ```
     id:<clientId>\n
     event:PB_CONNECT\n
     data:{"clientId":"<clientId>"}\n
     \n
     ```
     (no spaces after `id:`/`event:`/`data:`; event data is compact JSON; `id:` is the client id, not a per-message
     sequence). Then flushes.
   - If sending PB_CONNECT fails (hook error/write error): logs debug and returns `nil` (connection closed)
     (`lines 101-108`).
6. Starts `maxTimer` (`MaxTimeout`) and `idleTimer` (`IdleTimeout`) (`lines 110-117`).
7. Loop selects (`lines 119-165`):
   - `maxTimer` fired -> `cancelRequest()` (closes connection).
   - `idleTimer` fired -> `cancelRequest()`.
   - `msg, ok := <-client.Channel()`:
     - `!ok` (channel closed via `Discard`) -> return.
     - wraps in `OnRealtimeMessageSend` hook; writes SSE (`id:<clientId>`, `event:<msg.Name>`,
       `data:<msg.Data + "\n\n"`) and flushes; hook/write error -> logs debug and returns (connection closed).
     - on success resets `idleTimer` to `IdleTimeout` (`lines 155-156`). PB_CONNECT send does not reset idle timer.
   - request context done -> log debug and return.
8. `IdleTimeout`/`MaxTimeout` can be modified inside `OnRealtimeConnectRequest` before `e.Next()`; modifications after
   next have no effect per doc comments (`core/events.go:462-486`).

Events fired: `OnRealtimeConnectRequest` (1), `OnRealtimeMessageSend` (1 for PB_CONNECT + 1 per delivered message)
(tests `apis/realtime_test.go:22-109`). On close, client is unregistered; tests assert broker has 0 clients.

### 5.2 `POST /api/realtime` (set subscriptions)

Request body (JSON, form, or multipart; `BindBody`) (`realtime.go:169-182`):

| Field | Type | Validation | Error key/code |
|---|---|---|---|
| `clientId` | string | required, length 1..255 (note `Length(1,255)` with non-empty value -> `validation_length_out_of_range` if outside range; empty -> `validation_required`) | `clientId` |
| `subscriptions` | []string | optional; max 1000 entries (`validation_length_too_long` >1000); each entry length 0..2500 (`validation_length_too_long` if >2500, nested by index e.g. `subscriptions.1`) | `subscriptions` / `subscriptions.<i>` |

`BindBody` error -> `e.BadRequestError("", err)` -> `400 Something went wrong while processing your request.`
with `data:{}`. Validation error -> `e.BadRequestError("", err)` -> `400 Something went wrong while processing your
request.` with `data` validation map (`lines 188-196`; tests `realtime_test.go:140-224`).

Lookup and auth:
- `SubscriptionsBroker().ClientById(clientId)`; not found -> `404 Missing or invalid client id.` `data:{}`
  (`lines 198-202`; `broker.go:41-48`). No IP check on subscribe (test different IP succeeds, `realtime_test.go:226-255`).
- Stored client auth is read from client context key `"auth"` (`RealtimeClientAuthKey`).
  If `clientAuth != nil && !isSameAuth(clientAuth, e.Auth)` -> `403 The current and the previous request authorization
  don't match.` `data:{}` (`lines 204-208`). `isSameAuth` compares record id AND collection id; nil matches only nil
  (`lines 829-839`).
  Consequences:
  - guest -> guest: allowed
  - guest (nil) -> any authenticated record/superuser: allowed (binds auth)
  - authenticated same record -> same record: allowed
  - authenticated -> different record/superuser, or authenticated -> guest (header absent): forbidden
- Fires `OnRealtimeSubscribeRequest` event with `Client`, `Subscriptions` (`lines 210-215`).
- Default handler (`lines 215-234`):
  1. `e.Client.Set("auth", e.Auth)` (updates auth state to current request auth, including nil from guest).
  2. `e.Client.Unsubscribe()` — removes ALL previous subscriptions.
  3. `e.Client.Subscribe(e.Subscriptions...)` — adds new ones.
  4. Responds `204 No Content` via `execAfterSuccessTx(true, ...)`.
- Success logs activity (POST not wrapped in `SkipSuccessActivityLog`); debug log includes clientId and subscriptions.
- Tests: `realtime_test.go:111-479` (missing client 404, empty data validation, 1000/1001 subscription limit,
  topic length 2500/2501, guest->auth upgrade, same/mismatched auth, unauth client with stored auth 403, empty
  subscriptions clears all, old subscriptions replaced).

### 5.3 Subscription topic strings and options

Client subscription store is keyed by the **full raw subscription string** as submitted
(`tools/subscriptions/client.go:151-196`):
- `url.Parse(s)` then reads query param named `options`:
  ```json
  {
    "query": { "filter": "status = 'active'", "fields": "id,title", "expand": "author" },
    "headers": { "X-Token": "abc" }
  }
  ```
- `options` JSON unmarshal errors are ignored; absent/empty -> empty maps.
- Query values: `cast.ToString(v)` (single values only; numbers/bools converted to strings).
- Header keys: normalized via `inflector.Snakecase(k)` (e.g. `X-Token` -> `x_token`); values cast to string.
- Empty subscription string `""` is ignored (`lines 158-161`).
- Topics recognized for record broadcasts (`realtime.go:591-600`):
  - `<collection.Name>/<recordId>` and `<collection.Id>/<recordId>` -> authorized with collection `ViewRule`
  - `<collection.Name>/*` and `<collection.Id>/*` -> authorized with collection `ListRule`
  - deprecated `<collection.Name>` and `<collection.Id>` -> authorized with collection `ListRule`
- `Client.Subscriptions(prefixes...)` matches using `strings.HasPrefix(s+"?", prefix)` (`client.go:121-149`);
  therefore prefixes used by broadcast include the trailing `?`, so both `collection/*` and
  `collection/*?options=...` match topic `<collection>/*`, and `collection/recordId?options=...` matches
  `<collection>/<recordId>`. Note `Subscriptions()` returns a shallow copy keyed by original `s`.
- Broadcast message `Name` is the raw subscription key `sub` (the full string as submitted, including `?options=...`
  if present), not a normalized topic (`realtime.go:626-735`). **Important for SSE `event:` names.**
- Options used by broadcast: `query["filter"]`, `query["expand"]`, `query["fields"]` (`realtime.go:660-719`, 856).
  Other query params/headers are visible in `@request.query.*` / `@request.headers.*` for rule evaluation.

### 5.4 Broadcast rules & message format

Events bound when router created (`bindRealtimeEvents`, `realtime.go:316-513`):
- On `ModelAfterCreateSuccess` (priority -99): for record models (`*core.Record`, `core.RecordProxy`, or custom model
  whose table name matches cached collection) except `_logs`, broadcast action `"create"`, `dryCache=false`.
- On `ModelAfterUpdateSuccess` (priority -99): broadcast `"update"`.
- On `ModelDelete` (priority 99): broadcast dry-cached `"delete"` (access checks use outside app instance so cascade
  deletes still work); messages stored in client context under key `delete/<tableName>/<pk>`.
- On `ModelAfterDeleteSuccess` (priority -99): flush dry-cached delete messages (unset key, send each).
- On `ModelAfterDeleteError` (priority -99): clear dry-cached delete messages.
- Model type resolution: `realtimeResolveRecord`; collection type filter for auth records; custom model table lookup
  (`realtime.go:515-568`). Deletion message is sent only after successful delete.

Broadcast processing (`realtimeBroadcastRecord`, lines 580-759):
- `record.Collection()` required else error.
- Clients chunked in groups of `clientsChunkSize = 150` (`line 26`), processed concurrently per chunk but clients
  within a chunk sequentially.
- For each client, checks each subscription rule-map entry prefix: `<name>/<id>?`, `<id>/<id>?` (ViewRule),
  `<name>/*?`, `<id>/*?` (ListRule), `<name>?`, `<id>?` (ListRule). For every matching subscription `sub` with
  `options`:
  1. Build `RequestInfo{Context: "realtime", Method: "GET", Query: options.Query, Headers: options.Headers,
     Auth: clientAuth}` (`lines 627-634`).
  2. `realtimeCanAccessRecord`: calls `App.CanAccessRecord(record, requestInfo, rule)`; if `options.Query["filter"]`
     non-empty, also rejects if non-superuser filter references `@collection.` or `@request.` (only superusers can
     filter by those: `checkForSuperuserOnlyRuleFields`, `record_helpers.go:521-544`), then builds filter expression
     with `core.NewRecordFieldResolver(app, collection, requestInfo, false)` and runs
     `SELECT (1) FROM <collection> WHERE <collection>.id = <record.Id> AND <filter expr> LIMIT 1`; must return a row
     (`realtime.go:841-887`). Any error -> skip delivery to that subscription.
  3. `cleanRecord := record.Fresh()` (only current collection fields, no unknown/expand data; `core/record_model.go:622-633`).
  4. If `requestInfo.HasSuperuserAuth()`: `cleanRecord.Unhide(all collection field names)` (superusers see hidden
     fields; regular users do not — test `realtime_test.go:580-693`).
  5. Trigger `OnRecordEnrich` hooks with the realtime `RequestInfo`. After hooks, finalizer:
     - if `options.Query["expand"]` non-empty: `app.ExpandRecord(cleanRecord, split(expand, ","), expandFetch(app, requestInfo))`;
       expansion errors only logged debug.
     - if collection is auth: ignore email visibility when `isSameAuth(clientAuth, cleanRecord)` OR
       `realtimeCanAccessRecord(app, cleanRecord, requestInfo, collection.ManageRule)`.
     - enrich hook error -> skip this subscription's message (logged debug).
  6. If `options.Query["fields"]` non-empty: `picker.Pick(cleanRecord, fields)`; on error keep full record.
  7. Build `recordData{Record: cleanRecord, Action: action}` marshaled to JSON:
     ```json
     {"record":{"id":"rec1","collectionId":"...","collectionName":"posts","created":"...","updated":"...","title":"Hello"},"action":"create"}
     ```
     (field `record` = picked/expanded record or map; `action` = `"create"|"update"|"delete"`).
  8. Create `subscriptions.Message{Name: sub, Data: dataBytes}`; if dryCache append to client's dry-cache slice,
     else fire-and-forget `client.Send(msg)`.
- Multiple matching subscriptions can yield multiple messages for one record event (one per matching subscription key).
- On delivery, SSE frame is:
  ```
  id:<clientId>\n
  event:<subscription string>\n
  data:{"record":{...},"action":"create"}\n
  \n
  ```
- `OnRealtimeMessageSend` is fired for every message and PB_CONNECT (`realtime.go:94-100,135-145`).

### 5.5 Realtime auth state maintenance

Bound hooks maintain `client.Get("auth")` (`realtime.go:316-403,243-314`):
- On auth collection update (`OnCollectionUpdate` priority -99): if cached old collection secret differs from
  `e.Collection.AuthToken.Secret`, all clients authenticated with that collection have auth unset.
- On auth collection delete (`OnCollectionAfterDeleteSuccess` priority -99): all clients auth in that collection unset.
- On model update success (auth collection record): clients whose auth id + collection name match:
  - if `clientAuth.TokenKey() != updatedRecord.TokenKey()` -> unset auth;
  - else replace with updated record (so subsequent rule checks see new field values).
- On model delete success (auth collection model): matching clients have auth unset.
- On model create/update success record broadcast also fires (same hook).
- Superuser/collection token changes etc follow the same hooks (superuser collection is auth).

---

## 6. Settings API

Sources: `apis/settings.go`, `core/settings_model.go`, `core/settings_query.go`, `forms/test_*.go`,
`forms/apple_client_secret_create.go`, `apis/settings_test.go`.

All endpoints require a valid superuser Authorization token via group `RequireSuperuserAuth`
(`apis/settings.go:13-22`). Guest -> `401`; regular auth record -> `403` default messages (`data:{}`).

### 6.1 `GET /api/settings`

- Clones `app.Settings()` (deep clone; error -> `500` with raw err).
- Fires `OnSettingsListRequest` event with `Settings: clone`.
- Default handler responds `200` JSON clone (masked, see §6.3) via `execAfterSuccessTx(true, ...)`
  (`apis/settings.go:24-39`).
- Tests: unauthorized 401, regular user 403, superuser 200 contains keys `meta`, `logs`, `smtp`, `s3`, `backups`,
  `batch`; `OnSettingsListRequest` fired 1 (`apis/settings_test.go:18-93`).

### 6.2 `PATCH /api/settings`

Request body: partial or full Settings JSON object; bound into a clone of current settings
(`apis/settings.go:41-59`). Because JSON unmarshal is applied onto the existing clone, omitted fields keep their
current values (partial update). Empty body (`ContentLength==0`) returns nil binding and updates/re-saves unchanged
settings (test expects 200 and model/reload events, `settings_test.go:128-153`). Invalid JSON -> `400` message
`An error occurred while loading the submitted data.` `data:{}`.

Flow (`apis/settings.go:61-76`):
1. `event.OldSettings` = clone; `event.NewSettings` = clone (both cloned before binding).
2. `BindBody(&event.NewSettings)`.
3. Trigger `OnSettingsUpdateRequest`.
4. Default handler: `e.App.Save(e.NewSettings)`.
   - validation error -> `400` message `An error occurred while saving the new settings.` with validation `data`
     map (test expects `"meta":{"appName":{"code":"validation_required"...` for `{"meta":{"appName":""}}`).
   - other save error -> `400` same message `data:{}`.
5. On success respond `200` JSON with fresh clone of current app settings (masked) via `execAfterSuccessTx(true,...)`.

Hooks fired (`settings_test.go:144-224`):
- On success: `OnSettingsUpdateRequest` 1, model events `OnModelUpdate`, `OnModelUpdateExecute`,
  `OnModelAfterUpdateSuccess`, `OnModelValidate`, plus `OnSettingsReload` 1 (settings save system hook reloads app
  settings: `core/settings_model.go:33-61`).
- On validation failure: `OnSettingsUpdateRequest` 1, `OnModelUpdate`, `OnModelValidate`,
  `OnModelAfterUpdateError` (no update execute, no reload).
- Hook transaction behavior: if hook wraps `e.Next()` in `RunInTransaction` and returns error after it, response
  body is written only after tx complete; test expects `400 TX_ERROR` with response not written (`settings_test.go:227-252`).

Secrets persistence/round-trip:
- `PATCH` with `"smtp":{"password":"new_smtp_password"}`, `"s3":{"secret":"new_s3_secret"}`,
  `"backups":{"s3":{"secret":"new_backups_s3_secret"}}` persists those values (test verifies app settings values)
  while response omits secret keys entirely (`settings_test.go:176-225`).
- Sending JSON obtained from `GET /api/settings` back without secret fields preserves existing secrets because
  omitted fields are not touched. Sending explicit empty string overwrites to empty. (For S3 configs `secret` has
  `json:"secret,omitempty"`; empty is omitted from serialization.)

### 6.3 Settings JSON shape, defaults, masking, validation

Top-level `settings` struct (`core/settings_model.go:121-134`), JSON field order in Go struct order (deterministic
marshalling sorts map keys only; struct order preserved):

`superuserIPs`, `smtp`, `backups`, `s3`, `meta`, `rateLimits`, `trustedProxy`, `batch`, `logs`.

Default settings (`newDefaultSettings`, lines 144-187) serialized to JSON (with secrets removed)(shape confirmed by
`settings_model_test.go:72-96,158-186`):
```json
{
  "superuserIPs": [],
  "smtp": {
    "enabled": false,
    "port": 587,
    "host": "smtp.example.com",
    "username": "",
    "authMethod": "",
    "tls": false,
    "localName": ""
  },
  "backups": {
    "cron": "",
    "cronMaxKeep": 3,
    "s3": {
      "enabled": false,
      "bucket": "",
      "region": "",
      "endpoint": "",
      "accessKey": "",
      "forcePathStyle": false
    }
  },
  "s3": {
    "enabled": false,
    "bucket": "",
    "region": "",
    "endpoint": "",
    "accessKey": "",
    "forcePathStyle": false
  },
  "meta": {
    "accentColor": "#1055c9",
    "appName": "Acme",
    "appURL": "http://localhost:8090",
    "senderName": "Support",
    "senderAddress": "support@example.com",
    "hideControls": false
  },
  "rateLimits": {
    "rules": [
      {"label":"*:auth","audience":"","duration":3,"maxRequests":2},
      {"label":"*:create","audience":"","duration":5,"maxRequests":20},
      {"label":"/api/batch","audience":"","duration":1,"maxRequests":3},
      {"label":"/api/","audience":"","duration":10,"maxRequests":300}
    ],
    "excludedIPs": [],
    "enabled": false
  },
  "trustedProxy": {
    "headers": [],
    "useLeftmostIP": false
  },
  "batch": {
    "enabled": false,
    "maxRequests": 50,
    "timeout": 3,
    "maxBodySize": 0
  },
  "logs": {
    "maxDataSize": 0,
    "maxDays": 5,
    "minLevel": 0,
    "logIP": true,
    "logAuthId": false
  }
}
```

Secret masking (`Settings.MarshalJSON`, `core/settings_model.go:327-351`; `SMTPConfig.MarshalJSON`, lines 408-422):
- `copy.SMTP.hidePassword = true` -> SMTP `password` field is omitted entirely (`json:"password,omitempty"` alias).
- `S3.Secret` and `Backups.S3.Secret` tags `json:"secret,omitempty"` -> omitted when empty (masking clears them for
  output).
- Therefore GET/PATCH responses never include `"password"` or `"secret"` keys when values are non-empty/empty;
  tests assert `NotExpectedContent: ["secret","password"]` (`settings_test.go:212-215`).
- DB persistence (`Settings.DBExport`, lines 243-277): marshals `s.settings` directly (NOT `MarshalJSON`), so SMTP
  password is stored even if empty (no `omitempty` on `password` in stored JSON), S3 secret is stored when non-empty;
  if the env var named by `BaseAppConfig.EncryptionEnv` has a non-empty value, the JSON bytes are encrypted using
  `security.Encrypt(data, key)`. Stored in `_params` row id `"settings"` (`paramsKeySettings`), columns `id,value,created,updated`
  (`migrations/1640988000_init.go:102-114`). Deleting the `settings` param row is blocked by a system hook
  (`settings_model.go:63-73`).

Field config details & validation (`core/settings_model.go:353-741`):

| Config / field | JSON/form type | Default | Validation (and error behavior) |
|---|---|---|---|
| `superuserIPs` | `[]string` | `[]` | Each required + IPOrSubnet (`validation_required`, `validation_invlaid_ip_or_subnet`) (lines 121-124,286) |
| `smtp.enabled` | bool | `false` | — |
| `smtp.port` | int | `587` | when enabled: required + `Min(0)` (line 393-396) |
| `smtp.host` | string | `"smtp.example.com"` | `is.Host`; when enabled: required (line 387-391) |
| `smtp.username` | string | `""` | — |
| `smtp.password` | string | `""` | masked in API JSON; stored in DB (hidden) |
| `smtp.authMethod` | string | `""` | `In("LOGIN","PLAIN")` (`mailer.SMTPAuthLogin/Plain`) (line 397-403) |
| `smtp.tls` | bool | `false` | — |
| `smtp.localName` | string | `""` | `is.Host` (line 404) |
| `s3.enabled` | bool | `false` | — |
| `s3.bucket` | string | `""` | required when enabled (line 440) |
| `s3.region` | string | `""` | required when enabled (line 441) |
| `s3.endpoint` | string | `""` | `is.URL`; required when enabled (line 439) |
| `s3.accessKey` | string | `""` | required when enabled (line 442) |
| `s3.secret` | string | `""` | masked/omitempty; required when enabled (line 443) |
| `s3.forcePathStyle` | bool | `false` | — |
| `backups.cron` | string | `""` | optional; if non-empty must parse via `cron.NewSchedule`, error code `validation_invalid_cron` with raw parse message (lines 495,504-516) |
| `backups.cronMaxKeep` | int | `3` | when `cron != ""`: required + `Min(1)` (lines 496-500) |
| `backups.s3.*` | object | same as `s3` defaults | same `S3Config.Validate` (lines 493-494,426-445) |
| `meta.accentColor` | string | `"#1055c9"` | `Length(7,7)` + `is.HexColor` (line 536) |
| `meta.appName` | string | `"Acme"` | required + `Length(1,255)` (line 537) |
| `meta.appURL` | string | `"http://localhost:8090"` | required + `is.URL` (line 539) |
| `meta.senderName` | string | `"Support"` | required + `Length(1,255)` (line 540) |
| `meta.senderAddress` | string | `"support@example.com"` | `is.EmailFormat` + required (line 541) |
| `meta.hideControls` | bool | `false` | — |
| `logs.maxDataSize` | int64 | `0` (effective 16384) | `Min(0)`, `Max(maxSafeJSONInt)` (line 563) |
| `logs.maxDays` | int | `5` | `Min(0)`, `Max(maxSafeJSONInt)` (line 564) |
| `logs.minLevel` | int | `0` | `Max(maxSafeJSONInt)` (line 565; no min check, negatives allowed) |
| `logs.logIP` | bool | `true` | — |
| `logs.logAuthId` | bool | `false` | — |
| `trustedProxy.headers` | `[]string` | `[]` | no validation (lines 571-586) |
| `trustedProxy.useLeftmostIP` | bool | `false` | no validation |
| `rateLimits.rules` | `[]RateLimitRule` | default 4 rules above | when enabled: Required; unique label conflict check; each rule validation: label required+regex, maxRequests required Min 1, duration required Min 1, audience In("","@guest","@auth") (lines 631-643,645-726) |
| `rateLimits.excludedIPs` | `[]string` | `[]` | each required + IPOrSubnet (lines 638-641) |
| `rateLimits.enabled` | bool | `false` | — |
| `batch.enabled` | bool | `false` | — |
| `batch.maxRequests` | int | `50` | when enabled: required + `Min(0)`; always `Min(0)` (line 467) |
| `batch.timeout` | int64 seconds | `3` | when enabled: required + `Min(0)`; always `Min(0)` (line 468) |
| `batch.maxBodySize` | int64 bytes | `0` (fallback 128 MiB at runtime) | `Min(0)` (line 469) |

(For `validation.When(Enabled, validation.Required)` with enabled true + zero value: returns `validation_required`.
`Min(0)` with `0` passes. `Max(maxSafeJSONInt)` etc. Tests for each config validation are in
`core/settings_model_test.go:196-505`.)

On settings reload, any collection rename also updates rate-limit rule labels prefixed with
`<oldCollectionName>:` to `<newCollectionName>:` and saves settings (`settings_model.go:75-112`).

### 6.4 `POST /api/settings/test/s3`

Superuser only. Body (`forms.NewTestS3Filesystem`, `forms/test_s3_filesystem.go:18-87`):
```json
{"filesystem":"storage"}
```
- `filesystem` required, `In("storage","backups")` (lines 32-40).
- Bind error -> `400 An error occurred while loading the submitted data.` `data:{}`.
- Validation error -> `400 Failed to test the S3 filesystem.` with validation `data`
  (e.g. `{"filesystem":{"code":"validation_required",...}}` or `validation_in_invalid`).
- Chooses `Settings.Backups.S3` for `"backups"`, else `Settings.S3`; if not enabled -> raw error
  `S3 storage filesystem is not enabled` -> `400 Failed to test the S3 filesystem. Raw error: \nS3 storage filesystem is not enabled`
  `data:{}` (test expects `"data":{}`, `settings_test.go:283-326`).
- Creates S3 filesystem, uploads `"test"` to `pb_settings_test_<5 random chars>/test.txt`, then deletes prefix
  (`DeletePrefix`) to test both upload/list/delete. Any error -> `400 Failed to test the S3 filesystem. Raw error: \n...`.
- Success -> `204 No Content` (empty body). Events: none beyond request logging.
- Tests: 401 unauthorized, 403 regular user, 400 missing/invalid file system, 400 enabled false
  (`settings_test.go:260-331`).

### 6.5 `POST /api/settings/test/email`

Superuser only (`apis/settings.go:100-120`; `forms/test_email_send.go`).

Body:
```json
{"email":"test@example.com","template":"verification","collection":"users"}
```
| Field | Type | Required | Validation |
|---|---|---|---|
| `email` | string | yes | length 1..255, `is.EmailFormat` |
| `template` | string | yes | `In("verification","password-reset","email-change","otp","login-alert")` (`forms/test_email_send.go:13-19,49-59`) |
| `collection` | string | no | length 1..255; if non-empty must resolve via `FindCollectionByNameOrId` to an auth collection, else custom error `validation_invalid_auth_collection` message `Must be a valid auth collection id or name.` (lines 63-75) |

- Invalid JSON/content type -> `400 An error occurred while loading the submitted data.` `data:{}` (test line 365-375).
- Validation error -> `400 Failed to send the test email.` with validation data map (test checks validation_required
  for email/template on `{}`).
- Fallback collection when empty: `_superusers` (line 83-86).
- Creates dummy record from collection, sets all non-hidden fields to `"__pb_test_<fieldName>__"`, refreshes token
  key, sets email; sends template:
  - `verification`: `mails.SendRecordVerification(app, record)`
  - `password-reset`: `mails.SendRecordPasswordReset(app, record)`
  - `email-change`: `mails.SendRecordChangeEmail(app, record, form.Email)`
  - `otp`: `mails.SendRecordOTP(app, record, "_PB_TEST_OTP_ID_", "123456")`
  - `login-alert`: `mails.SendRecordAuthAlert(app, record, "<now> - TEST_IP TEST_USER_AGENT")`
- Mailer/form errors (non-validation) -> `400 Failed to send the test email. Raw error: \n<err.Error()>` `data:{}`.
- Success -> `204 No Content`, empty body. Events: `OnMailerSend` + template-specific hook (`OnMailerRecordVerificationSend`,
  `OnMailerRecordPasswordResetSend`, `OnMailerRecordEmailChangeSend`, `OnMailerRecordOTPSend`, etc.); tests verify
  status/content/recipient for verification, password-reset, email-change, otp (`settings_test.go:333-540`).

### 6.6 `POST /api/settings/apple/generate-client-secret`

Superuser only (`apis/settings.go:122-145`; `forms/apple_client_secret_create.go`).

Body:
```json
{
  "clientId": "com.example.web",
  "teamId": "1234567890",
  "keyId": "1234567891",
  "privateKey": "-----BEGIN PRIVATE KEY-----\n...\n-----END PRIVATE KEY-----",
  "duration": 3600
}
```
Validation (`forms/apple_client_secret_create.go:52-60`):
- `clientId`: required.
- `teamId`: required, exact length 10 (`validation_length_invalid`).
- `keyId`: required, exact length 10.
- `privateKey`: required, match multiline regex `(?m)-----BEGIN PRIVATE KEY-----[\s\S]+-----END PRIVATE KEY-----`.
- `duration`: required, min 1, max 15777000 (~6 months).

Responses:
- Bind error -> `400 An error occurred while loading the submitted data.` `data:{}`.
- Validation error -> `400 Invalid client secret data.` with validation data map (test checks codes
  `validation_required`, `validation_length_invalid`, `validation_match_invalid`,
  `validation_min_greater_equal_than_required`; `settings_test.go:594-635`).
- Key parse / signing error -> `400 Failed to generate client secret. Raw error: \n<err>` `data:{}`.
- Success `200`:
  ```json
  {"secret":"eyJhbGciOiJFUzI1NiIsImtpZCI6IjEyMzQ1Njc4OTEifQ.eyJhdWQiOiJodHRwczovL2FwcGxlaWQuYXBwbGUuY29tIiwiaXNzIjoiMTIzNDU2Nzg5MCIsInN1YiI6ImNvbS5leGFtcGxlLndlYiIsImlhdCI6MTcwMDAwMDAwMCwiZXhwIjoxNzAwMDAzNjAwfQ.sig"}
  ```
  (JWT ES256; claims `aud:"https://appleid.apple.com"`, `sub:clientId`, `iss:teamId`, `iat:now`, `exp:now+duration`,
  header `kid:keyId`; `forms/apple_client_secret_create.go:63-86`.)
- Tests: `settings_test.go:542-661`.

---

## 7. Logs API

Routes all under `/api/logs` group with `RequireSuperuserAuth()` + `SkipSuccessActivityLog()`
(`apis/logs.go:13-23`). Guest -> 401, regular user -> 403, default messages `data:{}`. Logs are stored in separate
auxiliary database (`_logs` table in the auxiliary DB, `AuxDB`/`AuxModelQuery`; migration
`migrations/1640988000_aux_init.go`). JSON model
(`core/log_model.go:21-28`):
```json
{
  "id": "873f2133-9f38-44fb-bf82-c8f53b310d91",
  "created": "2022-05-01 10:00:00.123Z",
  "data": {"status": 200},
  "message": "GET /api/health",
  "level": 0
}
```
(No `updated` field.) Date format `2006-01-02 15:04:05.000Z` UTC (`tools/types/datetime.go:11-12,105-111`).

### 7.1 `GET /api/logs` (list)

- Uses search provider over `AuxModelQuery(&core.Log{})`, field resolver with exact fields:
  `id`, `created`, `level`, `message`, `data`, plus regex `^data\.[\w\.\:]*\w+$` for nested data keys (e.g.
  `data.status`) (`apis/logs.go:25-42`).
- Query params (search provider `tools/search/provider.go`):
  - `page` (default 1; `<=0` normalized to 1)
  - `perPage` (default 30; `<=0` -> 30; max 1000; >1000 clamped to 1000)
  - `sort` (comma-separated; `-field` descending, `+`/none ascending; max 8 sort fields, field name <=255;
    unsupported/non-column fields fail with error `invalid sort field %q` → 400 default message) (`tools/search/sort.go:26-45`)
  - `filter` (PocketBase filter expression; individual filter max length 3500, max 200 expressions)
  - `skipTotal` bool (if true, skips count query and returns `totalItems:-1`, `totalPages:-1`)
- Invalid parse/filter/sort/DB error -> `400` with empty message -> default
  `Something went wrong while processing your request.` `data:{}` (`apis/logs.go:37-39`).
- Response `200`:
  ```json
  {
    "items": [
      {
        "id": "f2133873-44fb-9f38-bf82-c918f53b310d",
        "created": "2022-05-02 10:00:00.123Z",
        "data": {"status": 400},
        "message": "test_message2",
        "level": 8
      },
      {
        "id": "873f2133-9f38-44fb-bf82-c8f53b310d91",
        "created": "2022-05-01 10:00:00.123Z",
        "data": {"status": 200},
        "message": "test_message1",
        "level": 0
      }
    ],
    "page": 1,
    "perPage": 30,
    "totalItems": 2,
    "totalPages": 1
  }
  ```
- Tests (`apis/logs_test.go:11-84`): guest 401, regular 403, superuser returns page/perPage defaults and both seeded
  log ids, `?filter=data.status>200` returns only the 400/level-8 log (`f213...`). Seeded fixtures in
  `tests/dynamic_stubs.go:115-147`.
- `?fields=` on JSON response applies picker to each item (search result special case, §2.3).

### 7.2 `GET /api/logs/{id}`

- Missing/not found -> `404` default message `data:{}` (`apis/logs.go:66-78`; test line 110-124).
- Found -> `200` single log JSON object.
- Tests: `apis/logs_test.go:86-148`.

### 7.3 `GET /api/logs/stats`

- Optional `filter`: built with same simple field resolver; invalid filter -> `400 Invalid filter format.` `data:{}`
  (raw error not validation => `{}`).
- Calls `App.LogsStats(expr)`; error -> `400 Failed to generate logs stats.` `data:{}`.
- SQL (`core/log_query.go:55-69`):
  ```sql
  SELECT count(id) as total,
         strftime('%Y-%m-%d %H:00:00', created) as date
  FROM _logs
  [WHERE <filter expr>]
  GROUP BY date
  ```
  Returns `[]LogsStatsItem` with `date` DateTime (UTC formatted `YYYY-MM-DD HH:00:00.000Z`) and `total` int.
- Response `200` example (tests `apis/logs_test.go:173-206`):
  ```json
  [
    {"date":"2022-05-01 10:00:00.000Z","total":1},
    {"date":"2022-05-02 10:00:00.000Z","total":1}
  ]
  ```
  Empty result `[]`. Order is whatever SQLite returns (no explicit ORDER BY); tests expect chronological fixture
  order.

### 7.4 `DELETE /api/logs` (truncate)

- Executes `DELETE FROM _logs` directly on `AuxNonconcurrentDB()` (no model hooks fired) (`apis/logs.go:80-94`).
- On delete error -> `500 Failed to truncate all logs.` `data:{}`.
- Calls `AuxVacuum()`; failure only logs warning.
- Success -> `204 No Content` empty body. Tests: `apis/logs_test.go:214-268`.

---

## 8. Health API

`GET /api/health` (no auth middleware) (`apis/health.go:12-54`).

Success always `200 OK`. Response struct fields `message`, `code`, `data`:

Guest / regular user:
```json
{"message":"API is healthy.","code":200,"data":{}}
```

Superuser (valid `_superusers` Authorization token, and passing superuser IP whitelist):
```json
{
  "message": "API is healthy.",
  "code": 200,
  "data": {
    "canBackup": true,
    "realIP": "127.0.0.1",
    "possibleProxyHeader": "X-Forwarded-For"
  }
}
```
- `canBackup`: `!Store.Has(core.StoreKeyActiveBackup)` where key is `"@activeBackup"` (`health.go:31`;
  `core/backup.go:12-14`).
- `realIP`: `e.RealIP()` (`health.go:32`).
- `possibleProxyHeader`: first header with non-empty value among `Settings.TrustedProxy.Headers` in order, then
  `CF-Connecting-IP`, `Fly-Client-IP`, `X-Forwarded-For`; `""` if none (`lines 36-48`).
- Guest regular data is `{}` object (not null) (`line 50`).
- Tests: `apis/health_test.go:10-71`. No app hook events fired.

---

## 9. Backups API

Routes (`apis/backup.go:16-25`). Backups stored locally in `<dataDir>/backups` or S3 when `Settings.Backups.S3.Enabled`
(`core/base.go:867-888`). Active backup marker in app store key `"@activeBackup"` (`core/backup.go:12-14`).

Backup JSON item shape (`apis/backup.go:27-31`):
```json
{"modified":"2024-01-02 03:04:05.000Z","key":"pb_backup_acme_20240102030405.zip","size":123456}
```

### 9.1 `GET /api/backups` (list)

- `RequireSuperuserAuth` -> 401/403 defaults.
- Context timeout 30s; initializes backups filesystem; list `""` (`apis/backup.go:33-63`).
- Errors:
  - filesystem init -> `400 Failed to load backups filesystem.` `data:{}` (raw error not exposed in data)
  - list failure -> `400 Failed to retrieve backup items. Raw error: \n<err.Error()>` `data:{}`
- Response `200` JSON array (empty set -> `[]`, not null). `modified` from blob `ModTime` parsed as DateTime UTC
  default layout. Order: filesystem list order (**UNVERIFIED**; no explicit sort in handler; tests only check presence
  and keys `test1.zip`,`test2.zip`,`test3.zip`, `apis/backup_test.go:18-87`).
- No app hooks fired.

### 9.2 `POST /api/backups` (create)

- `RequireSuperuserAuth`.
- If store has active backup -> `400 Try again later - another backup/restore process has already been started`
  (no trailing period in source string; `apis/backup_create.go:11-14`). Test `backup_test.go:119-134` checks 400
  `data:{}`.
- Body `{"name":"test.zip"}` optional (`name` can be omitted/empty -> auto-generated).
  Bind error -> `400 An error occurred while loading the submitted data.` `data:{}`.
- Validation (`apis/backup_create.go:41-76`):
  - `name` `Length(1,150)` (only applies when non-empty because ozzo Length treats empty as valid; no `Required`)
  - `Match(^[a-z0-9_-]+\.zip$)`
  - `checkUniqueName`: if fsys `Exists(name)` (or exists check error) -> custom `validation_backup_name_exists`
    message `The backup file name is invalid or already exists.`
  - Validation error -> `400 An error occurred while validating the submitted data.` with `data` map; test invalid
    `"!test.zip"` expects `"name":{"code":"validation_match_invalid"` (`backup_test.go:164-180`).
- Calls `App.CreateBackup(name)`:
  - re-checks active backup; sets store key to name; defer remove;
  - fires `OnBackupCreate` with `BackupEvent{App, Name, Exclude:[backups, .pb_temp_to_delete, .pb_notify,
    .autocert_cache, lost+found]}` (`core/backup_create.go:66-132`; `core/base.go:40-47`).
  - default handler: if name empty generates `pb_backup_<snakecase(AppName up to 50)>_<UTC yyyyMMddHHmmss>.zip`
    (`core/backup.go:16-29`). Creates zip via temp file in `<dataDir>/.pb_temp_to_delete/`:
    1. listens for filesystem deletes (copies files to zip before deletion unless S3 enabled; excluded log);
    2. `VACUUM INTO {:path}` copy of main DB (`data.db`) to temp then add to zip; marks excluded data.db, -wal, -shm;
    3. stops delete listener;
    4. listens for new filesystem writers and marks new files excluded (non-S3);
    5. `VACUUM INTO` copy of aux DB (`auxiliary.db`) and add;
    6. runs `PRAGMA wal_checkpoint(TRUNCATE)` on both DBs (errors ignored);
    7. zips rest of `pb_data` excluding `backups/`, `.pb_temp_to_delete/`, `.pb_notify/`, `.autocert_cache/`,
       `lost+found/`, data.db, auxiliary.db, WAL/SHM, and concurrently created/deleted storage files;
    8. uploads zip to backups filesystem under generated/provided name. Zip deflate compression BestSpeed.
  - On error -> handler returns `400 Failed to create backup.` wrapped with the raw error (`e.BadRequestError("Failed to create backup.", err)`); if `err` is `validation.Errors`, `data` resolves its validation map, otherwise `data:{}`.
- Success `204 No Content` (response does not retrieve file because S3 may be eventually consistent;
  `apis/backup_create.go:34-36`). Tests `backup_test.go:89-215`: 401/403, pending active backup 400, autogenerated
  name prefix `pb_backup_`, invalid name 400 code, valid name `test.zip` creates one file, `OnBackupCreate` fired 1.

### 9.3 `POST /api/backups/upload`

- Route middlewares `BodyLimit(0)` (replaces global 32MB by Id; test upload >32MB must not get 413,
  `backup_test.go:349-361`) then `RequireSuperuserAuth`.
- Multipart `POST` with file field name `file` (`e.FindUploadedFiles("file")`; first file used;
  `apis/backup_upload.go:12-39`).
- Validation (`backup_upload.go:43-71`):
  - `file` required (`validation_required` if absent; test missing file 400 `"data":{`),
  - mime type must be `application/zip` (`validation_invalid_mime_type`),
  - unique original filename: if `fsys.Exists(file.OriginalName)` -> `validation_backup_name_exists` message
    `Backup file with the specified name already exists.` (test existing name checks `"data":{"file":{`).
- Validation error -> `400 An error occurred while validating the submitted data.` with data map.
- Upload failure (`fsys.UploadFile(form.File, form.File.OriginalName)`) -> `400 Failed to upload backup.` raw error.
- Stored key is original uploaded filename (no sanitization beyond blob).
- Success `204 No Content`. Tests `backup_test.go:217-367`.

### 9.4 `GET /api/backups/{key}` (download)

- No `RequireSuperuserAuth` middleware (`apis/backup.go:22`); auth solely via query `?token=<fileToken>`.
- Handler (`backup.go:65-97`):
  - Reads `token` query; `FindAuthRecordByToken(token, core.TokenTypeFile)` (type must be `"file"`).
  - If error OR record not superuser -> `403 Insufficient permissions to access the resource.` `data:{}`
    (test all: no token, Authorization header auth tokens ignored/403, regular user token, expired/regular file token,
    superuser auth token in token param 403; `backup_test.go:369-443`).
  - If `Settings.SuperuserIPs` non-empty and `RealIP()` not in list -> same `403`.
  - Initializes backups filesystem (error -> `500 Failed to load backups filesystem.`), context timeout 10 minutes.
  - `fsys.Serve(res, req, key, filepath.Base(key))` (`backup.go:89-96`). Response headers/cache/disposition behavior
    per `filesystem.Serve` (§4.2): zip is not inline type => `Content-Disposition: attachment; filename="<base>"`,
    default CSP `sandbox` header, `Cache-Control: max-age=2592000, stale-while-revalidate=86400`.
  - URL-escaped key path value is decoded by router (`%40test4.zip` -> `@test4.zip`, tests line 514-529).
  - Missing file -> `fsys.Serve` returns not-found -> router `ToApiError` maps fs/sql not found to 404 default
    (`backup_test.go:484-495`).
- Success `200` with zip bytes.

### 9.5 `DELETE /api/backups/{key}`

- `RequireSuperuserAuth`.
- Context timeout 30s; init filesystem error -> `500 Failed to load backups filesystem.` `data:{}` (note backup.go
  uses 500 here unlike list's 400).
- If `key != ""` and `cast.ToString(Store.Get("@activeBackup")) == key` -> `400 The backup is currently being used and
  cannot be deleted.` `data:{}`.
- `fsys.Delete(key)` error (including missing) -> `400 Invalid or already deleted backup file. Raw error: \n<err>`
  `data:{}` (test missing.zip 400).
- Success `204 No Content`. Tests `backup_test.go:589-755`.

### 9.6 `POST /api/backups/{key}/restore`

- `RequireSuperuserAuth`.
- If store has active backup -> `400 Try again later - another backup/restore process has already been started.`
  (with period, `apis/backup.go:124-127`; test `backup_test.go:807-823`).
- Context timeout 30s to init filesystem and check `fsys.Exists(key)`; missing/invalid -> `400 Missing or invalid
  backup file.` `data:{}` (test missing 400; `backup.go:129-144`).
- Fire-and-forget goroutine (`backup.go:146-157`):
  - sleep 1 second to allow response write;
  - context timeout 10 minutes;
  - `e.App.WithContext(ctx).RestoreBackup(key)`; failure only logs error (`Failed to restore backup`, key, error).
- Handler immediately returns `204 No Content`.
- Core `RestoreBackup` (`core/backup_restore.go:17-192`):
  - re-checks active backup; sets store key; fires `OnBackupRestore` with `Exclude: ["backups", ".pb_temp_to_delete",
    ".autocert_cache", "lost+found"]`;
  - not supported on Windows -> error;
  - creates temp dir `<dataDir>/.pb_temp_to_delete`; checks backup exists; extracts backup into
    `pb_restore_<8 random>` (for S3 downloads blob to temp zip first; for local uses
    `<dataDir>/backups/<basename>` directly);
  - requires extracted `data.db` exists, else error `data.db file is missing or invalid: ...`;
  - wraps main + aux transactions: moves current `dataDir` content excluding list to `old_pb_data_<8 random>`, moves
    extracted content into dataDir;
  - calls `App.Restart()` (execve on UNIX); on restart failure moves dirs back (panic if revert fails); log says
    experimental/UNIX only.
  - Tests only cover 401/403/missing/active backup (`backup_test.go:757-829`); actual restore/restart not exercised.

### 9.7 Backup autobackup job

Registered on bootstrap/settings reload (`core/backup.go:31-135`):
- Job id `__pbAutoBackup__`; if `Settings.Backups.Cron` empty -> removed, else added with that expression.
- On run: creates backup named `@auto_pb_backup_<snakecase(AppName ≤50)>_<UTC timestamp>.zip`; on creation error logs
  error and sends system alert email to all superusers (`sendSystemAlertToAllSuperusers`).
- Retention: only when cron generated backup (maxKeep = `Backups.CronMaxKeep`); if 0 -> no limit; lists files with
  prefix `@auto_pb_backup_`, sorts by ModTime desc, deletes those after first `maxKeep`.

---

## 10. Crons API

Routes under `/api/crons` with group `RequireSuperuserAuth` (`apis/cron.go:15-19`).

Cron engine (`tools/cron/*`):
- 5-field expressions `minute hour day-of-month month day-of-week` (ranges 0-59, 0-23, 1-31, 1-12, 0-6 with Sunday=0);
  segments support `*`, single, `a-b`, `*/n`, `a-b/n`, comma lists; macros:
  `@yearly`/`@annually` -> `0 0 1 1 *`, `@monthly` -> `0 0 1 * *`, `@weekly` -> `0 0 * * 0`,
  `@daily`/`@midnight` -> `0 0 * * *`, `@hourly` -> `0 * * * *` (`tools/cron/schedule.go:64-158`).
- Macro expansion happens before storing `rawExpr`, so `expr` returned by API is expanded expression.
- Default interval 1 minute, timezone UTC (`tools/cron/cron.go:32-43`); `Add` replaces same id; `Jobs()` copy
  (`cron.go:83-152`). Ticker aligned to next interval boundary; runs due jobs fire-and-forget (`cron.go:178-236`).
- Job JSON shape (`tools/cron/job.go:29-41`): `{"id":"...","expression":"..."}`.
- Built-in jobs registered at bootstrap/startup:
  - `__pbLogsCleanup__` = `"0 */6 * * *"` (`core/base.go:1732`)
  - `__pbDBOptimize__` = `"0 0 * * *"` (`core/base.go:1526`).
  - `__pbMFACleanup__` = `"0 * * * *"` (`core/mfa_model.go:125`)
  - `__pbOTPCleanup__` = `"0 * * * *"` (`core/otp_model.go:123`)
  - `__pbAutoBackup__` (only if `Backups.Cron` non-empty) (`core/backup.go:33-42`)
  - `__pbRateLimitersCleanup__` = `"2 * * * *"` (added lazily when rate-limiter store initializes;
    `apis/middlewares_rate_limit.go:219`)
- Tests expect default list contains `__pbLogsCleanup__`, `__pbDBOptimize__`, `__pbMFACleanup__`, `__pbOTPCleanup__`
  with those expressions (`apis/cron_test.go:56-63`).

### 10.1 `GET /api/crons`

- Requires superuser (401/403 defaults).
- Gets `app.Cron().Jobs()`, stable-sorts with comparator:
  ```go
  if strings.HasPrefix(a.Id(), "__pb") { return 1 }
  if strings.HasPrefix(b.Id(), "__pb") { return -1 }
  return strings.Compare(a.Id(), b.Id())
  ```
  (so non-`__pb` jobs first, then `__pb` jobs; exact ordering among `__pb` entries is implementation-coupled —
  **UNVERIFIED/do not rely**; tests only assert presence).
- Response `200` JSON array; empty -> `[]` (`cron_test.go:37-48`). Example:
  ```json
  [
    {"id":"__pbLogsCleanup__","expression":"0 */6 * * *"},
    {"id":"__pbDBOptimize__","expression":"0 0 * * *"},
    {"id":"__pbMFACleanup__","expression":"0 * * * *"},
    {"id":"__pbOTPCleanup__","expression":"0 * * * *"}
  ]
  ```

### 10.2 `POST /api/crons/{id}`

- Requires superuser; exact id match among `Cron().Jobs()`; missing -> `404 Missing or invalid cron job` `data:{}`
  (`apis/cron.go:37-52`).
- Existing -> starts `routine.FireAndForget(func(){ foundJob.Run() })` and returns `204 No Content` immediately.
- Tests verify call count 1 after 50ms (`apis/cron_test.go:73-148`). No hook events.

---

## 11. Batch API

Route: `POST /api/batch` (`apis/batch.go:26-29`), no auth middleware (guest allowed); global body limit unbound and
replaced with inline batch limit.

### 11.1 Feature gate & limits

- Requires `Settings.Batch.Enabled == true` AND `Settings.Batch.MaxRequests > 0`; otherwise
  `403 Batch requests are not allowed.` `data:{}` (`apis/batch.go:96-99`; test disabled 403).
- Transaction timeout: `Settings.Batch.Timeout` seconds; if `<=0` fallback 3 seconds (`lines 101-105`).
- Max body size: `Settings.Batch.MaxBodySize` bytes; if `<=0` fallback `128 << 20` = 134,217,728 bytes (128 MiB)
  (`lines 106-114`). Applied via `applyBodyLimit`; exceeded -> `413 Request entity too large.` `data:{}`
  (test `batch_test.go:730-749`).

### 11.2 Request format

JSON body:
```json
{
  "requests": [
    {
      "method": "POST",
      "url": "/api/collections/demo2/records?expand=author",
      "headers": {"X-Custom": "value"},
      "body": {"title": "batch1"}
    }
  ]
}
```
InternalRequest fields (`core/event_request_batch.go:17-33`):
- `method`: required, one of `GET`, `POST`, `PUT`, `PATCH`, `DELETE` (validation error codes `validation_required`,
  `validation_in_invalid`).
- `url`: required, length 0..2000 (empty -> required; >2000 -> `validation_length_too_long`).
- `headers`: map[string]string optional.
- `body`: map[string]any optional (for file uploads values must be `*filesystem.File` or `[]*filesystem.File`;
  these can only originate from multipart form upload, not JSON).

`requests` validation (`apis/batch.go:79-89,145-149`):
- required + `Length(0, maxRequests)` -> >max requests yields `validation_length_too_long` at the `requests` key
  (`batch_test.go:51-70`, maxRequests 2 with 3 requests).
- Request item validation errors nested under `requests.<index>.<field>` (e.g. `0.method`, `2.method`, `3.url`;
  `batch_test.go:71-99`).
- BindBody error -> `400 Failed to read the submitted batch data.` `data:{}`.
- Invalid form -> `400 Invalid batch request data.` with validation data map (`lines 145-149`).

Multipart/form-data format (`apis/batch.go:91-94,124-143,457-484`):
- Regular request fields JSON must be submitted in form field `@jsonPayload` (serialized `{"requests":[...]}`).
  `UnmarshalRequestData` parses `@jsonPayload` after regular fields.
- File fields use key prefix `requests.<N>.<field>` or `requests[<N>].<field>` (e.g. `requests.0.files`,
  `requests[2].files`; test `batch_test.go:17-35`). Multiple files under same key become `[]*filesystem.File`
  assigned to `ir.Body[field]`.
- If reading multipart files fails -> `400 Failed to read the submitted batch files data.` `data:{}`.
- Test `batch_test.go:601-681` shows 3 files on `requests.0.files`, 0 on request 1, 1 on `requests[2].files`,
  plus PATCH body `"files-": "test_..."` removal.

### 11.3 Allowed batch actions

Only record CRUD actions are accepted (`ValidBatchActions`, `apis/batch.go:38-72`). Each key regex matched against
`strings.ToUpper(method) + " " + url` (note URL query retained):

| Pattern | Action |
|---|---|
| `^PUT /api/collections/(?P<collection>[^\/\?]+)/records(?P<query>\?.*)?$` | "upsert": if body has non-empty `id` and `FindRecordById(collection,id)` succeeds -> rewrite method `PATCH`, URL `/api/collections/<collection>/records/<id><query>`, path param `id=id`, call `recordUpdate(false, next)`; otherwise rewrite method `POST`, URL `/api/collections/<collection>/records<query>`, call `recordCreate(false, next)` |
| `^POST /api/collections/(?P<collection>[^\/\?]+)/records(\?.*)?$` | `recordCreate(false, next)` |
| `^PATCH /api/collections/(?P<collection>[^\/\?]+)/records/(?P<id>[^\/\?]+)(\?.*)?$` | `recordUpdate(false, next)` |
| `^DELETE /api/collections/(?P<collection>[^\/\?]+)/records/(?P<id>[^\/\?]+)(\?.*)?$` | `recordDelete(false, next)` |

- Any other method/url (e.g. `GET /api/health`) -> error `unknown batch request action` -> wrapped as batch failure
  response (test `batch_test.go:101-120`).
- Note `recordCreate/Update/Delete(false, ...)` pass `responseWriteAfterTx=false` so inner response is written before
  outer transaction completes; transaction envelope is managed by batch.
- Tests exercise upsert `PUT /records` with no id creates and with id updates (`batch_test.go:169-225`).
- Request headers applied to cloned request except any `Authorization` header in per-request `headers` is ignored
  (case-insensitive) because auth state is inherited from base event (`apis/batch.go:339-350`; tests
  `batch_test.go:288-350,352-421`).

### 11.4 Transaction semantics and processing

`batchTransaction` triggers `OnBatchRequest` event with `Batch: form.Requests` (`apis/batch.go:151-168`). Default
handler (`batchProcessor.Process`, lines 180-234):
1. Runs inside `app.RunInTransaction(func(txApp) ...)` (single main DB transaction for the whole batch).
2. Spawns goroutine running `p.process(txApp, batch, 0)` recursively:
   - Processes requests sequentially; each `processInternalRequest` delegates `optNext` to process next item.
   - Collects `BatchRequestResult` in `p.results` (recursion appends in reverse; on success `slices.Reverse`).
   - On first error, records `p.failedIndex` (first failing index; index 0 stays 0), returns error; recursion stops.
3. Concurrently waits in select:
   - `p.errCh` -> returns tx error (causes rollback if non-nil).
   - `time.After(timeout)` -> returns `errors.New("batch transaction timeout")` (rolls back; not 408, comment says
     avoid browser auto-retry). Test timeout 1s with two 600ms requests -> 400 `data:{}` and zero records persisted
     (`batch_test.go:551-599`).
   - request context done -> `errors.New("batch request interrupted")`.
4. On error from processing: wraps as validation error:
   ```go
   validation.Errors{"requests": validation.Errors{
       strconv.Itoa(failedIndex): &BatchResponseError{
           code:    "batch_request_failed",
           message: "Batch request failed.",
           err:     router.ToApiError(err),
       },
   }}
   ```
5. `batchTransaction` wraps `bp.Process` error via
   `firstApiError(err, e.BadRequestError("Batch transaction failed.", err))`. `p.errCh` carries a
   `validation.Errors` (subrequest failure) or a plain `errors.New` (timeout/interrupted); neither wraps an
   `*router.ApiError`, so `firstApiError` returns the `BadRequestError` with message `Batch transaction failed.`
   and `data` resolved from `err` by `safeErrorsData`. For subrequest failure `data.requests.<index>` is:
   ```json
   {
     "code": "batch_request_failed",
     "message": "Batch request failed.",
     "response": {
       "status": 400,
       "message": "Failed to create record.",
       "data": {"title":{"code":"validation_required","message":"Cannot be blank."}}
     }
   }
   ```
   (`BatchResponseError.Resolve` injects `response`; `MarshalJSON` includes message/code/response;
   `apis/batch.go:520-550`). For timeout/interrupted plain errors, `data` is `{}` (top-level response `400`,
   `message:"Batch transaction failed."`). For an unknown action, `router.ToApiError(errors.New("unknown batch request action"))`
   creates a generic 400 (`NewBadRequestError("", err)`) whose message is
   `Something went wrong while processing your request.` and `data` is `{}`; this becomes the `response` object of
   `batch_request_failed` (test only checks `batch_request_failed` and `"response":{`).
6. Each sub-request runs `processInternalRequest` (`apis/batch.go:276-389`):
   - `prepareInternalAction` resolves action; builds multipart body from `ir.Body` via
     `multipartDataFromInternalRequest`: regular fields JSON-serialized into `@jsonPayload` form field; file values
     become multipart file parts with key = field name and filename `file.Name` (`lines 391-455`).
   - Constructs `http.NewRequest(strings.ToUpper(ir.Method), ir.URL, body)`; copies path params; clones base request
     protocol/host/RemoteAddr/TLS/TransferEncoding/Trailer/Header; applies `ir.Headers` except Authorization; sets
     `Content-Type: <multipart boundary>`; creates new `core.RequestEvent` with `App = txApp`,
     `Auth = baseEvent.Auth`, copies event store (`SetAll(baseEvent.GetAll())`), sets `infoContext` store key
     `"infoContext"` = `"batch"` (`RequestInfoContextBatch`), request body `RereadableReadCloser`, response
     `httptest.NewRecorder` wrapped in `router.ResponseWriter` (`lines 352-377`).
   - Calls action handler; any returned error aborts (no result for that request).
   - On success parses recorder body with `types.ParseJSONRaw(rec.Body.Bytes())` and returns
     `BatchRequestResult{Status: result.StatusCode, Body: body}`; 204 empty body -> `body` serialized as `null`.
7. Success response `200 OK`: JSON array preserving request order (recursion reversed back):
   ```json
   [
     {"status":200,"body":{"id":"...","collectionId":"...","title":"batch1", "...":"..."}},
     {"status":200,"body":{"id":"...","title":"batch2"}},
     {"status":204,"body":null}
   ]
   ```
   (`apis/batch.go:155-167,270-272`; tests `batch_test.go:288-421` check status 200/204, body object/null,
   expand query params preserved `batch_test.go:682-728`).
8. All batch actions happen inside one transaction: any failure rolls back all prior record changes, including cascade
   delete/update effects; tests `batch_test.go:122-167,227-286,288-350,352-421,494-549` verify rollback and commit.
   `OnBatchRequest` fired 1 time; nested record hooks (OnRecordCreateRequest, OnModelCreate, etc.) fire per sub-request
   normally (see event count expectations in tests).
9. Cascade delete/update in batch: deleting 2 records cascades to related records; events counts tested
   (`batch_test.go:494-549`).

---

## 12. SQL API

Route: `POST /api/sql`, group `RequireSuperuserAuth` (`apis/sql.go:21-25`). Guest 401, regular user 403.

### 12.1 Request & validation

Body (`apis/sql.go:53-61`):
```json
{"query":"select 1"}
```
- `query` required + `Length(0,5000)` (`validation_required` if empty, `validation_length_too_long` if >5000;
  test 5001 chars -> 400 `data.query` error; 5000 chars query returns 200 — test uses 4985-char literal total query
  length 5000).
- Bind error -> `firstApiError(err, 400 "An error occurred while loading the submitted data.")` => 400 message
  `An error occurred while loading the submitted data.` `data:{}` (JSON syntax errors not ApiError).
- Validation error -> 400 `An error occurred while validating the submitted data.` with data validation map.
- Additional in-handler superuser guard -> `403` default message.

### 12.2 Execution semantics

`executeQuery(app, query, maxRows=1000)` (`apis/sql.go:16-19,63-194`):
- Trim whitespace; empty -> error `empty query` -> 400 `Failed to execute query. Raw error:\nempty query` `data:{}`.
- Write detection: `ucQuery := strings.ToUpper(query)`; if not prefixed `SELECT`, check known write prefixes:
  `INSERT`, `CREATE`, `UPDATE`, `DELETE`, `DROP`, `DETACH`, `ALTER`, `REPLACE` (`lines 76-99`).
- Timeout context 3 minutes (`runSQLMaxTimeout`), created from `context.Background()` (not request/app context).
- `execTime` measured in ms via defer (`time.Since(now).Milliseconds()`).
- Write path (`lines 119-140`):
  - Executes inside `app.RunInTransaction` using `txApp.NonconcurrentDB().NewQuery(query).WithContext(ctx).Execute()`.
    Multiple semicolon-separated statements allowed; affected rows from the final statement via `RowsAffected()`
    (errors fetching affected rows only logged debug). Transaction rollback on any error.
  - Response shape: `columns: []`, `rows: []`, `affectedRows` int, `execTime` int. Test single `create table` ->
    affectedRows 0; `create table; insert` -> affectedRows 1, row count 1; `...;invalid` -> 400 and table not created.
- Read path (any query not matching write prefixes; usually SELECT):
  - `app.ConcurrentDB().NewQuery(query).WithContext(ctx).Rows()`; rows closed after.
  - Gets `rows.ColumnTypes()` -> column list `{name, type: DatabaseTypeName(), nullable: bool}` (`Nullable` returns
    false if unknown; SQLite expression test returns `nullable:true` for `select 1`).
  - Scans each row into `*string` pointers; non-null values become JSON strings, SQL NULL becomes `null`.
  - Reads at most `maxRows = 1000` rows (breaks once len == 1000; no truncation marker in response).
  - Multiple SELECT statements return only the last statement's columns/rows (test `select 1;select 2` -> columns
    `[{"name":"2","type":"","nullable":true}]`, rows `[["2"]]`, `apis/sql_test.go:196-214`).
  - Response: `affectedRows: 0`, `columns: [...]`, `rows: [[...]]`, `execTime` ms. Empty result arrays `[]`.
- Execution error -> `400 Failed to execute query. Raw error:\n<err.Error()>` `data:{}` (test invalid SQL checks
  `"Raw error:"` and `SQL logic error`; rollback test checks same).
- Success `200 OK`. No app hooks fired; examples/tests `apis/sql_test.go:11-220`.

Example read response:
```json
{
  "execTime": 0,
  "affectedRows": 0,
  "columns": [{"name":"1","type":"","nullable":true}],
  "rows": [["1"]]
}
```
Example write response:
```json
{
  "execTime": 1,
  "affectedRows": 1,
  "columns": [],
  "rows": []
}
```

---

## 13. Installer flow (first superuser)

There is no dedicated installer REST endpoint. Flow (`apis/installer.go`, `apis/serve.go:261-269`,
`core/record_model_superusers.go`, `core/record_tokens.go`):

1. `Serve` sets `serveEvent.InstallerFunc = DefaultInstallerFunc` unless overridden; `ServeEvent.Listener` bound
   before installer starts (`apis/serve.go:209-269`; `core/events.go:114-130`).
2. After listener bound, `loadInstaller` runs fire-and-forget (`apis/serve.go:261-269`):
   - `needInstallerSuperuser(app)` returns `true` iff `CountRecords("_superusers", email != "__pbinstaller@example.com") == 0`
     (`installer.go:63-69`). If `installerFunc == nil` or not needed -> no-op.
   - `findOrCreateInstallerSuperuser`: finds superuser by email `core.DefaultInstallerEmail = "__pbinstaller@example.com"`
     (`core/record_model_superusers.go:14-16`); if missing creates new `_superusers` record, sets email to that,
     `SetRandomPassword()`, saves (`installer.go:71-94`).
3. `DefaultInstallerFunc(app, systemSuperuser, baseURL)` (`installer.go:25-44`):
   - If `ui.DistDirFS == nil` (no bundled UI): prints magenta hint
     `You can create your first superuser by running: <executable> superuser upsert EMAIL PASS` and returns nil
     (`executable` is `go run .` when run via go run, else `os.Args[0]`; `installer.go:96-102`).
   - Otherwise generates a static auth token valid 30 minutes:
     `systemSuperuser.NewStaticAuthToken(30 * time.Minute)`.
     Static auth token = HS256 JWT claims `{type:"auth", id:<id>, collectionId:<_superusers id>, refreshable:false,
     exp:now+30m}`, signed with `record.TokenKey() + collection.AuthToken.Secret` (`core/record_tokens.go:36-63`).
   - Builds URL `<baseURL without trailing slash>/_/#/pbinstall/<token>` (`installer.go:31-37`) and tries
     `osutils.LaunchURL(url)` (errors ignored); prints the URL in bold cyan with fallback CLI instruction.
4. The installer UI is expected to load the token into auth store and call normal Web APIs (e.g. create a superuser
   via collections API; exact UI implementation not in Go source — **UNVERIFIED**). When a non-installer superuser
   is created, a hook on `OnRecordCreateExecute("_superusers")` deletes the installer record
   (`core/record_model_superusers.go:48-83`). The installer record cannot have password reset emails sent
   (`OnMailerRecordPasswordResetSend` error `cannot reset the password for the installer superuser`, lines 75-86).
5. Superuser protections: deleting the last remaining superuser is rejected by `OnRecordDelete("_superusers")` with
   `400 You can't delete the only existing superuser` (`record_model_superusers.go:18-42`); superuser records are
   always marked verified on create/update execute; `_superusers` collection name cannot change, OAuth2 disabled,
   password auth forced on, OTP requires MFA (`lines 88-120`).

---

## 14. Hooks / events fired summary (other APIs)

Event hook ticket names are exposed on `core.App` getters (`core/base.go:963-979,1177-1215,1321`):

| Endpoint / action | App hooks fired (beyond request logging/model validation hooks of saved models) | Source |
|---|---|---|
| `GET /api/settings` | `OnSettingsListRequest` (1) | `apis/settings.go:30-38` |
| `PATCH /api/settings` | `OnSettingsUpdateRequest` (1); then `Save` fires `OnModelUpdate`, `OnModelValidate`, `OnModelUpdateExecute`, `OnModelAfterUpdateSuccess` or `OnModelAfterUpdateError`, and on success `OnSettingsReload` (1) | `apis/settings.go:61-75`; `core/settings_model.go:33-61`; `settings_test.go:144-224` |
| `POST /api/settings/test/s3` | none (form only) | `apis/settings.go:78-98` |
| `POST /api/settings/test/email` | `OnMailerSend` + template hook (`OnMailerRecordVerificationSend`, `OnMailerRecordPasswordResetSend`, `OnMailerRecordEmailChangeSend`, `OnMailerRecordOTPSend`, auth alert) on send | `forms/test_email_send.go:103-117`; `settings_test.go:419-534` |
| `POST /api/settings/apple/generate-client-secret` | none | `apis/settings.go:122-145` |
| `GET /api/logs`, `GET /api/logs/{id}`, `GET /api/logs/stats`, `DELETE /api/logs` | none | `apis/logs.go`; `logs_test.go` |
| `GET /api/health` | none | `apis/health.go`; `health_test.go` |
| `POST /api/backups` | `OnBackupCreate` (1, inside `CreateBackup` after handler validates; not fired if active/pending/validation failure) | `core/backup_create.go:76-131`; `backup_test.go:158-208` |
| `GET /api/backups`, `POST /api/backups/upload`, `GET /api/backups/{key}`, `DELETE /api/backups/{key}` | none | `apis/backup*.go`; `backup_test.go` |
| `POST /api/backups/{key}/restore` | `OnBackupRestore` fires asynchronously after 1s inside `RestoreBackup` (if restore starts) | `apis/backup.go:146-157`; `core/backup_restore.go:57-63` |
| `GET /api/crons`, `POST /api/crons/{id}` | none | `apis/cron.go`; `cron_test.go` |
| `POST /api/files/token` | `OnFileTokenRequest` (1; can mutate `event.Token`) | `apis/file.go:73-82`; `file_test.go:42-84` |
| `GET /api/files/{collection}/{recordId}/{filename}` | `OnFileDownloadRequest` (1 on success; can inspect/modify `ServedPath`, `ServedName`, `ThumbError`, headers; not fired for pre-handler 404s/rate-limit) | `apis/file.go:156-216`; `file_test.go:172-489` |
| `GET /api/realtime` | `OnRealtimeConnectRequest` (1); `OnRealtimeMessageSend` (1 for PB_CONNECT + 1 per message delivered) | `apis/realtime.go:68-165`; `realtime_test.go:22-109` |
| `POST /api/realtime` | `OnRealtimeSubscribeRequest` (1; after validation/client/auth checks) | `apis/realtime.go:210-234`; `realtime_test.go:111-479` |
| `POST /api/batch` | `OnBatchRequest` (1, after body/form validation and before processing); each sub-request triggers the normal record request/model hooks inside the transaction | `apis/batch.go:151-168`; `batch_test.go:116-120,192-214` |
| `POST /api/sql` | none | `apis/sql.go`; `sql_test.go` |
| Realtime broadcasts (side effect of any model create/update/delete) | triggers `OnRecordEnrich` per delivered subscription record; broadcast itself hooked on `OnModelAfterCreateSuccess`, `OnModelAfterUpdateSuccess`, `OnModelDelete`, `OnModelAfterDeleteSuccess`, `OnModelAfterDeleteError`, plus auth-state maintenance on collection/record update/delete hooks | `apis/realtime.go:316-513,580-759,829-887`; `realtime_test.go:580-693` |

---

## 15. Tests as behavior fixtures (reference index)

| Area | Test files |
|---|---|
| Settings list/set/test/s3/email/apple | `apis/settings_test.go` |
| Settings model defaults/masking/validation/rate rule matching | `core/settings_model_test.go` |
| Realtime connect/subscribe/broadcast/auth maintenance | `apis/realtime_test.go` |
| Subscriptions client/broker/message unit tests | `tools/subscriptions/*_test.go` |
| Files token/download/thumbs/protected/rate-limit/HEAD | `apis/file_test.go`; `core/field_file_test.go` |
| File field normalization/serving thumbs | `tools/filesystem/filesystem.go` (no direct API tests beyond file_test) |
| Logs list/view/stats/truncate | `apis/logs_test.go`; `tests/dynamic_stubs.go:115-147` |
| Health guest/user/superuser | `apis/health_test.go` |
| Backups list/create/upload/download/delete/restore | `apis/backup_test.go`; `core/backup_test.go`; `core/backup_create.go` |
| Crons list/run | `apis/cron_test.go`; `tools/cron/*_test.go` |
| Batch API all scenarios | `apis/batch_test.go`; `core/event_request_batch_test.go` |
| SQL API | `apis/sql_test.go` |
| Middleware body limit/rate limit/CORS/gzip | `apis/middlewares_body_limit_test.go`, `middlewares_rate_limit_test.go`, `middlewares_cors_test.go`, `middlewares_gzip.go` |
| Router/error semantics | `tools/router/error_test.go`, `tools/router/router_test.go`, `tools/router/event_test.go` |
| Activity logger/request log attrs | `apis/middlewares_test.go`, `tools/logger/batch_handler_test.go` |
