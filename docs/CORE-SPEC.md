# NimBase core — Phase 2 module contracts

All modules import `core/types.nim` (shared types; read it fully first) and follow
`docs/ARCHITECTURE.md` conventions. PocketBase behaviour to replicate is described in
`docs/pocketbase-ref/*.md`; when in doubt read the Go source in `tmp/pocketbase`.

General rules:

* Validation failures raise `ValidationError` (errors JObject keyed by field name / path,
  values `{"code": "validation_xxx", "message": "..."}` with the **same codes and messages
  as PocketBase**). Not-found returns `nil` from `find*` procs (never raises).
* IDs: 15 chars `[a-z0-9]` (`generateId()` in collections.nim).
* Timestamps: `$nowPb()` from tools/datetime ("2024-01-02 15:04:05.123Z").
* Only `app.db` (data.db) holds collections/records; `app.auxDb` holds `_logs`.
* Table and column names are always quoted with `quoteIdent`.

---

## tools/fexpr.nim — filter expression parser (port of tmp/fexpr)

Faithful port of `tmp/fexpr/scanner.go` and `parser.go` (+ ALL tests).

```nim
type
  TokenKind* = enum tkUnexpected, tkEOF, tkWS, tkJoin, tkSign, tkIdentifier, tkFunction,
                    tkNumber, tkText, tkGroup, tkComment
  Token* = object
    kind*: TokenKind
    literal*: string
    meta*: JsonNode            # function args etc. if the Go version has them; else nil
  JoinOp* = enum joinAnd = "&&", joinOr = "||"
  SignOp* = enum signEq = "=", signNeq = "!=", signLike = "~", signNlike = "!~", signLt = "<",
                 signLte = "<=", signGt = ">", signGte = ">=", signAnyEq = "?=", signAnyNeq = "?!=",
                 signAnyLike = "?~", signAnyNlike = "?!~", signAnyLt = "?<", signAnyLte = "?<=",
                 signAnyGt = "?>", signAnyGte = "?>="
  ExprKind* = enum ekExpr, ekGroup
  ExprGroup* = object          # mirrors fexpr.ExprGroup {Join, Item}
    join*: JoinOp
    case kind*: ExprKind
    of ekExpr: left*, right*: Token; op*: SignOp
    of ekGroup: items*: seq[ExprGroup]
proc parse*(text: string): seq[ExprGroup]        # raises ValueError with the Go error messages
proc scanAll*(text: string): seq[Token]           # for tests
```
(Adapt the exact structure to whatever the Go code does — function tokens such as
`geoDistance(a,b,c,d)` and `strftime(...)` must be supported if the Go scanner supports them.)

## db/query.nim — tiny SELECT builder

```nim
type
  JoinClause* = object
    kind*: string        # "LEFT JOIN", "INNER JOIN"
    table*: string       # already quoted table expression
    alias*: string       # already quoted alias or ""
    on*: string
  SelectQuery* = object
    distinct*: bool
    selects*: seq[string]        # raw select expressions; empty -> "*"
    fromExpr*: string            # e.g. "\"posts\""
    joins*: seq[JoinClause]
    wheres*: seq[string]         # ANDed, each wrapped in parentheses
    groupBy*: seq[string]
    orderBy*: seq[string]
    limit*: int                  # 0 = none
    offset*: int
    params*: Params              # named params (sqlite.nim `Params`)
proc newSelect*(fromExpr: string): SelectQuery
proc andWhere*(q: var SelectQuery, expr: string, params: Params = @[])
proc addJoin*(q: var SelectQuery, kind, table, alias, on: string)  # de-duplicated by alias
proc build*(q: SelectQuery): string
proc countSql*(q: SelectQuery): string    # "SELECT COUNT(*) FROM (<q without order/limit>)" ; with distinct handled
proc nextParamName*(prefix = "p"): string # unique-per-process param names: "p1", "p2", ...
```

## tools/search.nim — filter/sort → SQL (port of tmp/pocketbase/tools/search)

Port `filter.go`, `sort.go`, `provider.go`, `identifier_macros.go`, `token_functions.go`,
`multi_match_subquery.go`, `simple_field_resolver.go` + tests.

```nim
type
  ResolverResult* = object
    identifier*: string           # SQL expression
    noCoalesce*: bool
    params*: Params
    multiMatchSubQuery*: ref MultiMatchSubquery   # nil if none (see Go multi_match_subquery.go)
    afterBuild*: proc (expr: string): string      # may be nil
  MultiMatchSubquery* = object ...   # port
  FieldResolver* = ref object of RootObj
method resolve*(r: FieldResolver, field: string): ResolverResult {.base.}   # raises ValueError for unknown
method updateQuery*(r: FieldResolver, q: var SelectQuery) {.base.}           # add joins etc.
type SimpleFieldResolver* = ref object of FieldResolver  # allowed fields list with "*" / regex-ish patterns, like Go
proc buildFilterExpr*(filter: string, resolver: FieldResolver): (string, Params)  # SQL boolean expr
type SortField* = object
  name*: string
  direction*: string   # "ASC" | "DESC"
proc parseSortFromString*(s: string): seq[SortField]
proc buildSortExpr*(f: SortField, resolver: FieldResolver): string
type SearchResult* = object
  page*, perPage*, totalItems*, totalPages*: int
  rows*: seq[Row]
proc search*(db: DbConn, q: SelectQuery, resolver: FieldResolver, page, perPage: int,
             filter: string, sort: string, skipTotal: bool, maxPerPage = 1000,
             defaultPerPage = 30): SearchResult
  # applies filter (ANDed), sort, pagination exactly like Go provider.go
  # (page>=1, perPage<=0 -> default, >max -> max; totalItems/totalPages -1 when skipTotal)
proc identifierMacros*(): handles @now, @yesterday, ... (port identifier_macros.go)
```

## core/fields.nim — concrete field types

Implement every field type of types.nim (text, number, bool, email, url, editor, date,
autodate, select, json, file, relation, password, geoPoint) by overriding the base
methods declared in fields.nim (already present; keep them and their signatures). Register
each with `registerFieldType` in a top-level `registerBuiltinFields()` call. Exact option
JSON keys, defaults, `columnType` strings, normalisation (`prepareValue`), validation codes
and messages: `docs/pocketbase-ref/03-collections-fields.md` §3–§4 and the Go
`core/field_*.go` files.

Also:
```nim
proc generateRandomByPattern*(pattern: string): string   # in tools/randomregex.nim: supports the subset
   # PocketBase uses for autogeneratePattern: literals, [a-z0-9_] classes, ranges, escapes \d \w, {n}, {n,m}, ?, +, *
proc newTextFieldId*(): TextField   # the standard "id" primary key field of every collection:
   # name "id", system, primaryKey, required, min 15, max 15, pattern "^[a-z0-9]+$",
   # autogeneratePattern "[a-z0-9]{15}", id "text3208210256"
proc fieldsToJson*(fields: seq[Field]): JsonNode
proc fieldsFromJson*(arr: JsonNode): seq[Field]
proc defaultFieldId*(f: Field): string   # PocketBase style "<type><crc32 of name>" ids for new fields
```
Notes: values in `record.data` are canonical JSON: text-like → JString; number → JFloat or
JInt (integers stored as JInt); bool → JBool; date/autodate → JString (PB format or "");
select/relation/file single → JString, multiple → JArray of JString (unique, non-empty);
json → any JsonNode (JNull when empty); geoPoint → {"lon":0,"lat":0}; password → JString
holding the bcrypt hash. `prepareValue` must accept DB text (e.g. JSON-encoded arrays for
multi fields, "1"/"0" for bools, numeric strings) and form strings.
`validateValue` for relation checks the ids exist in the related collection
(`app.db`, `app.collectionsById`); for file uses `record.newFiles` (size, mime, maxSelect).
Password `validateValue` checks `record.plainPassword` (min/max/pattern) only when
`record.passwordChanged`.
Use the `regex` nimble package (`import regex`) for patterns, never std/re.

## core/collections.nim — collection model

```nim
proc generateId*(): string
proc newCollection*(kind, name: string, id = ""): Collection
   # default fields/options/indexes per type (ref 03 §1.4, §2.1): id field always;
   # auth: password, tokenKey, email, emailVisibility, verified (+ default unique indexes);
   # view: none besides id inferred; authOptions defaults incl. random token secrets (50 chars).
proc collectionToJson*(c: Collection): JsonNode     # full PocketBase JSON (with secrets, superuser view)
proc collectionFromJson*(node: JsonNode, base: Collection = nil): Collection
   # base == nil: build new (missing keys -> defaults, then normalize);
   # base != nil: returns a deep copy of base with keys present in node overridden (PATCH semantics,
   # fields array replaces the whole list but fields matched by id keep unspecified options).
proc normalizeCollection*(c: Collection)   # (re)adds required system fields/options for its type
proc copyCollection*(c: Collection): Collection   # deep copy (via JSON round trip is fine)
proc validateCollection*(app: App, c: Collection, original: Collection)   # raises ValidationError; ref 03 §5
proc collectionFromRow*(r: Row): Collection        # `_collections` row -> model
proc collectionToDbParams*(c: Collection): Params  # columns of `_collections`
proc tokenDuration*(c: Collection, tokenName: string): int64   # e.g. "authToken" -> secs
proc tokenSecret*(c: Collection, tokenName: string): string
proc passwordAuthEnabled*(c): bool ; identityFields*(c): seq[string] ; otpEnabled ; mfaEnabled ; oauth2Enabled
```

## core/tablesync.nim — record tables

```nim
proc createRecordTable*(app: App, c: Collection)            # CREATE TABLE + indexes (base/auth) or CREATE VIEW (view)
proc syncRecordTable*(app: App, newC, oldC: Collection)     # rename table, add/drop/rename columns, recreate indexes (ref 03 §6.2)
proc dropRecordTable*(app: App, c: Collection)
proc inferViewFields*(app: App, viewQuery: string): seq[Field]   # ref 03 §7
```

## core/collections_db.nim — persistence + cache

```nim
proc reloadCollections*(app: App)                     # loads all `_collections` rows into the caches
proc findCollection*(app: App, nameOrId: string): Collection     # cache lookup, name case-insensitive; nil
proc allCollections*(app: App): seq[Collection]       # sorted by created then name? (match PB list default: created ASC)
proc saveCollection*(app: App, c: Collection)
   # create or update (by existence of id in DB). Order: onCollectionValidate(final=validateCollection)
   # -> onCollectionCreate/Update(final= transaction{ upsert row, create/sync table } + cache update)
   # -> onCollectionAfterCreateSuccess/AfterUpdateSuccess. Sets created/updated.
   # Renaming a collection / changing relation targets must keep other collections consistent (ref 03).
proc deleteCollection*(app: App, c: Collection)       # refuses system collections and ones referenced by relations (plain ValueError like PB, not ValidationError)
proc truncateCollection*(app: App, c: Collection)     # deletes all records via record delete logic (cascades/files)
proc importCollections*(app: App, data: JsonNode, deleteMissing: bool)   # ref 03 import semantics
```

## core/records.nim — record model, persistence, finders

```nim
proc newRecord*(c: Collection): Record               # isNew, data = zero values for every field
proc recordFromRow*(c: Collection, row: Row): Record # via field.fromDbValue; sets original
proc get*(r: Record, key: string): JsonNode          # JNull if missing
proc getString*(r, key): string ; getInt*: int ; getFloat*: float ; getBool*: bool ; getStrings*: seq[string]
proc set*(r: Record, key: string, value: JsonNode)
   # handles modifiers "field+" (append), "+field" (prepend), "field-" (remove) for multi fields
   # (select/relation/file) and number "field+"/"field-" (increment/decrement); calls prepareValue.
   # "password" key -> setPassword. Unknown keys ignored.
proc setPassword*(r: Record, plain: string)          # stores bcrypt hash (cost from field), plainPassword, passwordChanged
proc validatePassword*(r: Record, plain: string): bool
proc email*(r): string ; verified*(r): bool ; tokenKey*(r): string ; refreshTokenKey*(r)
proc isFieldChanged*(r: Record, name: string): bool
proc addNewFiles*(r: Record, fieldName: string, files: seq[UploadedFile], mode = "replace|append|prepend")
   # generates PB-style stored filenames "<sanitized base>_<10 random>.<ext>" and updates data
proc removeFiles*(r: Record, fieldName: string, names: seq[string])
proc recordToJson*(r: Record, showHidden = false): JsonNode
   # PocketBase public export (ref 01 §9): "collectionId","collectionName", then fields in collection
   # order, hidden fields omitted unless showHidden or customVisibility[f]=true, password/tokenKey never
   # unless explicitly visible, email omitted when emailVisibility=false and not ignoreEmailVisibility,
   # "expand" key only when non-empty, customData merged.
proc validateRecord*(app: App, r: Record)            # onRecordValidate hook, final = per-field validateValue; ValidationError
proc saveRecord*(app: App, r: Record, validate = true, requestInfo: RequestInfo = nil)
   # hook order (ref 06 §3.7): onRecordValidate -> onRecordCreate/Update(final: onRecordCreate/UpdateExecute(final:
   # field onRecordSave, INSERT/UPDATE inside app.db.transaction, write newFiles to storage)) ->
   # onRecordAfterCreate/UpdateSuccess (after commit; delete replaced files) ; on failure onRecordAfter*Error and re-raise.
   # Auth records: tokenKey auto-generated, email lowercased? (match PB), unique email error codes.
proc deleteRecord*(app: App, r: Record, requestInfo: RequestInfo = nil)   # hooks + cascade (ref 01 §8) + delete files
proc findRecordById*(app: App, collectionNameOrId, id: string): Record
proc findRecordsByIds*(app: App, collectionNameOrId: string, ids: seq[string]): seq[Record]  # keeps ids order
proc findFirstRecordByData*(app: App, collectionNameOrId, field: string, value: JsonNode): Record
proc findAuthRecordByEmail*(app: App, collectionNameOrId, email: string): Record   # case-insensitive
proc countRecords*(app: App, c: Collection, whereSql = "", params: Params = @[]): int
```

## core/resolver.nim — record field resolver + API rule helpers

Port of `core/record_field_resolver*.go` implementing `search.FieldResolver`.

```nim
type RecordFieldResolver* = ref object of FieldResolver
proc newRecordFieldResolver*(app: App, baseCollection: Collection, requestInfo: RequestInfo,
                             allowHiddenFields: bool): RecordFieldResolver
proc findRecordsByFilter*(app: App, c: Collection, filter: string, sort = "", limit = 0, offset = 0,
                          params: JsonNode = nil): seq[Record]      # params replace {:name} placeholders like PB
proc findFirstRecordByFilter*(app: App, c: Collection, filter: string, params: JsonNode = nil): Record
proc canAccessRecord*(app: App, r: Record, requestInfo: RequestInfo, rule: Option[string]): bool
   # none -> only superusers; "" -> true; else SELECT 1 FROM table WHERE id = r.id AND (rule)
proc ruleWhere*(app, c, rule: string, requestInfo): (string, Params, resolver updates)   # for list queries
```

## core/settings.nim

```nim
proc defaultSettings*(): JsonNode        # full PB settings shape with defaults (ref 05 settings section)
proc loadSettings*(app: App)            # from `_params` key "settings" (decrypt if encryptionEnv set) merged over defaults
proc saveSettings*(app: App, s: JsonNode)   # validate + persist + app.settings = s
proc redactedSettings*(s: JsonNode): JsonNode   # secrets masked like PB GET /api/settings
proc validateSettings*(s: JsonNode)      # ValidationError
```

## core/tokens.nim

```nim
proc newAuthToken*(app: App, r: Record): string           # claims per ref 02 (id, type "auth", collectionId, refreshable)
proc newStaticAuthToken*(app: App, r: Record, durationSecs: int64): string   # impersonate (refreshable false)
proc newVerificationToken*(app, r): string ; newPasswordResetToken*(app, r): string
proc newEmailChangeToken*(app, r, newEmail: string): string ; newFileToken*(app, r): string
proc findRecordByToken*(app: App, token: string, tokenTypes: varargs[string]): Record
   # parse unverified -> load collection+record by claims -> verify with record.tokenKey & collection secret; nil if invalid
```

## core/filesystem.nim

```nim
type LocalFileSystem* = ref object of FileSystem
  root*: string
proc newLocalFileSystem*(root: string): LocalFileSystem
method upload*(fs: FileSystem, content: string, key: string) {.base.}
method read*(fs: FileSystem, key: string): string {.base.}          # IOError if missing
method exists*(fs: FileSystem, key: string): bool {.base.}
method delete*(fs: FileSystem, key: string) {.base.}                 # no error if missing
method deletePrefix*(fs: FileSystem, prefix: string) {.base.}        # remove a "dir"
method list*(fs: FileSystem, prefix: string): seq[string] {.base.}
method size*(fs: FileSystem, key: string): int64 {.base.}
method localPath*(fs: FileSystem, key: string): string {.base.}      # "" if not local
proc recordFileKey*(r: Record, filename: string): string   # "<collectionId>/<recordId>/<filename>"
```

## core/logs.nim, core/app.nim, core/migrations.nim

```nim
proc newApp*(config = AppConfig(dataDir: "data")): App      # all hooks newHook, router, cron, no I/O
proc bootstrap*(app: App)
   # mkdir dataDir; open data.db + auxiliary.db (DefaultPragmas); run system migrations
   # (create `_migrations`, `_params`, `_collections`, `_logs` exactly as PB DDL + system collections
   # _superusers, _externalAuths, _mfas, _otps, _authOrigins and the default "users" collection);
   # loadSettings; reloadCollections; filesystem = LocalFileSystem(dataDir/storage); register
   # system cron jobs (__pbLogsCleanup__ etc.); then onBootstrap hook; bootstrapped = true.
proc registerMigration*(name: string, up: proc(app: App), down: proc(app: App) = nil)   # user migrations (global registry)
proc runMigrations*(app: App)       # applies pending registered migrations in name order, records them in `_migrations`
proc log*(app: App, level: int, message: string, data: JsonNode = nil)   # buffered; flushed to auxDb `_logs`
proc flushLogs*(app: App)
proc logsCleanup*(app: App)          # delete logs older than settings.logs.maxDays
proc close*(app: App)
```
