# Coronet architecture

Coronet is a re-implementation of [PocketBase](https://pocketbase.io) in Nim 2.x.

**Goals**

1. **REST/realtime API compatibility with PocketBase** (v0.23+ API) so the official
   `pocketbase` JS/Dart SDKs work unchanged against a Coronet server. The PocketBase
   behaviour reference lives in `docs/pocketbase-ref/*.md` (derived from the Go source in
   `tmp/pocketbase`, which is not committed).
2. **Single self-contained binary**: SQLite is vendored and compiled in
   (`src/coronet/vendor/sqlite`), the admin UI (`ui/`, Vite + React + Bootstrap 5) is embedded at
   compile time and served at `/_/`.
3. **Usable as a library**: `import coronet` gives an `App` with hooks, custom routes,
   collection/record APIs and a `start()` proc, like `pocketbase.New()` in Go.
4. Data in a data directory (default `./data`, never committed): `data.db`,
   `auxiliary.db` (logs), `storage/` (uploaded files), `backups/`.

**Non-goals for the core library**: Go-specific plugins (ghupdate). The JS hooks
VM (`pb_hooks`) is an opt-in module (`coronet/jsvm`, vendored QuickJS-ng) used by
the binary; `import coronet` never compiles it. See `docs/wiki/library/js-hooks.md`.

## Runtime model

* One OS thread runs a `std/asyncdispatch` event loop with `std/asynchttpserver` (a vendored copy in `src/coronet/vendor/asynchttpserver.nim` that accepts requests without `Content-Length`).
* **Request handlers, hooks and the DB layer are synchronous** (plain closures, not
  `{.async.}`). SQLite calls are fast and serialised; this keeps the core and the
  library API simple. Only the HTTP server, SSE realtime fan-out and file streaming are
  async.
* A response may carry a `stream` callback (`proc(sock: AsyncSocket): Future[void]`) for
  SSE and large file downloads; the server writes the headers and awaits the callback.
* Slow outbound I/O (SMTP) runs on a background thread fed by a channel, so it never
  blocks the loop.
* Errors are Nim exceptions. `ApiError` (status, message, data) is converted to the
  PocketBase error JSON `{"status":400,"message":"...","data":{...}}` by the server;
  anything else becomes a 500 (message hidden unless `--dev`).

## Source layout

```
src/coronet.nim                 public library module: re-exports the API
src/coronet/
  db/sqlite3_ffi.nim            raw SQLite C bindings + amalgamation compile (DONE)
  db/sqlite.nim                 DbConn, DbValue, Row, exec/query, named params, tx (savepoints), stmt cache
  tools/security.nim            random, sha256, hmac, base64url, AES-256-GCM, JWT HS256
  tools/bcrypt.nim              bcrypt hash/verify ($2a$/$2b$/$2y$)
  tools/hook.nim                generic Hook[T] with priority/id, e.next() chaining, tagged hooks
  tools/router.nim              generic Router[T]: path patterns, groups, middlewares
  tools/multipart.nim           multipart/form-data parser, urlencoded parser
  tools/mime.nim                content sniffing (magic bytes) + extension -> mime table
  tools/datetime.nim            PocketBase DateTime ("2006-01-02 15:04:05.000Z") parse/format
  tools/cron.nim                cron expression parser + scheduler
  tools/picker.nim              `?fields=` picker incl. `:excerpt(max, ellipsis)` modifier
  tools/inflector.nim           snakecase, columnify, ucFirst, singularize
  tools/fexpr.nim               filter expression lexer/parser (AST)
  tools/search.nim              filter/sort -> SQL compiler over a FieldResolver interface
  tools/mailer.nim              SMTP client + message type
  tools/thumbs.nim              image thumbnails (stb_image, vendored)
  core/types.nim                ALL core object types (App, Collection, Field, Record, events)
  core/...                      models, persistence, validation, table sync, migrations, settings
  apis/...                      HTTP route handlers, one file per area, + server.nim
  cli.nim                       command line (serve, superuser, migrate)
  vendor/sqlite/, vendor/stb/   SQLite 3.55.0 amalgamation, stb image libraries (C, compiled in;
                                inside src/ so nimble installs them with the package)
src/coronet_main.nim -> bin coronet (thin: `let app = newApp(); app.runCli()`)
ui/                             Vite + React + Bootstrap 5 admin UI, uses the `pocketbase` npm SDK
tests/                          std/unittest tests: tests/test_<module>.nim; tests/run_all.sh runs them all
tests/e2e/                      node scripts using the official pocketbase JS SDK against a live server
```

## Coding conventions (all contributors, human or agent)

* Nim 2.4, `--mm:orc`, 2-space indent, exported symbols with `*`, `std/` prefix on imports.
* Compile/test from the repo root: `nim c -r --hints:off tests/test_<x>.nim`
  (`tests/config.nims` sets the path to `src/` and the output dir `tmp/testbin/`).
* No new nimble dependencies except those listed in `coronet.nimble`
  (`nimcrypto`, `regex`). The stdlib `std/re` is NOT allowed (needs libpcre).
* Every module has a `tests/test_<module>.nim` exercising the public API.
* Errors: raise `ValueError`/`DbError`/`ApiError` (never return error codes silently).
* JSON: `std/json` (`JsonNode` objects keep insertion order, which we rely on for output).
* Times are UTC. Use `tools/datetime` for the PocketBase text format.
* Keep modules free of global mutable state; state lives on `App`.

## Phase-1 module contracts (leaf modules, no dependency on core)

### db/sqlite.nim

```nim
type
  DbError* = object of CatchableError
    code*: int                    # sqlite extended result code
  DbValueKind* = enum dvNull, dvInt, dvFloat, dvText, dvBlob
  DbValue* = object
    case kind*: DbValueKind
    of dvNull: discard
    of dvInt: i*: int64
    of dvFloat: f*: float64
    of dvText: s*: string
    of dvBlob: b*: seq[byte]
  Row* = object
    cols*: seq[string]            # column names (same order as vals)
    vals*: seq[DbValue]
  DbConn* = ref object            # owns the sqlite3 handle + prepared statement cache
  Params* = seq[(string, DbValue)]   # named params, names WITHOUT the leading ':'

const DefaultPragmas* = [ "journal_mode = WAL", "synchronous = NORMAL",
  "foreign_keys = ON", "busy_timeout = 10000", "journal_size_limit = 200000000",
  "temp_store = MEMORY", "cache_size = -32000" ]

proc openDb*(path: string, pragmas: openArray[string] = DefaultPragmas): DbConn  # ":memory:" ok; creates parent dir
proc close*(db: DbConn)
proc dbValue*(x: <int|int64|float|string|bool|seq[byte]|JsonNode|type(nil)>): DbValue  # overloads; also `converter`-free
proc toJson*(v: DbValue): JsonNode ; proc `$`*(v: DbValue): string ; proc isNull*(v): bool
proc exec*(db: DbConn, sql: string, args: varargs[DbValue]): int64          # positional `?`, returns changes
proc exec*(db: DbConn, sql: string, params: Params): int64                  # named `:name`
proc execScript*(db: DbConn, sql: string)                                   # many statements, no params
proc query*(db: DbConn, sql: string, args: varargs[DbValue]): seq[Row]
proc query*(db: DbConn, sql: string, params: Params): seq[Row]
proc queryOne*(...same overloads...): Option[Row]                           # first row or none
proc scalar*(...): DbValue                                                 # first col of first row or dvNull
iterator rows*(db: DbConn, sql: string, params: Params): Row
proc lastInsertRowId*(db: DbConn): int64
proc inTransaction*(db: DbConn): bool
proc transaction*(db: DbConn, body: proc ()) # BEGIN IMMEDIATE / nested -> SAVEPOINT; commit, or rollback + re-raise
proc tableExists*(db: DbConn, name: string): bool
proc tableColumns*(db: DbConn, name: string): seq[string]
proc quoteIdent*(name: string): string       # `"name"` with inner quotes doubled
proc backupTo*(db: DbConn, destPath: string) # sqlite3 online backup API
proc `[]`*(r: Row, col: string): DbValue ; proc `[]`*(r: Row, i: int): DbValue   # KeyError on missing
proc getStr*(v: DbValue): string ; getInt*: int64 ; getFloat*: float ; getBool*: bool  # lenient conversions
proc toJsonObject*(r: Row): JsonNode
```

### tools/security.nim, tools/bcrypt.nim

```nim
const AlphanumericAlphabet* = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
proc randomString*(length: int): string                      # crypto RNG (std/sysrand), alphanumeric
proc randomStringWithAlphabet*(length: int, alphabet: string): string
proc pseudorandomString*(length: int): string                # std/random, non-crypto
proc sha256*(s: string): string   # lowercase hex
proc sha512*(s: string): string   # lowercase hex
proc md5*(s: string): string      # lowercase hex (std/md5 is fine)
proc hmacSha256*(data, key: string): string       # lowercase hex
proc hmacSha256Raw*(data, key: string): string    # raw bytes in a string
proc equal*(a, b: string): bool                    # constant time
proc base64UrlEncode*(s: string, pad = false): string ; proc base64UrlDecode*(s: string): string
proc encrypt*(data: string, key: string): string   # AES-256-GCM, key must be 32 bytes; std base64 of nonce(12)||ciphertext||tag
proc decrypt*(cipherText: string, key: string): string   # inverse; raises ValueError
type JwtError* = object of ValueError
proc newJwt*(payload: JsonNode, signingKey: string, durationSecs: int64): string   # HS256, sets "exp" = now+duration (unix secs)
proc parseJwt*(token: string, verificationKey: string): JsonNode    # verifies alg HS256, signature, exp (and nbf/iat if present); JwtError
proc parseUnverifiedJwt*(token: string): JsonNode                   # claims only, still JwtError on malformed

proc bcryptHash*(password: string, cost = 10): string   # "$2a$10$..." (Go x/crypto compatible); password truncated at 72 bytes
proc bcryptVerify*(password, hash: string): bool        # accepts $2a$ $2b$ $2y$
```

### tools/hook.nim

```nim
type
  HookEvent* = ref object of RootObj        # base for all events
    nextFn*: proc () {.closure.}            # set by the hook runner
  HookHandler*[T] = object
    id*: string                             # auto-generated when empty
    priority*: int                          # lower runs first; stable for equal priority
    fn*: proc (e: T) {.closure.}
  Hook*[T] = ref object
proc newHook*[T](): Hook[T]
proc next*(e: HookEvent)                    # calls the next handler or the final callback; no-op at end
proc bindFn*[T](h: Hook[T], fn: proc(e: T)): string                    # priority 0, returns id
proc bind*[T](h: Hook[T], handler: HookHandler[T]): string             # replaces same id
proc unbind*[T](h: Hook[T], ids: varargs[string]) ; proc unbindAll*[T](h: Hook[T]) ; proc len*[T](h: Hook[T]): int
proc trigger*[T](h: Hook[T], e: T, final: proc(e: T) = nil)
   # Runs handlers in order; each must call e.next() to continue. After the last handler,
   # `final` runs (if not nil). If a handler does not call next, the chain stops (final not run).
   # Exceptions propagate. Restores e.nextFn afterwards so nested triggers on the same event work.
type TaggedHook*[T] = object    # view over a Hook[T] filtering by tags
proc tagged*[T](h: Hook[T], tags: varargs[string]): TaggedHook[T]
proc bindFn*[T](h: TaggedHook[T], fn: proc(e: T)): string
   # Handler runs only when `e.tags()` contains one of the tags (or tags empty); otherwise it just calls e.next().
   # Requires a `proc tags(e: T): seq[string]` overload for T (mixin).
```

### tools/router.nim (generic, knows nothing about App)

```nim
type
  Middleware*[T] = object
    id*: string
    priority*: int          # lower first; default 0; stable order
    fn*: proc (e: T) {.closure.}
  Route*[T] = ref object
    httpMethod*: string     # "GET", "POST", ... or "" for any
    pattern*: string        # "/api/collections/{collection}/records/{id}" ; "{path...}" = rest wildcard
    action*: proc (e: T) {.closure.}
    middlewares*: seq[Middleware[T]]
    excludedMiddlewares*: seq[string]
  RouterGroup*[T] = ref object
    prefix*: string
    middlewares*: seq[Middleware[T]]
    excludedMiddlewares*: seq[string]
    children: routes and sub groups
  Router*[T] = ref object of RouterGroup[T]
  MatchResult*[T] = object
    found*: bool
    methodMismatch*: bool              # path matched but not the method -> 405
    route*: Route[T]
    params*: seq[(string, string)]     # url-decoded path params
    middlewares*: seq[Middleware[T]]   # flattened group+route chain, sorted by priority, minus excluded ids
proc newRouter*[T](): Router[T]
proc group*[T](g: RouterGroup[T], prefix: string): RouterGroup[T]
proc get*/post*/patch*/put*/delete*/any*[T](g: RouterGroup[T], pattern: string, action: proc(e: T)): Route[T]
proc route*[T](g, httpMethod, pattern, action): Route[T]
proc bindMw*[T](g: RouterGroup[T] | Route[T], mw: Middleware[T]) ; proc bindFn*(g|r, fn)  # chainable
proc unbindMw*[T](g|r, id: string)                                   # adds to excluded list
proc match*[T](r: Router[T], httpMethod, path: string): MatchResult[T]
   # Static segments beat params, params beat wildcards. Trailing slash ignored. HEAD matches GET.
```
The app-level chain runner (in apis/server.nim) runs `middlewares` then `action` using the
same `e.next()` mechanism as hooks (T must inherit HookEvent).

### tools/multipart.nim, tools/mime.nim

```nim
type UploadedFile* = object
  fieldName*, filename*, contentType*: string
  content*: string
type FormData* = object
  values*: seq[(string, string)]     # repeated keys preserved in order
  files*: seq[UploadedFile]
proc boundaryFromContentType*(ct: string): string            # "" if absent
proc parseMultipart*(body, boundary: string): FormData        # raises ValueError on malformed
proc parseUrlEncoded*(body: string): seq[(string, string)]   # + and %XX decoding
proc detectMime*(content: string, filename = ""): string      # magic bytes first (png, jpg, gif, webp, svg, pdf, zip, mp4, webm, mp3, wav, ogg, ico, bmp, avif, heic, json?, text/plain fallback), then extension; default "application/octet-stream"
proc mimeFromExt*(ext: string): string                        # ".png" -> "image/png"
```

### tools/datetime.nim

```nim
type PbDateTime* = object          # zero value = empty/unset
  t*: Time ; isSet*: bool
const PbDateLayout* = "yyyy-MM-dd HH:mm:ss'.'fff'Z'"     # "2024-01-02 15:04:05.000Z"
proc nowPb*(): PbDateTime
proc parsePbDate*(s: string): PbDateTime   # accepts PB format, RFC3339/ISO ("2024-01-02T15:04:05Z", with offset, with/without ms), "2024-01-02 15:04:05", "2024-01-02", unix seconds number; "" -> unset; ValueError otherwise
proc `$`*(d: PbDateTime): string            # PB format, "" if unset; always UTC
proc toUnix*(d): int64 ; proc fromUnix*(s: int64): PbDateTime ; proc `<`, `==`, add(d, dur)
```

### tools/cron.nim

```nim
type Schedule* = object   # parsed 5-field cron: minute hour day-of-month month day-of-week
proc parseCron*(expr: string): Schedule     # supports *, */n, a-b, a-b/n, lists, and macros @yearly @annually @monthly @weekly @daily @midnight @hourly; ValueError on bad input
proc isDue*(s: Schedule, t: DateTime): bool # minute resolution, UTC
type Cron* = ref object   # job registry; tick() is called once per minute by the app timer
proc newCron*(): Cron
proc add*(c: Cron, id, expr: string, fn: proc ()) ; proc remove*(c: Cron, id: string)
proc jobs*(c: Cron): seq[(string, string)]   # (id, expression) sorted by id
proc run*(c: Cron, id: string)               # run a job now (KeyError if missing)
proc tick*(c: Cron, t: DateTime)             # run due jobs; exceptions are caught and logged with echo
proc start*(c: Cron)                         # asyncdispatch timer aligned to the minute (addTimer)
```

### tools/picker.nim, tools/inflector.nim

```nim
proc pickFields*(data: JsonNode, fields: string): JsonNode
  # PocketBase `?fields=` semantics: comma list of dot paths, "*" wildcard per level,
  # applies to objects and arrays of objects (e.g. list responses: "items" are picked per item when
  # the caller passes the items array), and the ":excerpt(maxLen, withEllipsis?)" modifier that
  # strips HTML and truncates text. See docs/pocketbase-ref/01-records-api.md.
proc snakecase*(s: string): string ; proc columnify*(s: string): string ; proc ucFirst*(s: string): string
proc singularize*(s: string): string ; proc sentenize*(s: string): string
```
