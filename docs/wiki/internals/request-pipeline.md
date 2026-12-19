# Request pipeline

Source: `src/coronet/apis/server.nim`, `src/coronet/apis/base.nim`, `src/coronet/apis/llms.nim`, `src/coronet/apis/middlewares.nim`, `src/coronet/apis/helpers.nim`, `src/coronet/core/request.nim`, `src/coronet/core/types.nim`, `src/coronet/tools/router.nim`, `src/coronet/tools/hook.nim`, `src/coronet/apis/records_crud.nim`, `src/coronet/tenants.nim` (multi-tenant resolver)

An HTTP request enters through `apis/server.nim`, is wrapped in a `RequestEvent`, matched by the router, and passed through a priority-ordered middleware chain that ends in the route handler (or a 404/405 handler). Handlers run synchronously, write to a `Response`, or install an async stream callback for SSE and file downloads.

## From socket to RequestEvent

`listenAndServeResolved(resolver, address, maxBody = DefaultMaxBody)` uses `newAsyncHttpServer` from the vendored `src/coronet/vendor/asynchttpserver.nim` (the stdlib module with the `411` for bodiless POSTs removed) with `(reuseAddr = true, maxBody = 256 * 1024 * 1024)` (`DefaultMaxBody`). For each accepted request, `handleHttpResolved` builds a `Request` (method, path, query, headers, body, `remoteIp` from the socket peer) and then calls the **request resolver**:

```nim
type RequestResolver* = proc (httpMethod, hostHeader, path,
                              rawQuery: string): ResolvedRequest {.closure, gcsafe.}
```

Resolution happens **before any `RequestEvent` exists**, so it can only use operator configuration (never per-tenant `trustedProxy` settings, which do not exist yet). The `ResolvedRequest` outcome is one of:

| Outcome | Response |
|---|---|
| `roApp` | dispatch `app` at the (possibly rewritten) `path`, with `request.basePath` set to the stripped prefix (`""` when none); the optional `finish` callback runs once the response — including a stream — is fully written |
| `roRedirect` | 301 with the returned `Location` (multi-tenant prefix mode: `/t/<slug>` → `/t/<slug>/`, query kept) |
| `roNotFound` | PocketBase-shaped 404 JSON `"The requested resource wasn't found."` |
| `roUnavailable` / `roTooMany` | 503 `"Tenant temporarily unavailable."` / `"Too many active tenants, try again later."` |

An unexpected resolver exception is logged to stderr and answered with the generic 500. Single-tenant `listenAndServe(app, address, maxBody)` is a thin wrapper that uses `singleAppResolver(app)`: every request maps to the same app with the path unchanged, so single-tenant behaviour is identical to the pre-resolver design. The multi-tenant resolver lives in `src/coronet/tenants.nim` ([Multi-tenancy](../concepts/multi-tenancy.md)).

For the `roApp` case, `handleHttpResolved` then builds:

- `RequestEvent(app, request, response)` with a fresh `Response(status: 0, headers: newHttpHeaders())`.
- `Request` fields: uppercase `httpMethod`, `path` (rewritten by the resolver), `rawQuery`, decoded `query` pairs from `parseQueryString`, `headers`, `body`, `remoteIp` (socket peer hostname passed by asynchttpserver), `realIp` initialized from the same value, `pathParams` later filled by the router, `host`, `scheme: "http"`, `basePath` (stripped tenant prefix or `""`).
- `dispatch(app, e)` is called inside `{.cast(gcsafe).}`. The error adapter and response writer then send the response, and `finish()` runs last (in a `finally`).

`testRequest(app, method, url, body, headers)` performs the same pipeline in-process without sockets and returns the `Response`. If `body` is non-empty and no `Content-Type` header was supplied, it sets `application/json`. Stream responses are not executed in `testRequest`. A `TenantHost` has its own `testRequest(host, ...)` (`src/coronet/tenants.nim`) that goes through the tenant resolver first (Host header and/or prefix).

## Routing and matching

`app.router` is a `Router[RequestEvent]` (`tools/router.nim`). Patterns use literal segments, `{param}` single-segment parameters (decoded with `decodeUrl(seg, decodePlus = false)`), and `{path...}` rest wildcards allowed only as the last segment. Trailing slashes are ignored (`splitPath` strips trailing `/`).

Matching rules:

- Static segments beat parameter segments, which beat wildcards; comparison is lexicographic by segment specificity (static 3, param 2, wildcard 1), so registration order does not matter for specificity. For equal specificity, exact method match beats implicit HEAD→GET, which beats an any-method (`""`) route.
- `HEAD` matches `GET` routes as a fallback quality (2 vs 3 for exact method). `any` routes have empty `httpMethod`.
- Middlewares bound to groups along the matched route's chain (root → nested groups → route) are flattened using PocketBase's `Hook.Bind` semantics: a named middleware (`id != ""`) with the same id as an inherited middleware replaces it in place, while anonymous middlewares always append. Each middleware has an `id` and `priority`; flattened chains are stable-sorted ascending by priority (equal priorities preserve the resulting order). Middleware ids excluded at the route or relevant group level are removed. `unbindMw` removes from the relevant group/route and adds the id to excluded lists (recursively for groups); `bindMw` clears that id from excluded list when re-binding.
- A path match with no compatible method sets `methodMismatch = true`. `dispatch` then still runs the **root middlewares** only, with a final handler that raises 405 `"Method Not Allowed."`; if no route path matched at all, the same root chain runs and the final handler raises 404 `"The requested resource wasn't found."`. If a route matched, the chain is `matched.middlewares` + route action.

`runChain(e, middlewares, action)` uses the same continuation mechanism as hooks: every middleware receives the event and must call `e.next()` to continue; not calling `next()` stops the chain and prevents the action from running. Exceptions propagate out to `dispatch`. `e.nextFn` is saved/restored so nested chains work.

## Root middlewares and effective order

`registerApiRoutes(app, cfg)` (called once per app; guarded by `app.store["__routesRegistered"]`) binds these global middlewares once. Their priorities place them in this ascending execution order:

| Order | Middleware | Id | Priority | Behavior |
|---|---|---|---|---|
| 1 | CORS (`cors(cfg.allowedOrigins)`) | `pbCors` | -1041 | Adds `Vary: Origin`. OPTIONS with no Origin answers 204 immediately. For an Origin, matches it against configured origins (`*`, exact string, single-segment domain wildcard like `https://*.example.com` where scheme must match and component count/positions match, or a glob fallback `*`/`?` when origin length ≤ 261 and contains `://`). If matched, sets `Access-Control-Allow-Origin`; non-preflight calls `next()`. Preflight (OPTIONS) with matched origin adds `Vary: Access-Control-Request-Method`, `Vary: Access-Control-Request-Headers`, `Access-Control-Allow-Methods: GET,HEAD,PUT,PATCH,POST,DELETE`, echoes `Access-Control-Request-Headers` as `Access-Control-Allow-Headers`, and answers 204. Unmatched preflight also answers 204. |
| 2 | Activity logger (`activityLogger()`) | `pbActivityLogger` | -1040 | Records start time, calls `next()`, catches exceptions, logs after the chain and re-raises. Skips when `logs.maxDays == 0`; skips successful requests (2xx/3xx with no/ignorable error) when `e.store["__skipSuccessActivityLogger"]` is set (realtime GET, OAuth2 redirect routes, `/api/logs` group). Details below. |
| 3 | Panic recover (`panicRecover()`) | `pbPanicRecover` | -1030 | Pass-through `e.next()`. Actual exception conversion happens in `dispatch`/`handleException`. |
| 4 | Load auth token (`loadAuthToken()`) | `pbLoadAuthToken` | -1020 | If `e.auth` is nil, reads the `Authorization` header via `bearerToken()` (strips optional case-insensitive `Bearer ` prefix and surrounding whitespace) and calls `findRecordByToken(app, token, "auth")`; a valid token sets `e.auth` to the record, invalid/expired tokens are ignored. |
| 5 | Superuser IP whitelist (`superuserIPsWhitelist()`) | `pbSuperuserIPsWhitelist` | -1015 | If `e.auth` is a superuser and `settings.superuserIPs` is non-empty and `realIp(e)` is not in the list (IP or CIDR), raises 403 `"You are not allowed to perform this request."`. |
| 6 | Security headers (`securityHeaders()`) | `pbSecurityHeaders` | -1010 | Sets `X-XSS-Protection: 1; mode=block`, `X-Content-Type-Options: nosniff`, `X-Frame-Options: SAMEORIGIN`, `Cross-Origin-Opener-Policy: same-origin`, then `next()`. |
| 7 | Rate limit (`rateLimit()`) | `pbRateLimit` | -1000 | When `settings.rateLimits.enabled` and the request is not superuser-authenticated and the client IP is not in `excludedIPs`: searches rules by labels `["<METHOD> <path>", "<path>"]` with audience list `["", "@auth"]` for authenticated records or `["", "@guest"]` for guests. Uses the first exact label match or prefix rule (label ending `/` matches against the first search label with trailing slash prefix check). Consumes one token per `(label, audience)` limiter in `app.store["__pbRateLimiters__"]` keyed by client IP; fixed window resets when `now - start >= duration`; when exhausted raises 429 `"Too Many Requests."`. |
| 8 | Body limit (`bodyLimit(32 * 1024 * 1024)`) | `pbBodyLimit` | -990 | If `request.body.len > 32 MiB`, raises 413 `"Request entity too large."`. A route-level `pbBodyLimit` (same id) replaces this inherited middleware. |
| 9 | Reject unknown token (`rejectUnknownToken()`) | `pbRejectUnknownToken` | 9999 | After all normal middleware/handler levels? It runs near the end of the chain (priority 9999), before the route action and route-level middlewares with lower priorities. If `e.auth` is nil and an `Authorization` header token is present (non-empty `bearerToken`), raises 401 `"Missing or invalid authentication."`. |

Notes:

- The `pbRateLimit` middleware is **excluded** on the record CRUD route group (`/api/collections/{collection}/records`), because per-collection rate limiting (collection tag rules like `collection:create` and `*:auth` etc.) is implemented inside record/auth handlers and their route middlewares. Auth routes additionally bind `collectionRateLimitMw` with tags like `authWithPassword`, `auth`, etc. and route restrictions (for example `requireSameCollectionContextAuthMw` on auth-refresh and request-email-change; `requireSuperuserAuthMw` on impersonate). All share the limiter store.
- `/api/backups/upload` and `/api/batch` unbind the global `pbBodyLimit` (batch enforces its own).
- POST/PATCH `/api/collections/{collection}/records` bind a route-level `pbBodyLimit` (same id, priority -990) that **replaces** the inherited global 32 MiB middleware in place (named middlewares with the same id replace each other, PocketBase `Hook.Bind` semantics) and computes 32 MiB + per-file `maxSize` (default 5 MiB) × `maxSelect` (default 1) + JSON `maxSize` (default 1 MiB) / editor `maxSize` (default 5 MiB). Missing collections return 404 `"Missing or invalid collection context."` (unless batch); exceeding raises 413 `"Request entity too large."`.
- Route groups bind priority-0 auth middlewares: `/api/collections` superuser; `/api/settings`, `/api/logs`, `/api/crons` superuser (`401 "The request requires valid record authorization token."` guest; `403 "The authorized record is not allowed to perform this action."` non-superuser); `/api/files/token` `requireAuth()`; `/api/backups` superuser except download; auth routes public except impersonate; realtime GET and `/api/logs` bind skip-success-log; root `/llm.txt`, `/llms.txt`, `/llms-full.txt` are public with root middlewares.

`requireAuth(collections...)` raises 401 when unauthenticated and 403 if an allowed collection list is supplied and the auth record's collection name is not in it. `requireSuperuserOrOwnerAuth` (auth record id must equal path param, default `id`) and `requireSameCollectionContextAuth` (auth record must belong to the `{collection}` path param's collection) raise the corresponding 401/403 messages.

## IP resolution

`apis/helpers.nim`:

- `remoteIp(e)` returns the direct socket peer IP (`request.remoteIp`, falling back to `realIp`), stripped of port/brackets and normalized to Go-style expanded IPv6 when parseable; otherwise `"invalid IP"` for empty or the raw string.
- `realIp(e)` honors `settings.trustedProxy`: it iterates configured header names in order, reads the last value of each header (`headers.table` case-insensitive lookup), splits comma-separated values, and picks the first parseable IP from the left if `useLeftmostIP` is true, otherwise the first parseable IP from the right. If no trusted header yields an IP, falls back to `request.realIp` (or `remoteIp`).
- `isIPInList(ipsOrSubnets, ip)` matches exact IPs or CIDR subnets (IPv4 0–32, IPv6 0–128; invalid entries ignored).

The `trustedProxy` settings are used for rate limiting, superuser IP restrictions, logs (`userIP`) and health information.

## Body parsing and request info

`RequestEvent` lazily parses the body once on first `e.body` / `e.files` access (`parseBody`), mirroring PocketBase's `router.Event.BindBody`:

- The raw `Content-Type` header is matched by prefix (case-sensitive, as Go `strings.HasPrefix`), not split/lower-cased.
- Empty body → empty `bodyData` object for any content type.
- `application/json` prefix: parsed with `std/json`; invalid JSON or a non-object top-level value raises 400 `"Failed to load the submitted data due to invalid formatting."`. An empty `Content-Type` with a non-empty body is treated as unsupported, not as JSON.
- `multipart/form-data` prefix: boundary from `Content-Type`; malformed multipart raises the same 400. Form fields become string values in `bodyData` (repeated keys become arrays). Multiple uploaded files are stored in `bodyFiles` with their field name, filename, content type and content. A form field named `@jsonPayload` is parsed as JSON (must be an object) and its keys are merged into `bodyData` (PocketBase/JS SDK batch format); invalid JSON there also raises the same 400.
- `application/x-www-form-urlencoded` prefix: parsed with `+`/`%XX` decoding into repeated-key-aware string values.
- `text/xml` / `application/xml` prefix: XML parsed into a JSON object for struct-form endpoints; capitalized child tags map to lower-camel keys (plus `mfaId`, `OTPId`→`otpId`), lowercase tags ignored, nested/repeated elements become objects/arrays. Invalid XML raises the same 400 formatting error. `POST /api/collections` replaces `bodyData` with `{"fields": "invalid xml collection binding"}` to mimic PocketBase's second-bind failure. Record `RequestInfo` map binding rejects XML with default 400.
- Any other non-empty body raises 400 `"Unsupported Content-Type."` and sets `e.store["__pbUnsupportedContentType"]`. Handlers wrap/preserve it like PocketBase's `firstApiError`: record CRUD and most auth routes preserve; settings/backups/collections/batch wrap; `handleException` preserves it for auth paths whose PB handlers use `firstApiError`.

`requestInfo(e)` builds the `@request.*` context used by API rules:

| Field | Value |
|---|---|
| `httpMethod` | Request method |
| `context` | Defaults to `"default"` (auth flows set values like `"oauth2"`, `"otp"`, `"password"`, protected files `"protectedFile"`, realtime `"realtime"`) |
| `query` | First value per query parameter (decoded) |
| `headers` | All headers keyed by lower-cased name with `-` replaced by `_` (first value per key) |
| `body` | Parsed body object; parse errors (`ApiError`) are ignored leaving empty body; a non-empty XML body raises the default 400 map-bind error; uploaded files add their field name with the filename string (repeated keys arrays) |
| `auth` | `e.auth` record or nil |

`bearerToken(e)` returns the `Authorization` header trimmed, removing a leading case-insensitive `Bearer ` prefix (if length > 7). `isSuperuserAuth(e)` is `e.auth.isSuperuser`.

## Response writing

Response helpers on `RequestEvent` (`core/request.nim`):

| Helper | Behavior |
|---|---|
| `json(e, status, data)` | Applies `?fields=` picking exactly once to **every** 2xx JSON response when the query param is present. If `data` looks like a paginated search result (an object with exactly 5 keys `page`, `perPage`, `totalItems`, `totalPages` as integers and `items` as an array), only `items` is passed through `pickFields`; otherwise the whole object is picked. Picker errors raise the default 400 ApiError. Sets status, `Content-Type: application/json`, writes `$data` (or `"null"` for nil), marks written. |
| `str(e, status, data)` | Sets status/body; sets `Content-Type: text/plain; charset=utf-8` if not already set. |
| `html(e, status, data)` | Sets `Content-Type: text/html; charset=utf-8` then writes via `str`. |
| `blob(e, status, contentType, data)` | Sets `Content-Type` then writes via `str`. |
| `noContent(e, status = 204)` | Sets status, empty body, marks written. |
| `redirect(e, status, url)` | Sets status, `Location`, empty body, marks written. |
| `stream(e, status, contentType, fn)` | Sets status, optional content type, stores the async callback in `Response.stream`, marks written. The server later sends headers and awaits the stream. |

Header/query access: `e.setHeader(key, value)`, `e.pathParam(name)`, `e.queryParam(name)` (first decoded value or `""`), `e.hasQueryParam(name)`, `e.header(name)` (case-insensitive `HttpHeaders.getOrDefault`), `e.contentType()`.

When `dispatch` finishes and `response.written` is still false, it sets `response.status = 204`. For HTTP writes, `writeResponseTo` defaults status 0 to 200, sends streams with `Connection: close` if unset and closes the socket afterwards, or calls `req.respond(HttpCode(status), body, headers)`. `HEAD` requests get a manually written status line and headers including `Content-Length` equal to the body length, with no body. For `stream` responses, the headers are written directly; file downloads write chunks (`StreamChunkSize = 64 KiB` in `apis/files.nim`).

## Error conversion

`writeError(e, status, message, data)` clears any `stream` callback and writes JSON `{"data": data or {}, "message": message, "status": status}` using `e.json` (so error responses bypass 2xx `?fields=` picking). `errorJson` normalizes the top-level message and every nested `message` string in `data` with `sentenize` (trim, uppercase first character, append `.` unless the text ends with `.`, `?` or `!`), matching PocketBase's `NewApiError` and validation-leaf serialization.

`handleException(e, err)` in `dispatch`:

- `ApiError`: status from the error, message normalized by `errorJson`/`sentenize`, data from the error. When `e.store["__pbUnsupportedContentType"]` is set and the path is an auth route whose PocketBase handler uses `firstApiError`, the 400 `"Unsupported Content-Type."` message is preserved even for handlers that wrap bind errors.
- `ValidationError`: 400, `"An error occurred while validating the submitted data."`, data = `err.errors` (nested messages sentenized by `errorJson`).
- Anything else (including `Defect` caught separately in `dispatch`): prints details to stderr only when `app.config.isDev`, and writes 500 `"Something went wrong while processing your request."`.

If a handler raises after writing part of a response, `writeError` replaces the body/status; note the `stream` field is cleared so the server sends JSON instead.

## Activity logging

`activityLogger` logs one entry per request after the chain completes or fails:

- Skips when `settings.logs.maxDays == 0`.
- Status comes from the response if non-zero; otherwise from the exception status (ApiError status or 500) or 200 if no error.
- `isOKState = status < 400 and status > 199 and (no error or benign error)`. Benign errors are messages containing `http2: request body closed due to handler exiting`, `http2: stream closed`, `write: broken pipe`, or `write error: client disconnected`; for these when status is OK, the error message gets `" (often benign, see #8361)"` appended.
- If `isOKState` and `e.store` has `"__skipSuccessActivityLogger"`, nothing is logged. Non-2xx/3xx requests are logged regardless (including 4xx/5xx).
- Builds `data` object:
  - `type: "request"`, `url`: path + `?rawQuery` truncated to 3000 characters, `method` truncated 50, `referer` truncated 2000, `userAgent` truncated 2000.
  - If there is an error: `error` = exception message (with benign suffix when applicable); for `ApiError`, `details` = `apiErr.data` copy if non-empty, otherwise `null`. (PocketBase instead stores wrapped Go error text in `details`; see [Compatibility](compatibility.md).)
  - `status`, and `execTime` in milliseconds as a float from `epochTime() - started`.
  - `meta` = `e.store["pbLogMeta"]` if set.
  - `auth` = authenticated record's collection name (or `""`); `authId` = auth record id only when `settings.logs.logAuthId` is true. If unauthenticated, `auth` is `""`.
  - When `settings.logs.logIP` is true (default true): `userIP` = `realIp(e)`, `remoteIP` = `remoteIp(e)`.
- Message is `METHOD <decoded requestUri>` (falls back to raw URI on decode errors). Level is INFO (0) when `isOKState`, otherwise ERROR (8).
- `core.logs.log` buffers the entry (with `__created` timestamp) and writes to `_logs` on flush; entries below `settings.logs.minLevel` or when `maxDays <= 0` are dropped.

Note that a successful request to a route that writes a 400/500 validation response returns normally (the error is caught by handlers and converted to a response) or raises ApiError; activity logger logs the effective status and level accordingly.

## Streaming and realtime

- `Response.stream` is used by `GET /api/realtime` for the SSE connection and by file downloads. In `writeResponseTo`, stream responses write the status line and headers manually, set `Connection: close` unless already present, await the stream callback with the client socket, catch `CatchableError` silently, then close the socket.
- File tokens (`POST /api/files/token`) return a JWT with type `file` for authenticated records; the handler triggers `onFileTokenRequest` whose final callback writes `{"token": ev.token}`. `GET /api/files/{collection}/{recordId}/{filename}` handles `?thumb=`, `?download=1`, `?token=` and triggers `onFileDownloadRequest` with a final stream-writing callback.
- Realtime clients are stored on `app.realtimeClients`; record/collection after-success hooks broadcast events to subscribed clients and run per-client API rule checks and `onRealtimeMessageSend` hooks. See [Realtime](../concepts/realtime.md).

## See also

- [Architecture](architecture.md)
- [Database layer](database.md)
- [Hook system](hook-system.md)
- [HTTP API overview](../api/overview.md)
- [API rules](../concepts/api-rules.md)
- [Multi-tenancy](../concepts/multi-tenancy.md)
- [Realtime](../concepts/realtime.md)
- [Files and thumbnails](../concepts/files-and-thumbnails.md)
- [Compatibility with PocketBase](compatibility.md)
