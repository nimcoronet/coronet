# Tools (security, cron, datetime, ...)
Source: `src/coronet/tools/security.nim`, `src/coronet/tools/bcrypt.nim`, `src/coronet/tools/datetime.nim`, `src/coronet/tools/cron.nim`, `src/coronet/tools/hook.nim`, `src/coronet/tools/router.nim`, `src/coronet/tools/mailer.nim`, `src/coronet/tools/mime.nim`, `src/coronet/tools/multipart.nim`, `src/coronet/tools/picker.nim`, `src/coronet/tools/inflector.nim`, `src/coronet/tools/fexpr.nim`, `src/coronet/tools/search.nim`, `src/coronet/tools/thumbs.nim`, `src/coronet/tools/html2text.nim`, `src/coronet/tools/randomregex.nim`, `src/coronet/tools/dbindex.nim`, `src/coronet/tools/zip.nim`, `src/coronet/tools/inflate.nim`, `src/coronet/tools/s3.nim`, `src/coronet/tools/ecdsa.nim`

`import coronet` re-exports `security`, `datetime`, `cron`, `hook`, `router`, `mailer`
and `multipart`. The other modules listed here are imported explicitly from
`coronet/tools/<module>`. All tools are leaf modules (no dependency on `App`) unless
noted.

## security

Source: `src/coronet/tools/security.nim`

```nim
const AlphanumericAlphabet* = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
type JwtError* = object of ValueError

proc randomStringWithAlphabet*(length: int, alphabet: string): string
proc randomString*(length: int): string
proc pseudorandomString*(length: int): string
proc sha256*(s: string): string
proc sha512*(s: string): string
proc md5*(s: string): string
proc hmacSha256Raw*(data, key: string): string
proc hmacSha256*(data, key: string): string
proc equal*(a, b: string): bool
proc base64UrlEncode*(s: string, pad = false): string
proc base64UrlDecode*(s: string): string
proc encrypt*(data: string, key: string): string
proc decrypt*(cipherText: string, key: string): string
proc newJwt*(payload: JsonNode, signingKey: string, durationSecs: int64): string
proc parseJwt*(token: string, verificationKey: string): JsonNode
proc parseUnverifiedJwt*(token: string): JsonNode
```

- `randomStringWithAlphabet` uses `std/sysrand` with rejection sampling (uniform);
  length <= 0 returns `""`; alphabet length must be 1..256 or raises `ValueError`.
  `randomString` uses `AlphanumericAlphabet`; `pseudorandomString` uses `std/random`
  (not cryptographically secure).
- Hashes are lowercase hex (`hmacSha256Raw` returns raw bytes; argument order is
  `(data, key)`). `equal` is a constant-time comparison for equal-length strings.
- `base64UrlEncode` uses the URL-safe alphabet without padding by default;
  `base64UrlDecode` accepts unpadded input and raises `ValueError` on bad characters or
  padding.
- `encrypt`/`decrypt` implement AES-256-GCM with a 12-byte random nonce and 16-byte tag;
  the wire format is standard base64 of `nonce || ciphertext || tag`. The key must be
  exactly 32 bytes (`ValueError("AES-256 key must be exactly 32 bytes")`); decrypt raises
  `ValueError` on empty/invalid ciphertext, wrong padding, or authentication failure.
- `newJwt` creates HS256 JWTs (`{"alg":"HS256","typ":"JWT"}`), sets `exp = now +
  durationSecs` (unix seconds), then copies all payload keys over (so a payload `exp`
  overrides the generated one). Payload must be a JSON object.
- `parseJwt` expects three base64url segments, requires `alg == "HS256"`, verifies the
  HMAC-SHA256 signature in constant time, validates `exp` (expired when `now >= exp`),
  `nbf` (`now < nbf` → not valid yet) and `iat` (`now < iat` → used before issued), and
  returns the claims object. Errors raise `JwtError`.
- `parseUnverifiedJwt` parses the segments, requires HS256 and valid JSON object
  header/payload, validates the same time claims, and does **not** verify the
  signature (but still requires a valid base64url signature segment).

## bcrypt

Source: `src/coronet/tools/bcrypt.nim`

```nim
proc bcryptHash*(password: string, cost = 10): string
proc bcryptVerify*(password, hash: string): bool
```

- `bcryptHash` returns `$2a$<cost>$<salt><hash>`, using 16 random salt bytes;
  passwords longer than 72 bytes are truncated. A cost below 4 is reset to the
  default 10; a cost above 31 raises `ValueError("bcrypt cost out of range (4..31)")`.
- `bcryptVerify` accepts `$2a$`, `$2b$` and `$2y$` hashes, checks length 60, cost
  4..31 and valid base64 alphabet characters; malformed hashes return false rather
  than raising.

## ecdsa

Source: `src/coronet/tools/ecdsa.nim`

```nim
type
  EcPrivateKey* = object
    d*: array[32, byte]           # big-endian scalar, 1 <= d < n
  EcPublicKey* = object
    x*, y*: array[32, byte]       # big-endian affine coordinates

proc parseEcPrivateKeyPem*(pem: string): EcPrivateKey
proc publicKey*(key: EcPrivateKey): EcPublicKey
proc es256Sign*(key: EcPrivateKey, message: openArray[byte]): array[64, byte]
proc es256Sign*(key: EcPrivateKey, message: string): array[64, byte]
proc es256Verify*(pub: EcPublicKey, message: openArray[byte], sig: array[64, byte]): bool
proc es256Verify*(pub: EcPublicKey, message: string, sig: array[64, byte]): bool
proc signJwtES256*(header, claims: JsonNode, key: EcPrivateKey): string
```

ES256 (ECDSA over NIST P-256) used by
`POST /api/settings/apple/generate-client-secret` (Sign in with Apple client
secrets) and available for any other ES256/JWS need. It is **pure Nim** —
no C crypto and no new dependencies; nimcrypto supplies only SHA-256 and
HMAC-SHA256.

- `parseEcPrivateKeyPem` accepts PKCS#8 `-----BEGIN PRIVATE KEY-----`
  (the Apple .p8 format) and SEC1 `-----BEGIN EC PRIVATE KEY-----`, with
  CRLF/whitespace tolerance and Go-like skipping of leading non-PEM text.
  It raises `ValueError` for bad PEM/base64, malformed DER, non-EC keys,
  other curves and out-of-range scalars; the messages match golang-jwt v5
  for the cases the Apple endpoint can hit.
- `es256Sign` implements ECDSA with **RFC 6979 deterministic nonces**
  (HMAC-SHA256, section 3.2) and returns the JWS ES256 format: `r || s`,
  32 bytes each, big-endian, no low-s normalisation.
- `es256Verify` is the mirror image and also rejects `r`/`s` outside
  `[1, n-1]` and public keys that are not curve points.
- `signJwtES256` signs `base64url(header).base64url(claims)` and appends
  the base64url signature; `JsonNode` key insertion order is preserved, so
  callers control the exact header/claims order.
- Field arithmetic is 8x32-bit Montgomery multiplication (CIOS); point
  arithmetic is Jacobian (dbl-2001-b / add-2007-bl / madd-2007-bl);
  inversions use Fermat's little theorem. Secret scalars (the RFC 6979
  nonce and `d`) are multiplied with a fixed 4-bit window over a constant
  G-table selected with masks, so no branch or memory index depends on
  secret data.

## datetime

Source: `src/coronet/tools/datetime.nim`

```nim
const PbDateLayout* = "yyyy-MM-dd HH:mm:ss'.'fff'Z'"
type PbDateTime* = object
  t*: Time
  isSet*: bool
proc parsePbDate*(s: string): PbDateTime
proc nowPb*(): PbDateTime
proc `$`*(d: PbDateTime): string
proc toUnix*(d: PbDateTime): int64
proc fromUnix*(s: int64): PbDateTime
proc `<`*(a, b: PbDateTime): bool
proc `==`*(a, b: PbDateTime): bool
proc `<=`*(a, b: PbDateTime): bool
proc add*(d: PbDateTime, dur: Duration): PbDateTime
proc add*(d: PbDateTime, interval: TimeInterval): PbDateTime
```

- The zero/unset value (`isSet = false`) stringifies to `""`; `toUnix` returns Go's
  zero `time.Time` Unix value `-62135596800`; `fromUnix` sets the instant.
- `parsePbDate("")` returns an unset value. Numeric strings (optional sign, digits and
  one dot) are parsed as Unix seconds (float allowed). Otherwise dates must start with
  `YYYY-MM-DD`; optional time separator `T`, `t` or space followed by `HH:MM:SS`;
  optional fractional seconds (`.`/`,`, up to nanoseconds); optional `Z`/`z` or
  `±HH[:MM]`/`±HHMM` offset. The result is normalized to UTC. Invalid forms,
  out-of-range month/day/hour/min/sec/year or timezone offsets raise `ValueError`
  (`"invalid date: ..."`, `"invalid time: ..."`, `"invalid month: ..."`, etc.).
- `$` formats in UTC using `PbDateLayout` (`"2026-12-18 12:34:56.000Z"`).
- Comparisons order unset values before set values and consider two unset values
  equal. `add` accepts `std/times` `Duration` or `TimeInterval`.

## cron

Source: `src/coronet/tools/cron.nim`

```nim
type Schedule* = object
  minutes*, hours*, days*, months*, daysOfWeek*: HashSet[int]
  rawExpr*: string
type Cron* = ref object   # internal job list and timer generation
proc parseCron*(expr: string): Schedule
proc isDue*(s: Schedule, t: DateTime): bool
proc newCron*(): Cron
proc add*(c: Cron, id, expr: string, fn: proc ())
proc remove*(c: Cron, id: string)
proc removeAll*(c: Cron)
proc jobs*(c: Cron): seq[(string, string)]
proc run*(c: Cron, id: string)
proc tick*(c: Cron, t: DateTime) {.gcsafe.}
proc start*(c: Cron)
proc stop*(c: Cron)
```

- `parseCron` accepts 5 space-separated fields (`minute hour day-of-month month
  day-of-week`) or macros `@yearly`/`@annually`, `@monthly`, `@weekly`, `@daily`/
  `@midnight`, `@hourly`. Each segment supports `*`, lists with `,`, ranges `a-b`,
  steps `*/n` or `a-b/n`, and single values (step > 1 requires wildcard/range). Bounds
  are minutes 0–59, hours 0–23, days 1–31, months 1–12, weekdays 0–6 (0 = Sunday).
  Errors raise `ValueError` with messages such as `"invalid cron expression - must be
  a valid macro or to have exactly 5 space separated segments"`, `"invalid segment
  value - must be between the min and max of the segment"`.
- `isDue(schedule, t)` converts `t` to UTC and matches minute/hour/day-of-month
  (Go weekday numbering 0 = Sunday)/month/weekday. The day-of-month and weekday are
  both ANDed (no OR semantics).
- `Cron`: `add(id, expr, fn)` requires a non-nil `fn` (`ValueError("failed to add new
  cron job: fn must be non-nil function")`), parses the expression (`ValueError`
  prefixed `"failed to add new cron job: "`), and replaces an existing job with the
  same id. `remove` is a no-op if missing; `removeAll` clears; `jobs` returns
  `(id, expression)` sorted by id; `run(id)` executes immediately and raises
  `KeyError("cron job not found: " & id)` if missing.
- `tick(c, t)` snapshots jobs, runs each due job, catches `CatchableError` and prints
  `cron job '<id>' failed: <msg>` to stdout.
- `start(c)` schedules an async timer aligned to the next minute boundary and repeats
  every minute (calling `start` again restarts with a new generation); `stop`
  invalidates the pending timer. `serve` calls `app.cron.start()`; `bootstrap` only
  registers jobs, so library apps using `bootstrap` directly must start cron
  themselves if desired.

## hook

Source: `src/coronet/tools/hook.nim` (re-exported by `coronet` and used by every
`App` hook). See [Hooks reference](hooks.md) for the full semantics and all `App`
hooks. Public API:

```nim
type
  HookEvent* = ref object of RootObj
    nextFn*: proc () {.closure.}
  HookHandler*[T] = object
    id*: string
    priority*: int
    fn*: proc (e: T) {.closure.}
  Hook*[T] = ref object
  TaggedHook*[T] = object

proc newHook*[T](): Hook[T]
proc next*(e: HookEvent)
proc `bind`*[T](h: Hook[T], handler: HookHandler[T]): string {.discardable.}
proc bindFn*[T](h: Hook[T], fn: proc (e: T)): string {.discardable.}
proc unbind*[T](h: Hook[T], ids: varargs[string])
proc unbindAll*[T](h: Hook[T])
proc len*[T](h: Hook[T]): int
proc trigger*[T: HookEvent](h: Hook[T], e: T, final: proc (e: T) = nil)
proc tagged*[T](h: Hook[T], tags: varargs[string]): TaggedHook[T]
proc `bind`*[T](h: TaggedHook[T], handler: HookHandler[T]): string {.discardable.}
proc bindFn*[T](h: TaggedHook[T], fn: proc (e: T)): string {.discardable.}
```

## router

Source: `src/coronet/tools/router.nim`. See [Routing and middlewares](routing.md) for
matching rules, middleware chain semantics and the `RequestEvent` pipeline.
Public API:

```nim
type
  Middleware*[T] = object
    id*: string
    priority*: int
    fn*: proc (e: T) {.closure.}
  Route*[T] = ref object
    httpMethod*, pattern*: string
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
    found*, methodMismatch*: bool
    route*: Route[T]
    params*: seq[(string, string)]
    middlewares*: seq[Middleware[T]]

proc newRouter*[T](): Router[T]
proc group*[T](g: RouterGroup[T], prefix: string): RouterGroup[T] {.discardable.}
proc route*[T](g: RouterGroup[T], httpMethod, pattern: string, action: proc (e: T)): Route[T] {.discardable.}
proc get*[T](g: RouterGroup[T], pattern: string, action: proc (e: T)): Route[T] {.discardable.}
proc post*[T](g: RouterGroup[T], pattern: string, action: proc (e: T)): Route[T] {.discardable.}
proc patch*[T](g: RouterGroup[T], pattern: string, action: proc (e: T)): Route[T] {.discardable.}
proc put*[T](g: RouterGroup[T], pattern: string, action: proc (e: T)): Route[T] {.discardable.}
proc delete*[T](g: RouterGroup[T], pattern: string, action: proc (e: T)): Route[T] {.discardable.}
proc any*[T](g: RouterGroup[T], pattern: string, action: proc (e: T)): Route[T] {.discardable.}
proc head*[T](g: RouterGroup[T], pattern: string, action: proc (e: T)): Route[T] {.discardable.}
proc options*[T](g: RouterGroup[T], pattern: string, action: proc (e: T)): Route[T] {.discardable.}
proc search*[T](g: RouterGroup[T], pattern: string, action: proc (e: T)): Route[T] {.discardable.}
proc bindMw*[T](g: RouterGroup[T], mw: Middleware[T]): RouterGroup[T] {.discardable.}
proc bindMw*[T](r: Route[T], mw: Middleware[T]): Route[T] {.discardable.}
proc bindMw*[T](r: Router[T], mw: Middleware[T]): Router[T] {.discardable.}
proc bindFn*[T](g: RouterGroup[T], fn: proc (e: T)): RouterGroup[T] {.discardable.}
proc bindFn*[T](r: Route[T], fn: proc (e: T)): Route[T] {.discardable.}
proc bindFn*[T](r: Router[T], fn: proc (e: T)): Router[T] {.discardable.}
proc unbindMw*[T](g: RouterGroup[T], id: string): RouterGroup[T] {.discardable.}
proc unbindMw*[T](r: Route[T], id: string): Route[T] {.discardable.}
proc unbindMw*[T](r: Router[T], id: string): Router[T] {.discardable.}
proc match*[T](r: Router[T], httpMethod, path: string): MatchResult[T]
proc runChain*[T: HookEvent](e: T, middlewares: seq[Middleware[T]], action: proc (e: T))
```

## mailer

Source: `src/coronet/tools/mailer.nim`. See [Mailer](mailer.md) for the MIME builder,
SMTP/sendmail behavior, timeouts, TLS rules and App-level record email helpers.

## mime

Source: `src/coronet/tools/mime.nim`

```nim
const DefaultMime* = "application/octet-stream"
proc mimeFromExt*(ext: string): string
proc detectMime*(content: string, filename = ""): string
```

- `mimeFromExt` accepts an extension with or without a leading dot, case-insensitive;
  unknown/empty returns `DefaultMime`.
- `detectMime` first checks content magic bytes (PNG, JPEG, GIF, WebP, WAV, PDF, ZIP,
  Ogg audio/video, ICO, BMP, MP3, ISO BMFF MP4/AVIF/HEIC/HEIF, WebM/Matroska, SVG,
  JSON), then the filename extension, then returns `"text/plain"` if the content looks
  like valid UTF-8 text, otherwise `DefaultMime`.

## multipart

Source: `src/coronet/tools/multipart.nim` (re-exported by `coronet`)

```nim
type
  UploadedFile* = object
    fieldName*, filename*, contentType*: string
    content*: string
    originalName*: string
type FormData* = object
  values*: seq[(string, string)]
  files*: seq[UploadedFile]

proc parseHeaderParams*(s: string): seq[(string, string)]
proc boundaryFromContentType*(ct: string): string
proc parseMultipart*(body, boundary: string): FormData
proc parseUrlEncoded*(body: string): seq[(string, string)]
```

- `parseHeaderParams` parses `; key=value` parameters, lower-casing keys and unquoting
  quoted values with backslash escapes.
- `parseMultipart` requires a non-empty boundary and CRLF-delimited boundaries; it
  raises `ValueError` with messages `"multipart: missing boundary"`, `"multipart:
  boundary not found in body"`, `"multipart: malformed boundary"`, etc. It parses
  folded headers, `Content-Disposition: form-data` with `name`, `filename`, `filename*`
  (RFC 5987 decoding), skips file parts with an empty filename, defaults file
  `contentType` to `"application/octet-stream"`, and preserves repeated value fields
  in order in `values` and file parts in `files`.
- `parseUrlEncoded` splits on `&`, splits each part on the first `=`, and decodes `+`
  and `%XX` in keys and values.

## picker

Source: `src/coronet/tools/picker.nim`

```nim
proc pickFields*(data: JsonNode, fields: string): JsonNode
```

Implements PocketBase `?fields=` selection: comma-separated dot paths, `*` wildcard
per level, objects and arrays of objects (non-object array items are copied as-is),
and the modifier `field:excerpt(max, withEllipsis?)`. `excerpt` requires a positive
integer max (`"max argument is required - expected (max, withEllipsis?)"`, `"max
argument must be > 0"`), accepts optional Go-bool second argument, parses the value
as HTML, strips excluded elements (`head`, `style`, `script`, `iframe`, `embed`,
`applet`, `object`, `svg`, `img`, `picture`, `dialog`, `template`, `button`, `form`,
`textarea`, `input`, `select`, `option`), collapses whitespace, treats non-inline tags
as spaces, truncates to `max` runes (trimmed) and appends `"..."` when requested.
Unknown modifiers or malformed expressions raise `ValueError`. Returns a new tree; the
input is not modified.

## inflector

Source: `src/coronet/tools/inflector.nim`

```nim
proc ucFirst*(s: string): string
proc columnify*(s: string): string
proc sentenize*(s: string): string
proc snakecase*(s: string): string
proc camelize*(s: string): string
proc sanitize*(str: string, removePattern: string): string
proc singularize*(s: string): string
```

- `ucFirst` upper-cases the first Unicode rune; `columnify` keeps only `[A-Za-z0-9_.
  *-@#]`; `sentenize` trims, upper-cases first, and appends `.` unless ending in `.`,
  `?` or `!`.
- `snakecase` removes non-alphanumeric characters and converts to lowercase snake_case
  (e.g. `"myTestDB"` → `"my_test_db"`); `camelize` removes non-alphanumeric characters
  and upper-cases each word (including the first), preserving digits; `singularize`
  applies the ported PocketBase regex singularization rules.
- `sanitize` removes all regex matches of `removePattern`; invalid regex raises
  `ValueError`.

## fexpr

Source: `src/coronet/tools/fexpr.nim`

```nim
type
  TokenKind* = enum tkUnexpected = "unexpected", tkEOF = "eof", tkWS = "whitespace",
    tkJoin = "join", tkSign = "sign", tkIdentifier = "identifier",
    tkFunction = "function", tkNumber = "number", tkText = "text",
    tkGroup = "group", tkComment = "comment"
  Token* = object
    kind*: TokenKind
    literal*: string
    meta*: JsonNode
    args*: seq[Token]
  JoinOp* = enum joinAnd = "&&", joinOr = "||"
  SignOp* = enum signEq = "=", signNeq = "!=", signLike = "~", signNlike = "!~",
    signLt = "<", signLte = "<=", signGt = ">", signGte = ">=",
    signAnyEq = "?=", signAnyNeq = "?!=", signAnyLike = "?~", signAnyNlike = "?!~",
    signAnyLt = "?<", signAnyLte = "?<=", signAnyGt = "?>", signAnyGte = "?>="
  ExprKind* = enum ekExpr, ekGroup
  ExprGroup* = object
    join*: JoinOp
    case kind*: ExprKind
    of ekExpr: left*, right*: Token; op*: SignOp
    of ekGroup: items*: seq[ExprGroup]
  Scanner* = object   # internal state for newScanner/scan
  # Go-style quoting helpers
proc goQuote*(s: string): string
proc goQuoteRune*(cp: int32): string
proc newScanner*(data: string): Scanner
proc scan*(s: var Scanner): tuple[token: Token, err: string]
proc scanAll*(text: string): seq[Token]
proc parse*(text: string): seq[ExprGroup]
```

`parse` tokenizes and parses a PocketBase filter expression into a flat list of
`ExprGroup` values (no operator precedence; groups communicate joins). It supports
function tokens (`geoDistance`, `strftime`, nested functions up to depth 3), comments,
quoted text, numbers, identifiers and all sign/join operators. Invalid input raises
`ValueError` with Go-compatible messages (`"empty filter expression"`, `"invalid or
incomplete filter expression"`, `"expected && or ||, got ..."`). `goQuote`/`goQuoteRune`
mirror Go's `strconv.Quote`/`QuoteRune`.

## search

Source: `src/coronet/tools/search.nim` (also exports `sqlite.Params`/`DbValue`/`Row`/
`DbConn` and `query.SelectQuery`/`newSelect`/`andWhere`/`addJoin`/`build`/`countSql`/
`nextParamName`/`mergeParams`/`mergeParamsInto`/`paramsSet`/`normalizeSql`)

```nim
const DefaultPerPage* = 30
const MaxPerPage* = 1000
const DefaultFilterExprLimit* = 200
const DefaultSortExprLimit* = 8
const MaxFilterLength* = 3500
const MaxSortFieldLength* = 255
const SortAsc* = "ASC"
const SortDesc* = "DESC"
const RandomSortKey* = "@random"
const RowidSortKey* = "@rowid"

type
  NullFallbackPreference* = enum NullFallbackAuto = 0,
    NullFallbackDisabled = 1, NullFallbackEnforced = 2
  Join* = object
    tableName*, tableAlias*, on*: string
    params*: Params
  MultiMatchSubquery* = object
    targetTableAlias*, fromTableName*, fromTableAlias*, valueIdentifier*: string
    joins*: seq[Join]
    params*: Params
  ResolverResult* = object
    identifier*: string
    nullFallback*: NullFallbackPreference
    noCoalesce*: bool
    params*: Params
    multiMatchSubquery*: ref MultiMatchSubquery
    afterBuild*: proc (expr: string): string
  FieldResolver* = ref object of RootObj
  SimpleFieldResolver* = ref object of FieldResolver
    allowedFields*: seq[string]
  SortField* = object
    name*, direction*: string
  SearchResult* = object
    page*, perPage*, totalItems*, totalPages*: int
    rows*: seq[Row]
  TokenResolverFn* = proc (tok: Token): ResolverResult
  TokenFunction* = proc (argResolver: TokenResolverFn, args: seq[Token]): ResolverResult
  Provider* = ref object
    fieldResolver*: FieldResolver
    query*: SelectQuery
    hasQuery*: bool
    countCol*: string
    sorts*: seq[SortField]
    filters*: seq[string]
    page*, perPage*: int
    skipTotal*: bool
    maxFilterExprLimit*, maxSortExprLimit*: int

var macroTimeNow*: proc (): Time = proc (): Time = getTime()

proc identifierMacros*(): OrderedTable[string, proc (): DbValue]
proc build*(m: MultiMatchSubquery, params: var Params): string
proc build*(m: MultiMatchSubquery): string
proc geoDistanceFunction*(argResolver: TokenResolverFn, args: seq[Token]): ResolverResult
proc strftimeFunction*(argResolver: TokenResolverFn, args: seq[Token]): ResolverResult
proc tokenFunctions*(): Table[string, TokenFunction]
method resolve*(r: FieldResolver, field: string): ResolverResult {.base.}
method updateQuery*(r: FieldResolver, q: var SelectQuery) {.base.}
proc newSimpleFieldResolver*(allowedFields: varargs[string]): SimpleFieldResolver
proc newSimpleFieldResolver*(allowedFields: seq[string]): SimpleFieldResolver
method resolve*(r: SimpleFieldResolver, field: string): ResolverResult
method updateQuery*(r: SimpleFieldResolver, q: var SelectQuery)
proc replacePlaceholders*(raw: string, replacements: Params): string
proc replacePlaceholders*(raw: string, replacements: JsonNode): string
proc buildFilterExprWithLimit*(filter: string, resolver: FieldResolver,
  maxExpressions: int, replacements: Params): (string, Params)
proc buildFilterExprWithLimit*(filter: string, resolver: FieldResolver,
  maxExpressions: int): (string, Params)
proc buildFilterExprWithLimit*(filter: string, resolver: FieldResolver,
  maxExpressions: int, replacements: JsonNode): (string, Params)
proc buildFilterExpr*(filter: string, resolver: FieldResolver): (string, Params)
proc buildFilterExpr*(filter: string, resolver: FieldResolver,
  replacements: Params): (string, Params)
proc buildFilterExpr*(filter: string, resolver: FieldResolver,
  replacements: JsonNode): (string, Params)
proc parseSortFromString*(s: string): seq[SortField]
proc buildSortExpr*(f: SortField, resolver: FieldResolver): string
proc aliasOrIdentifier*(s: string): string
proc execSearch*(db: DbConn, baseQuery: SelectQuery, resolver: FieldResolver,
  filters: seq[string], sorts: seq[SortField], page, perPage: int,
  skipTotal: bool, maxPerPage = MaxPerPage, defaultPerPage = DefaultPerPage,
  maxFilterExprLimit = DefaultFilterExprLimit, maxSortExprLimit = DefaultSortExprLimit,
  countCol = "id"): SearchResult
proc search*(db: DbConn, q: SelectQuery, resolver: FieldResolver,
  page, perPage: int, filter: string, sort: string, skipTotal: bool,
  maxPerPage = 1000, defaultPerPage = 30,
  maxFilterExprLimit = DefaultFilterExprLimit, maxSortExprLimit = DefaultSortExprLimit,
  countCol = "id"): SearchResult
proc newProvider*(fieldResolver: FieldResolver): Provider
proc withMaxFilterExprLimit*(p: Provider, max: int): Provider
proc withMaxSortExprLimit*(p: Provider, max: int): Provider
proc withQuery*(p: Provider, q: SelectQuery): Provider
proc withoutQuery*(p: Provider): Provider
proc withSkipTotal*(p: Provider, skipTotal: bool): Provider
proc withCountCol*(p: Provider, name: string): Provider
proc withPage*(p: Provider, page: int): Provider
proc withPerPage*(p: Provider, perPage: int): Provider
proc withSort*(p: Provider, sort: seq[SortField]): Provider
proc addSort*(p: Provider, field: SortField): Provider
proc withFilter*(p: Provider, filter: seq[string]): Provider
proc addFilter*(p: Provider, filter: string): Provider
proc parse*(p: Provider, urlQuery: string)
proc exec*(p: Provider, db: DbConn): SearchResult
proc parseAndExec*(p: Provider, db: DbConn, urlQuery: string): SearchResult
```

- `identifierMacros()` returns 16 thunks: `@now`, `@yesterday`, `@tomorrow`, `@second`,
  `@minute`, `@hour`, `@day`, `@month`, `@weekday`, `@year`, `@todayStart`,
  `@todayEnd`, `@monthStart`, `@monthEnd`, `@yearStart`, `@yearEnd`, using
  `macroTimeNow()` (overridable, UTC).
- `tokenFunctions()` maps `"geoDistance"` and `"strftime"` to the token functions used
  by the filter compiler.
- `SimpleFieldResolver` allows fields matching any allowed entry; entries wrapped in
  `^...$` are compiled as regular expressions (`contains`), otherwise exact matches
  are required. An empty allowed list allows everything. It resolves dot paths,
  relation ids, JSON paths and supports `MultiMatchSubquery` via `updateQuery`.
- `buildFilterExpr*` compiles a filter to SQL expression + named `Params` with limit
  `DefaultFilterExprLimit` (200 expressions); `buildFilterExprWithLimit` lets you set
  the limit. `replacePlaceholders` replaces `{:name}` in raw filter strings with
  serialized values (strings Go-quoted; JSON strings escaped, arrays/objects
  serialized). `parseSortFromString` splits comma lists and treats a leading `-` as
  `"DESC"`, optional leading `+` as `"ASC"`, otherwise `"ASC"`. `buildSortExpr`
  resolves `@random` to `RANDOM()` and `@rowid` to `_rowid_`; anything else uses the
  resolver.
- `search`/`execSearch` compile filters (ANDed), sorts, call `resolver.updateQuery`,
  normalize `page <= 0` to 1 and `perPage` (`<=0` → default 30, `>maxPerPage` →
  maxPerPage), run a `COUNT(DISTINCT <countCol>)` unless `skipTotal` (then totalItems
  and totalPages are `-1`), and apply limit/offset. Length/limit violations raise
  `ValueError` (`"max filter length limit reached"`, `"max sort expressions limit
  reached"`, `"max sort field length limit reached"`, `"max filter expressions limit
  reached"`).
- `Provider`: `newProvider(resolver)` starts with `page=1`, `perPage=30`,
  `skipTotal=false`, `countCol="id"`, limits 200/8; `parse` reads query params
  `skipTotal` (Go bool), `page`, `perPage` (Go int, raises on invalid), `sort`, and
  `filter` (multiple query params are read by first value; semicolon in the query
  raises `ValueError("invalid semicolon separator in query")`); `exec` requires a query
  (`ValueError("search query is not set")`); `parseAndExec` does both.

## thumbs

Source: `src/coronet/tools/thumbs.nim`

```nim
proc createThumb*(original: string, thumbSize: string,
                  contentType: string): tuple[data: string, contentType: string]
```

Generates a thumbnail from image bytes (`original` is the image content; `contentType`
is the detected input type). `thumbSize` must be `WxH`, `WxHt`, `WxHb` or `WxHf`
(positive or zero dimensions; both zero invalid): `WxH` center-fills/crops, `t`/`b`
crop aligned top/bottom, `f` fits inside the box preserving aspect ratio; a zero
width or height preserves the aspect ratio in the other dimension. Decoding supports
PNG, JPEG, GIF and BMP via vendored stb; encoding returns `image/jpeg` for JPEG input
and `image/png` otherwise (GIF/BMP become PNG, matching the recorded divergence;
WebP is decoded as unsupported and callers fall back to the original). Images above
64 MP are refused. Invalid sizes or undecodable/empty images raise `ValueError`.

## html2text

Source: `src/coronet/tools/html2text.nim`

```nim
proc html2Text*(htmlDocument: string): string
```

Port of PocketBase's simple HTML-to-text converter: not an HTML validator; links become
`[text](url)`, `<li>` items get `"- "`, indentation is stripped, trailing spaces are
preserved, consecutive newlines collapse unless separated by `<br>`, and content of
`style`, `script`, `iframe`, `applet`, `object`, `svg`, `img`, `button`, `form`,
`textarea`, `input`, `select`, `option`, `template` is skipped (raw-text tags are
handled without nested parsing).

## randomregex

Source: `src/coronet/tools/randomregex.nim`

```nim
proc generateRandomByPattern*(pattern: string): string
```

Generates a random string matching the supported regex subset used by
`autogeneratePattern`: literals, character classes/ranges and negation, escapes
(`\d`, `\w`, `\s` and negations, `\n`, `\t`, ...), `.` (printable ASCII 32..126),
groups, alternation, `?`, `*`, `+`, `{n}`, `{n,}`, `{n,m}`, and anchors `^`/`$`.
Unbounded quantifiers use max repeat 6. Empty/malformed/unsupported patterns raise
`ValueError`.

## dbindex

Source: `src/coronet/tools/dbindex.nim`

```nim
type
  IndexColumn* = object
    name*, collate*, sort*: string
  Index* = object
    schemaName*, indexName*, tableName*, where*: string
    columns*: seq[IndexColumn]
    unique*, optional*: bool

proc isValid*(idx: Index): bool
proc build*(idx: Index): string
proc parseIndex*(createIndexExpr: string): Index
proc findSingleColumnUniqueIndex*(indexes: seq[string], column: string): tuple[index: Index, found: bool]
proc hasSingleColumnUniqueIndex*(indexes: seq[string], column: string): bool
```

- `parseIndex` parses `CREATE [UNIQUE] INDEX [IF NOT EXISTS] [schema.]name ON table
  (cols...) [WHERE ...]` (case-insensitive, quotes/backticks/brackets stripped,
  per-column `COLLATE` and `ASC|DESC`, quoted/parenthesized expressions preserved). On
  no match returns an empty `Index`; invalid columns clear `columns`.
- `isValid` requires non-empty `indexName`, `tableName` and `columns`; `build` returns
  `""` when invalid, otherwise reconstructs SQL with backtick-quoted identifiers (raw
  column expressions containing space/`(` are kept as-is) and newline formatting for
  multi-column indexes.
- `findSingleColumnUniqueIndex` returns the first unique single-column index whose
  column name matches case-insensitively; `hasSingleColumnUniqueIndex` is its bool
  wrapper. Used by field/collection validation for email/tokenKey/identity fields.

## zip

Source: `src/coronet/tools/zip.nim`, `src/coronet/tools/inflate.nim`

```nim
type
  ZipError* = object of CatchableError
  ZipEntry* = object
    name*: string
    `method`*: int             ## 0 = stored, 8 = deflated
    crc32*: uint32
    compressedSize*, uncompressedSize*: uint64
    localHeaderOffset*: uint64
    modTime*, modDate*: uint16
    isDir*: bool
  ZipWriter* = ref object
    path*: string
    closed*: bool
    # private offset/file/entries

const MaxZipEntrySize* = 1024'u64 * 1024'u64 * 1024'u64  # 1 GiB bomb guard

proc crc32*(content: string): uint32
proc dosDateTime*(t: Time): tuple[time, date: uint16]
proc zipSafePath*(name: string): string
proc newZipWriter*(path: string): ZipWriter
proc addEntry*(z: ZipWriter, name, content: string, mtime = getTime())
proc close*(z: ZipWriter)
proc writeZip*(path: string, entries: openArray[tuple[name, content: string]])
proc readZipEntries*(path: string): seq[ZipEntry]
proc readZipEntry*(f: File, e: ZipEntry,
                   maxUncompressedSize = MaxZipEntrySize): string
proc readZip*(path: string,
              maxUncompressedSize = MaxZipEntrySize): seq[tuple[name, content: string]]
proc extractZip*(zipPath, destDir: string,
                 maxUncompressedSize = MaxZipEntrySize)
```

- Writing uses stored entries with CRC-32 and DOS timestamps (UTC); names must be
  non-empty relative forward-slash paths without drive letters, backslashes, NUL or
  `..` (ZipError). >4 GiB rejected; no Zip64. `newZipWriter` creates/truncates (with
  parent dirs); `addEntry` writes a local header+content; `close` writes the central
  directory/EOCD (idempotent); `writeZip` writes all and closes.
- Reading: `readZipEntries` parses the central directory (tolerates trailing comment;
  zip64/encrypted/malformed raise `ZipError`). `readZipEntry` supports **stored (0)
  and deflated (8)** entries; deflate uses pure-Nim RFC 1951 `inflateRaw`
  (`coronet/tools/inflate.nim`, stored/fixed/dynamic Huffman blocks). Other methods,
  encryption and zip64 raise `ZipError`. Size is checked against the central
  directory and optional `maxUncompressedSize` (default `MaxZipEntrySize` = 1 GiB) and
  CRC-32 is verified. `readZip` loads all entries; `extractZip` applies `zipSafePath`
  (zip-slip protection), creates dirs and writes under `destDir`.
- `inflate.nim`: `InflateError`, `DefaultMaxInflateOutput = 256 MiB`,
  `inflateRaw*(data: string, maxOutputSize: int = DefaultMaxInflateOutput): string`
  (raises `InflateError` on malformed input or output over the limit).

## s3

Source: `src/coronet/tools/s3.nim`. See [Filesystem](filesystem.md) for the client
operations, uploader, list parameters, errors and key escaping used by `S3FileSystem`.
Summary of public types/procs:

```nim
type
  S3Request* = object
    httpMethod*, url*: string
    headers*: seq[(string, string)]
    body*: string
  S3Response* = object
    status*: int
    headers*: seq[(string, string)]
    body*: string
  S3Transport* = proc (req: S3Request): S3Response {.closure.}
  GoUrlMode* = enum gmPath, gmPathSegment, gmQueryComponent, gmFragment
  GoUrl* = object
    ok*: bool
    scheme*, host*, path*, rawQuery*, rawFragment*, opaque*: string
  S3Client* = ref object
    bucket*, region*, endpoint*, accessKey*, secretKey*: string
    usePathStyle*: bool
    timeoutMs*: int
    transport*: S3Transport
  S3Error* = object of CatchableError
    status*: int
    code*, s3Message*, requestId*, resource*, raw*: string
  S3NotFound* = object of S3Error
  HeadObjectResponse* = object
    contentType*, contentDisposition*, contentEncoding*, contentLanguage*,
      cacheControl*, contentRange*, etag*: string
    contentLength*: int64
    lastModified*: Time
    metadata*: seq[(string, string)]
  CopyObjectResponse* = object
    etag*: string
    lastModified*: Time
  ListObjectContent* = object
    key*, etag*, storageClass*: string
    size*: int64
    lastModified*: Time
  ListObjectsResponse* = object
    contents*: seq[ListObjectContent]
    commonPrefixes*: seq[string]
    isTruncated*: bool
    nextContinuationToken*: string
    keyCount*, maxKeys*: int
  ListParams* = object
    prefix*, delimiter*, continuationToken*, startAfter*, encodingType*: string
    maxKeys*: int
    fetchOwner*: bool

const AwsS3ServiceCode* = "s3"
const AwsSignAlgorithm* = "AWS4-HMAC-SHA256"
const AwsTerminationString* = "aws4_request"
const MetadataPrefix* = "x-amz-meta-"
const AwsDateTimeLayout* = "yyyyMMdd'T'HHmmss'Z'"
const AwsDateLayout* = "yyyyMMdd"
const Rfc1123Layout* = "ddd, dd MMM yyyy HH:mm:ss 'GMT'"
const S3DefaultTimeoutMs* = 30_000
const S3DefaultMaxConcurrency* = 5
const S3DefaultMinPartSize* = 6 shl 20
const GoXmlHeader* = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"

proc newS3Client*(bucket, region, endpoint, accessKey, secretKey: string,
                  usePathStyle: bool): S3Client
proc getHeader*(headers: seq[(string, string)], name: string): string
proc setHeader*(headers: var seq[(string, string)], name, value: string)
proc hexLower*(data: openArray[byte]): string
proc sha256Hex*(content: string): string
proc hmacSha256Raw*(key: openArray[byte], content: string): seq[byte]
proc shouldEscape*(c: char): bool
proc escape*(s: string): string
proc escapePath*(path: string): string
proc escapeQuery*(values: seq[(string, seq[string])]): string
proc shouldEscapeGo*(c: char, mode: GoUrlMode): bool
proc escapeGo*(s: string, mode: GoUrlMode): string
proc goQueryEscape*(s: string): string
proc goPathEscape*(s: string): string
proc unescapeGo*(s: string, mode: GoUrlMode): tuple[ok: bool, value: string]
proc parseGoQuery*(rawQuery: string): seq[(string, seq[string])]
proc parseGoUrl*(s: string): GoUrl
proc url*(c: S3Client, path: string): string
proc canonicalAndSignedHeaders*(headers: seq[(string, string)]):
    tuple[canonical, signed: string]
proc sign*(c: S3Client, req: var S3Request, now: Time)
proc parseXmlRoot*(body: string): XmlNode
proc childText*(root: XmlNode, name: string): string
proc xmlEscapeText*(s: string): string
proc newS3Error*(status: int, code = "", message = "", requestId = "",
                 resource = "", raw = ""): ref S3Error
proc parseS3ErrorBody*(status: int, rawBody: string): ref S3Error
proc raiseS3ErrorFromResponse*(resp: S3Response)
proc signAndSend*(c: S3Client, req: S3Request): S3Response
proc extractMetadata*(headers: seq[(string, string)]): seq[(string, string)]
proc loadHead*(resp: S3Response): HeadObjectResponse
proc getObject*(c: S3Client, key: string): tuple[head: HeadObjectResponse, body: string]
proc headObject*(c: S3Client, key: string): HeadObjectResponse
proc deleteObject*(c: S3Client, key: string)
proc copyObjectResult*(c: S3Client, srcKey, dstKey: string): CopyObjectResponse
proc copyObject*(c: S3Client, srcKey, dstKey: string)
proc encode*(params: ListParams): string
proc listObjects*(c: S3Client, params: ListParams): ListObjectsResponse
proc uploadObject*(c: S3Client, key, payload: string, contentType = "",
                   metadata: openArray[(string, string)] = @[],
                   minPartSize = S3DefaultMinPartSize,
                   maxConcurrency = S3DefaultMaxConcurrency)
proc putObject*(c: S3Client, key, content: string, contentType = "",
                metadata: openArray[(string, string)] = @[])
```

- `signAndSend` signs with SigV4 (`AWS4-HMAC-SHA256`) and sends through
  `client.transport` when set or a real HTTP client otherwise; responses with status
  >= 300 raise `S3Error`/`S3NotFound`.
- URL escaping follows Go's `net/url` semantics (`escapeGo`, `goQueryEscape`,
  `goPathEscape`, `parseGoUrl`, `parseGoQuery`); `url(c, path)` builds virtual-host or
  path-style object URLs (`usePathStyle`).
- `loadHead`/`extractMetadata` parse response headers into `HeadObjectResponse`
  (`x-amz-meta-*` keys lower-cased without the prefix; unparsable dates become
  `default(Time)`). `copyObjectResult`/`listObjects` parse S3 XML responses and raise
  `ValueError("failed to parse ...")` on unexpected XML.
- `getObject` returns `(head, body)`; `headObject` checks existence/metadata;
  `deleteObject` deletes; `putObject`/`uploadObject` use a single PUT below
  `minPartSize` (default 6 MiB) and sequential multipart upload above it, aborting on
  failure.

## Complete example

```nim
import std/[json, options, times, os]
import coronet
import coronet/tools/[bcrypt, dbindex, fexpr, html2text, inflector, mime,
                     multipart, picker, randomregex, search, thumbs, zip]

# security + JWT
let random = randomString(16)
let token = newJwt(%*{"sub": "u1"}, "secret-key", 3600)
let claims = parseJwt(token, "secret-key")
echo claims["sub"].getStr, " ", random.len
let key = "01234567890123456789012345678901"
let cipher = encrypt("data", key)
echo decrypt(cipher, key)
echo base64UrlDecode(base64UrlEncode("hi")) == "hi"

# bcrypt
let hash = bcryptHash("secret", 4)
echo bcryptVerify("secret", hash), " ", bcryptVerify("wrong", hash)

# datetime
let now = nowPb()
let parsed = parsePbDate("2026-12-18T12:34:56Z")
echo $parsed, " ", now.toUnix, " ", $parsePbDate("")
let later = parsed.add(initDuration(hours = 2))

# cron
let cron = newCron()
cron.add("job", "0 * * * *", proc () = echo "tick")
echo cron.jobs().len, " ", parseCron("@daily").isDue(now().utc)
cron.run("job")
cron.remove("job")

# multipart / mime / html2text
let form = parseMultipart("--b\r\nContent-Disposition: form-data; name=\"x\"\r\n\r\ny\r\n--b--\r\n", "b")
echo form.values.len, " ", boundaryFromContentType("multipart/form-data; boundary=b")
echo detectMime("hello", "note.txt"), " ", mimeFromExt(".json")
echo html2Text("<p>Hello <a href=\"https://example.com\">link</a></p>")

# picker / inflector / randomregex
echo $pickFields(%*{"a": 1, "b": {"c": 2}}, "a,b.c")
echo snakecase("myTestDB"), " ", camelize("blog_posts"), " ", singularize("people")
echo generateRandomByPattern("[a-z]{4}")

# dbindex
let idx = parseIndex("CREATE UNIQUE INDEX `idx_x` ON `posts` (`title`)")
echo idx.isValid, " ", idx.build()

# fexpr / search
let groups = fexpr.parse("title = 'x' && views >= 2")
echo groups.len
let resolver = newSimpleFieldResolver("id", "title", "views")
let (whereSql, params) = buildFilterExpr("title = {:t}", resolver, %*{"t": "Hello"})
echo whereSql, " ", params.len

# zip
let zipPath = "tmp/wiki_wiki-library-tools.zip"
writeZip(zipPath, [("a.txt", "hello")])
let entries = readZipEntries(zipPath)
echo entries.len, " ", readZip(zipPath)[0][1]
extractZip(zipPath, "tmp/wiki_wiki-library-unzip")
removeFile(zipPath)
echo zipSafePath("a/b.txt")
```

## See also

- [Hooks reference](hooks.md)
- [Routing and middlewares](routing.md)
- [Mailer](mailer.md)
- [Filesystem](filesystem.md)
- [Filter syntax](../concepts/filter-syntax.md)
- [Database layer](../internals/database.md)
