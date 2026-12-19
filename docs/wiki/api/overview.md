# HTTP API overview

Source: `src/coronet/apis/base.nim`, `src/coronet/apis/server.nim`, `src/coronet/apis/middlewares.nim`, `src/coronet/apis/helpers.nim`, `src/coronet/core/request.nim`, `src/coronet/tools/search.nim`, `src/coronet/tools/picker.nim`

Coronet exposes a PocketBase-compatible REST API under `/api/` on the address passed to `serve --http` (default `127.0.0.1:8090`). This page describes the shared rules that apply to every endpoint: the middleware pipeline, error envelope, request parsing, pagination, sorting, filtering, field picking, relation expansion, rate limits, body limits, CORS and response headers.

## Base URL and authentication

- Base path: `/api/` (for example `http://127.0.0.1:8090/api/collections/posts/records`).
- Requests authenticate with the `Authorization` header. The `Bearer ` prefix is optional and matched case-insensitively, and surrounding whitespace is trimmed; the raw header value is also accepted.
- Only `auth`-type tokens are loaded as the request auth record. A superuser is an auth record in the `_superusers` collection.
- No auth header means a guest request (`e.auth == nil`).
- An `Authorization` header that does not resolve to a valid auth record is rejected with `401 {"data":{},"message":"Missing or invalid authentication.","status":401}` by the global `rejectUnknownToken` middleware (route middlewares that run earlier, such as `auth-refresh` and `request-email-change`, can return their own `401` message first).
- The superuser IP whitelist (`settings.superuserIPs`) is enforced for any request authenticated as a superuser; if the list is non-empty and the real client IP is not in it (IP or CIDR), the request fails with `403 "You are not allowed to perform this request."`.

## Middleware pipeline

`registerApiRoutes()` binds the global middlewares and all route groups once per app. Middlewares are sorted ascending by priority; equal priorities keep registration order.

| Order | Middleware id | Priority | What it does |
|---|---|---|---|
| 1 | `pbCors` | -1041 | Handles CORS headers and preflight `OPTIONS`. |
| 2 | `pbActivityLogger` | -1040 | Records every request in `_logs` according to `settings.logs` (skips success log when a route binds `pbSkipSuccessActivityLog`; `logs.maxDays == 0` disables logging). |
| 3 | `pbPanicRecover` | -1030 | No-op: exceptions are caught by `dispatch` instead. |
| 4 | `pbLoadAuthToken` | -1020 | Reads `Authorization`; if valid auth token, loads the auth record into `e.auth`. |
| 5 | `pbSuperuserIPsWhitelist` | -1015 | Rejects superuser requests from IPs outside `settings.superuserIPs`. |
| 6 | `pbSecurityHeaders` | -1010 | Adds the security headers listed below. |
| 7 | `pbRateLimit` | -1000 | Applies `settings.rateLimits` rules; record CRUD routes exclude this global middleware and check limits inline; record auth routes also bind collection-specific rate-limit middleware. |
| 8 | `pbBodyLimit` | -990 | Global body limit of 32 MiB. |
| 9 | route/group middlewares | 0 | Authorization checks (`requireSuperuserAuth`, `requireAuth`, `requireSameCollectionContextAuth`, etc.) and route-specific checks. |
| 10 | `pbRejectUnknownToken` | 9999 | Rejects requests that still have no auth record but supplied a token. |
| 11 | handler | — | Route action. |

Other notes:

- Unmatched paths still pass through the global middlewares and then return `404` (or `405` if the path exists for another method). A catch-all `GET /{path...}` route is always registered; when no `publicDir` is configured it returns `404 {"data":{},"message":"File not found.","status":404}`.
- `HEAD` requests are routed to `GET` handlers by the router, and the server sends headers with `Content-Length` but omits the body.
- Every unwritten response defaults to status `204` with an empty body.
- Hooks are Nim callbacks registered on the `App` object (see [Hooks reference](../library/hooks.md)), and the binary can additionally run PocketBase-style JavaScript hooks from `pb_hooks/*.pb.js` through the opt-in `coronet/jsvm` module (see [JavaScript hooks (pb_hooks)](../library/js-hooks.md)). The hook names and order fired by each endpoint are documented on the endpoint pages.
- A request with neither `Content-Length` nor chunked encoding has an empty body (RFC 9112), as in PocketBase. Coronet uses a vendored copy of `std/asynchttpserver` (`src/coronet/vendor/asynchttpserver.nim`) whose only change is that the stdlib's `411 Content-Length required.` answer is removed.

## Error format

All JSON API errors use one envelope:

```json
{"data":{},"message":"The requested resource wasn't found.","status":404}
```

- `status` is the HTTP status code.
- `message` is a string normalized with PocketBase's `Sentenize()`: surrounding whitespace is trimmed, the first character is uppercased when lowercase, and a trailing `.` is appended when the message does not already end with `.`, `?` or `!` (for example `"Invalid or expired OTP"` from `auth-with-otp` is returned as `"Invalid or expired OTP."`). Validation leaf `message` values in `data` are normalized the same way.
- `data` is always a JSON object. For validation failures it contains field-keyed error objects:

```json
{
  "data": {
    "title": {
      "code": "validation_min_text_constraint",
      "message": "Must be at least 2 character(s).",
      "params": {"min": 2}
    }
  },
  "message": "Failed to create record.",
  "status": 400
}
```

Each validation leaf has `code`, `message`, and optional `params` (`params` is omitted when there are no parameters). Nested field errors use numeric index keys or nested error objects (for example collection `fields.<index>.<option>` or `authAlert.emailTemplate.subject`).

Error constructors/default messages used by handlers:

| Status | Default / common messages | Notes |
|---|---|---|
| `400` | `Something went wrong while processing your request.` | Default bad request and generic internal error message in Coronet. |
| `400` | `An error occurred while validating the submitted data.` | Uncaught `ValidationError`; `data` holds field errors. |
| `400` | `Unsupported collection type.` | Create/update/delete on a view collection's records. |
| `400` | `Unsupported Content-Type.` | Record create/update body with unsupported Content-Type. |
| `401` | `Missing or invalid authentication.` | Global `rejectUnknownToken`. |
| `401` | `The request requires valid record authorization token.` | Authorization middleware when no auth record was loaded. |
| `403` | `The authorized record is not allowed to perform this action.` | Default forbidden message from `forbiddenError` / superuser-only checks. |
| `403` | `You are not allowed to perform this request.` | Superuser IP whitelist, `requireSuperuserOrOwnerAuth`, and some handlers. |
| `404` | `The requested resource wasn't found.` | Default not-found message. |
| `404` | `File not found.` | Unmatched `GET` catch-all route. |
| `404` | `Missing collection context.` | GET/DELETE record handlers (and `requireCollection`). |
| `404` | `Missing or invalid collection context.` | POST/PATCH record body-limit middleware; collection/auth routes rate-limit middleware. |
| `404` | `Missing or invalid auth collection context.` | Auth handler lookup for a missing/non-auth collection (when the rate-limit middleware did not already return the previous message). |
| `405` | `Method Not Allowed.` | Path matched a route, method did not. |
| `413` | `Request entity too large.` | Body exceeds a body limit. |
| `429` | `Too Many Requests.` | Rate limit exceeded. |
| `500` | `Something went wrong while processing your request.` | Unhandled exception / generic internal error. |
| `500` | `Failed to enrich record.` / `Failed to enrich records.` | Enrich hook failure in record handlers. |

Other handler-specific messages and validation codes are listed on the corresponding endpoint pages ([Records](records.md), [Record auth](auth.md), [Collections](collections.md)).

Coronet-specific exceptions to the error envelope:

- MFA-pending responses from auth endpoints are `401` with body `{"mfaId":"<id>"}` (no `data`/`message`/`status` keys).
- The OAuth2 redirect endpoints (`/api/oauth2-redirect` and `/api/oauth2-redirect/confirm`) return HTML success/confirmation/failure pages with `Content-Type: text/html; charset=utf-8`; failure pages use HTTP `400`.
- In development mode (`--dev`), unhandled exceptions are also written to stderr with a stack trace.

Field-picker errors (invalid modifiers, invalid `excerpt` arguments, etc.) are caught by `e.json()` on every route and return `400` with the default message `Something went wrong while processing your request.`. See [Field picker](#field-picker-fields) below.

## Request bodies and Content-Type

Body parsing is lazy (`e.body`). The parsed values are available to rules and hooks.

| Content-Type | Behaviour |
|---|---|
| `application/json` prefix | Parsed as JSON. The top-level value must be a JSON object; an array/primitive or malformed JSON fails with `400` `Failed to load the submitted data due to invalid formatting.` Handlers map bind failures to their own message (record create/update returns the default `Something went wrong while processing your request.`; most auth endpoints return `An error occurred while loading the submitted data.`). |
| `multipart/form-data` prefix | Form values are strings; repeated keys become arrays. Every part named `@jsonPayload` is parsed as a JSON object and its keys are merged/overlaid onto the data in order. Uploaded file parts are stored separately and exposed by field name. |
| `application/x-www-form-urlencoded` prefix | Form values are strings; repeated keys become arrays. |
| `text/xml` or `application/xml` prefix | Decoded like PocketBase's `BindBody` for struct forms: XML child elements matching exported Go field names (capitalized, e.g. `<Name>`, `<Email>`, `<Query>`) populate the corresponding lower-camel form keys; lowercase elements are ignored. Record CRUD and other `RequestInfo` map bindings cannot decode XML, so a non-empty XML body on those routes returns `400` with the default message. Invalid XML is a parse error wrapped by the handler's bind-error message. |
| Anything else | Any non-empty body with an unsupported Content-Type raises `400 "Unsupported Content-Type."`. Handlers using `firstApiError` (record CRUD, most auth endpoints) return that message directly; handlers with an explicit bind-error message (settings, backups, batch, collection create/import, etc.) wrap it in their own message. |

Content-Type matching uses the raw header prefix (case-sensitive, as in PocketBase's `strings.HasPrefix` on `BindBody`). An empty body is always accepted as an empty object regardless of the header.

Notes:

- There is no form value type inference in Coronet: urlencoded/multipart values are strings (repeated keys become JSON arrays of strings). Use `@jsonPayload` in multipart requests to send typed nested objects/arrays.
- Multipart file keys for record file fields support the base field name, `+field` and `field+` (see [Records](records.md#multipart-uploads-and-file-modifiers)).
- Empty bodies parse to an empty object `{}`.
- Request size is checked against the limits described below.

## Query parameters

- Query parameter values are URL-decoded by `parseQueryString`; handlers use the **first** value when a parameter is repeated.
- The search provider (`page`, `perPage`, `sort`, `filter`, `skipTotal`) parses the raw query string itself; a semicolon `;` in the raw query raises `invalid semicolon separator in query` and becomes `400` with the default message.
- Query values are available to filter rules as `@request.query.<name>` (first value as string).

## Pagination

List endpoints (`GET /api/collections/{collection}/records`, `GET /api/collections`, logs, etc.) return the standard search envelope:

```json
{
  "items": [],
  "page": 1,
  "perPage": 30,
  "totalItems": 0,
  "totalPages": 0
}
```

| Param | Type | Default | Behaviour |
|---|---|---|---|
| `page` | int | `1` | Values `<= 0` are normalized to `1`. A non-integer value returns `400` (default message). Offset is `perPage * (page - 1)`. |
| `perPage` | int | `30` | Values `<= 0` become `30`; values `> 1000` are clamped to `1000`. A non-integer value returns `400`. |
| `skipTotal` | bool | `false` | Accepts Go `ParseBool` values: `1`, `t`, `T`, `TRUE`, `true`, `True` (true) and `0`, `f`, `F`, `FALSE`, `false`, `False` (false). Any other value returns `400`. When true the count query is skipped and `totalItems` and `totalPages` are both `-1`. |

- When there are no matching rows (and `skipTotal` is false), `totalItems` and `totalPages` are `0`.
- Requesting a page past the end returns `"items":[]` but echoes the normalized requested `page` and `perPage`.
- Constants: default per page `30`, maximum per page `1000`.

## Sorting

`?sort=` is a comma-separated list of fields.

- A leading `-` sorts descending; a leading `+` or no prefix sorts ascending. Whitespace around each item is stripped.
- Limits: at most 8 sort expressions and each field name at most 255 characters; exceeding either, an unknown/unresolvable field, or an invalid field returns `400` with the default message.
- Special keys:
  - `@random` compiles to SQL `RANDOM()` (direction prefix is ignored).
  - `@rowid` sorts by `_rowid_` with the requested direction; on queries with a `FROM` table it is qualified with the table alias.
- Field resolution depends on the endpoint (for records: schema fields, plus `@request.*`/`@collection.*` support subject to the access checks; hidden fields are rejected for non-superusers). For collections list only `id`, `created`, `updated`, `name`, `system`, `type` are resolvable.
- Default ordering when `sort` is omitted is SQLite's natural result order (no explicit ORDER BY).

## Filtering

`?filter=` is a single PocketBase filter expression (see [Filter syntax](../concepts/filter-syntax.md) for the grammar, operators, macros and functions).

- Maximum filter string length: `3500` bytes; maximum number of filter expressions: `200`. Exceeding either, or any parse/resolution error, returns `400` with the default message `Something went wrong while processing your request.`.
- The filter is combined with the collection's stored API rule with `AND` (the stored rule is not applied to superusers).
- Non-superusers cannot use the literal substrings `@collection.` or `@request.` anywhere in `filter` or `sort`; doing so returns `403 "Only superusers can filter by @collection."` or `"Only superusers can filter by @request."` (checked in that order).
- Hidden collection fields can be used in stored rules; client `filter`/`sort` on hidden fields is rejected for non-superusers and allowed for superusers.
- Available identifier macros include `@now`, `@yesterday`, `@tomorrow`, `@second`, `@minute`, `@hour`, `@day`, `@month`, `@weekday`, `@year`, `@todayStart`, `@todayEnd`, `@monthStart`, `@monthEnd`, `@yearStart`, `@yearEnd`; functions `geoDistance(...)` and `strftime(...)`; boolean literals `true`, `false`, `null`.
- Filter rules can reference `@request.auth.*`, `@request.body.*`, `@request.query.*`, `@request.headers.*`, and `@collection.<collection>.<field>` (the latter two back-relation/collection joins are superuser-restricted in client filters).

## Field picker (`?fields=`)

Every successful (`2xx`) JSON response produced with `e.json()` passes through the field picker when the `fields` query parameter is non-empty. For a paginated search result (`items`, `page`, `perPage`, `totalItems`, `totalPages`), only the objects inside `items` are picked; the envelope keys remain untouched. `204`/empty responses and error responses are not picked.

Syntax:

- Comma-separated paths, for example `id,title,author.name` or `id,expand.author.name`.
- Nested paths use dots and pick into nested objects/arrays; missing keys are simply omitted.
- `*` copies every key not explicitly matched by another requested path.
- A path can have one modifier: `:excerpt(max)` or `:excerpt(max, withEllipsis)`.
- Duplicate field names in the list overwrite earlier entries (the picker stores them in a table keyed by name).
- Strings in single/double/backtick quotes and parentheses are respected when splitting commas.

`:excerpt` behaviour:

- `max` is required and must be an integer `> 0`; at most two arguments are allowed. `withEllipsis` uses Go-style true values (`1`, `t`, `T`, `TRUE`, `true`, `True`); any other string is false. Invalid/missing arguments, an empty modifier, unknown modifiers, or unbalanced quotes/parentheses cause a picker error.
- HTML input is parsed and converted to text: excluded tags (`head`, `style`, `script`, `iframe`, `embed`, `applet`, `object`, `svg`, `img`, `picture`, `dialog`, `template`, `button`, `form`, `textarea`, `input`, `select`, `option`) are dropped; block tags introduce spaces; whitespace is collapsed; text is trimmed; then it is truncated to `max` runes, trimmed again, and `...` is appended when `withEllipsis` is true.
- Non-string values are left untouched.

Example (captured from a running server):

```bash
curl 'http://127.0.0.1:8431/api/collections/posts/records?fields=id,title:excerpt(5,true)'
```

```json
{"items":[{"id":"a1zm2u658cb9ijt","title":"Field..."}],"page":1,"perPage":30,"totalItems":1,"totalPages":1}
```

Picker behaviour notes:

- `?fields=` is applied exactly once per response, centrally inside `e.json()`; record handlers do not pre-pick the data. For example a post body `<p>Some <b>html</b> body text here</p>` with `?fields=id,body:excerpt(10,true)` returns `"body":"Some html..."`.
- Invalid expressions (for example `?fields=name:unknown(1)` or a bad `excerpt` argument) return `400` with message `Something went wrong while processing your request.` on every JSON route.

## Expanding relations (`?expand=`)

`expand` is a comma-separated list of relation paths; it is supported on record list/view/create/update responses and on auth responses (not on collection endpoints).

- Paths are normalized by removing spaces, trimming leading/trailing dots, dropping empty entries, deduplicating, and dropping paths that are prefixes of a longer requested path (for example `author` is dropped when `author.profile` is present).
- Direct relation path: `field` or `field.nested`. The field must be a relation field on the record's collection.
- Back-relation path: `<collection>_via_<field>` (or the legacy `<collection>(<field>)`), where `<field>` is a relation field on `<collection>` pointing at the current collection. Back-relations return up to 1000 matching IDs per record.
- Maximum nesting depth is 6 (`MaxExpandDepth`). Deeper paths are not expanded.
- Expanded records are placed in the response record's `expand` object: a single relation is an object, a multiple relation is an array. Nested expands are placed inside the related record's own `expand`.
- If an expand path is valid and processed but no related record is visible/found, the record still receives `"expand":{}` (for record records; auth responses use `recordToJson` which omits empty `expand`).
- Fetching expanded records for the API uses the same request context (`"expand"`):
  - A superuser can expand any relation field and any related collection; expanded records have hidden fields visible and email visibility ignored.
  - A non-superuser gets an expansion failure (logged as a warning, not returned as an error) when the relation field is hidden (`only superusers can expand hidden field "<name>"`) or the related collection has `viewRule = null` (`only superusers can view collection "<name>" records`). A non-empty `viewRule` is applied to filter the related records; related records that fail the rule are omitted. `manageRule` matches allow email visibility on expanded auth records.
- Expansion failures are logged as warnings and the endpoint still succeeds. Invalid/unknown relation fields produce no `expand` key (unless another expand path initialized the map).
- Auth responses expand the returned auth record using a simpler fetch: related records are loaded by ID and, for non-superusers, require a non-hidden relation field, `viewRule != null`, and the record passes the view rule.

Example:

```bash
curl 'http://127.0.0.1:8431/api/collections/posts/records/r6lxcoimr0aqnn5?expand=author'
```

As superuser (captured):

```json
{
  "collectionId": "pbc_1125843985",
  "collectionName": "posts",
  "id": "r6lxcoimr0aqnn5",
  "title": "Expanded post",
  "views": 1,
  "tags": [],
  "body": "",
  "author": "f3uckdif87ngepi",
  "expand": {
    "author": {
      "collectionId": "_pb_users_auth_",
      "collectionName": "users",
      "id": "f3uckdif87ngepi",
      "email": "alice@example.com",
      "emailVisibility": true,
      "verified": false,
      "name": "Alice",
      "avatar": "",
      "created": "2026-12-18 18:02:08.272Z",
      "updated": "2026-12-18 18:02:08.272Z"
    }
  }
}
```

As a guest, the related user fails the users `viewRule` (`id = @request.auth.id`), so the response has `"expand":{}`.

## Field limits and validation in queries

- `filter` max length 3500 characters, max 200 expressions.
- `sort` max 8 expressions, max 255 characters per field name.
- Text fields default max length 5000 runes when `max` is 0; file/default sizes etc. are described in [Fields](../concepts/fields.md) and [Collections API](collections.md).
- `perPage` max 1000; `page` minimum normalized to 1.

## Rate limits

Rate limiting is configured by `settings.rateLimits`:

| Key | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Master switch. |
| `rules` | array of rule objects | 4 default rules (below) | Rate limit rules; required non-empty when `enabled` is true. |
| `excludedIPs` | array of strings | `[]` | IP addresses or CIDR subnets exempt from rate limiting. |

Rule object fields:

| Field | Type | Description |
|---|---|---|
| `label` | string | Rule label. Valid formats: `"METHOD /path"` (path characters `A-Za-z0-9_/-`), `"/path"`, `"collection:tag"`, `"*:tag"`, or a bare word. Required; invalid format gives `validation_match_invalid "Must be in a valid format."`. |
| `maxRequests` | int | Number of allowed requests in the window; required and must be `>= 1` (`validation_min_greater_equal_than_required`, `"Must be no less than 1."`). |
| `duration` | int | Window length in seconds; required and must be `>= 1` (`"Must be no less than 1."`). |
| `audience` | string | `""` (all), `"@guest"` (unauthenticated), or `"@auth"` (authenticated). Any other value gives `validation_in_invalid "Must be a valid value."`. |

Default rules (present in the defaults but inactive until `enabled` is set to true):

```json
{
  "enabled": false,
  "excludedIPs": [],
  "rules": [
    {"label": "*:auth", "audience": "", "duration": 3, "maxRequests": 2},
    {"label": "*:create", "audience": "", "duration": 5, "maxRequests": 20},
    {"label": "/api/batch", "audience": "", "duration": 1, "maxRequests": 3},
    {"label": "/api/", "audience": "", "duration": 10, "maxRequests": 300}
  ]
}
```

Behaviour:

- Skipped entirely when `enabled` is false, when the request is authenticated as a superuser, or when the client's real IP (honoring `settings.trustedProxy`) matches `excludedIPs`.
- Rule lookup walks candidate labels in order and returns the first rule whose `label` matches exactly and whose `audience` matches (the caller passes the accepted audiences: `["", "@guest"]` for guests, `["", "@auth"]` for auth). A rule label ending with `/` is also treated as a path prefix rule for path labels.
- Global rate limit middleware candidates are the request's `"METHOD /path"` then `"/path"` labels.
- Collection-scoped rate limits add tags such as `"<collectionName>:list"`, `"<collectionName>:create"`, `"*:list"`, `"*:create"`, etc. before the route labels. Record CRUD endpoints unbind the global middleware and call the check inline. Record auth routes use collection tags documented on the [Record auth page](auth.md).
- The first time a rule key is seen, the bucket stores its `maxRequests`/`duration` and per-IP client state in memory (`app.store["__pbRateLimiters__"]`); state resets when the process restarts. Each request consumes one available slot; the window resets once `duration` seconds have elapsed since the stored start.
- Exceeding a limit returns `429 {"data":{},"message":"Too Many Requests.","status":429}` (some auth flows use more specific messages).
- Rule configuration errors: duplicate/conflicting `label`+`audience` combinations (including a label that is a prefix of another for the same audience) produce `validation_conflicting_rate_limit_rule` with message `Rate limit rule configuration with label <label> already exists or conflicts with another rule.` and params `{label}`. `rules` must be non-empty when enabled (`validation_required "Cannot be blank."`). Invalid `excludedIPs` entries produce `validation_invlaid_ip_or_subnet "Invalid IP or CIDR subnet."` (note the spelling `invlaid` in the code).
- Hard-coded limits that apply even when `settings.rateLimits.enabled` is false:
  - `auth-with-otp`: 5 attempts per 180 seconds per record/IP key; over the limit returns `429 "Too many attempts, please try again later with a new OTP."`.
  - `POST /api/oauth2-redirect/confirm`: 3 attempts per 180 seconds per state/IP key; over the limit sends an OAuth2 error to the realtime client and renders the failure page.
  - List timing throttle: a non-superuser list request with a non-empty `listRule`, non-empty `?filter=` and zero results consumes a 3-requests/3-seconds bucket; when exhausted the response is delayed by a pseudo-random `0..499` ms (only when rate limits are enabled; superusers/excluded IPs skipped).

## Body limits

- Global middleware body limit: **32 MiB** (`32 * 1024 * 1024` bytes), applied to every route before route middlewares. Requests larger than the limit return `413 {"data":{},"message":"Request entity too large.","status":413}`.
- Record `POST` and `PATCH` routes bind a dynamic collection body limit with the same middleware id `pbBodyLimit`: base 32 MiB plus, for non-view collections, each file field's `maxSize * maxSelect` (defaults `5 MiB * 1`), each JSON field's `maxSize` (default 1 MiB), and each editor field's `maxSize` (default 5 MiB). View collections use 32 MiB. Because a child middleware with the same id replaces the inherited global one (PocketBase's router/Hook.Bind semantics), the collection's computed limit is the effective limit and bodies above 32 MiB are accepted when it is larger.
- The HTTP server also has a socket-level hard cap (`DefaultMaxBody` = 256 MiB).
- Exactly `limit` bytes is allowed; the check is `body.len > limit`.

## CORS

CORS is configured by the serve option `--origins=LIST` (comma-separated, default `["*"]`), stored as `ServeConfig.allowedOrigins`.

- Every response gets `Vary: Origin`.
- If the request has no `Origin` header: preflight `OPTIONS` returns `204` with no body; other methods continue normally without CORS headers.
- If `Origin` matches an allowed origin (`*`, exact string, single-segment host wildcard such as `https://*.example.com`, or glob fallback where `*`/`?` match within the origin string if origin is `<= 261` chars and contains `://`), the response gets `Access-Control-Allow-Origin`: `"*"` when configured as `*`, otherwise the request origin is echoed.
- Preflight `OPTIONS` for an allowed origin returns `204` with:
  - `Vary: Access-Control-Request-Method`
  - `Vary: Access-Control-Request-Headers`
  - `Access-Control-Allow-Methods: GET,HEAD,PUT,PATCH,POST,DELETE`
  - `Access-Control-Allow-Headers` equal to the request's `Access-Control-Request-Headers` value when present
- Preflight `OPTIONS` for a disallowed origin also returns `204` but with no `Access-Control-Allow-*` headers.
- No `Access-Control-Allow-Credentials` or `Access-Control-Max-Age` header is emitted.
- Because CORS runs first (priority -1041) and returns without calling `e.next()` for `OPTIONS`, a preflight `OPTIONS` to any path is answered by the CORS middleware alone; activity logging and the security headers middleware do not run for preflight responses (verified: preflight responses contain only the CORS/Vary headers).

## Response headers

`pbSecurityHeaders` adds these headers to every response that reaches the middleware chain (all normal API responses and JSON errors; not CORS `OPTIONS` preflight responses, which short-circuit in `pbCors`):

| Header | Value |
|---|---|
| `X-XSS-Protection` | `1; mode=block` |
| `X-Content-Type-Options` | `nosniff` |
| `X-Frame-Options` | `SAMEORIGIN` |
| `Cross-Origin-Opener-Policy` | `same-origin` |

JSON responses set `Content-Type: application/json`. Other content types used by the API are `text/html; charset=utf-8` (OAuth2 redirect pages), `text/plain; charset=utf-8` (text helper), and file MIME types (files API). `Vary: Origin` is always present (CORS).

Captured headers for a simple query:

```http
HTTP/1.1 200 OK
x-frame-options: SAMEORIGIN
vary: Origin
cross-origin-opener-policy: same-origin
x-content-type-options: nosniff
content-type: application/json
x-xss-protection: 1; mode=block
access-control-allow-origin: *
```

## Documentation routes

Coronet-only extension (not in PocketBase): `GET /llm.txt`, `GET /llms.txt` and `GET /llms-full.txt` all serve the same Markdown documentation document, built from files embedded at compile time and assembled once on first use (then cached in memory).

- No auth; routes are bound on the root router so global middlewares apply (CORS, activity logging, rate limiting when enabled, security headers, invalid-`Authorization`-token check). `HEAD` routes to `GET`.
- With `settings.llms.enabled` true (default; missing/non-boolean treated as true): `200 OK`, `Content-Type: text/plain; charset=utf-8`, `Cache-Control: public, max-age=3600`. The document contains wiki pages in `docs/wiki/Home.md` order, then unlisted wiki pages (sorted), then specs (`ARCHITECTURE`, `CORE-SPEC`, `API-SPEC`, `UI-SPEC`, `S3-SPEC`, `DSL-SPEC`, `DECISIONS`) and `proposals/*.md` (sorted); `pocketbase-ref/` and `queued/` are excluded. Pages are nested under headings, get a `Path:` line, and relative links become `docs/...` paths. `-d:coronetDocsDir=/abs/path` embeds another docs folder; `-d:coronetNoDocs` (or missing docs dir) answers `200` with a short not-embedded notice. Rebuild after editing docs.
- With `settings.llms.enabled: false`, all three return `404 {"data":{},"message":"File not found.","status":404}` like an unknown path. The Coronet-only `llms` key lives in `GET/PATCH /api/settings`; admin UI toggle: Settings → Application → "LLM documentation (/llm.txt)". See [Settings](../concepts/settings.md#llms), [Settings API](settings.md#llms-coronet-extension), [Installation and building](../getting-started/installation.md#build-flags).

```bash
curl -s http://127.0.0.1:8090/llm.txt | head
```

## Real IP and trusted proxies

`realIp(e)` is used for rate limits, `_logs`, auth origins/login alerts, superuser IP whitelist, and OAuth2 redirect confirmation:

- If `settings.trustedProxy.headers` is configured, Coronet reads the last value of each configured header in order, splits comma-separated IPs, and takes the rightmost parseable IP (or leftmost when `settings.trustedProxy.useLeftmostIP` is true), expanded to full IPv6/text form.
- Otherwise it falls back to the socket peer IP (`remoteIp`).

## Minimal example

```bash
# list published posts
curl 'http://127.0.0.1:8431/api/collections/posts/records?page=1&perPage=20&sort=-views&fields=id,title,author'

# create a record with a superuser token
curl -X POST 'http://127.0.0.1:8431/api/collections/posts/records' \
  -H 'Authorization: Bearer <token>' \
  -H 'Content-Type: application/json' \
  -d '{"title":"Hello world","views":1}'
```

```js
import PocketBase from 'pocketbase';

const pb = new PocketBase('http://127.0.0.1:8431');

const posts = await pb.collection('posts').getList(1, 20, {
  sort: '-views',
  fields: 'id,title,author',
  expand: 'author',
});
```

## See also

- [Records API](records.md)
- [Record auth API](auth.md)
- [Collections API](collections.md)
- [Files API](files.md)
- [Realtime API](realtime.md)
- [Settings API](settings.md)
- [Logs API](logs.md)
- [SQL console API](sql.md)
- [Filter syntax](../concepts/filter-syntax.md)
- [API rules](../concepts/api-rules.md)
- [Request pipeline](../internals/request-pipeline.md)
- [Compatibility with PocketBase](../internals/compatibility.md)
