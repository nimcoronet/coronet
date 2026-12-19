# JavaScript hooks (pb_hooks)

Source: `src/coronet/jsvm.nim`, `src/coronet/jsvm/*.nim`, `src/coronet_main.nim`, `src/coronet/cli.nim`, `tests/test_jsvm_*.nim`

Coronet implements PocketBase-style JavaScript hooks under `pb_hooks/*.pb.js` on
vendored **QuickJS-ng v0.18.0**. The API is a deliberately documented subset of
PocketBase's goja VM: the common hooks, routes, middlewares, `Record`/`Collection`
wrappers, `$app`, `$apis`, `$security`, `$os.getenv`, `$http`, `cronAdd`/`cronRemove`
and local CommonJS `require` work with PocketBase's JS names, while the missing
pieces are listed under [Differences from PocketBase's goja VM](#differences-from-pocketbases-goja-vm).

The JS hooks module is **opt-in** and lives outside the library facade: `import coronet`
does not import or compile QuickJS. Only the `coronet` binary wires it in (or library
code that explicitly imports `coronet/jsvm`).

## Enabling

### The binary

`src/coronet_main.nim` imports `coronet/jsvm` and registers it for the CLI. Flags
(mirroring PocketBase's JSVM flags, plus Coronet's timeout flag):

| Flag | Default | Meaning |
|---|---|---|
| `--hooksDir=PATH` | `parent(dataDir)/pb_hooks` | Hooks directory. With the default `--dir=data`, the default is `./pb_hooks` (a sibling of the data directory), resolved to an absolute path. A missing directory does nothing: no error, no QuickJS runtime is created. |
| `--hooksWatch[=BOOL]` | `true` | Poll the hooks directory every second and restart when a file under it changes (recursively, skipping hidden directories and `node_modules`). `--hooksWatch=false` disables it. |
| `--hooksPool=N` | `15` accepted | Accepted for PocketBase compatibility and **ignored**: Coronet uses one QuickJS VM per App. It must still parse as a non-negative integer. |
| `--hooksTimeout=MS` | `30000` | Per top-level JS invocation timeout in milliseconds. `0` disables the timeout. Bad/negative values fail flag parsing. |

The flags are accepted by `serve`, `superuser` and `migrate` (the binary registers
the JS hooks plugin before those commands' bootstrap). Invalid flag values print
`Error: ...` and exit 1.

### As a Nim library

```nim
import coronet
import coronet/jsvm

let app = newApp(AppConfig(dataDir: "data"))

registerJsvm(app, JsvmConfig(
  hooksDir: "pb_hooks",     # "" = default parent(dataDir)/pb_hooks
  hooksWatch: false,        # true polls the hooks dir and calls terminate(isRestart = true)
  timeoutMs: 30_000,        # 0 = no timeout
  memoryLimitMb: 256,       # 0 = no JS_SetMemoryLimit
))

app.runCli()
```

Call `registerJsvm(app, config)` after `newApp` and before `bootstrap()` / `serve()`
so JS `onBootstrap` and hook handlers exist when the app starts. Useful exports:

```nim
type JsvmConfig* = object
  hooksDir*: string
  hooksWatch*: bool
  hooksFilesPattern*: string  # default r"^.*(\.pb\.js|\.pb\.ts)$"
  timeoutMs*: int
  memoryLimitMb*: int

proc defaultJsvmConfig*(): JsvmConfig
proc registerJsvm*(app: App, config = defaultJsvmConfig())
```

`hooksFilesPattern` is matched with the Nim `regex` package (RE2-like syntax) against
file **names** in the hooks directory.

`registerJsvm` also writes the TypeScript declarations to `<dataDir>/types.d.ts`
(only when the content changed) using `coronet/jsvm/typesdts.writeTypesDts(dataDir)`.
Library users may call `writeTypesDts(dataDir)` directly from
`coronet/jsvm/typesdts` if they want the file without registering the VM.

### Hooks files and loading order

- At registration, the hooks directory is scanned **non-recursively** with
  `walkDir`; subdirectories are ignored for automatic loading (put helpers in
  subdirectories and load them with `require`).
- Files whose names match `hooksFilesPattern` are sorted lexicographically and
  evaluated in that order as global scripts (not wrapped in a module function).
  Default pattern: `^.*(\.pb\.js|\.pb\.ts)$`.
- `.pb.ts` files are **not executed**: they are skipped with a warning
  (`Skipping TypeScript hook file (only .pb.js is executed)`), matching the fact
  that QuickJS here only runs JavaScript. Only `.pb.js` is supported.
- A syntax/runtime error while loading a hook file closes the VM and raises a Nim
  `JsError` with the file name, so startup fails loudly.
- Every `.pb.js` script has the globals documented below; the hooks directory
  itself is available as `__hooks` (absolute path).
- `require()` resolves local CommonJS modules inside `hooksDir` only
  (`.js`, `.json`, directory `index.js`/`index.json`). Relative paths are
  resolved from the requiring file, modules are cached per VM, and `module.exports`,
  `exports`, `__filename`, `__dirname` are provided. Paths escaping `hooksDir`
  (including via `..` or symlinks) and missing/npm modules are errors. There are no
  Node.js built-in modules (`fs`, `path`, `http`, ...) or `node_modules` lookup.
- With `hooksWatch` enabled, a 1-second async poll watches all files under the hooks
  directory (hidden dirs and `node_modules` excluded). A change logs
  `File <path> changed, restarting...`, sets `app.store["__restartRequested"] = true`
  and calls `app.terminate(isRestart = true)`. The CLI `serve` terminate handler
  waits 500 ms and re-execs the binary; a library host must handle its own restart.

### Editor types (`types.d.ts`)

`<dataDir>/types.d.ts` is a hand-written TypeScript declaration file describing
exactly the API below (globals, `$app`, `$apis`, `$security`, `$os`, `$http`,
`Record`, `Collection`, every event interface and hook registration function,
error classes, `require`, cron, console, `sleep`, `toString`/`toBytes`, `__hooks`).
Add the reference at the top of a hook file so editors and `tsc` pick it up:

```js
/// <reference path="../data/types.d.ts" />
```

The path assumes Coronet's default data directory `data` and hooks directory
`../data/pb_hooks` (adjacent to the data directory). With PocketBase's `pb_data`
layout use `/// <reference path="../pb_data/types.d.ts" />`; adjust for custom
`--dir`/`--hooksDir` paths. `tests/test_jsvm_types.nim` verifies the file with the
TypeScript compiler when `tsc` is installed.

## Runtime model and limits

- **One QuickJS runtime + context per `App`**, created on registration and freed on
  `onTerminate` (all held JS values are released before `JS_FreeRuntime`). A tenant in
  multi-tenant mode gets its own VM per open `App`.
- **Single-threaded and synchronous**: every call into JS runs on the asyncdispatch
  event-loop thread. There are no JS worker threads or per-request VMs; global state
  and closures persist across requests for the lifetime of the app. Closures capturing
  outer variables work (this is a superset of PocketBase, whose pooled VMs forbid it).
- **Timeout**: `JS_SetInterruptHandler` aborts JS execution after `timeoutMs`
  (default 30 s, `0` disables) with a JS error `JS execution timeout` (name
  `InternalError`). The stored request receives the same error response as any other
  thrown JS error. A timeout only measures JS execution; it cannot interrupt a native
  blocking call (`sleep`, `$http.sendSync`), which delays the event loop until it
  returns. Each top-level invocation gets a fresh deadline; nested calls keep the
  outer deadline.
- **Memory limit**: `JS_SetMemoryLimit` to `memoryLimitMb` (default 256 MiB, `0`
  disables). Exceeding it throws a JS error mentioning memory; the VM remains usable
  afterwards.
- **Blocking caveat**: `sleep(ms)` and `$http.sendSync()` block the entire single
  event loop (all requests, hooks, crons and realtime). Use `$http.sendSync` only in
  places that cannot await (transactional hooks) and never for slow external calls.
  See the async section below for the non-blocking API.
- WebAssembly and ES modules (`import`/`export`) are not a thing here; hook files
  are classic scripts and local sharing is done with `require`.

## Error semantics across the JS/Nim boundary

### JS → Nim

- Throw an `ApiError` instance (`BadRequestError`, `NotFoundError`, `ForbiddenError`,
  `UnauthorizedError`, `TooManyRequestsError`, `InternalServerError`, or
  `new ApiError(status, message, data)`): it becomes the matching Nim `ApiError`, so
  the HTTP response has exactly PocketBase's shape
  `{"status":...,"message":"...","data":{...}}`. Constructor messages are
  sentence-normalized (trimmed, first letter uppercased, trailing `.` added unless
  ending in `.`, `?` or `!`); empty messages use PocketBase's defaults. `data` is
  sanitized to safe error items: nested objects are walked recursively and every
  leaf becomes `{"code":"validation_invalid_value","message":"Invalid value."}`;
  non-object data/arrays become `{}`.
- Any other thrown exception (plain `Error`, `TypeError`, a string, timeout) is a
  plain error. In a JS route handler it produces PocketBase's plain-error response:
  `400 {"data":{},"message":"Something went wrong while processing your request.","status":400}`;
  a missing-record `/ no rows` error from `$app` becomes
  `404 {"data":{},"message":"The requested resource wasn't found.","status":404}`
  in routes (matching Go's `sql.ErrNoRows` mapping). From other hooks the error
  propagates into the surrounding operation, which answers with its usual error
  (for example `400 "Failed to create record."` for record writes, or 500 if
  unhandled). The JS message/name/stack is logged with the hook/route context
  (`{"error","name","stack"}` in the app log; also printed to stderr in `--dev`).
- `$app` lookups that find nothing throw a JS `Error` whose `name` is `GoError` and
  message is `sql: no rows in result set` (e.g. `$app.findRecordById` on a missing
  id, `findAuthRecordByEmail` on unknown email, `findCollectionByNameOrId` on an
  unknown collection). `findRecordsByIds`/`findRecordsByFilter` return arrays (empty
  when nothing matches); `findFirstRecordByFilter` throws `GoError` when missing.
- `$security.parseJWT`/`parseUnverifiedJWT` invalid tokens and other Nim `ValueError`s
  become plain JS `Error`s.

### Nim → JS

- A Nim `ApiError` raised inside a bound function (for example a missing `$app`
  record is converted to a `GoError`, while other operations raise API errors) is
  thrown into JS as an `Error` with `name = "ApiError"`, `status` and `data`
  properties; catching and rethrowing it reproduces the same response. Other Nim
  exceptions become plain JS `Error`s (`name = "Error"`, or the maintained JS name,
  e.g. `GoError` for missing lookups). JS can catch and inspect them like normal
  errors.

### Error classes

```js
new ApiError(status, message?, data?)
new BadRequestError(message?, data?)        // status 400
new NotFoundError(message?, data?)          // status 404
new ForbiddenError(message?, data?)         // status 403
new UnauthorizedError(message?, data?)      // status 401
new TooManyRequestsError(message?, data?)   // status 429
new InternalServerError(message?, data?)    // status 500
```

All are `Error` subclasses with `.status` and `.data`. `Status 400`
(`BadRequestError`) defaults to `"Something went wrong while processing your request."`,
`NotFoundError` to `"The requested resource wasn't found."`, `ForbiddenError` to
`"You are not allowed to perform this request."`, `UnauthorizedError` to
`"Missing or invalid authentication."`, `TooManyRequestsError` to
`"Too Many Requests."`, `InternalServerError` to
`"Something went wrong while processing your request."`. An `ApiError` with an empty
message uses the standard HTTP status text for its `status`.

## Globals reference

| Global | Description |
|---|---|
| `__hooks` | Absolute path of the hooks directory |
| `$app` | App data/query API (see [`$app`](#app)) |
| `$apis` | Route middlewares and helpers (see [`$apis`](#apis)) |
| `$security` | Hashing, HMAC, random strings, JWT, AES-GCM helpers (see [`$security`](#security)) |
| `$os` | Only `$os.getenv(name)` (returns `""` when unset) |
| `$http` | HTTP client: `sendSync(config)` (blocking), and `send(config)` (async; see the async section) |
| `routerAdd(method, path, handler, ...middlewares)` | Register a route; handler receives a `RequestEvent` |
| `routerUse(...middlewares)` | Register global middlewares (after route matching) |
| `Middleware(func, priority?, id?)` | Construct a middleware object; `new` is optional. `func` may be a function or a JS source string (evaluated). Lower priority runs first; default priority `0`, id `""` |
| `cronAdd(id, expr, handler)` / `cronRemove(id)` | Register/replace or remove a cron job; `expr` is 5-field cron syntax |
| `sleep(ms)` | Blocking sleep (see limits) |
| `toString(value)` / `toBytes(value)` | String/byte conversions (subset; see below) |
| `console.log/info/warn/error/debug(...args)` | Writes to the app log at the corresponding level; in `--dev` also prints to stdout |
| `require(path)` | Local CommonJS loader under `hooksDir` |
| `ApiError` & subclasses | Errors (above) |
| `Record`, `Collection` | Constructors/wrappers for records and collections |
| Hook registration `on*` functions | See [Hook registration](#hook-registration) |

`toString(v)` returns `""` for `null`/`undefined`, the string itself for strings,
converts byte arrays (`0..255` numbers) back to a binary string, JSON-serializes
other objects/arrays, and uses JS string conversion for numbers/booleans.
`toBytes(v)` converts `null`/`undefined` to `[]`, strings to their UTF-8/byte values,
array items via `& 0xFF`, objects to their JSON text bytes, and other values via
string conversion. Both ignore extra arguments.

`console.*` formats values like PocketBase: strings stay as-is, errors include their
stack, objects are JSON-stringified, `undefined`/`null` become their names, joined
with spaces.

## Routes and middlewares

```js
/// <reference path="../data/types.d.ts" />

routerUse(new Middleware((e) => {
  if (e.request.url.path === "/api/hello") {
    console.log("global middleware", e.request.header.get("X-Test"));
  }
  e.next(); // required: without it the chain stops
}, -100, "global-logger"));

routerAdd("GET", "/api/hello/{name}", (e) => {
  const name = e.request.pathValue("name");
  const q = e.request.url.query();
  const info = e.requestInfo();
  e.json(200, {
    message: "Hello " + name,
    query: q.get("q"),
    method: e.request.method,
    header: e.request.header.get("X-Test"),
    auth: e.auth ? e.auth.id : null,
    superuser: e.hasSuperuserAuth(),
  });
}, $apis.requireAuth("users"));
```

- `routerAdd(method, path, handler, ...middlewares)` requires non-empty method/path
  and a callable handler; middlewares may be functions or `Middleware` objects.
  Path patterns use Coronet/PocketBase router syntax: static segments, `{name}`
  one-segment parameters, and `{path...}` trailing wildcards. Unmatched path -> 404, wrong method -> 405
  (as usual). A handler that writes no response yields `204` with an empty body.
- Middlewares run in ascending priority (lower first; stability by registration
  order); a middleware that does not call `e.next()` stops the remaining middleware
  and route handler. Route handler is the final action.
- `e.request` shape: `.method`, `.url` (`path`, `rawQuery`, `toString()`/`string()`,
  `query()` returning Go `url.Values`-like `{get(k), getAll(k), has(k), encode()}`;
  `scheme` and `host` fields exist but are currently `""`), `.header.get(name)`
  (case-insensitive, `""` when absent), `.pathValue(name)`, `.formValue(name)`
  (currently reads the query parameter of that name).
- `e.requestInfo()` returns `{method, context, query, headers, body, auth}` where
  `query`/`headers`/`body` are plain objects (body parsed from the request; query is
  first value per key; headers lower-cased with `-` → `_`, first value per key) and
  `auth` is the auth `Record` or `null`, plus methods `hasSuperuserAuth()` and
  `clone()`. On record/model events `requestInfo` is a property (`e.requestInfo`,
  `null` outside a request) instead of a method.
- Response helpers on request events: `e.json(status, data?)` (applies `?fields=`
  picking on 2xx JSON like PocketBase), `e.string(status, text)` (default status
  200), `e.html(status, html)` (default 200), `e.noContent(status = 204)`,
  `e.redirect(status, url)` (default status 302). There is no `e.blob`/stream helper.
- Other request-event helpers: `e.auth` (settable `Record`/`null`),
  `e.next()`, `e.bindBody(obj)` (copies parsed body keys into `obj`),
  `e.hasSuperuserAuth()`, `e.isTLS()`, `e.realIP()`, `e.remoteIP()`.

## `$apis`

`$apis` holds route middlewares and request helpers. Middleware functions return
`Middleware` objects, which can be passed to `routerAdd`, `routerUse`, or nested.

| Member | Behaviour |
|---|---|
| `requireAuth(...collections)` | Requires an authenticated record; guest gets 401. With collection names/ids, an auth record from another collection gets 403 |
| `requireSuperuserAuth()` | Requires a superuser record (guest 401, non-superuser 403) |
| `requireGuestOnly()` | Requires no authenticated record (an authenticated request gets 400) |
| `requireSuperuserOrOwnerAuth(param = "id")` | Allows a superuser or the auth record whose `id` equals the route path parameter `param` |
| `requireSameCollectionContextAuth(param = "collection")` | Requires the auth record's collection to equal the collection resolved from path parameter `param` |
| `bodyLimit(bytes)` | Rejects request bodies larger than `bytes` (413) |
| `skipSuccessActivityLog()` | Skips logging the successful request to the activity log |
| `enrichRecord(e, record, ...expandFields)` | Enriches a `Record` for the request event like a list/view response (visibility, expansion, hooks); returns `undefined` |

Additional validation helpers/APIs from PocketBase's `$apis` (for example
`static`, `recordAuthResponse`, `middleware` helpers beyond those above) are not
implemented.

## Hook registration

All hook registration functions take `(handler, ...tags)`. `handler` receives the
event and must call `e.next()` to continue the chain (the same chain semantics as
Coronet's Nim hooks; see [Hooks reference](hooks.md)). Extra `tags` strings filter
tagged hooks by collection id/name (records/collections/mailer/request events or
`"_collections"` for collection models); for untagged hooks tags are not matched.
Every handler receives `e.app` and `e.next()`. If a handler throws, the chain stops;
`ApiError`s keep their HTTP shape and plain errors propagate as described above.
Not calling `e.next()` stops the remaining handlers and the built-in action.

| JS hook | Event class | Tagged |
|---|---|---|
| `onBootstrap` | `BootstrapEvent` | no |
| `onServe` | `ServeEvent` | no |
| `onTerminate` | `TerminateEvent` | no |
| `onSettingsReload` | `SettingsReloadEvent` | no |
| `onBackupCreate`, `onBackupRestore` | `BackupEvent` | no |
| `onModelValidate`, `onModelCreate`, `onModelCreateExecute`, `onModelAfterCreateSuccess`, `onModelUpdate`, `onModelUpdateExecute`, `onModelAfterUpdateSuccess`, `onModelDelete`, `onModelDeleteExecute`, `onModelAfterDeleteSuccess` | `ModelEvent` | by collection id/name, `"_collections"` for collections |
| `onModelAfterCreateError`, `onModelAfterUpdateError`, `onModelAfterDeleteError` | `ModelErrorEvent` | same as `ModelEvent` |
| `onRecordEnrich` | `RecordEnrichEvent` | by collection id/name |
| `onRecordValidate`, `onRecordCreate`, `onRecordCreateExecute`, `onRecordAfterCreateSuccess`, `onRecordUpdate`, `onRecordUpdateExecute`, `onRecordAfterUpdateSuccess`, `onRecordDelete`, `onRecordDeleteExecute`, `onRecordAfterDeleteSuccess` | `RecordEvent` | by collection id/name |
| `onRecordAfterCreateError`, `onRecordAfterUpdateError`, `onRecordAfterDeleteError` | `RecordErrorEvent` | by collection id/name |
| `onCollectionValidate`, `onCollectionCreate`, `onCollectionAfterCreateSuccess`, `onCollectionUpdate`, `onCollectionAfterUpdateSuccess`, `onCollectionDelete`, `onCollectionAfterDeleteSuccess` | `CollectionEvent` | by collection id/name |
| `onMailerSend` | `MailerEvent` | no |
| `onMailerRecordAuthAlertSend`, `onMailerRecordPasswordResetSend`, `onMailerRecordVerificationSend`, `onMailerRecordEmailChangeSend`, `onMailerRecordOTPSend` | `MailerRecordEvent` | by collection id/name |
| `onRealtimeConnectRequest` | `RealtimeConnectRequestEvent` | no |
| `onRealtimeSubscribeRequest` | `RealtimeSubscribeRequestEvent` | no |
| `onRealtimeMessageSend` | `RealtimeMessageEvent` | no |
| `onRecordsListRequest` | `RecordsListRequestEvent` | by collection id/name |
| `onRecordViewRequest`, `onRecordCreateRequest`, `onRecordUpdateRequest`, `onRecordDeleteRequest` | `RecordRequestEvent` | by collection id/name |
| `onRecordAuthRequest` | `RecordAuthRequestEvent` | by collection id/name |
| `onRecordAuthWithPasswordRequest`, `onRecordAuthWithOAuth2Request`, `onRecordAuthWithOTPRequest`, `onRecordAuthRefreshRequest`, `onRecordRequestOTPRequest`, `onRecordRequestPasswordResetRequest`, `onRecordConfirmPasswordResetRequest`, `onRecordRequestVerificationRequest`, `onRecordConfirmVerificationRequest`, `onRecordRequestEmailChangeRequest`, `onRecordConfirmEmailChangeRequest` | `RecordAuthFlowRequestEvent` | by collection id/name |
| `onCollectionsListRequest` | `CollectionsListRequestEvent` | no |
| `onCollectionViewRequest`, `onCollectionCreateRequest`, `onCollectionUpdateRequest`, `onCollectionDeleteRequest` | `CollectionRequestEvent` | no |
| `onSettingsListRequest`, `onSettingsUpdateRequest` | `SettingsRequestEvent` | no |
| `onFileDownloadRequest` | `FileDownloadRequestEvent` | by collection id/name |
| `onFileTokenRequest` | `FileTokenRequestEvent` | by collection id/name |
| `onBatchRequest` | `BatchRequestEvent` | no |

Collection after-error hooks (`onCollectionAfterCreateError` etc.) do not exist
because Coronet's `App` has no such hooks. Any other PocketBase hook name not in
this table is not registered. For when each hook fires and what `e.next()` runs,
see the corresponding Nim hook section in [Hooks reference](hooks.md).

### Event objects

Common to all events: `e.app` (the `$app` object) and `e.next()`.

| Event | Fields | Methods |
|---|---|---|
| `BootstrapEvent` | `app` | `next()` |
| `ServeEvent` | `address` (read-only) | `next()` |
| `TerminateEvent` | `isRestart` (settable boolean) | `next()` |
| `SettingsReloadEvent` | — | `next()` |
| `BackupEvent` | `name` (settable), `exclude` (settable string array) | `next()` |
| `ModelEvent` | `model` (the `Record` or `Collection`, read-only) | `next()`, `tags()` |
| `ModelErrorEvent` | `model`, `error` (JS `Error`) | `next()`, `tags()` |
| `RecordEvent` | `record` (settable `Record`/`null`), `requestInfo` (`RequestInfo`/`null`, property) | `next()`, `tags()` |
| `RecordErrorEvent` | `record`, `requestInfo`, `error` (JS `Error`) | `next()`, `tags()` |
| `RecordEnrichEvent` | `record` (settable), `requestInfo` (property) | `next()`, `tags()` |
| `CollectionEvent` | `collection` (settable `Collection`/`null`) | `next()`, `tags()` |
| `CollectionErrorEvent` | `collection`, `error` | `next()`, `tags()` |
| `MailerEvent` | `message` (`from`, `to`, `cc`, `bcc`, `subject`, `html`, `text`, `headers`, `attachments`; assignable/mutable) | `next()` |
| `MailerRecordEvent` | `message`, `record` (settable), `meta` (settable JSON object) | `next()`, `tags()` |
| `RequestEvent` | `request`, `auth` (settable) | `next()`, `json`, `string`, `html`, `noContent`, `redirect`, `requestInfo()`, `hasSuperuserAuth()`, `isTLS()`, `realIP()`, `remoteIP()`, `bindBody(obj)` |
| `RecordRequestEvent` | all `RequestEvent`, plus `collection`, `record` | plus `tags()` |
| `RecordsListRequestEvent` | all `RequestEvent`, plus `collection`, `records` (settable array), `result` (settable paginated JSON object) | plus `tags()` |
| `RecordAuthRequestEvent` | all `RequestEvent`, plus `collection`, `record`, `token` (settable), `authMethod` (settable), `meta` (settable JSON) | plus `tags()` |
| `RecordAuthFlowRequestEvent` | all `RequestEvent`, plus `collection`, `record`, `data` (settable JSON) | plus `tags()` |
| `CollectionRequestEvent` | all `RequestEvent`, plus `collection` | plus `tags()` |
| `CollectionsListRequestEvent` | all `RequestEvent`, plus `collections` (settable array), `result` (settable) | `RequestEvent` methods (no `tags()`) |
| `SettingsRequestEvent` | all `RequestEvent`, plus `oldSettings`, `newSettings` (settable JSON) | `RequestEvent` methods (no `tags()`) |
| `FileTokenRequestEvent` | all `RequestEvent`, plus `record`, `token` (settable) | plus `tags()` |
| `FileDownloadRequestEvent` | all `RequestEvent`, plus `collection`, `record`, `fileField` (field JSON or `null`), `servedPath` (settable), `servedName` (settable) | plus `tags()` |
| `RealtimeConnectRequestEvent` | all `RequestEvent`, plus `client` (`{id, auth, closed}` or `null`), `idleTimeout` / `idleTimeoutMs` (settable number; aliases) | `RequestEvent` methods (no `tags()`) |
| `RealtimeSubscribeRequestEvent` | all `RequestEvent`, plus `client`, `subscriptions` (settable string array) | `RequestEvent` methods (no `tags()`) |
| `RealtimeMessageEvent` | `client`, `name` (settable), `data` (settable) | `next()` |
| `BatchRequestEvent` | all `RequestEvent`, plus `batch` (settable JSON) | `RequestEvent` methods (no `tags()`) |

`e.error` on error events is a JS `Error` with `name`, `message`, `stack`; for a
Nim/JS `ApiError` it also has `status` and `data`.

`MailMessage` objects expose `from` (`{name, address}`), `to`/`cc`/`bcc` (arrays of
`{name, address}`), `subject`, `html`, `text`, `headers` (string map) and
`attachments` (array of `{filename, contentType, content}`). Assigning `e.message =
...` or mutating its fields before `e.next()` updates the outgoing message.

## `$app`

All collection arguments accept a `Collection` wrapper, a collection id or a
collection name. Missing records/collections throw a JS `Error` with `name =
"GoError"` and message `sql: no rows in result set`.

| Method | Behaviour |
|---|---|
| `findRecordById(collection, id)` | Returns the record or throws `GoError` |
| `findRecordsByIds(collection, ids)` | Returns an array of records (missing ids skipped) |
| `findFirstRecordByData(collection, key, value)` | First record whose field `key` equals `value`; throws `GoError` when missing or field unknown |
| `findFirstRecordByFilter(collection, filter, params?)` | First matching record using PocketBase filter + named `{:param}` values; throws `GoError` when missing |
| `findRecordsByFilter(collection, filter, sort?, limit?, offset?, params?)` | Matching records array (limit `0` = all; filter errors throw) |
| `countRecords(collection, filter?, params?)` | Count matching records. The second argument may be the filter string (with optional params) or directly the params object |
| `findAuthRecordByEmail(collection, email)` | Auth record by email; throws `GoError` when missing, JS error when not an auth collection |
| `findAuthRecordByToken(token, ...types?)` | Auth record from a JWT; optional token type strings; empty missing token or invalid token throws |
| `findCollectionByNameOrId(collectionOrNameOrId)` | Returns a `Collection`; throws `GoError` when missing |
| `save(model)` | Saves a `Record` or `Collection` with validation (fires the normal hooks) |
| `saveNoValidate(model)` | Saves without validation (still fires hooks) |
| `delete(model)` | Deletes a `Record` or `Collection` (fires normal hooks) |
| `settings()` | Current settings as a plain JSON object |
| `logger()` | Returns `{debug, info, warn, error}`; call `logger().info(message, ...keyvals)` where keyvals are alternating `key, value` pairs (an unpaired trailing value is stored under `"!BADKEY"`). `message` is string-converted |
| `isDev()` | Whether `AppConfig.isDev` is set |
| `dataDir()` | App data directory path |
| `isBootstrapped()` | Whether bootstrap has completed |

Extra `expands` arguments to `findRecordById` are not applied (use record field
access / `expandedOne`/`expandedAll` or query the record directly). `findRecordsByFilter`
takes positional `sort`, `limit`, `offset`, `params` — not an options object.

## `Record` and `Collection`

`new Record(collection, data?)` creates a new (unsaved) record for a `Collection`
object or collection id/name; `Record(...)` without `new` also works. If the
collection is missing/unknown a bare `Record` with `isNew() === true` is returned.
Passing a data object applies each key through `set`. `new Collection(data?)`
creates a collection from JSON (no argument creates an empty base collection;
passing an existing `Collection` copies it). `Collection`/`Record` fields are plain
JSON objects/arrays (no `TextField` etc. constructors).

### `Record` methods and properties

| Member | Behaviour |
|---|---|
| `.id` (get/set) | Record id string |
| `get(key)` / `getRaw(key)` | JSON value for `key` (`null` if missing; `expand` returns the expand object) |
| `set(key, value)` | Sets a field value through the field normalizers (`prepareValue`); unknown fields are ignored; password fields are hashed, autodate fields are no-ops. Accepts any JSON-like JS value |
| `setRaw(key, value)` | Writes the raw JSON value directly into the record data without field normalization/unknown-key checks |
| `load(obj)` | Applies each key of `obj` through `set` |
| `getString/getInt/getInt64/getFloat/getBool/getStringSlice/getDateTime(key)` | Typed getters (`getInt64` is an alias of `getInt`; missing/wrong types give zero values; `getStringSlice` returns unique strings; `getDateTime` returns the value formatted with `T` between date and time or the raw/empty string) |
| `email()` / `setEmail(v)` | Shortcuts for the `email` field |
| `emailVisibility()` / `setEmailVisibility(v)` | Shortcuts for the `emailVisibility` field |
| `verified()` / `setVerified(v)` | Shortcuts for `verified` |
| `setPassword(v)` / `validatePassword(v)` | Hash a new password (marking it changed) / check a plain password against the stored hash |
| `tokenKey()` / `setTokenKey(v)` / `refreshTokenKey()` | Auth token-key helpers |
| `collection()` | The associated `Collection` or `null` |
| `isNew()` / `isSuperuser()` | Whether the record is unsaved / belongs to `_superusers` |
| `tableName()` | Collection name (or `""`) |
| `publicExport()` / `toJSON()` | API JSON representation (`toJSON` is used by `JSON.stringify`) |
| `original()` | Copy of the record with its original loaded data |
| `expandedOne(relField)` / `expandedAll(relField)` | Expanded relation record or array from the record's `expand` data (`null`/`[]` when absent) |
| `expand()` / `setExpand(obj)` | Get/set the raw `expand` JSON object |
| `hide(...fields)` / `unhide(...fields)` / `ignoreEmailVisibility(bool)` | Visibility helpers; return a wrapper of the same record |
| `withCustomData(...args)` | Accepted for compatibility; currently a no-op returning `undefined` |

### `Collection` properties and methods

Settable properties: `id`, `name`, `type` (collection type string), `viewQuery`,
`system`, `listRule`, `viewRule`, `createRule`, `updateRule`, `deleteRule`,
`authRule`, `manageRule` (rule values are `string` or `null`), `fields` (array of
field JSON objects, normalized on save), `indexes` (string array). Read-only
properties: `created`, `updated`. Methods: `tableName()` (name), `isBase()`,
`isAuth()`, `isView()`, `toJSON()` (collection JSON object), `string()` (JSON string).

## `$security`

| Method | Behaviour |
|---|---|
| `md5(text)` / `sha256(text)` / `sha512(text)` | Lower-case hex digests |
| `hs256(data, key)` / `hs512(data, key)` | Lower-case hex HMAC-SHA256 / HMAC-SHA512 |
| `equal(a, b)` | Constant-time string equality |
| `randomString(n)` | Cryptographically random alphanumeric string of length `n` |
| `randomStringWithAlphabet(n, alphabet)` | Random string of length `n` from `alphabet` (throws on empty alphabet) |
| `randomStringByRegex(pattern)` | Random string generated from a PocketBase pattern regex |
| `pseudorandomString(n)` / `pseudorandomStringWithAlphabet(n, alphabet)` | Non-crypto-random variants |
| `createJWT(payload, key, durationInSeconds)` | HS256 JWT with `exp` added (duration `0` still encodes payload; payload must be a JSON object) |
| `parseJWT(token, key)` | Verifies HS256 signature and returns claims object; invalid token throws |
| `parseUnverifiedJWT(token)` | Returns claims without verifying signature; malformed token throws |
| `encrypt(data, key)` / `decrypt(data, key)` | AES-256-GCM string encryption helpers (base64/encoded output matching PocketBase's format) |

## `$os` and `sleep`

`$os.getenv(name)` returns the environment variable or `""`. No other `$os`
helpers (no file, exec or process APIs) exist. `sleep(ms)` blocks the event loop
for `ms` milliseconds (synchronous timer; use with care).

## Cron jobs

```js
cronAdd("cleanup", "*/30 * * * *", () => {
  console.log("every 30 minutes");
});

cronRemove("cleanup");
```

`cronAdd(id, expr, handler)` requires non-empty `id` and a callable handler and
parses the standard 5-field cron expression (invalid expressions throw a JS
`Error`); adding an existing id replaces the job. `cronRemove(id)` removes it if
present. When a cron handler throws, the error (with `jobId`, `error`, and JS
`name`/`stack`) is logged as `[cronAdd] failed to execute cron job` and the
scheduler continues.

## `$http`

`$http.sendSync(config)` performs a **blocking** HTTP request on the event-loop
thread using Nim's `httpclient`: while it waits, the entire server (all requests,
hooks and crons) is paused. Default timeout is **10 seconds** (`timeout` is in
seconds, values `<= 0` fall back to 10, maximum clamped to 120). Config fields:

- `url` (required, missing/empty throws)
- `method` (default `"GET"`, uppercased)
- `headers`: object of `name -> scalar` or `name -> array of scalars`
- `body`: converted to string
- `data`: legacy object; JSON-encoded as the body when `body` is absent/empty
- `timeout`: seconds

The returned `HttpResponse` has:

- `statusCode`: integer status
- `headers`: object mapping canonical header names to arrays of strings
  (e.g. `res.headers["Content-Type"][0]`)
- `cookies`: object mapping cookie name to a parsed cookie object (`name`, `value`,
  `path`, `domain`, `expires`, `rawExpires`, `maxAge`, `secure`, `httpOnly`,
  `sameSite`, `partitioned`, `raw`, `unparsed`)
- `raw`: response body as a string
- `body`: array of byte values (0..255) of the body
- `json`: parsed JSON object/array when the body is JSON, otherwise `null`

```js
const res = $http.sendSync({
  url: "https://example.com/api",
  method: "POST",
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify({ title: "test" }),
  timeout: 10,
});
console.log(res.statusCode, res.headers["Content-Type"][0], res.json);
```

The non-blocking `$http.send(config)` returns a Promise of the same response shape
(and is what you should normally use, especially from async routes and
fire-and-forget hooks); see the async section below.

## Async: $http.send, async routes and fire-and-forget

Coronet's JS VM is single-threaded and synchronous at the core, but outgoing
HTTP from JS never has to freeze the server.

### `$http.send` (async, returns a Promise)

`$http.send(config)` is **always asynchronous** and returns a JS `Promise`.
It uses `std/asynchttpclient`; while a request is in flight the event loop
keeps serving other requests (HTTP routes, realtime SSE, hooks, etc.).
`await` or `.then()` resolves with the same object shape as PocketBase's
`$http.send`:

```js
const res = await $http.send({ url: "https://example.com/api", method: "GET" });
// res.statusCode, res.headers, res.cookies, res.raw, res.body (byte array),
// res.json (or null)
```

* `timeout` is in seconds: default **30 s**, clamped to at most **120 s**.
  The Promise **rejects** with a JS Error on network failure or timeout
  (message `request timeout`). Config errors (e.g. missing `url`) also reject
  the Promise.
* Concurrency is capped at `JsvmConfig.httpMaxConcurrent` (default **32**).
  Extra calls wait in a queue (up to 1024 calls); beyond that the Promise is
  rejected with `$http.send: too many queued requests`.
* Every event-loop callback that settles a Promise drains the QuickJS pending
  job queue (`JS_ExecutePendingJob` until empty, under the script timeout) so
  `.then()` / `await` continuations and their errors behave normally.
* On shutdown (`onTerminate`) pending requests are closed/cancelled; their
  Promises are dropped without running JS after the runtime is freed.

### `$http.sendSync(config)` (blocking, for transactional hooks)

`$http.sendSync` is the original **blocking** variant: it uses
`std/httpclient` on the event-loop thread, so the whole server pauses while
the request is in flight. `timeout` defaults to **10 s** (maximum **120 s**).
Use it only inside hooks that cannot be suspended (see below) or for tiny
local calls. Never use it from a route that should stay responsive.

### Async routes and middlewares

`routerAdd(method, path, handler, ...middlewares)` handlers and their JS
middlewares may be `async` / return a Promise. The server waits for the
Promise **without blocking the event loop**, then writes the response:

```js
routerAdd("GET", "/weather", async (e) => {
  const r = await $http.send({ url: "https://api.example.com/weather" });
  e.json(200, r.json);
});

routerUse(new Middleware(async (e) => {
  await $http.send({ url: "http://127.0.0.1:9000/audit", method: "POST" });
  e.next();
}, 0));
```

* A rejected Promise behaves like a thrown error: an `ApiError` family
  instance (`BadRequestError`, `NotFoundError`, `ForbiddenError`, ...,
  `ApiError(status, message, data)`) produces the same HTTP response as
  throwing it synchronously; any other JS error becomes the generic 400
  response with its stack logged (a `sql: no rows` style lookup maps to 404).
* A synchronous handler/middleware has exactly the old behaviour and cost
  (no pending-future slot is allocated).
* An `async` middleware may `await` before calling `e.next()`; the chain
  resumes when it does.

### Which hooks can await, and which cannot

Core hooks are still **not awaited** by Coronet: returning a Promise from a
hook starts fire-and-forget work. Its continuation keeps running on later
event-loop callbacks and errors are logged, never crashing the server.
This applies to `onRecordAfter*Success` / `onRecordAfter*Error`,
`onCollectionAfter*Success`, `onModelAfter*Success` / `Error`, `onMailer*`,
`onRealtime*`, `on*Request`, `onRecordEnrich`, `onBootstrap`, `onServe`,
`onTerminate`, `onSettingsReload`, `onBackupCreate` / `onBackupRestore`,
`cronAdd` handlers and the other non-transactional hooks. Calling `e.next()`
after an `await` still advances the hook chain, but the core does not wait for
that chain (prefer calling `e.next()` synchronously or letting the hook end
when it is the last one).

Hooks **inside a save / database transaction** cannot be suspended:
`onRecordValidate`, `onRecordCreate`, `onRecordCreateExecute`,
`onRecordUpdate`, `onRecordUpdateExecute`, `onRecordDelete`,
`onRecordDeleteExecute`, the matching `onModel*` and `onCollection*`
save/execute hooks. Core must run them synchronously before validating and
writing. If one of these returns a Promise that is still pending when the
hook returns, Coronet logs a warning **once per hook name** explaining that
it will not be awaited and pointing to `$http.sendSync` or an
`After*Success` hook. The Promise still runs fire-and-forget (with errors
logged), but your database work will not wait for it.

### Recommended pattern: the outbox

Do not make blocking HTTP calls inside transactional hooks. Instead write the
outgoing work to an `outbox` collection inside the save, and deliver it
asynchronously from an `onRecordAfterCreateSuccess` hook or a cron job:

```js
onRecordCreate((e) => {
  // inside the transaction: just record the intent
  e.next();
}, "orders");

// collection `outbox` records are created from application code in the same
// transaction; delivery happens after commit, non-blocking:
onRecordAfterCreateSuccess(async (e) => {
  const row = e.record;
  try {
    await $http.send({
      url: "https://erp.example.com/orders",
      method: "POST",
      body: row.getString("payload"),
      headers: { "Content-Type": "application/json" },
      timeout: 30,
    });
    e.app.delete(row); // or mark delivered
  } catch (err) {
    $app.logger().error("outbox delivery failed", "id", row.id, "error", String(err));
    // keep the row for a cron retry
  }
  e.next();
}, "outbox");
```

A cron job (`cronAdd("outbox-deliver", "* * * * *", async () => { ... })`) can
retry undelivered rows. This keeps the write transaction fast, survives
failures in the external service, and never blocks the single-threaded server.
Remember that the JS helper `sleep(ms)` still blocks the event loop; do not
use it in routes or hooks — use async `$http.send` and the outbox pattern.

## Differences from PocketBase's goja VM

- **One VM per App, not a pool**: globals persist across requests and closures
  capturing outer variables work (PocketBase forbids closures because its pooled
  goja VMs execute serialized functions without their defining scope). `--hooksPool`
  is accepted and ignored. State sharing between requests is therefore possible in
  Coronet but hooks should not rely on PocketBase preserving module/global state.
- **QuickJS-ng instead of goja**: some Go/JS object surface differs (e.g. no Go
  reflection/runtime types, no `goja` quirks). JS language support follows
  QuickJS-ng v0.18.0.
- **Not implemented** (compared with PocketBase's `pb_hooks` API): `$app.db()` /
  `$dbx`, `$mails`, `$filesystem` (file read/write/delete), `$template`
  (`$template.loadFiles`, `render`), `$os` beyond `getenv`, `$apis.static(...)`,
  `$apis.recordAuthResponse(...)` and other richer `$apis` helpers, `$http` options
  beyond the documented fields (no `FormData`/multipart convenience), global
  helpers `unmarshal`, `arrayOf`, `readerToString`, `nullString`/`nullInt`/
  `nullFloat`/`nullBool`/`nullArray`/`nullObject`, field wrapper constructors
  (`TextField`, `RelationField`, ...), `RequestInfo` global constructor, field
  methods other than the JSON objects described above, `DynamicModel`, and
  JavaScript migrations (`pb_migrations` / `migrate()` is not loaded at all;
  Coronet migrations are Nim).
- `.pb.ts` hooks are matched by the default pattern but skipped with a warning;
  TypeScript is not executed or transpiled.
- `$app` is a subset: no `runInTransaction`, `findAllRecords`, `newMailClient`,
  `expandRecord`, custom `on*` hook binding from JS, etc. `countRecords`'s
  optional filter/params signatures and `findRecordsByFilter`'s positional
  arguments follow the table above. `findRecordById` ignores extra `expands`
  arguments.
- Collection fields are plain JSON objects (from the field JSON representation),
  not typed `Field` class instances; `withCustomData` on records is a compatibility
  no-op.
- Request events expose `e.request`/`e.auth`/response-writing helpers only; there is
  no `e.response` object, no streaming/blob helper, no `e.request.cookies` helper
  and `e.request.url`'s `scheme`/`host` fields are currently empty strings.
- `toBytes`/`toString` are minimal conversions (no `maxBytes`, readers, or typed
  array buffers) and `require` is a local CommonJS subset (no `node_modules`, no
  built-in modules, no package.json resolution).
- `$http.sendSync` blocks the single event loop; `sleep` blocks it too. The
  timeout interrupts JS execution only, not time spent inside these native calls.
- Collection after-error hooks are absent because Coronet's `App` does not define
  those hooks.

## Multi-tenancy

Every tenant `App` gets its **own** QuickJS runtime/context (and its own
`types.d.ts` in its data directory), created when the tenant is opened and freed
when the tenant is evicted or terminated. The CLI's `tenants` command parser
accepts the same hooks flags (`--hooksDir`, `--hooksWatch`, `--hooksPool` ignored,
`--hooksTimeout`) and applies them to every tenant through the jsvm hook:
`--hooksDir` is usually shared, so each tenant loads the same JS files into a
separate VM with isolated globals/state. Closing a tenant frees its VM; reopening
it reloads the hook files fresh. See [Multi-tenancy](../concepts/multi-tenancy.md).

## See also

- [Hooks reference](hooks.md)
- [Routing and middlewares](routing.md)
- [Command line](../getting-started/cli.md)
- [Compatibility with PocketBase](../internals/compatibility.md)
