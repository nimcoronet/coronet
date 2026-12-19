# Routing and middlewares
Source: `src/coronet/tools/router.nim`, `src/coronet/apis/server.nim`, `src/coronet/apis/base.nim`, `src/coronet/apis/llms.nim`, `src/coronet/core/request.nim`, `src/coronet/apis/middlewares.nim`, `src/coronet/apis/helpers.nim`, `src/coronet/core/types.nim`

Coronet's HTTP layer is a synchronous request pipeline on top of one
`std/asyncdispatch` event loop. `app.router` is a generic `Router[RequestEvent]`:
groups and routes hold middlewares, and a request is matched to one route, then its
flattened middleware chain plus action are run with the same `e.next()` continuation
mechanism as hooks.

## Router types and registration

```nim
type
  Middleware*[T] = object
    id*: string
    priority*: int
    fn*: proc (e: T) {.closure.}

  Route*[T] = ref object
    httpMethod*: string
    pattern*: string
    action*: proc (e: T) {.closure.}
    middlewares*: seq[Middleware[T]]
    excludedMiddlewares*: seq[string]

  RouterGroup*[T] = ref object of RootObj
    prefix*: string
    middlewares*: seq[Middleware[T]]
    excludedMiddlewares*: seq[string]
    # childRoutes, childGroups, childOrder

  Router*[T] = ref object of RouterGroup[T]

  MatchResult*[T] = object
    found*: bool
    methodMismatch*: bool
    route*: Route[T]
    params*: seq[(string, string)]
    middlewares*: seq[Middleware[T]]
```

| Proc | Signature | Behaviour |
|---|---|---|
| `newRouter` | `proc newRouter*[T](): Router[T]` | Creates an empty root router |
| `group` | `proc group*[T](g: RouterGroup[T], prefix: string): RouterGroup[T] {.discardable.}` | Creates a child group with a prefix; group prefixes are joined to route patterns. Returns the child group |
| `route` | `proc route*[T](g: RouterGroup[T], httpMethod, pattern: string, action: proc (e: T)): Route[T] {.discardable.}` | Registers a route. `httpMethod = ""` means any method. Validates the pattern |
| `get`/`post`/`patch`/`put`/`delete`/`head`/`options`/`search` | `proc get*[T](g: RouterGroup[T], pattern: string, action: proc (e: T)): Route[T] {.discardable.}` (same for the others with their HTTP method) | Convenience wrappers around `route` |
| `any` | `proc any*[T](g: RouterGroup[T], pattern: string, action: proc (e: T)): Route[T] {.discardable.}` | Route with method `""` (matches any method, including non-standard ones) |
| `bindMw` | `proc bindMw*[T](g: RouterGroup[T], mw: Middleware[T]): RouterGroup[T]`; also for `Route[T]` and `Router[T]` | Appends middleware to that scope and removes its id from that scope's excluded list |
| `bindFn` | `proc bindFn*[T](g: RouterGroup[T], fn: proc (e: T)): ...`; also for `Route[T]` and `Router[T]` | Shorthand for binding an anonymous `Middleware` with `id = ""`, `priority = 0` |
| `unbindMw` | `proc unbindMw*[T](g: RouterGroup[T], id: string): RouterGroup[T]`; also for `Route[T]` and `Router[T]` | Removes middleware with `id` from that scope; for a group/router it recursively removes it from children and adds `id` to excluded lists. Empty id is a no-op |
| `match` | `proc match*[T](r: Router[T], httpMethod, path: string): MatchResult[T]` | Finds the best matching route and computes its middleware chain |
| `runChain` | `proc runChain*[T: HookEvent](e: T, middlewares: seq[Middleware[T]], action: proc (e: T))` | Runs middlewares in order then `action` with `e.next()`; stops if a middleware omits `next()`; restores `e.nextFn` |

### Patterns and matching

- Paths are split on `/`; trailing slashes are ignored (`"/a/"` and `"/a"` match the
  same pattern). A leading `/` is optional in patterns.
- Pattern segments are static (`items`), parameter (`{id}` — matches one non-empty
  segment), or wildcard (`{path...}` — must be the last segment; matches the rest of
  the path, possibly empty). A wildcard anywhere else raises `ValueError` when the
  route is registered.
- Captured path parameter values are URL-decoded (`decodeUrl(..., decodePlus = false)`)
  and stored in `Request.pathParams` by `dispatch`; read them with `e.pathParam(name)`.
- Specificity: a static segment beats a parameter (rank 3 vs 2), and a parameter beats
  a wildcard (rank 1); patterns are compared segment by segment. If one pattern is a
  strict prefix of another, the shorter pattern wins when all compared ranks tie (so a
  static route that ends there beats a wildcard capturing an empty remainder).
- Method quality: exact method match (3) beats implicit `HEAD` → `GET` (2), which beats
  an any-method route (1). Routes with equal specificity and quality keep the first
  registered route.
- `MatchResult.methodMismatch` is `true` when a route path matched but no method
  matched (for example `POST /api/health` when only GET/HEAD exist); `dispatch` turns
  that into `405 "Method Not Allowed."`. Otherwise unmatched paths become
  `404 "The requested resource wasn't found."`.
- Middleware chain order: collect root router -> nested groups -> route middlewares.
  Named middlewares (`id != ""`) follow PocketBase `loadMux`/`Hook.Bind` semantics:
  the same `id` **replaces** the earlier middleware in place (e.g. route-level
  `pbBodyLimit` replaces the global one); anonymous middlewares append. Parent
  middleware is skipped if excluded by its own, the innermost group's, or the
  route's excluded list; innermost-group middleware if excluded by that group or
  the route; route middleware if excluded by the route. Empty ids cannot be
  excluded. The result is stable-sorted by ascending `priority`. See
  `flattenMiddlewares` in `src/coronet/tools/router.nim`.

## Request dispatch and errors

`dispatch(app, e)` never raises:

1. Matches `e.request.httpMethod` and `e.request.path`.
2. On a match, sets `e.request.pathParams = result.params` and executes
   `runChain(e, result.middlewares, result.route.action)`.
3. If not found, runs the root middlewares with a final action that raises 405
   (`Method Mismatch`) or 404.
4. If the handler chain finished without writing a response, sets `response.status =
   204`.
5. Catches `CatchableError` and `Defect`, calls `handleException`:

| Exception | Response |
|---|---|
| `ApiError` | `e.writeError(err.status, message, data)`; `errorJson` `sentenize`s the message and every nested `message` in `data` (trim, uppercase first char, append `.` unless ending `.?!`). Body: `{"data": ..., "message": ..., "status": <int>}` |
| `ValidationError` | HTTP 400, `"An error occurred while validating the submitted data."`, `data = err.errors` (leaf messages sentenized) |
| any other exception/defect | HTTP 500, `"Something went wrong while processing your request."`; when `app.config.isDev`, prints the error message and stack trace to stderr |

`errorJson(status, message, data)` builds the error object; `writeError(e, status,
message, data = nil)` clears any response stream and writes it through `e.json`.

### `RequestEvent` and the request object

`RequestEvent` fields (`types.nim`): `app`, `request`, `response`, `auth: Record`,
`bodyData: JsonNode`, `bodyFiles: seq[UploadedFile]`, `store: Table[string, JsonNode]`.
Derived events add the fields listed in [Hooks reference](hooks.md).

`Request` (`types.nim`, built by `newRequest`/`handleHttp`): `httpMethod` (upper-case),
`path`, `rawQuery`, `query` (decoded `seq[(string, string)]` preserving order),
`headers`, `body`, `remoteIp`, `realIp` (initialized to `remoteIp`), `pathParams`,
`host`, `scheme`.

### Response writers (`coronet/core/request`)

| Proc | Behaviour |
|---|---|
| `setHeader*(e, key, value: string)` | Sets `e.response.headers[key] = value` |
| `json*(e, status: int, data: JsonNode)` | Applies `?fields=` once for 2xx non-nil `data`; paginated shapes (exact keys `page`, `perPage`, `totalItems`, `totalPages`, `items`) pick `items` only, others pick directly. Picker errors raise `badRequestError()` (400 default). Sets `Content-Type: application/json`, body `$data` (`"null"` when nil), `written = true` |
| `str*(e, status: int, data: string)` | Sets body, `written = true`; sets `Content-Type: text/plain; charset=utf-8` only if no header is already set |
| `html*(e, status: int, data: string)` | Sets `Content-Type: text/html; charset=utf-8`, then `str` |
| `blob*(e, status: int, contentType: string, data: string)` | Sets `Content-Type: contentType`, then `str` |
| `noContent*(e, status = 204)` | Sets status, empty body, `written = true` |
| `redirect*(e, status: int, url: string)` | Sets status, `Location: url`, empty body, `written = true` |
| `stream*(e, status: int, contentType: string, fn: StreamProc)` | Sets status, optional `Content-Type`, `response.stream = fn`, `written = true`. The server writes status + headers (adding `Connection: close` if absent), awaits `fn(sock)`, and closes the socket. `StreamProc = proc (sock: AsyncSocket): Future[void] {.closure, gcsafe.}` |

The `?fields=` picker (`coronet/tools/picker.nim`) supports comma-separated dot paths,
`*` wildcards, and `field:excerpt(max, withEllipsis?)` (strips HTML tags such as
`script`, `style`, `svg`, `img`, `form`, truncates to `max` runes, appends `"..."` when
truthy). `e.json()` catches picker errors and raises `badRequestError()` (default 400
`"Something went wrong while processing your request."`) on every JSON route.

### Request accessors and body parsing

| Proc | Behaviour |
|---|---|
| `pathParam*(e, name: string): string` | First path param with `name`, or `""` |
| `queryParam*(e, name: string): string` | First decoded query value for `name`, or `""` |
| `hasQueryParam*(e, name: string): bool` | Whether any query entry has `name` |
| `header*(e, name: string): string` | Header value (`HttpHeaders.getOrDefault(name).toString`), or `""` |
| `contentType*(e): string` | Lower-cased media type before the first `;`, trimmed |
| `isSuperuserAuth*(e): bool` | `e.auth.isSuperuser` |
| `parseQueryString*(q: string): seq[(string, string)]` | `decodeQuery(q)` |
| `parseBody*(e)` | Lazily parses `e.request.body` once into `bodyData` and `bodyFiles` (sets `parsedBodyFlag`) |
| `body*(e): JsonNode` | Calls `parseBody` and returns `bodyData` (always a `JObject`) |
| `files*(e): seq[UploadedFile]` | Calls `parseBody` and returns `bodyFiles` |
| `filesFor*(e, fieldName: string): seq[UploadedFile]` | Filters `files` by `fieldName` |
| `requestInfo*(e): RequestInfo` | Builds `RequestInfo` for rules: `httpMethod`, `context = "default"`, `query` (first value per key), `headers` (lower-cased, `-` → `_`, first value per key), `body` (parsed object plus uploaded filenames added to form values; parse errors ignored), `auth = e.auth`. Body is parsed lazily once |
| `bearerToken*(e): string` | `Authorization` header stripped; a leading `Bearer ` (case-insensitive, 7+ chars) is removed and the remainder trimmed |

Body parsing details (`parseBody`):

- Empty body: `bodyData = {}`, no files, any content type. Non-empty bodies match the
  **raw** `Content-Type` by case-sensitive prefix (like PocketBase `BindBody`), not
  lower-cased or split at `;`.
- `application/json` prefix: body must be a JSON **object**; invalid JSON or a
  non-object raises 400 `"Failed to load the submitted data due to invalid formatting."`.
  Non-empty body with empty `Content-Type` is unsupported, not JSON.
- `multipart/form-data` prefix: parses with `boundaryFromContentType`; malformed
  bodies raise the same 400. Scalar fields become strings; repeated keys become
  arrays; `@jsonPayload` is parsed as a JSON object and merged (invalid JSON → same
  400); files go to `bodyFiles` as `UploadedFile(fieldName, filename, contentType,
  content, originalName)`.
- `application/x-www-form-urlencoded` prefix: decoded string values, repeated keys
  become arrays.
- `text/xml` / `application/xml` prefix: parsed with `std/xmlparser` into an object;
  capitalized child tags map to lower-camel keys (`OTPId`→`otpId`, `mfaId` special),
  lowercase tags are ignored, nested/repeated elements become objects/arrays. Invalid
  XML → same 400. For `POST /api/collections`, `bodyData` is replaced with `{"fields":
  "invalid xml collection binding"}` to mimic PocketBase's second-bind failure.
- Any other non-empty body raises 400 `"Unsupported Content-Type."` and sets
  `e.store["__pbUnsupportedContentType"] = true`. Record CRUD and most auth handlers
  preserve that message; settings/backups/batch/collection import wrap it; the auth
  paths using `firstApiError` have it preserved by `handleException`. Record
  `prepareRequestInfo`/`requestInfo` reject non-empty XML with default 400 before
  `parseBody` (the map body cannot decode XML).

`remoteIp(e)` returns the normalized direct socket peer IP (IPv6 expanded to full
groups; stripped port/brackets). `realIp(e)` honors
`settings.trustedProxy.headers` and `useLeftmostIP` (first parseable IP from the header
when leftmost, otherwise the rightmost parseable IP), falling back to the peer IP.
`isIPInList(ipsOrSubnets, ip)` matches exact IPs or CIDR subnets.

## Built-in routes and middlewares

`registerApiRoutes(app, cfg = defaultServeConfig())` registers the standard surface
once per `App`:

- Binds the root middlewares listed below, in this registration order (their
  priorities determine execution order).
- Binds every API module under the `/api` route group: health, settings, collections,
  record CRUD, record auth/OAuth2, realtime, files, logs, crons, batch, backups; see
  the HTTP API reference in the wiki index.
- Binds root documentation routes `GET /llm.txt`, `/llms.txt`, `/llms-full.txt`
  (`bindLlmText`), controlled by `settings.llms.enabled` (see
  [HTTP API overview](../api/overview.md#documentation-routes)).
- Binds the admin UI at `GET /_/{path...}` (`/_` redirects 307 to `/_/`; assets under
  `assets/` are cached; other unmatched paths fall back to `index.html`; when no UI
  is embedded it serves an informational HTML page).
- Binds `GET /{path...}` for static files: if `cfg.publicDir` is non-empty and
  exists, `servePublicDir` serves files from it (path traversal rejected with 404,
  directories use `index.html`, extensionless missing paths use the root
  `index.html` when `indexFallback` is true); otherwise the route raises
  `notFoundError("File not found.")`.
- Route groups from API binders add their own middlewares and exclusions (for
  example, the record CRUD group unbinds `pbRateLimit` and uses an inline per-action
  rate-limit check plus a route-level dynamic body limit; `/api/batch` unbinds
  `pbBodyLimit` and checks `settings.batch.maxBodySize` itself; `/api/collections`
  binds a superuser guard on the group).

Routes you add to `app.router` before `serve` (or inside `onServe` by mutating
`e.router` before `e.next()`) automatically receive the root middlewares because
matching computes the chain from the router at request time.

### Root middlewares

| Id | Priority | Default exported constant | Behaviour |
|---|---|---|---|
| `pbCors` | `-1041` | `DefaultCorsMiddlewareId`, `DefaultCorsMiddlewarePriority` | `cors(allowOrigins)`; adds `Vary: Origin`; resolves allowed origin by exact match/`*`, single-segment `*` wildcard host matching, or glob fallback; sets `Access-Control-Allow-Origin`; for `OPTIONS` preflight responds 204 with `Access-Control-Allow-Methods: GET,HEAD,PUT,PATCH,POST,DELETE` and echoes `Access-Control-Request-Headers` as `Access-Control-Allow-Headers`; preflight with no allowed origin also returns 204 without CORS headers |
| `pbActivityLogger` | `-1040` | `DefaultActivityLoggerMiddlewarePriority`, `RequestEventKeyExecStart`, `RequestEventKeyLogMeta` | Times the request, catches/rethrows errors, and logs a `type: "request"` entry with method, decoded URL, referer, user agent, status, execTime, error/details, meta, auth collection, optional authId and user IPs. Skips successful (<400) requests when `__skipSuccessActivityLogger` is in `e.store`; skips everything when `logs.maxDays == 0` |
| `pbPanicRecover` | `-1030` | `DefaultPanicRecoverMiddlewarePriority` | Calls `e.next()`; exception-to-response conversion is actually done by `dispatch`'s try/except |
| `pbLoadAuthToken` | `-1020` | `DefaultLoadAuthTokenMiddlewareId`, `DefaultLoadAuthTokenMiddlewarePriority` | If `e.auth` is nil and a bearer token exists, resolves it with `findRecordByToken(app, token, TokenTypeAuth)`; sets `e.auth` when valid, otherwise leaves it nil |
| `pbSuperuserIPsWhitelist` | `-1015` | `DefaultSuperuserIPsWhitelistMiddlewareId`, `DefaultSuperuserIPsWhitelistMiddlewarePriority` | When `e.auth` is a superuser and `settings.superuserIPs` is non-empty, rejects requests from IPs not in the list/CIDRs with 403 `"You are not allowed to perform this request."` |
| `pbSecurityHeaders` | `-1010` | `DefaultSecurityHeadersMiddlewareId`, `DefaultSecurityHeadersMiddlewarePriority` | Sets `X-XSS-Protection: 1; mode=block`, `X-Content-Type-Options: nosniff`, `X-Frame-Options: SAMEORIGIN`, `Cross-Origin-Opener-Policy: same-origin` |
| `pbRateLimit` | `-1000` | `DefaultRateLimitMiddlewareId`, `DefaultRateLimitMiddlewarePriority` | When `settings.rateLimits.enabled` and not superuser: skips `excludedIPs`, searches rules by `METHOD path`, `path`, then prefix labels ending in `/`, with audiences `["", "@auth"]` or `["", "@guest"]`; fixed-window per client IP and rule in `app.store`; raises 429 `"Too Many Requests."` |
| `pbBodyLimit` | `-990` | `DefaultBodyLimitMiddlewareId`, `DefaultBodyLimitMiddlewarePriority`, `DefaultMaxBodyLimit = 32 MiB` | `bodyLimit(32 * 1024 * 1024)`; if `request.body.len > limit` raises `ApiError(413, "Request entity too large.")`. Overloads: `bodyLimit(limitBytes: int64)` and `bodyLimit(limitBytes: int)` |
| `pbRejectUnknownToken` | `9999` | `DefaultRejectUnknownTokenMiddlewareId`, `DefaultRejectUnknownTokenMiddlewarePriority` | If `e.auth` is nil but a bearer token was supplied, raises 401 `"Missing or invalid authentication."`; runs after all other middlewares (priority 9999) but before the route action |

Additional exported middlewares (used by routes or available to your own routes):

| Proc | Id | Behaviour |
|---|---|---|
| `requireGuestOnly()` | `pbRequireGuestOnly` | Non-guest gets 400 `"The request can be accessed only by guests."` |
| `requireAuth(collections: varargs[string])` | `pbRequireAuth` | Guest gets 401 `"The request requires valid record authorization token."`; if collection names are given and `e.auth.collection.name` is not one of them, 403 `"The authorized record is not allowed to perform this action."` |
| `requireSuperuserAuth()` | `pbRequireSuperuserAuth` | Guest 401; non-superuser 403 (same messages as above) |
| `requireSuperuserOrOwnerAuth(ownerIdPathParam = "id")` | `pbRequireSuperuserOrOwnerAuth` | Guest 401 `"The request requires superuser or record authorization token."`; superuser passes; otherwise `e.auth.id` must equal the path param or 403 `"You are not allowed to perform this request."` |
| `requireSameCollectionContextAuth(collectionPathParam = "collection")` | `pbRequireSameCollectionContextAuth` | Guest 401; requires `e.auth.collection.id` to equal the collection resolved from the path param, else 403 `"The request requires auth record from <auth collection name> collection."` |
| `skipSuccessActivityLog()` / `SkipSuccessActivityLog()` | `pbSkipSuccessActivityLog` | Sets `e.store["__skipSuccessActivityLogger"] = true` and continues |
| `securityHeaders()`, `loadAuthToken()`, `rejectUnknownToken()`, `superuserIPsWhitelist()`, `panicRecover()`, `rateLimit()`, `activityLogger()`, `cors(allowOrigins)` | see above | The same factories used by `registerApiRoutes`; use them to build custom routers or to re-bind behavior after `unbindMw` |

`Middleware[T]` fields: `id: string` (used by `unbindMw`/exclusions and rate limiting),
`priority: int` (ascending), `fn: proc (e: T)`. `route.bindFn(fn)` creates a
priority-0 anonymous middleware.

## Complete example

```nim
import std/[json, options, strutils]
import coronet

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-routing"))

# A middleware that short-circuits with 401 when a query flag is missing.
let requireKey = Middleware[RequestEvent](
  id: "requireKey",
  priority: 0,
  fn: proc (e: RequestEvent) =
    if e.queryParam("key") != "secret":
      raise unauthorizedError("Missing key.")
    e.next()
)

# Group with a shared prefix; routes are matched by specificity.
let api = app.router.group("/api/v1")
discard api.get("/items/{id}", proc (e: RequestEvent) =
  e.json(200, %*{"id": e.pathParam("id")}))
discard api.post("/items", proc (e: RequestEvent) =
  let body = e.body
  e.json(201, %*{"title": body{"title"}.getStr}))
discard api.get("/files/{path...}", proc (e: RequestEvent) =
  e.str(200, "path=" & e.pathParam("path")))
discard api.get("/private", proc (e: RequestEvent) =
  e.json(200, %*{"user": e.auth.id})).bindMw(requireKey)
  .bindMw(requireAuth("users"))

# Route-level middleware without an id.
discard app.router.get("/hello/{name}",
  proc (e: RequestEvent) =
    e.json(200, %*{"hello": e.pathParam("name")}))
  .bindFn(proc (e: RequestEvent) =
    e.setHeader("X-Handled-By", "hello")
    e.next())

app.bootstrap()
registerApiRoutes(app)

# In-process request; `testRequest` skips sockets and does not run streams.
let res = testRequest(app, "GET", "/hello/world")
echo res.status, " ", res.body, " ", res.headers["X-Handled-By"]
app.terminate()
```

The same routes can be registered inside `onServe` before `e.next()`:

```nim
app.onServe.bindFn(proc (e: ServeEvent) =
  e.router.get("/api/hello/{name}", proc (r: RequestEvent) =
    r.json(200, %*{"message": "Hello " & r.pathParam("name")}))
  e.next())
```

## Testing without a socket

`newRequest(httpMethod, url, body = "", headers: HttpHeaders = nil, remoteIp =
"127.0.0.1"): Request` builds a request, parsing the URL, query string and headers;
`body` defaults `Content-Type` to `application/json` in `testRequest` when a body is
given and no header is set. `testRequest(app, method, url, body = "", headers =
[]): Response` creates a `Response`, a base `RequestEvent`, calls `app.dispatch`, and
returns the response. Stream callbacks are set on `response.stream` but not awaited;
`response.written`, `status`, `headers` and `body` reflect what the handler wrote.
`dispatch` catches all errors, so `testRequest` never raises for handler failures.

## See also

- [Embedding Coronet](embedding.md)
- [App lifecycle](app-lifecycle.md)
- [Hooks reference](hooks.md)
- [Request pipeline (internals)](../internals/request-pipeline.md)
- [Overview: errors, pagination, fields, expand, rate limits](../api/overview.md)
- [Files](../api/files.md)
- [Realtime](../api/realtime.md)
- [Batch](../api/batch.md)
