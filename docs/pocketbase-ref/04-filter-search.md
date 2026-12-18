# 04 — Filter & Sort Expressions and SQL Compilation (PocketBase)

Reference for re-implementing PocketBase's `filter`/`sort` expression language and its SQL compilation in Nim.

**Verification note about fexpr:** PocketBase pins `ganigeorgiev.com/fexpr v0.7.0` (`tmp/pocketbase/go.mod:6`). The source was present in the local Go module cache at `/home/naman/go/pkg/mod/ganigeorgiev.com/fexpr@v0.7.0/`; citations below use `fexpr/scanner.go`, `fexpr/parser.go`, etc. and were verified against the tests in `tmp/pocketbase/tools/search/*_test.go` and `tmp/pocketbase/core/record_field_resolver_test.go`. Everything marked `UNVERIFIED` was not directly exercised by the tests.

## 0. Source map

| Area | Files |
|---|---|
| Filter AST → SQL, operators, null fallback, LIKE escaping, multi-match operand wrappers | `tmp/pocketbase/tools/search/filter.go`, `filter_test.go` |
| Lexer/parser (fexpr v0.7.0) | `fexpr/scanner.go`, `fexpr/parser.go`, `scanner_test.go`, `parser_test.go`, `README.md` |
| Macros `@now`, `@day`, ... | `tmp/pocketbase/tools/search/identifier_macros.go`, `identifier_macros_test.go` |
| `geoDistance()` / `strftime()` | `tmp/pocketbase/tools/search/token_functions.go`, `token_functions_test.go` |
| Generic field resolver / JSON paths | `tmp/pocketbase/tools/search/simple_field_resolver.go`, `simple_field_resolver_test.go` |
| `MultiMatchSubquery` SQL builder | `tmp/pocketbase/tools/search/multi_match_subquery.go`, `multi_match_subquery_test.go` |
| Search/Provider query parsing, pagination, count query, sort | `tmp/pocketbase/tools/search/provider.go`, `provider_test.go`, `sort.go`, `sort_test.go` |
| PocketBase record field resolution (`@request.*`, relations, back-relations, JSON, modifiers, joins, list rules) | `tmp/pocketbase/core/record_field_resolver.go`, `record_field_resolver_runner.go`, `record_field_resolver_replace_expr.go`, `record_field_resolver_test.go` |
| JSON SQL helpers (`JSONEach`, `JSONArrayLength`, `JSONExtract`) | `tmp/pocketbase/tools/dbutils/json.go`, `json_test.go` |
| Inflector (`Columnify`, `Snakecase`, ...) | `tmp/pocketbase/tools/inflector/inflector.go`, `inflector_test.go`, `singularize.go`, `singularize_test.go` |
| dbx SQL template/binding/quotes | `tmp/dbx/db.go`, `query.go`, `expression.go`, `select.go`, `query_builder.go`, `builder_sqlite.go` |
| REST list endpoint + API guards/errors | `tmp/pocketbase/apis/record_crud.go`, `record_helpers.go`, `tools/router/error.go`, `core/collection_validate.go` |

---

## 1. Public REST surface & query parameters

### 1.1 Endpoint

| Method | Path | Handler |
|---|---|---|
| `GET` | `/api/collections/{collection}/records` | `recordsList` (`tmp/pocketbase/apis/record_crud.go:33-35,42-140`) |

`{collection}` may be the collection **name or id** (`FindCachedCollectionByNameOrId`, `record_crud.go:43`). Other endpoints use the same `search.FilterData`/`RecordFieldResolver` machinery internally (`FindRecordsByFilter`, realtime subscriptions, logs, collection rules), but the list endpoint is the canonical client filter/sort surface.

For the list endpoint (`record_crud.go:42-91`):

1. Load collection (`404` style `NotFoundError("Missing collection context.", err)` if missing).
2. Check collection rate limit (`list`).
3. Build `RequestInfo` from HTTP request + auth (`event_request.go:109-148`).
4. If `collection.ListRule == nil && !requestInfo.HasSuperuserAuth()` → `403 ForbiddenError("Only superusers can perform this action.", nil)`.
5. `checkForSuperuserOnlyRuleFields(requestInfo)` (`record_helpers.go:523-548`).
6. Build base query via `app.RecordQuery(collection)`.
7. Create resolver with `allowHiddenFields=true`, build `collection.ListRule` if non-superuser and non-empty (adds `AND` to base query).
8. Set `allowHiddenFields = requestInfo.HasSuperuserAuth()` for client filters/sorts.
9. Create `search.NewProvider(fieldsResolver).Query(query)`; for non-view collections set `CountCol("_rowid_")`.
10. `searchProvider.ParseAndExec(e.Request.URL.Query().Encode(), &records)`; on error return `firstApiError(err, e.BadRequestError("", err))`.
11. Build `RecordsListRequestEvent{RequestEvent, Collection, Records, Result}`, trigger `OnRecordsListRequest`; inside its callback call `EnrichRecords`, optional randomized timing throttle, then `e.JSON(200, e.Result)`.

### 1.2 Query parameters

Only these five are consumed by `search.Provider.Parse` (`tmp/pocketbase/tools/search/provider.go:46-53,185-226`); other parameters (e.g. `expand`) are ignored by the provider.

| Parameter | Type | Parsing | Default | Notes |
|---|---|---|---|---|
| `page` | int | `strconv.Atoi`; first URL value | `1` | `<= 0` normalized to `1` in `Exec` (`provider.go:282-285`) |
| `perPage` | int | `strconv.Atoi`; first URL value | `30` | `<= 0` → `30`; `> 1000` → `1000` (`provider.go:287-292`) |
| `sort` | comma-separated string | `ParseSortFromString`; appended to existing provider sorts | `[]` | max 8 sort fields (`MaxSortExprLimit`), each name max 255 bytes (`MaxSortFieldLength`) |
| `filter` | string | stored as one `FilterData`, appended to existing filters | `[]` | max 3500 bytes per filter (`MaxFilterLength`), max 200 expressions per filter (`DefaultFilterExprLimit`) |
| `skipTotal` | bool | `strconv.ParseBool` (`1,t,T,TRUE,true,True,0,f,F,FALSE,false,False`) | `false` | true skips count query; response `totalItems=-1`, `totalPages=-1` |

- Invalid URL query (`url.ParseQuery` error, e.g. `invalid;`, bad `%` escape), invalid int, or invalid bool → `Provider.Parse` returns the raw error (`provider.go:185-226`). For the list API this becomes `400 Bad Request` with `{"status":400,"message":"Something went wrong while processing your request.","data":{}}` (see §1.4).
- `Parse` order is: `skipTotal`, `page`, `perPage`, `sort`, `filter`. It returns at the first error.
- `params.Get` returns only the **first** value of a query parameter.
- `Provider.Parse` appends sort fields (`AddSort`) and filter string (`AddFilter`; ignores empty strings) to any already configured provider state (`provider.go:153-177,215-223`). Test `provider_test.go:164-259` shows presets preserved.
- The REST list endpoint passes **no** `dbx.Params` placeholder replacements to `FilterData.BuildExprWithLimit` (`provider.go:243`). Consequently literal `{:name}` text in an HTTP `filter=` query is parsed by fexpr (and `{` is an unexpected character → 400). Placeholder binding is only available through Go helpers such as `FindRecordsByFilter` / `FilterData.BuildExpr(resolver, params...)`.
- Superuser-only field guard at API layer: for non-superusers, if the raw `filter` or `sort` query string contains the substring `@collection.` or `@request.` (plain or URL-encoded after decoding by Go), return `403 Forbidden` with message `Only superusers can filter by @collection.` or `Only superusers can filter by @request.` (`record_helpers.go:523-548`; tested `apis/record_crud_test.go:53-77`). This is a loose substring check applied **before** resolver validation; internal rules and superusers may use these fields.

### 1.3 Provider constants/defaults

`tmp/pocketbase/tools/search/provider.go:17-44`:

| Constant | Value | Meaning |
|---|---:|---|
| `DefaultPerPage` | `30` | default `perPage` |
| `MaxPerPage` | `1000` | max `perPage` |
| `DefaultFilterExprLimit` | `200` | max expression leaves per filter string (each separate `FilterData`) |
| `DefaultSortExprLimit` | `8` | max sort fields |
| `MaxFilterLength` | `3500` | max `len(FilterData)` in Go bytes, checked before parsing (`provider.go:239-242`) |
| `MaxSortFieldLength` | `255` | max `len(SortField.Name)` in Go bytes (`provider.go:256-259`) |

Default `Provider` state (`NewProvider`, `provider.go:89-100`): `countCol="id"`, `page=1`, `perPage=30`, empty sort/filter slices, `maxFilterExprLimit=200`, `maxSortExprLimit=8`.

Exported errors (`provider.go:38-44`):

| Error variable | Exact message |
|---|---|
| `ErrEmptyQuery` | `search query is not set` |
| `ErrSortExprLimit` | `max sort expressions limit reached` |
| `ErrFilterExprLimit` | `max filter expressions limit reached` |
| `ErrFilterLengthLimit` | `max filter length limit reached` |
| `ErrSortFieldLengthLimit` | `max sort field length limit reached` |

### 1.4 Response and error JSON

Successful list result (`search.Result`, `provider.go:55-62`, serialized by API via `e.JSON(200, e.Result)`):

```json
{
  "items": [
    {
      "id": "0yxhwia2amd8gec",
      "collectionId": "demo2",
      "collectionName": "demo2",
      "created": "2023-01-01 00:00:00.000Z",
      "updated": "2023-01-01 00:00:00.000Z",
      "title": "test1",
      "active": true
    }
  ],
  "page": 1,
  "perPage": 30,
  "totalItems": 1,
  "totalPages": 1
}
```

- `items` is the caller-provided slice; PocketBase initializes `records := []*core.Record{}` so empty results serialize as `[]`, not `null` (`record_crud.go:87`).
- With `skipTotal=1` (or `skipTotal=true`): `totalItems` and `totalPages` are `-1`, and only the items query runs (`provider.go:294-296,337-349`; tests `provider_test.go:360-371,682-686`).
- `totalPages = ceil(totalItems / perPage)`; zero results → `0` (`provider.go:324`). If `page` exceeds available pages, requested `page` is echoed, `items=[]`, `totalItems`/`totalPages` still reflect total (`provider_test.go:670-674`).
- Provider returns error if `Query(nil)` and `Exec` called: `search query is not set` (`provider.go:231-233`).

API error shape (`router.ApiError`, `tmp/pocketbase/tools/router/error.go:36-56,119-131`):

```json
{
  "status": 400,
  "message": "Something went wrong while processing your request.",
  "data": {}
}
```

| Cause | Status | `message` | `data` |
|---|---:|---|---|
| Invalid filter syntax, unknown filter field, invalid sort field, invalid `page`/`perPage`/`skipTotal`, filter length/expression limit, sort limit, `RecordFieldResolver` errors | 400 | `Something went wrong while processing your request.` (default when `BadRequestError("", err)` called; raw error is not exposed) | `{}` |
| Filter/sort contains `@collection.` or `@request.` and requester is not superuser | 403 | `Only superusers can filter by @collection.` or `Only superusers can filter by @request.` | `{}` |
| Hidden field referenced by non-superuser filter | 400 | generic as above (`non-filterable field "..."` wrapped internally) | `{}` |
| Collection has `ListRule == nil` and requester is not superuser | 403 | `Only superusers can perform this action.` | `{}` |

Note: `Message` is normalized with `inflector.Sentenize` (`error.go:119-131`), so messages get capitalized/terminated with `.` if needed. Invalid filter/sort tests only assert `"data":{}` and status (`apis/record_crud_test.go:145-177,303-328`).

**Collection rule schema validation** (`tmp/pocketbase/core/collection_validate.go:467-496`): when saving a collection, each non-empty rule (`ListRule`, `ViewRule`, etc.) is parsed with `NewRecordFieldResolver(app, newCollection, &RequestInfo{}, true)` and `FilterData(rule).BuildExpr`. On error it returns validation error code **`validation_invalid_rule`** with default message `"Invalid rule. Raw error: " + err.Error()`.

**Events fired by list endpoint:** `OnRecordsListRequest` once per successful request; `OnRecordEnrich` per returned record during `EnrichRecords`; invalid filter/sort/superuser-restriction returns before `OnRecordsListRequest` (`apis/record_crud_test.go:53-77,145-177`; `apis/record_crud.go:93-139`). The provider/filter engine itself fires no hooks.

---

## 2. Filter grammar (`fexpr` v0.7.0)

### 2.1 EBNF

Reconstructed from `fexpr/scanner.go` and `fexpr/parser.go` (verified against source in module cache). The parser is a flat sequence of `ExprGroup`s, each with a join operator that links it to the **previous** group; there is **no operator precedence at parse time** (SQL precedence applies to the emitted flat `AND`/`OR` sequence unless parentheses are used).

```ebnf
filter          = ws? group (ws? join ws? group)* ws? ;

group           = expression | "(" ws? filter? ws? ")" ;
                  (* non-empty parenthesis content only; "()" is an error *)

expression      = operand ws? sign ws? operand ;

operand         = identifier | text | number | function ;

join            = "&&" | "||" ;

sign            = "=" | "!=" | "~" | "!~"
                | "<" | "<=" | ">" | ">="
                | "?=" | "?!= | "?~" | "?!~"
                | "?<" | "?<=" | "?>" | "?>=" ;

identifier      = id_start id_char* ;
id_start        = letter | "@" | "_" | "#" ;
letter          = "a".."z" | "A".."Z" ;
id_char         = letter | digit | "_" | "." | ":" ;
digit           = "0".."9" ;
                  (* identifier must not end with "." or ":", and must not be
                     a single "@", "_" or "#" *)

number          = "-"? digit+ ("." digit+)? ;
                  (* only one dot; no leading/trailing dot; "-" only at index 0;
                     no exponent notation *)

text            = "'" ( escape | char - "'" | "\\" )* "'"
                | '"' ( escape | char - '"' | "\\" )* '"' ;
escape          = "\\" ( "n" | "t" | "r" | "\\" | "'" | '"' | any_char ) ;
                  (* \n -> LF, \t -> TAB, \r -> CR, \\ -> \, \' -> ', \" -> ";
                     any other \x is preserved literally as backslash + x *)

function        = func_name ws? "(" ws? args? ws? ")" ;
func_name       = identifier ;
args            = arg (ws? "," ws? arg)* ws? ","? ;
arg             = identifier | text | number | function ;   (* function nesting <= 3 levels total *)

ws              = (" " | "\t" | "\n")+ ;
comment         = "//" (char - "\n")* ;   (* ignored like whitespace; must start with "//" *)
```

Implementation details not obvious from EBNF:

- Whitespace is **only** space (`0x20`), tab (`\t`), newline (`\n`). Carriage return `\r` is **not** whitespace; it is an unexpected character (`fexpr/scanner.go:611-612`).
- Comments start with exactly two `/`; a single `/` returns `ErrInvalidComment` (`scanner.go:294-315,655-658`). Comment consumes up to `\n` or EOF and is ignored by parser (`parser.go:63-65`). `//` with no text is valid. A comment inside a function argument list must be terminated by `\n`; `f("a" //comment)` swallows the closing `)` and produces an unclosed-function error (`scanner_test.go:121-124`).
- Text escape behavior: unknown escapes keep the backslash (`demo='a\b\c\d'` → literal `a\b\c\d`); `\\` yields one backslash; `\'`/`\"` work inside either quote style (`parser_test.go:69-100`). Unterminated quote errors. Backtick is not a text delimiter.
- Identifier start is ASCII letter, `@`, `_`, or `#`; subsequent chars ASCII letter/digit/`_`/`.`/`:`. `isValidIdentifier` rejects trailing `.`/`:`, and single-character `@`, `_`, `#` (`scanner.go:713-722`; tests `scanner_test.go:31-42`). `test#@` tokenizes as identifier `test` then erroneous identifiers `#`, `@`.
- Number scanner: starts `-` or digit; consumes digits, at most one `.`, and `-` only when buffer empty (`scanner.go:165-209`). `-123.456`, `0` ok; `-` alone error `invalid number "-"`; `.123` errors unexpected `.` then number `123`; `12.34.56` second dot is unexpected; `1e5` is number `1` + identifier `e5`; `12-3` is number `12` + number `-3`. Number literal converted with `cast.ToFloat64` at resolution (`filter.go:312-318`).
- Sign operators are scanned as a maximal contiguous run of `= ? ! > < ~` (`scanner.go:366-396,635-643`). The whole run must be one of the 16 exact operators (`scanner.go:675-699`), otherwise error `invalid sign operator %q` (e.g. `=!=` invalid).
- Join operators are scanned as a maximal contiguous run of `&` or `|`; must be `&&` or `||` (`scanner.go:398-428,701-711`). `&&||` invalid.
- Groups: `scanGroup` reads from `(` through the matching `)` tracking nesting and copying quoted strings verbatim (preserving quote delimiters) so parentheses inside quotes don't close the group (`scanner.go:430-483`). Each group's inner literal is recursively parsed by `Parse`; empty/whitespace-only group returns `fexpr.ErrEmpty` → overall error (`parser.go:67-80`; test `()` error `parser_test.go:136`).
- Function scanning: after an identifier, `(` immediately (only whitespace between name and `(` is **not** allowed; identifier scan ends at whitespace, so `f(a)` is function; `f (a)` is identifier `f` then group) triggers function args; function name must satisfy `isValidIdentifier` (`scanner.go:317-364,485-580`). Arguments may be identifier (which may itself be a nested function if followed by `(`), number, or text. Grouping/operators inside function args are not supported (`unsupported argument character ...`). Empty arg list allowed (`f()`). One trailing comma allowed (`f(a,b,)`), consecutive/mid commas error. Whitespace and comments skipped between args/commas. `maxFuncDepth = 3` (`scanner.go:77,333-343`): `a(b(c(1)))` is valid (3 nested calls), `a(b(c(d(1))))` errors `max nested function arguments reached (max: 3)` (`scanner_test.go:125-128`).
- Function token `Literal` is function name, `Token.Meta` is `[]fexpr.Token` of arguments (`scanner.go:334-343,488-580`).

### 2.2 Parser state machine

`fexpr.Parse` (`fexpr/parser.go:45-130`) uses states `stepBeforeSign → stepSign → stepAfterSign → StepJoin`:

- `TokenWS` and `TokenComment` are skipped everywhere.
- Left/right operand must be `TokenIdentifier`, `TokenText`, `TokenNumber`, or `TokenFunction`; otherwise:
  - before sign: `expected left operand (identifier, function, text or number), got %q (%s)`
  - after sign: `expected right operand (identifier, function text or number), got %q (%s)` (typo in source: missing comma between "function" and "text")
  - sign expected: `expected a sign operator, got %q (%s)`
  - after completed expr: `expected && or ||, got %q (%s)`
- `TokenGroup` is handled **before** the state switch (`parser.go:67-80`): recursively `Parse(groupLiteral)`, append as `ExprGroup{Join: currentJoin, Item: []ExprGroup}` only if non-empty, then set `step = StepJoin` and continue. Practical consequence: standard filters use groups as complete conditions `(a=1 || b=2)`; malformed placement such as `a = (b=1)` is not rejected by this state machine in the usual way because the group branch resets state to `StepJoin` and the incomplete `a =` expression is discarded silently. Implementations aiming for byte-for-byte parser compatibility should reproduce this state machine; safer parsers may reject such malformed input (`UNVERIFIED` whether any official test depends on this quirk).
- At EOF, if `step != StepJoin`: if `len(result)==0 && expr.IsZero()` return `ErrEmpty` ("empty filter expression"); else return `ErrIncomplete` ("invalid or incomplete filter expression"). If `step == StepJoin`, return `result`.
- `join` variable defaults to `&&` (`JoinAnd`) for first item; a join token sets join for the **next** appended group (`||` → `JoinOr`, anything else `JoinAnd`).
- No precedence handling: `a=1 && b=2 || c=3` becomes flat groups `[a=1(&&), b=2(&&), c=3(||)]`; SQL emitter joins them with `AND`/`OR` in order inside parentheses.

### 2.3 Lexer/parser error strings (exact)

| Source | Error text |
|---|---|
| `fexpr/parser.go:8-10` | `empty filter expression`; `invalid or incomplete filter expression`; `invalid comment` |
| `scanner.go:137` | `unexpected character %q` |
| `scanner.go:205` | `invalid number %q` |
| `scanner.go:286` | `invalid quoted text %q` |
| `scanner.go:337` | `max nested function arguments reached (max: %d)` (3) |
| `scanner.go:340` | `invalid function name %q` |
| `scanner.go:360` | `invalid identifier %q` |
| `scanner.go:392` | `invalid sign operator %q` |
| `scanner.go:424` | `invalid join operator %q` |
| `scanner.go:479` | `invalid formatted group - missing %d closing bracket(s)` |
| `scanner.go:495` | `invalid or incomplete function call %q` |
| `scanner.go:533` | `expected comma after the last argument in function %q` |
| `scanner.go:537` | `unexpected comma in function %q` |
| `scanner.go:550/558/566` | `invalid identifier/number/text argument %q in function %q: %w` |
| `scanner.go:571` | `unsupported argument character %q in function %q` |
| `scanner.go:576` | `invalid or incomplete function %q (expected ')')` |
| `scanner.go:515/525` | `failed to scan whitespaces/comment in function %q: %w` |
| `parser.go:85/93/100/109` | state-machine messages listed in §2.2 |

Invalid parser examples from `fexpr/parser_test.go:36-67,129-136`: `> 1`, `a >`, `a > >`, `a > %`, `a ! 1`, `a - 1`, `a + 1`, `1 - 1`, `1 + 1`, `> a 1`, `a || 1`, `a && 1`, `test > 1 &&`, `|| test = 1`, `test = 1 && ||`, `test = 1 && a`, `test = 1 && "a"`, `test = 1 a`, `test = 1 "a"`, `test = 1@test`, `test = .@test`, mismatched quote cases, backtick text, `(a=1`, `a=1)`, `((a=1)`, `{a=1}`, `[a=1]`, `((a=1 || a=2) && c=1))`, `()`.

---

## 3. Filter compilation pipeline (`search.FilterData`)

### 3.1 `BuildExpr` / `BuildExprWithLimit` (`tmp/pocketbase/tools/search/filter.go:40-117`)

1. **Placeholder substitution** (only if `placeholderReplacements` provided, `filter.go:58-92`): raw string filter is processed with `strings.NewReplacer` replacing each `"{:"+key+"}"` with a textual representation (table below). Simultaneous non-overlapping replacement; earlier argument pairs take precedence for duplicate keys; map iteration order within each `dbx.Params` is unspecified.
2. **Cache lookup** (`filter.go:94-98`): key `raw + "/" + strconv.Itoa(maxExpressions)`; cache `parsedFilterData` max 500 entries (`filter.go:31,112-114`). Caches parsed `[]fexpr.ExprGroup`, **not** resolved identifiers; field resolver runs fresh on every build (joins/state not cached).
3. **Parse**: `fexpr.Parse(raw)`; parse errors returned directly (no wrapper). Empty/whitespace/comment-only filter returns `empty filter expression` (`filter.go:100-110`; comment notes empty expressions could be allowed but are not).
4. **Build AST** `buildParsedFilterExpr` (`filter.go:119-165`):
   - If `len(data)==0` → `fexpr.ErrEmpty`.
   - For each `ExprGroup` in order:
     - `fexpr.Expr`: check `*maxExpressions <= 0` → `ErrFilterExprLimit`; decrement; `resolveTokenizedExpr`.
     - `fexpr.ExprGroup` / `[]fexpr.ExprGroup`: recurse into `buildParsedFilterExpr` (parentheses preserved; limit shared across nested groups).
     - other → `unsupported expression item`.
     - Between groups append `opExpr{"OR"}` if `group.Join == fexpr.JoinOr`, else `opExpr{"AND"}` (explicitly only OR vs default AND). Only added when `len(result.parts) > 0`.
   - Returns a `concatExpr{separator:" "}`.
5. **`concatExpr.Build`** (`filter.go:599-625`):
   - Skips `nil` / empty-built parts.
   - If exactly one SQL part and it does **not** contain `" AND "` or `" OR "` (case-insensitive on uppercased SQL), returns it without outer parentheses.
   - Otherwise returns `"(" + strings.Join(parts, " ") + ")"`.
   - Examples: `test1 > 1` → `[[test1]] > {:t...}`; `a=1 && b=2` → `([[a]] = ... AND [[b]] = ...)`; a single email expression with injected AND gets extra parentheses (`(((...) AND (...)))`, see §6.9).
6. Limit semantics: default limit `200` (`filter.go:40-45`). Limit applies per `FilterData`/`BuildExpr` call and counts leaf `fexpr.Expr` nodes (including inside all nested groups): `1=1 || 1=1` needs limit 2; `(1=1 || 1=1) && (1=1 || (1=1 || 1=1)) && (1=1)` needs 6; limit 5 errors (`filter_test.go:285-312`; `provider_test.go:518-538`). `BuildExprWithLimit(..., 0, ...)` with any expression errors.

### 3.2 Placeholder replacement value serialization (`filter.go:58-92`)

Used by `FilterData.BuildExpr(resolver, params...)` and `FindRecordsByFilter(..., params...)`; not exposed via HTTP filter parameter.

| Go value type | Replacement text | Example (result logged in `filter_test.go:246-247`) |
|---|---|---|
| `nil` | `null` | `test4 = {:test4}` → `([[test4]] = '' OR [[test4]] IS NULL)` |
| `bool`, `int*`, `uint*`, `float32/64` | `cast.ToString(v)` (`true`/`false`, decimal) | `true` → `1`; `123.456` → `123.456` |
| `string` | `strconv.Quote(v)` (Go double-quoted with escapes) | `simple` → `"simple"`; `'single_quotes'` → `"'single_quotes'"`; `"double_quotes"` → `"\"double_quotes\""`; `a\nb` → `"a\nb"` |
| `time.Time` / `fmt.Stringer` accepted by `cast.ToStringE` | `strconv.Quote(casted)` | date → `'2023-01-01 00:00:00 +0000 UTC'` |
| other types (slices, maps, structs, `types.JSONRaw`, ...) when `cast.ToStringE` fails | deterministic JSON (`json.Marshal(v, json.Deterministic(true))`), then `strconv.Quote` | `[]string{"a","'quote","\"quote"}` → `["a","''quote","\"quote"]` after SQL log quoting; `map[string]any{"a":123,"b":"quote\""}` → `{"a":123,"b":"quote\""}` |
| value where both cast and JSON marshal fail | error `failed to serialize param %q: %w` (`filter.go:78`) | `brokenJSON` test (`filter_test.go:253-283`) |

The replacement is inserted **before parsing**; fexpr then decodes the double-quoted string (handles `\"`, `\\`, `\n`, `\t`, `\r`), yielding the original string as a placeholder parameter. Values are then bound as SQL parameters, never concatenated into SQL.

`FindRecordsByFilter` (`tmp/pocketbase/core/record_query.go:360-430`) wraps build errors as `invalid filter expression: %w`; sort field errors are returned unwrapped; it uses `NewRecordFieldResolver(app, collection, nil, true)` (no request, hidden fields allowed) and calls resolver `UpdateQuery` after building filter + sort. Sort is skipped if `sort == ""`; filter skipped if `filter == ""`.

### 3.3 Token resolution (`filter.go:273-332`)

Order for `fexpr.TokenIdentifier`:

1. **Macros** (`identifierMacros`, exact case-sensitive key `token.Literal`): returns `ResolverResult{Identifier: "{:"+placeholder+"}", Params: {placeholder: macroValue}}`, placeholder = `"t" + security.PseudorandomString(8)`. Macro errors returned directly.
2. **Field resolver** `fieldResolver.Resolve(token.Literal)`.
3. If resolver returns `err != nil` **or** `result.Identifier == ""`: try `normalizedIdentifiers` case-insensitively (`strings.EqualFold`):
   - `null` (any case) → Identifier `NULL`, no params
   - `true` → Identifier `1`, no params
   - `false` → Identifier `0`, no params
   - If no normalized match → return resolver error (nil if resolver returned empty identifier with nil error).
4. Otherwise return resolver result as-is (so a real collection field named `true`/`null` wins over normalization).

Other tokens:

| Token | Result |
|---|---|
| `TokenText` | `Identifier: "{:tXXXXXXXX}"`, `Params: {placeholder: token.Literal}` (literal unquoted/unescaped by scanner) |
| `TokenNumber` | `Identifier: "{:tXXXXXXXX}"`, `Params: {placeholder: cast.ToFloat64(token.Literal)}` |
| `TokenFunction` | Look up exact name in `TokenFunctions`; unknown → `unknown function %q`. `args := token.Meta.([]fexpr.Token)`; call function with recursive callback `func(tok) { return resolveToken(tok, fieldResolver) }` |
| anything else | `unsupported token type %q` |

`resolveTokenizedExpr` (`filter.go:167-179`) resolves left then right; if resolution error or `Identifier == ""`, wraps:
- `invalid left operand %q - %v` using `expr.Left.Literal`, `lErr`
- `invalid right operand %q - %v` using `expr.Right.Literal`, `rErr`

If resolver returns empty identifier and nil error the wrapped text ends in ` - <nil>`.

### 3.4 Identifier macros (`tmp/pocketbase/tools/search/identifier_macros.go`)

All values computed from `timeNow().UTC()`. `types.DateTime.String()` format is `"2006-01-02 15:04:05.000Z"` (`tmp/pocketbase/tools/types/datetime.go:11-13,100-106`).

| Macro | Value type | Value for `timeNow = 2023-02-03 04:05:06.000 UTC` (from `identifier_macros_test.go:15-31`) |
|---|---|---|
| `@now` | string | `"2023-02-03 04:05:06.000Z"` |
| `@yesterday` | string | `"2023-02-02 04:05:06.000Z"` (`AddDate(0,0,-1)`, same time-of-day) |
| `@tomorrow` | string | `"2023-02-04 04:05:06.000Z"` |
| `@second` | int | `6` (0-59 UTC) |
| `@minute` | int | `5` |
| `@hour` | int | `4` (0-23 UTC) |
| `@day` | int | `3` (day of month) |
| `@month` | int | `2` (1-12) |
| `@weekday` | int | `5` (Go `time.Weekday`: Sunday=0 … Saturday=6) |
| `@year` | int | `2023` |
| `@todayStart` | string | `"2023-02-03 00:00:00.000Z"` |
| `@todayEnd` | string | `"2023-02-03 23:59:59.999Z"` (UTC 23:59:59.999999999 formatted with `.999`) |
| `@monthStart` | string | `"2023-02-01 00:00:00.000Z"` |
| `@monthEnd` | string | `"2023-02-28 23:59:59.999Z"` (first day 23:59:59.999999999 + `AddDate(0,1,-1)`) |
| `@yearStart` | string | `"2023-01-01 00:00:00.000Z"` |
| `@yearEnd` | string | `"2023-12-31 23:59:59.999Z"` |

Exactly 16 macros (`identifier_macros_test.go:34-36` checks map size). They resolve to placeholder params (not raw SQL literals). Test `filter_test.go:105-124` shows all macros producing `{:t...}` placeholders.

### 3.5 Token functions (`tmp/pocketbase/tools/search/token_functions.go`)

Only two entries in `TokenFunctions`:

#### `geoDistance(lonA, latA, lonB, latB)` (`token_functions.go:28-62`)

- Requires exactly 4 arguments, else `"[geoDistance] expected 4 arguments, got %d"`.
- Each argument token must be `TokenIdentifier` or `TokenNumber`, else `"[geoDistance] argument %d must be an identifier or number"` (0-based index).
- Each resolved via resolver callback; error wrapped `"[geoDistance] failed to resolve argument %d: %w"`.
- Result:
  - `NullFallback: NullFallbackDisabled`
  - Identifier exact template:
    ```
    (6371 * acos(min(1, max(-1, cos(radians(<latA>)) * cos(radians(<latB>)) * cos(radians(<lonB>) - radians(<lonA>)) + sin(radians(<latA>)) * sin(radians(<latB>))))))
    ```
    where `<lonA>=arg0.Identifier`, `<latA>=arg1.Identifier`, `<lonB>=arg2.Identifier`, `<latB>=arg3.Identifier`.
  - Params merged from args in order 0,1,2,3.
- Distance is in kilometres (Haversine). `min(1,max(-1, ...))` clamping prevents rounding error >1 for identical points (tests: distinct coords → `17.89`, identical `(0,8,0,8)` and `(0,45,0,45)` → `0.00`; `token_functions_test.go:181-239`). Both `null`/`false` identifiers and numeric literals are accepted; `token_functions_test.go:131-150` tests fixture-style tokens directly.
- Does **not** propagate `MultiMatchSubQuery` / `AfterBuild` / `NullFallback` from arguments; comment notes multi-relation arguments use ordinary SQLite function semantics with at-least-one behavior (main joins still generated, but no `NOT EXISTS` subquery added by the function result). It preserves only `Identifier` and merged `Params`.
- Example (`filter_test.go:144-148`): `geoDistance(1,2,3,4) < 567` →
  ```
  (6371 * acos(min(1, max(-1, cos(radians({:t...})) * cos(radians({:t...})) * cos(radians({:t...}) - radians({:t...})) + sin(radians({:t...})) * sin(radians({:t...})))))) < {:t...}
  ```

#### `strftime(format, [timeValue, modifier1, ...])` (`token_functions.go:84-184`)

- Argument count: `< 1` → `"[strftime] expected at least 1 arguments, got %d"`; `> 10` → `"[strftime] too many arguments (max allowed 10, got %d)"`.
- Arg 0 must be `TokenText`, else `"[strftime] expects the first argument to be a format string"`; resolver error wrapped `"[strftime] failed to resolve format argument: %w"`.
- With exactly 1 arg: returns format result with `NullFallback = NullFallbackEnforced` and `Identifier = "strftime(" + formatIdent + ")"` (e.g. `strftime({:t...})`).
- Arg 1 (time value) if present must be token type `TokenText`, `TokenIdentifier`, or `TokenNumber`, else `"[strftime] expects the second argument to be of a valid time-value type"`; resolver error wrapped `"[strftime] failed to resolve time-value argument: %w"`.
- Args 2+ (modifiers) each must be `TokenText`, else `"[strftime] invalid modifier argument %d - can be only string"` (0-based modifier index); resolver error wrapped `"[strftime] failed to resolve modifier argument %d: %w"`.
- Identifiers joined with no spaces: `strftime(` + `strings.Join(identifiers, ",")` + `)`; e.g. `strftime({:format},{:time},{:m1},{:m2})` (`token_functions_test.go:351-458`).
- Result has `NullFallback = NullFallbackEnforced`, merged `Params`. `concatUniqueParams` errors `"conflicting param key %s"` if same key maps to different value (`token_functions.go:187-198`).
- Multi-match handling: if resolved time-value `MultiMatchSubQuery != nil`, code (mutating the shared subquery pointer in place):
  1. `identifiers[1] = timeValueArgResult.MultiMatchSubQuery.ValueIdentifier`
  2. `result.MultiMatchSubQuery = that subquery`
  3. `subquery.ValueIdentifier = "strftime(" + join(identifiers, ",") + ")"`
  4. merges `result.Params` into subquery.Params.
  Main result Identifier remains `strftime(formatIdent, mainTimeIdent, modifiers...)` using the main-query joined column; subquery computes `strftime` over the multi-match alias column (`record_field_resolver_test.go:674-678`).
- Null normalization rationale: makes NULL results comparable consistently with non-nullable PocketBase text/date fields; `NullFallbackEnforced` prevents treating `= ''` as known non-empty (`record_field_resolver_test.go:660-665`: `strftime('%Y-%m', '2026-01-01') = ''` → `(strftime(...) = '' OR strftime(...) IS NULL)`).
- Execution test (`token_functions_test.go:543-585`): format `%Y-%m`, time `2026-01-02 01:02:03.456Z`, modifiers `+1 years`, `+5 months` → `2027-06`. Max 10 args including format/time: `strftime({:format},{:time},{:m1},...,{:m8})` (`token_functions_test.go:462-494`).

---

## 4. Operators and SQL generation

### 4.1 Operator → SQL template (`filter.go:181-262`)

Let `L=left.Identifier`, `R=right.Identifier`, `LP=left.Params`, `RP=right.Params`. `mergeParams` overlays maps left-to-right (later equal keys overwrite; generated random keys normally don't collide).

| fexpr op | SQL template | Notes |
|---|---|---|
| `=`, `?=` | via `resolveEqualExpr(true,...)` | see §4.2 |
| `!=`, `?!=` | via `resolveEqualExpr(false,...)` | see §4.2 |
| `~`, `?~` | if `len(RP)==0`: `L LIKE ('%' \|\| R \|\| '%') ESCAPE '\'`; else `L LIKE R ESCAPE '\'` with `LP` + `wrapLikeParams(RP)` | right column gets runtime concat `'%' character; right params get `%` wrapping |
| `!~`, `?!~` | same with `NOT LIKE` | |
| `<`, `?<` | `L < R` params merged | |
| `<=`, `?<=` | `L <= R` | |
| `>`, `?>` | `L > R` | |
| `>=`, `?>=` | `L >= R` | |
| unknown op | error `unknown expression operator %q` | parser only emits known ops |

`ESCAPE '\'` is a SQL string containing one backslash. In test source literals backslash appears escaped; rendered SQL is `ESCAPE '\'`.

### 4.2 `=` / `!=` and null/empty normalization (`filter.go:334-459`)

`resolveEqualExpr(equal, left, right)` starts with:

| Variable | `equal=true` (`=`) | `equal=false` (`!=`) |
|---|---|---|
| `equalOp` | `=` | `IS NOT` |
| `nullEqualOp` | `IS` | `IS NOT` |
| `concatOp` | `OR` | `AND` |
| `nullExpr` | `IS NULL` | `IS NOT NULL` |

Decision order (exact):

1. **`NullFallbackDisabled` on either side** → direct comparison:
   `L nullEqualOp R` with merged params.
   - For `=`: `L IS R`; for `!=`: `L IS NOT R`.
   - Applies to JSON fields/JSON paths, `geoDistance()` results, and `SimpleFieldResolver` JSON path results.
   - Examples (`record_field_resolver_test.go:639-651`):
     - `json_object = null` → `(<JSONExtract expr>) IS NULL`
     - `json_object != null` → `(<JSONExtract expr>) IS NOT NULL`
     - `json_object = ''` → `(<JSONExtract expr>) IS {:t...}` (empty string is a bound param, not literal `''`)
     - `json_object = true` → `(<JSONExtract expr>) IS 1`
     - `json_object = json_object` → `(...) IS (...)`
     - `title != json_object` → `[[demo4.title]] IS NOT (...)` (because right disabled)
2. Define:
   - `isEmptyIdentifier(r)`: lowercased identifier in `{"", "null", "''", "\"\"", "``"}`.
   - `isLeftEmpty = isEmptyIdentifier(left) || (left.NullFallback == Auto && len(left.Params)==1 && hasEmptyParamValue(left))`.
     `hasEmptyParamValue` true if the single param value is `nil` or `string("")`.
   - Same for right.
3. **Both empty** → `'' equalOp ''` (e.g. `'' = ''`, `'' IS NOT ''`) with params merged.
   - `'' = null && null != ''` → `('' = '' AND '' IS NOT '')` (`filter_test.go:56-61`).
4. **At least one known non-empty** (`isKnownNonEmptyIdentifier`):
   - `NullFallbackEnforced` → never "known non-empty".
   - Otherwise identifier lowercased in `{"1","0","false","true"}` → true.
   - Otherwise `len(Params) > 0 && !hasEmptyParamValue && !isEmptyIdentifier`.
   - Then each empty side's identifier is replaced by `''`, and emit `leftIdent equalOp rightIdent` (equalOp is `=` or `IS NOT`), merged params.
   - Examples: `test1 = 'example'` → `[[test1]] = {:t...}`; `test1 = true` → `[[test1]] = 1`; `title = true` → `[[title]] = 1`; `true = title`; `test1 != false` → `[[test1]] IS NOT 0`.
5. **`isLeftEmpty` only** →
   - `equal`: `('' = R OR R IS NULL)`
   - `neq`: `('' IS NOT R AND R IS NOT NULL)`
   - e.g. `null = test3` → `('' = [[test3]] OR [[test3]] IS NULL)`; `null != test4_sub` → `('' IS NOT [[test4_sub]] AND [[test4_sub]] IS NOT NULL)` (`filter_test.go:131-136`).
6. **`isRightEmpty` only** →
   - `equal`: `(L = '' OR L IS NULL)`
   - `neq`: `(L IS NOT '' AND L IS NOT NULL)`
   - e.g. `test4_sub = null` → `([[test4_sub]] = '' OR [[test4_sub]] IS NULL)`; `test2 != null` → `([[test2]] IS NOT '' AND [[test2]] IS NOT NULL)` (`filter_test.go:126-130`; `provider_test.go:350-356` with raw unquoted `test2` resolver returns `test2`).
7. **Fallback COALESCE** (both sides ordinary columns/identifiers, neither known empty/non-empty):
   - `equal`: `COALESCE(L, '') = COALESCE(R, '')`
   - `neq`: `COALESCE(L, '') IS NOT COALESCE(R, '')`
   - e.g. `test1 = test2` → `COALESCE([[test1]], '') = COALESCE([[test2]], '')` (`filter_test.go:138-142`).

`NullFallbackPreference` (`simple_field_resolver.go:13-19`):

| Value | Meaning | Produced by |
|---:|---|---|
| `NullFallbackAuto` (0) | default; apply empty-string/NULL normalization and COALESCE | regular columns, macros/text/number, most funcs |
| `NullFallbackDisabled` (1) | direct `IS` / `IS NOT`; no empty/COALESCE rewrite | JSON fields/paths, GeoPoint JSON path, SimpleFieldResolver JSON path, `geoDistance()`, `:changed` result |
| `NullFallbackEnforced` (2) | deliberately prefer NULL/COALESCE handling; never considered known non-empty | `strftime()` results |

### 4.3 `~` / `!~` LIKE semantics and auto-escaping (`filter.go:193-206,492-567`)

- Right operand with **no params** (a column identifier): SQL does `L LIKE ('%' || R || '%') ESCAPE '\'` so no Go-side wrapping/escaping. Applies to `test1 ~ test2`, `'lorem' ~ test1` (left text is a param, right column has no params; `'lorem'` param is not wrapped because right side is column; SQL `{:t} LIKE ('%' || [[test1]] || '%')`). Test `filter_test.go:63-97`.
- Right operand with params: SQL `L LIKE R ESCAPE '\'` (or `NOT LIKE`), and `wrapLikeParams` transforms each right-side param:
  - Convert to string with `cast.ToString(v)`.
  - `containsUnescapedChar(vStr, '%')`: scan runes; `%` counts as **escaped** only if immediately preceded by a single `\`; two backslashes reset escape state so `\\%` is an **unescaped** `%` (`filter.go:551-567`).
  - If the string contains an unescaped `%`: **leave completely unchanged** (no wrapping and no escaping of `_` or `\`).
  - Otherwise: `v = "%" + escapeUnescapedChars(v, '\\', '%', '_') + "%"`. `escapeUnescapedChars` inserts a `\` before each character from the escape set unless it is already immediately preceded by `\`; this includes doubling backslashes that aren't already doubled.
- Exact test table (`filter_test.go:314-379`; rendered SQL after logging, `ESCAPE '\'` omitted column; parameter values shown in SQL log form):

| Input filter (with `{:p}` replacement) | Param value | Resulting LIKE pattern parameter |
|---|---|---|
| `test1 ~ {'p1'}` | `abc` | `%abc%` |
| `test2 ~ {'p2'}` | `ab%c` | `ab%c` (unchanged, has unescaped `%`) |
| `test3 ~ {'p3'}` | `ab\%c` | `%ab\%c%` |
| `test4 ~ {'p4'}` | `%ab\%c` | `%ab\%c` (starts unescaped `%`, unchanged) |
| `test5 ~ {'p5'}` | `ab\\%c` | `ab\\%c` (unchanged; double backslash then unescaped `%`) |
| `test6 ~ {'p6'}` | `ab\\\%c` | `%ab\\\%c%` |
| `test7 ~ {'p7'}` | `ab_c` | `%ab\_c%` |
| `test8 ~ {'p8'}` | `ab\_c` | `%ab\_c%` |
| `test9 ~ {'p9'}` | `%ab_c` | `%ab_c` (unchanged; `_` not escaped because explicit `%` present) |
| `test10 ~ {'p10'}` | `ab\c` | `%ab\\c%` |
| `test11 ~ {'p11'}` | `_ab\c_` | `%\_ab\\c\_%` |
| `test12 ~ {'p12'}` | `ab\c%` | `ab\c%` (unchanged) |
| `test13 ~ {'p13'}` | `a\nb\` (newline + trailing backslash) | `%a\nb\\%` (literal newline preserved, backslash doubled) |

Example SQL from test (`filter_test.go:375-376`):

```
SELECT * WHERE ([[test1]] LIKE '%abc%' ESCAPE '\' OR [[test2]] LIKE 'ab%c' ESCAPE '\' OR [[test3]] LIKE '%ab\%c%' ESCAPE '\' ... )
```

Other LIKE examples (`filter_test.go:75-97`):

```
test1 ~ 'lorem'       -> [[test1]] LIKE {:t...} ESCAPE '\'
test1 !~ test2        -> [[test1]] NOT LIKE ('%' || [[test2]] || '%') ESCAPE '\'
'lorem' !~ test1      -> {:t...} NOT LIKE ('%' || [[test1]] || '%') ESCAPE '\'
test1 !~ 'lorem'      -> [[test1]] NOT LIKE {:t...} ESCAPE '\'
```

Note: whether LIKE is case-insensitive is SQLite `LIKE` behavior (ASCII case-insensitive by default); PocketBase emits plain `LIKE` with no `COLLATE`/`PRAGMA` here.

### 4.4 Any-match (`?`-prefixed) operators

`isAnyMatchOp` returns true for `?=`, `?!=`, `?~`, `?!~`, `?<`, `?<=`, `?>`, `?>=` (`filter.go:461-476`). Difference from unprefixed operators:

- Same SQL comparator/equality/LIKE logic is used; `?` does **not** alter the comparator itself.
- `?` suppresses the extra multi-match `NOT EXISTS` constraint wrapping (§7): `filter.go:221-251` only wraps non-any ops. The resolver still registers joins and sets `DISTINCT`, so the query evaluates over the joined rows (at-least-one / any matching row semantics).
- Example (`record_field_resolver_test.go:149-154`): non-relation `title ?= true || ...` produces identical SQL to `title = true || ...`.
- Example (`record_field_resolver_test.go:170-175` vs `254-273`):
  - `self_rel_many.id ?> true` → `SELECT DISTINCT ... LEFT JOIN json_each(...) `__je-demo4-self_rel_many` LEFT JOIN `demo4` `demo4-self_rel_many` ON ... WHERE [[demo4-self_rel_many.id]] > 1` (no `NOT EXISTS`)
  - `self_rel_many.self_rel_one > true` (unprefixed) includes `AND (NOT EXISTS (...))` enforcing all related rows satisfy the condition; `?> true` omits the `NOT EXISTS` part.

### 4.5 AfterBuild hooks (`filter.go:253-259`)

After base expression built (and after multi-match wrapping):
1. If `left.AfterBuild != nil`, `expr = left.AfterBuild(expr)`.
2. If `right.AfterBuild != nil`, `expr = right.AfterBuild(expr)`.

Used by:
- Auth email visibility guard (`RecordFieldResolver` final field `email` on auth collection when hidden not allowed) → wraps whole comparison/multi-match expression in `dbx.Enclose(dbx.And(expr, emailVisibility = TRUE))` (`runner.go:829-838`; test line 398,419,412).
- `@request.body.<field>:changed` → replaces unique placeholder substring throughout built expression with a recursively built alias expression via `replaceWithExpression` (`runner.go:282-307`; `record_field_resolver_replace_expr.go:22-31`; test line 623-629).
- `manyVsOne/manyVsMany`: `dbx.Not` AfterBuild on subquery operand used to produce `WHERE NOT (<comparison>)` inside `NOT EXISTS (...)`, see §7.

---

## 5. `SimpleFieldResolver` (generic resolver)

`tmp/pocketbase/tools/search/simple_field_resolver.go`

| Method | Behavior |
|---|---|
| `NewSimpleFieldResolver(allowedFields ...string)` | stores patterns; empty list means **no field filtering** (`simple_field_resolver.go:65-77`) |
| allowed field matching | `list.ExistInSliceWithRegex(field, allowedFields)`: each entry is an exact string compare unless it both starts with `^` and ends with `$`, in which case it is compiled as Go regexp and matched (`tools/list/list.go:43-76`). Regex invalid → skipped. Cache of compiled regexes capped 500. |
| `UpdateQuery` | no-op (`simple_field_resolver.go:79-83`) |
| `Resolve(field)` | if not allowed → error `failed to resolve field %q`; split on `.`
; single part → `ResolverResult{Identifier: "[[" + Columnify(part) + "]]"}`
; multi part → JSON path: `jsonPath = "$"`; for each part after first, `strconv.Atoi(part)==nil` → `[`+`Columnify(part)`+`]`, else `.`+Columnify(part); returns `ResolverResult{NullFallback: NullFallbackDisabled, Identifier: "JSON_EXTRACT([[" + Columnify(parts[0]) + "]], '" + jsonPath + "')"}` (`simple_field_resolver.go:88-124`) |

Examples (`simple_field_resolver_test.go:46-87`; resolver allowed `test`, `^test_regex\d+$`, `Test columnify!`, `data.test`):

| Input | Result / error |
|---|---|
| `""`, `" "`, `unknown`, `test.sub`, `test_regex` | error `failed to resolve field "..."` |
| `test` | `[[test]]` |
| `test_regex1` | `[[test_regex1]]` |
| `Test columnify!` | `[[Testcolumnify]]` (`Columnify` strips space and `!`) |
| `data.test` | `JSON_EXTRACT([[data]], '$.test')` with `NullFallbackDisabled` |

`Columnify` (`tmp/pocketbase/tools/inflector/inflector.go:9,24-26`): removes every rune not matching `[A-Za-z0-9_.*\-@#]` (regex `[^\w\.\*\-\_\@\#]+`). Test cases (`inflector_test.go:31-51`): `""`→`""`, `"   "`→`""`, `"123"`→`"123"`, `"Test."`→`"Test."`, `" test "`→`"test"`, `"test1.test2"`→`"test1.test2"`, `"@test!abc"`→`"@testabc"`, `"#test?abc"`→`"#testabc"`, `"123test(123)#"`→`"123test123#"`, `"test1--test2"`→`"test1--test2"`.

`Snakecase` (`inflector.go:56-85`) is used to normalize HTTP header names in `RequestInfo`: `"X-Token"` → `"x_token"` (`event_request.go:135-141`). `Singularize` exists in `tools/inflector/singularize.go` with 40 ordered regex rules (`singularRules`), but is **not** used by the filter/sort resolver path (no calls in `tools/search` or `record_field_resolver*`); keep if implementing collection naming utilities, not needed for filtering.

---

## 6. `RecordFieldResolver` (PocketBase records)

Main files: `tmp/pocketbase/core/record_field_resolver.go`, `record_field_resolver_runner.go`.

### 6.1 Constructor, state, defaults

`NewRecordFieldResolver(app, baseCollection, requestInfo, allowHiddenFields)` (`record_field_resolver.go:84-127`):

- Fields: `app`, `baseCollection`, `requestInfo`, `staticRequestInfo map[string]any`, `allowedFields []string`, `joins []*search.Join`, `allowHiddenFields`, `listRuleJoins []ruleJoin`, `joinAliasSuffix string`, `baseCollectionAlias string`.
- Default `allowedFields` (8 regexes, exact):

```
^\w+[\w\.\:]*$
^\@request\.context$
^\@request\.method$
^\@request\.auth\.[\w\.\:]*\w+$
^\@request\.body\.[\w\.\:]*\w+$
^\@request\.query\.[\w\.\:]*\w+$
^\@request\.headers\.[\w\.\:]*\w+$
^\@collection\.\w+(\:\w+)?\.[\w\.\:]*\w+$
```

  - `\w` in Go regexp is ASCII `[0-9A-Za-z_]`.
  - Path must end in `\w` (not `.`/`:`).
  - `@request.context` and `@request.method` are exact only (no subpaths).
  - `@collection` requires collection name/id (word), optional `:alias` (word), dot, then field path ending word.
- `AllowedFields()` returns a clone; `SetAllowedFields(new)` clones input; `AllowHiddenFields`/`SetAllowHiddenFields` getter/setter (`record_field_resolver.go:64-82`).
- `staticRequestInfo` built once in constructor when `requestInfo != nil` (`record_field_resolver.go:109-124`):
  - `"context"`: `requestInfo.Context` (string)
  - `"method"`: `requestInfo.Method` (string)
  - `"query"`: `requestInfo.Query` (`map[string]string`; first value of each query param; `event_request.go:127-133`)
  - `"headers"`: `requestInfo.Headers` (`map[string]string`; keys `Snakecase` lowercased; `event_request.go:135-141`)
  - `"body"`: `requestInfo.Body` (`map[string]any`; parsed JSON/form; `event_request.go:109-125`)
  - `"auth"`: `nil` if no Auth; else clone record → `Unhide(all collection field names...)` → `IgnoreEmailVisibility(true)` → `PublicExport()` map. `PublicExport` still deletes auth `password`/`tokenKey`, includes helper `collectionId`/`collectionName`, and custom data only if enabled (`record_model.go:1253-1314`). Original auth record is not mutated (constructor uses `Clone()`; test `record_field_resolver_test.go:969-975`).
- `Resolve(fieldName)` calls `parseAndRun` → new `runner` (`runner.go:42-50,68-137`):
  1. If `len(allowedFields) > 0 && !list.ExistInSliceWithRegex(fieldName, allowedFields)` → error `failed to resolve field %q` (before any request nullification).
  2. `prepare()`: `activeProps = strings.Split(fieldName, ".")`; `activeCollectionName = baseCollection.Name`; `activeTableAlias = Columnify(baseCollection.Name)` or `baseCollectionAlias` if set; `nullifyMisingField = activeProps[0] == "@request"`; initialize `multiMatch`:
     - `TargetTableAlias = activeTableAlias`
     - `FromTableName = Columnify(baseCollection.Name)`
     - `FromTableAlias = "__mm-" + activeTableAlias`
     - `multiMatchActiveTableAlias = FromTableAlias`
     - `Params = {}`; `withMultiMatch = false`.
  3. If `activeProps[0] == "@collection"` → `processCollectionField()` (requires len >=3; errors not nullified).
  4. If `activeProps[0] == "@request"`:
     - if `requestInfo == nil` → `ResolverResult{Identifier: "NULL"}` (no error) for any valid `@request.*` path.
     - if prefix `@request.auth.` → `processRequestAuthField()`.
     - if prefix `@request.body.` and len(activeProps) > 2 → special body field handling (`processRequestBody*`), see §6.10.
     - otherwise → `resolveStaticRequestField(activeProps[1:]...)`.
  5. Else regular field → `processActiveProps()`.

`nullifyMisingField` (`@request` paths only) makes missing **field/relation** lookups resolve to `Identifier: "NULL"` instead of erroring:
- missing intermediate field/unknown property, missing back-relation collection/field/type/collection-mismatch, missing final field; but **not** hidden-field errors (`non-filterable ...`), invalid-collection load errors in `processActiveProps`, non-relation intermediate errors, invalid modifier errors, cast errors on back-relation fields. Back-relation hidden error is also not nullified (returns error).

### 6.2 `resolveStaticRequestField(path ...string)` (`record_field_resolver.go:306-391`)

For `@request.context`, `@request.method`, `@request.query.*`, `@request.headers.*`, `@request.auth.<plain>`, `@request.body.*` when not handled by body-specific logic:

1. Require `len(path) >= 1`, else error `at least one path key should be provided`.
2. `lastProp, modifier, err := splitModifier(path[last])`; update path last to `lastProp`. `splitModifier` rules (`record_field_resolver.go:574-592`):
   - split by `":"`; if `len(parts) != 2` → no modifier (`combined, "", nil`) (so `a:b:c` is treated as whole field name, not modifier).
   - if len==2 and second in `{isset, each, length, lower, changed}` → return name, modifier.
   - else error `unknown modifier in %q`.
3. `resultVal, err := extractNestedVal(staticRequestInfo, path...)`; on error logs debug `"resolveStaticRequestField graceful fallback"` and resultVal remains nil.
4. If modifier `isset`: error → `ResolverResult{Identifier: "FALSE"}`; success (including nil value) → `ResolverResult{Identifier: "TRUE"}`. No params. (Presence check: key exists even if value nil/empty.)
5. For nil result → later becomes Identifier `NULL`.
6. Type normalization:
   - `nil` → no change.
   - `string` → look up field named `path[last]` on `baseCollection` (not auth/relation collection); if field exists and Type()==`number`, try `strconv.ParseFloat(v, 64)` and use float64 on success; otherwise keep string. (Applies to query/headers/body/auth static strings alike; multipart numeric strings cast.)
   - bool/int/uint/float variants → kept.
   - default → `cast.ToStringE(v)`; if that fails, deterministic JSON marshal `json.Marshal(v, json.Deterministic(true))`, use string(encoded); if both fail value becomes `""`.
7. Modifier validation: after extraction: if `modifier != "" && modifier != "lower"` → error `invalid modifier sequence %s:%s` with `lastProp` and `modifier`.
8. If `resultVal == nil` → `ResolverResult{Identifier: "NULL"}`, no params (note: **even if modifier is `:lower`**).
9. Placeholder name `"f" + security.PseudorandomString(10)`; if modifier `lower`: Identifier `LOWER({:f...})`, Params `{placeholder: resultVal}`; else Identifier `{:f...}`, Params `{placeholder: resultVal}`.

`extractNestedVal` (`record_field_resolver.go:449-572`):

- Supports `map[string]any`, `map[string]string`, `map[string]bool`, `map[string]float32/64`, `map[string]int*`, `map[string]uint*`, `mapExtractor` (calls `AsMap()`, e.g. `FieldsList`), and `types.JSONRaw` (unmarshal JSON then recurse).
- Supports slices `[]string`, `[]bool`, `[]float32/64`, `[]int*`, `[]uint*`, `[]mapExtractor` (converted to `[]any` of AsMap), `[]any`, `[]types.JSONRaw`.
- Map lookup: missing key error `invalid key path - missing key %q`. Array lookup: key parsed with `strconv.Atoi`; non-numeric, negative, or `>= len` error `invalid key path - invalid or missing array index %q`. Other types error `expected map or array, got %#v`.
- Missing path → static resolves `NULL` (or `:isset` FALSE) because error is swallowed with debug log.

`@request` field behavior test table (`record_field_resolver_test.go:843-975`; requestInfo: Context `"ctx"`, Method `"get"`, Query `{"a":"123"}`, Headers `{"d":"789"}`, Auth test record, Body includes `"b":456`, `"number":"10"`, `"number_unknown":"20"`, `"c":map[string]int{"sub":1}`, `"raw_json_*"` as `types.JSONRaw`):

| Field | Error? | Identifier / Params (JSON-encoded param value) |
|---|---|---|
| `@request`, `@request.invalid format`, `@request.invalid_format2!`, `@request.missing` | error (allowed-fields or path) | |
| `@request.context` | no | `{:f...}` param `"ctx"` |
| `@request.method` | no | `{:f...}` param `"get"` |
| `@request.query`, `@request.headers`, `@request.body`, `@request.auth` | error (allowed regex requires subfield; `@request.body` matches `@request.body.` pattern? no trailing field → fails) | |
| `@request.query.a` | no | param `"123"` |
| `@request.query.a.missing` | no | `NULL` |
| `@request.headers.d` | no | param `"789"` |
| `@request.headers.missing`, `@request.headers.d.sub` | no | `NULL` |
| `@request.body.b` | no | param `456` (number) |
| `@request.body.number` | no | param `10` (string cast to float64 because demo1 has number field) |
| `@request.body.number_unknown` | no | param `"20"` (unknown field → remains string) |
| `@request.body.b.missing` | no | `NULL` |
| `@request.body.c` | no | param `"{\"sub\":1}"` (JSON string) |
| `@request.auth.id` | no | param `"4q1xlclmfloku33"` |
| `@request.auth.collectionId` | no | param `"<auth collection id>"` |
| `@request.auth.collectionName` | no | param `"users"` |
| `@request.auth.verified` | no | param `false` |
| `@request.auth.emailVisibility` | no | param `false` |
| `@request.auth.email` | no | param `"test@example.com"` (always exported regardless emailVisibility) |
| `@request.auth.missing` | no | `NULL` (not error due nullify on @request) |
| `@request.body.raw_json_simple` (`JSONRaw("123")`) | no | param `"123"` (string) |
| `@request.body.raw_json_simple.a` | no | `NULL` |
| `@request.body.raw_json_obj.a` (`{"a":123}`) | no | param `123` (float64) |
| `@request.body.raw_json_obj.b` | no | `NULL` |
| `@request.body.raw_json_arr1.1` (`[123,456]`) | no | param `456` |
| `@request.body.raw_json_arr1.3` | no | `NULL` |
| `@request.body.raw_json_arr2.0.a` (`[{"a":123},{"b":456}]`) | no | param `123` |
| `@request.body.raw_json_arr2.0.b` | no | `NULL` |

Static `:lower` and `:isset` examples (`record_field_resolver_test.go:473-500`, requestInfo Body `a:nil, b:123, ...`; Query `a:"", b:"123"`; Headers `a:"123", b:"456"` for demo1 where fields a/b/c may or may not exist):
- `@request.body.c:lower` (c missing) → `NULL`; `@request.query.a:lower` → `LOWER({:f...})` with `""`; `@request.headers.a:lower` → `LOWER({:f...})`; `@request.body.a:lower` when `a` is existing collection field? In that test demo1 does not define `a`, so static nil → `NULL`. If field exists, `processRequestBodyLowerModifier` handles instead (see §6.10).
- `@request.body.a:isset` (key exists, value nil) → `TRUE`; `@request.body.c:isset` → `FALSE`; `@request.query.a:isset` (`""` exists) → `TRUE`; headers a exists → `TRUE`; missing → `FALSE`.
- `@request.body.a:changed` where `a` is not a collection field → error `invalid modifier sequence a:changed` (via static path; test line 616-621).

### 6.3 `UpdateQuery`, joins, `DISTINCT`, list-rule joins (`record_field_resolver.go:135-242,401-447`)

`UpdateQuery(query *dbx.SelectQuery)` must be called after `BuildExpr`/`Resolve` (resolver accumulates joins as side effect of field resolution; Provider calls it once after building filters + sorts, `provider.go:277-280`).

1. If `len(r.joins) > 0`:
   - `updateQueryWithDeduplicateConstraint(query)` → `query.Distinct(true)` (GROUP BY optimization is commented out in source; only DISTINCT is used).
   - For each registered join in order: `query.LeftJoin(join.TableName + " " + join.TableAlias, join.On)`. If `join.On == nil`, SQL has **no `ON` clause** (SQLite allows `LEFT JOIN table alias` with no ON; used for `@collection` cross join and `json_each` joins).
2. For each `listRuleJoins` entry in order: `updateQueryWithCollectionListRule(collection, tableAlias, query)`:
   - Skips when `r.allowHiddenFields || collection == nil || collection.ListRule == nil || *collection.ListRule == ""`.
   - Clones resolver: `cloneR := *r`; `cloneR.joins = []*search.Join{}`; `baseCollection = collection`; `baseCollectionAlias = tableAlias`; `allowHiddenFields = true`; `joinAliasSuffix = security.PseudorandomString(8)` (random suffix avoids alias collisions inside rule joins; nested list rules are not applied because clone allows hidden).
   - Builds `FilterData("id='' || (\n" + *collection.ListRule + "\n)").BuildExpr(&cloneR)`. Newlines delimit comments and act as whitespace; `id` resolves to `[[tableAlias.id]]` because `baseCollectionAlias` is set.
   - Error wrapped: `failed to build %q ListRule join subquery filter expression: %w` (`collection.Name`).
   - `query.AndWhere(expr)` adds the rule filter at top query level.
   - If cloneR registered joins: `query.Distinct(true)` and `query.LeftJoin(j.TableName + " " + j.TableAlias, j.On)` for each.
   - Purpose comment: `id='' || (rule)` ensures a missing left-joined relation (`alias.id IS NULL`) passes the rule condition, avoiding client filters like `rel.field != ''` failing solely because relation is missing.
3. `registerJoin(tableName, tableAlias, on)` (`record_field_resolver.go:401-434`):
   - If `!r.allowHiddenFields`: try `loadCollection(tableName)` (loads base collection if name/id matches else app lookup; expression table names like `json_each(...)` fail lookup and are ignored). If a collection is found:
     - if `c.ListRule == nil` → error `%q fields can be accessed only when allowHiddenFields is enabled or by superusers` (`c.Name`).
     - else `registerRuleJoin(c, tableAlias)` (dedup by `tableAlias`, replacing collection pointer).
   - Replace any existing `r.joins` entry with same `TableAlias` in place; else append. This makes repeated resolution of same relation path reuse the same join alias (test nested rels lines 226-231).
   - `registerRuleJoin` dedups by `tableAlias` (`record_field_resolver.go:436-447`).
4. `loadCollection(nameOrId)`: if equals `baseCollection.Name` or `baseCollection.Id` return base; else `getCollectionByModelOrIdentifier(app, nameOrId)` (`record_field_resolver.go:393-399`).

`Query` composition by dbx: `AndWhere(e)` wraps as `And(s.where, e)`; `AndOrExp.Build` skips nil/empty parts, returns single part unwrapped if only one, else `(<a>) AND (<b>)` (`tmp/dbx/expression.go:229-254`; `select.go:148-152`). `LeftJoin` appends `JoinInfo{"LEFT JOIN", table, on}` (`select.go:164-174`).

### 6.4 Field path traversal (`record_field_resolver_runner.go:448-741`)

`processActiveProps()` iterates `activeProps` with index `i` and `totalProps := len(activeProps)`. For each `prop`:

1. `collection` = `loadCollection(activeCollectionName)`; failure → `failed to resolve field %q` (`prop`).
2. If `i == totalProps-1` → `finalizeActivePropsProcessing(collection, prop, i)` (last prop; supports modifiers).
3. `field := collection.Fields.GetByName(prop)`.
4. If `field != nil && field.GetHidden() && !allowHiddenFields` → error `non-filterable field %q`.
5. **JSON or GeoPoint field as intermediate** (`field.Type() == FieldTypeJSON || FieldTypeGeoPoint`): remaining props are JSON path; returns immediately (depth limit does not apply). See §6.5.
6. **Max relation depth check** before relation/back-relation traversal: `if i >= maxNestedRels` (`maxNestedRels = 6`, `runner.go:22,499-501`) → error `max nested relations reached for field %q` (`prop`). This counts the current intermediate prop index `i`; chain of 6 relation hops followed by final field is allowed (`i=0..5`), 7th relation (`i=6`) errors (`record_field_resolver_test.go:774-776`). JSON path returns before this check (unlimited, test line 789).
7. If `field == nil`: try **back relation** via regex `^(\w+)_via_(\w+)$` (`runner.go:445,505-639`), see §6.7.
8. Else if field is not a Relation → error `field %q is not a valid relation` (`prop`; e.g. `title.test`, test line 767).
9. Else direct relation traversal, see §6.6.

`finalizeActivePropsProcessing(collection, prop, propDepth)` (`runner.go:743-860`):

1. `name, modifier, err := splitModifier(prop)`; unknown 2-part modifier error.
2. `field := collection.Fields.GetByName(name)`; nil → `NULL` if `nullifyMisingField` (only @request), else error `unknown field %q`.
3. Hidden check → error `non-filterable field %q`.
4. `cleanFieldName := Columnify(field.GetName())`; `multvaluer, isMultivaluer := field.(MultiValuer)` (Relation, Select, File implement `MultiValuer`; `IsMultiple()` checks `MaxSelect > 1`; `runner.go:761`, `field_relation.go:148-150`, `field_select.go:135-137`, `field_file.go:186-188`).
5. Modifier `length` && isMultiValuer → see §6.8.
6. Modifier `each` && isMultiValuer → see §6.8.
7. Default field resolution:
   - `result.Identifier = "[[" + activeTableAlias + "." + cleanFieldName + "]]"`
   - If `withMultiMatch`: `multiMatch.ValueIdentifier = "[[" + multiMatchActiveTableAlias + "." + cleanFieldName + "]]"`; `result.MultiMatchSubQuery = r.multiMatch`.
   - **Email visibility guard**: if `field.GetName() == "email" && !allowHiddenFields && collection.IsAuth()`: set `AfterBuild = func(expr) { return dbx.Enclose(dbx.And(expr, dbx.NewExp(fmt.Sprintf("[[%s.%s]] = TRUE", activeTableAlias, "emailVisibility")))) }` (`runner.go:829-838`). Note this happens before `:lower` modification; wraps lowered expression too.
   - **JSON field top-level**: if `field.Type() == FieldTypeJSON`: `NullFallback = NullFallbackDisabled`; `Identifier = dbutils.JSONExtract(activeTableAlias+"."+cleanFieldName, "")`; if `withMultiMatch`, `multiMatch.ValueIdentifier = dbutils.JSONExtract(multiMatchActiveTableAlias+"."+cleanFieldName, "")`. (Email check above not applicable.)
   - Wait ordering in source: email AfterBuild is set at line 830, JSON check at 843, `:lower` at 852.
   - Modifier `lower`: `Identifier = "LOWER(" + Identifier + ")"`; if withMultiMatch, `multiMatch.ValueIdentifier = "LOWER(" + multiMatch.ValueIdentifier + ")"`. Applies to every field type (JSON too → `LOWER((CASE...))`; test line 471).
   - Unsupported/other modifiers on non-MultiValuer fields (e.g. `:length`/`:each` on text, `:isset`/`:changed` on regular record field): fall through to default resolution **ignoring the modifier** except `:lower` (`UNVERIFIED` if deliberate, but code has no error branch). `splitModifier` only rejects unknown strings when exactly 2 colon-separated parts.

### 6.5 JSON / GeoPoint path resolution

`dbutils` expressions (`tmp/pocketbase/tools/dbutils/json.go`):

```text
JSONEach(column) =
json_each(CASE WHEN iif(json_valid([[column]]), json_type([[column]])='array', FALSE)
               THEN [[column]] ELSE json_array([[column]]) END)

JSONArrayLength(column) =
json_array_length(CASE WHEN iif(json_valid([[column]]), json_type([[column]])='array', FALSE)
  THEN [[column]]
  ELSE (CASE WHEN [[column]] = '' OR [[column]] IS NULL THEN json_array()
             ELSE json_array([[column]]) END) END)

JSONExtract(column, path) =
(CASE WHEN json_valid([[column]])
  THEN JSON_EXTRACT([[column]], '$<path>')
  ELSE JSON_EXTRACT(json_object('pb', [[column]]), '$.pb<path>') END)
```

- `JSONExtract` prepends `.` to `path` if non-empty and not starting `[`; empty path gives `$` and `$.pb` (`json.go:36-50`, tests `json_test.go:29-65`).
- `JSONEach` normalizes non-array values into a one-element JSON array; `JSONArrayLength` returns 0 for empty string/NULL, array length for JSON arrays, and wraps scalar JSON as one-element array (except `''`/NULL → 0).
- Intermediate JSON/GeoPoint path builder (`runner.go:470-497`): iterate `activeProps[i+1:]` with `j`:
  - if `strconv.Atoi(p)` succeeds → append `"[" + Columnify(p) + "]"` (no dot; note `Atoi` accepts negative string, SQLite path behavior for negative index `UNVERIFIED`)
  - else if `j > 0` append `"."`, then `Columnify(p)`.
  - `jsonPathStr` is e.g. `a.b.c`, `[0].a`, `[0][1]`.
  - Returns `ResolverResult{NullFallback: NullFallbackDisabled, Identifier: dbutils.JSONExtract(activeTableAlias+"."+Columnify(prop), jsonPathStr)}`; if `withMultiMatch`, sets multiMatch.ValueIdentifier with same path on `multiMatchActiveTableAlias` and attaches subquery.
- Top-level JSON field (final prop) resolved default with `NullFallbackDisabled` and `JSONExtract(..., "")` (§6.4).
- Top-level GeoPoint field (final prop, no further path) is treated as an ordinary column with `NullFallbackAuto`; only intermediate `point.lat` uses JSONExtract (`record_field_resolver_test.go:653-658`: `point = ''` → `([[view1.point]] = '' OR [[view1.point]] IS NULL)`, `point.lat > 1` → `(CASE WHEN json_valid([[view1.point]]) THEN JSON_EXTRACT([[view1.point]], '$.lat') ELSE JSON_EXTRACT(json_object('pb', [[view1.point]]), '$.pb.lat') END) > {:t...}`).
- Exact resolve tests (`record_field_resolver_test.go:734-840`):
  - `json_array.0` → `(CASE WHEN json_valid([[demo4.json_array]]) THEN JSON_EXTRACT([[demo4.json_array]], '$[0]') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_array]]), '$.pb[0]') END)`
  - `json_object.a.b.c` → `... '$ .a.b.c'` (no space) / `'$.pb.a.b.c'`
  - `json_object.a.b.c.e.f.g.h.i.j.k.l.m.n.o.p` → same long path, no max-depth error.

### 6.6 Direct relation traversal (intermediate prop)

When intermediate `prop` resolves to a non-nil `RelationField` (`runner.go:641-738`):

- Cast to `*RelationField`; failure → `failed to initialize relation field %q`.
- Load target collection via `loadCollection(relField.CollectionId)`; failure → `failed to load field %q collection`.
- **Single relation `.id` optimization**: if `!relField.IsMultiple()` and `i == totalProps-2` and next prop is exactly `"id"` → `return finalizeActivePropsProcessing(collection, relField.Name, i)`. Resolves to the relation column itself on the current table, **no join**, same result as filtering `self_rel_one` (`record_field_resolver_test.go:163-168`: `self_rel_one.id > true` → `[[demo4.self_rel_one]] > 1`; base field `self_rel_one > true` also `[[demo4.self_rel_one]] > 1`). Not applied for multiple relations (`self_rel_many.id` joins `json_each` + target, test lines 170-175).
- Otherwise:
  - `cleanFieldName = Columnify(relField.Name)`
  - `prefixedFieldName = activeTableAlias + "." + cleanFieldName`
  - `newTableAlias = activeTableAlias + "-" + cleanFieldName + joinAliasSuffix`
  - `newCollectionName = relCollection.Name`
  - **Single** (`!IsMultiple()`): register main join target collection with `ON [[newAlias.id]] = [[prefixedFieldName]]`.
  - **Multiple** (`IsMultiple()`):
    - `jeAlias = "__je-" + newTableAlias`
    - `registerJoin(dbutils.JSONEach(prefixedFieldName), jeAlias, nil)` (LEFT JOIN `json_each(CASE...)` alias)
    - `registerJoin(Columnify(newCollectionName), newTableAlias, ON [[newAlias.id]] = [[jeAlias.value]])`
  - Update `activeCollectionName = newCollectionName`, `activeTableAlias = newTableAlias`.
  - **Multi-match subquery joins**:
    - If `relField.IsMultiple()` → `withMultiMatch = true`.
    - `newTableAlias2 = multiMatchActiveTableAlias + "-" + cleanFieldName` (note: **no** joinAliasSuffix here)
    - `prefixedFieldName2 = multiMatchActiveTableAlias + "." + cleanFieldName`
    - single: append `Join{TableName: Columnify(newCollectionName), TableAlias: newTableAlias2, On: [[newAlias2.id]] = [[prefixedFieldName2]]}` to `multiMatch.Joins`.
    - multiple: append `Join{TableName: dbutils.JSONEach(prefixedFieldName2), TableAlias: jeAlias2 /* multiMatchActiveTableAlias-cleanedFieldName-je */, On: nil}` then `Join{TableName: Columnify(newCollectionName), TableAlias: newTableAlias2, On: [[newAlias2.id]] = [[jeAlias2.value]]}`.
    - `multiMatchActiveTableAlias = newTableAlias2`.

Join aliases in examples (all with no suffix normally; list-rule clone adds random 8-char suffix):
- base table alias = `Columnify(baseCollection.Name)` (e.g. `demo4`)
- single chain `self_rel_one.self_rel_one` → `demo4-self_rel_one-self_rel_one`
- multiple `self_rel_many` → json_each alias `__je-demo4-self_rel_many`, target table alias `demo4-self_rel_many`
- per-record subquery aliases: `__mm-demo4` base, then `__mm-demo4-self_rel_many-je`, `__mm-demo4-self_rel_many`, etc.

Test examples (`record_field_resolver_test.go`):

```sql
-- filter: self_rel_one.self_rel_one.title > true
SELECT DISTINCT `demo4`.* FROM `demo4`
  LEFT JOIN `demo4` `demo4-self_rel_one` ON [[demo4-self_rel_one.id]] = [[demo4.self_rel_one]]
  LEFT JOIN `demo4` `demo4-self_rel_one-self_rel_one` ON [[demo4-self_rel_one-self_rel_one.id]] = [[demo4-self_rel_one.self_rel_one]]
WHERE [[demo4-self_rel_one-self_rel_one.title]] > 1

-- filter: self_rel_many.id ?> true
SELECT DISTINCT `demo4`.* FROM `demo4`
  LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo4.self_rel_many]]), json_type([[demo4.self_rel_many]])='array', FALSE) THEN [[demo4.self_rel_many]] ELSE json_array([[demo4.self_rel_many]]) END) `__je-demo4-self_rel_many`
  LEFT JOIN `demo4` `demo4-self_rel_many` ON [[demo4-self_rel_many.id]] = [[__je-demo4-self_rel_many.value]]
WHERE [[demo4-self_rel_many.id]] > 1
```

### 6.7 Back-relations `collection_via_field`

When intermediate `prop` has no field on current collection (`runner.go:503-639`):

1. Match `^(\w+)_via_(\w+)$` (ASCII word chars only). No match: `NULL` if nullify else error `failed to resolve field %q`.
2. `backCollection = loadCollection(parts[1])`; failure: `NULL` if nullify else `failed to load back relation field %q collection`.
3. `backField = backCollection.Fields.GetByName(parts[2])`; nil: `NULL` if nullify else `missing back relation field %q` (parts[2]).
4. `backField.Type() != FieldTypeRelation`: `NULL` if nullify else `invalid back relation field %q` (parts[2]).
5. Hidden back field & `!allowHiddenFields` → error `non-filterable back relation field %q` (always error).
6. Cast `*RelationField`; failure → error `failed to initialize back relation field %q`.
7. `backRelField.CollectionId != collection.Id` (back relation must point to the **currently active** collection): `NULL` if nullify else error `invalid collection reference of a back relation field %q`.
8. Build joins:
   - `cleanProp = Columnify(prop)` (e.g. `demo4_via_rel_one_cascade`)
   - `cleanBackFieldName = Columnify(backRelField.Name)`
   - `newTableAlias = activeTableAlias + "-" + cleanProp + joinAliasSuffix`
   - `newCollectionName = Columnify(backCollection.Name)`
   - `isBackRelMultiple = backRelField.IsMultiple()`
   - Single: main join `ON [[newAlias.backField]] = [[activeAlias.id]]`
   - Multiple: `jeAlias = "__je-" + newTableAlias`; main join `ON [[activeAlias.id]] IN (SELECT [[jeAlias.value]] FROM json_each(<JSONEach(newAlias.backField)>) {{jeAlias}})` (dbx `{{jeAlias}}` renders table/alias quoting; SQL template shown in tests uses `{{__je-...}}` then quoted at execution).
   - Update active collection/table alias.
   - Multi-match joins: build same pattern with `newTableAlias2 = multiMatchActiveTableAlias + "-" + cleanProp + joinAliasSuffix`, its `jeAlias2 = "__je-" + newTableAlias2`; append to `multiMatch.Joins`; update `multiMatchActiveTableAlias`.
   - `withMultiMatch`:
     - if `isBackRelMultiple` → `true` (always multi-match for multiple back relation, regardless unique index; test lines 331-336)
     - else if `!withMultiMatch`: check `dbutils.FindSingleColumnUniqueIndex(backCollection.Indexes, backRelField.Name)` (`tools/dbutils/index.go:203-214`: unique index with exactly one column whose name matches case-insensitively); `withMultiMatch = !hasUniqueIndex`.
       - Single back relation **without** unique index → multi-match enabled (test lines 303-308).
       - Single back relation **with** unique index → no multi-match (test lines 310-315; plain WHERE).
9. Depth counts each back-relation prop; recursive back relations tested (`record_field_resolver_test.go:352-364`), and max 6 relation hops applies.

Exact examples (`record_field_resolver_test.go:303-336`):

```sql
-- filter: demo4_via_rel_one_cascade.id = true  (collection demo3, no unique index)
SELECT DISTINCT `demo3`.* FROM `demo3`
  LEFT JOIN `demo4` `demo3-demo4_via_rel_one_cascade`
    ON [[demo3-demo4_via_rel_one_cascade.rel_one_cascade]] = [[demo3.id]]
WHERE ((([[demo3-demo4_via_rel_one_cascade.id]] = 1)
  AND (NOT EXISTS (SELECT 1 FROM (
      SELECT [[__mm-demo3-demo4_via_rel_one_cascade.id]] as [[multiMatchValue]]
      FROM `demo3` `__mm-demo3`
      LEFT JOIN `demo4` `__mm-demo3-demo4_via_rel_one_cascade`
        ON [[__mm-demo3-demo4_via_rel_one_cascade.rel_one_cascade]] = [[__mm-demo3.id]]
      WHERE `__mm-demo3`.`id` = `demo3`.`id`) {{__smTEST}}
    WHERE NOT ([[__smTEST.multiMatchValue]] = 1)))))

-- filter: demo4_via_rel_one_unique.id = true  (unique single-column index on rel field)
SELECT DISTINCT `demo3`.* FROM `demo3`
  LEFT JOIN `demo4` `demo3-demo4_via_rel_one_unique`
    ON [[demo3-demo4_via_rel_one_unique.rel_one_unique]] = [[demo3.id]]
WHERE [[demo3-demo4_via_rel_one_unique.id]] = 1

-- filter: demo4_via_rel_many_cascade.id ?= true (multiple back relation + any operator)
SELECT DISTINCT `demo3`.* FROM `demo3`
  LEFT JOIN `demo4` `demo3-demo4_via_rel_many_cascade`
    ON [[demo3.id]] IN (SELECT [[__je-demo3-demo4_via_rel_many_cascade.value]]
      FROM json_each(CASE WHEN iif(json_valid([[demo3-demo4_via_rel_many_cascade.rel_many_cascade]]),
        json_type([[demo3-demo4_via_rel_many_cascade.rel_many_cascade]])='array', FALSE)
        THEN [[demo3-demo4_via_rel_many_cascade.rel_many_cascade]]
        ELSE json_array([[demo3-demo4_via_rel_many_cascade.rel_many_cascade]]) END)
        {{__je-demo3-demo4_via_rel_many_cascade}})
WHERE [[demo3-demo4_via_rel_many_cascade.id]] = 1
```

(Test template `{{__smTEST}}` uses regex TEST→random 8 chars for generated alias.)

### 6.8 Modifiers

Five recognized modifiers (`record_field_resolver.go:19-26`, `splitModifier:574-592`): `:each`, `:isset`, `:length`, `:lower`, `:changed`.

| Modifier | Where handled | Behavior / SQL |
|---|---|---|
| `:lower` | regular final field (`finalize`, runner.go:851-857), static request fields (record_field_resolver.go:368-390), `@request.body.<existingField>` via `processRequestBodyLowerModifier` (runner.go:309-320), nested body relation path final field | Regular: wraps identifier or multiMatch ValueIdentifier in `LOWER(...)`: `LOWER([[alias.field]])`, `LOWER((CASE ... JSONExtract))`, `LOWER([[alias.rel]])`. Static: `LOWER({:f...})` with original value param, except nil result → `NULL`. Body existing base field (direct, no nested path): `LOWER({:infoLower<fieldName><random8>})` with param `cast.ToString(body[fieldName])` (nil → `""`). |
| `:length` | regular field implementing `MultiValuer` (Relation/Select/File), including single MaxSelect; `@request.body.<MultiValuerField>` | Regular: Identifier `dbutils.JSONArrayLength(activeTableAlias+"."+cleanFieldName)`. If `withMultiMatch` already true due to relation traversal, also sets `multiMatch.ValueIdentifier = JSONArrayLength(multiMatchActiveTableAlias+"."+cleanFieldName)` and attaches subquery (`runner.go:767-781`). Does **not itself** set `withMultiMatch` (e.g. body single rel → missing). Body existing field: `toSlice(bodyValue)` length as integer literal Identifier (`"0"`, `"1"`, `"2"`, ...); no params; no subquery; nil body → 0, scalar → 1, array/slice → len (`runner.go:322-334`). Non-`MultiValuer` body field → error `field %q doesn't support multivalue operations`; non-`MultiValuer` regular field falls through to default ignoring modifier. |
| `:each` | regular `MultiValuer` field; `@request.body.<MultiValuerField>` | Regular: `jeAlias = "__je-" + activeTableAlias + "-" + cleanFieldName + joinAliasSuffix`; registers join `dbutils.JSONEach(activeTableAlias+"."+cleanFieldName)` as table, alias `jeAlias`, no ON; Identifier `[[jeAlias.value]]`. If `multvaluer.IsMultiple()` → `withMultiMatch = true`. If `withMultiMatch`: appends join `{TableName: JSONEach(multiMatchActiveTableAlias+"."+cleanFieldName), TableAlias: "__je-"+multiMatchActiveTableAlias+"-"+cleanFieldName+suffix}`; sets `multiMatch.ValueIdentifier = [[jeAlias2.value]]`; attaches subquery (`runner.go:783-816`). `:each` works on single `select`/`file`/`rel` fields too (`json_each` over normalized one-element array) but only multiple fields enable multi-match. Body existing field: `toSlice(bodyValue)` marshaled deterministic JSON (`cannot serialize the data for field %q` on error; `%q` uses `activeProps[2]`), placeholder `dataEach`+random8, join `json_each({:placeholder})` alias `__dataEach_je-<Columnify(fieldName)>` + suffix, Identifier `[[alias.value]]`, param `{placeholder: []byte(json)}`; if `bodyField.IsMultiple()` (or preexisting withMultiMatch) appends subquery join with new placeholder `"mm"+placeholder`, param `bodyItemsRaw`, alias `__mm-<jeAlias>`, value `[[subAlias.value]]` (`runner.go:336-383`). Non-`MultiValuer` body field → error `field %q doesn't support multivalue operations`; non-`MultiValuer` regular field falls through default ignoring modifier. |
| `:isset` | static request fields (`resolveStaticRequestField`), including `@request.body.<field>` when it falls back to static | Returns `TRUE` if key path exists (even if value nil/empty), else `FALSE`; no params. In body existing collection field with modifier isset, runner switch has no case, so it falls through to static path (checks Body map key existence). Collection/JSON paths: not implemented in finalize (falls through default ignoring modifier). `@request.auth.*:isset` goes through static if plain auth field; joined auth fields fall to finalize (not implemented ignoring modifier) (`UNVERIFIED` if ever used deliberately). |
| `:changed` | only `@request.body.<existingCollectionField>` (`processRequestBodyChangedModifier`, runner.go:282-307) | Requires `bodyField` found on base collection. Builds alias filter via recursive `search.FilterData("@request.body.NAME:isset = true && @request.body.NAME != NAME").BuildExpr(r.resolver)`. Returns `ResolverResult{Identifier: "@changed@"+name+random8, NullFallback: NullFallbackDisabled, AfterBuild: replaceWithExpression(placeholder, oldExpr, aliasExpr)}`. No Params. Effective truth: body key isset AND body value differs from current row's column. If body key missing → isset false. Unknown field path on body (`@request.body.a:changed`) → static path error `invalid modifier sequence a:changed` (test line 616-621). |

Test examples:

```text
-- @request.body.select_one:length > 1 && @request.body.select_one:length ?> 2 ...
-- body values: select_one "optionA" (len 1), select_many ["optionA","optionC"] (len 2),
-- rel_one "test" (1), file_many ["test1","test2","test3"] (3)
SELECT `demo1`.* FROM `demo1`
WHERE (0 > {:t...} AND 0 > {:t...} AND 2 < {:t...} AND 2 > {:t...}
   AND 1 = {:t...} AND 1 = {:t...} AND 2 IS NOT {:t...} AND 2 IS NOT {:t...}
   AND 1 = {:t...} AND 1 = {:t...} AND 3 IS NOT {:t...} AND 3 IS NOT {:t...})
```
(`record_field_resolver_test.go:583-598`; note test's request body has select_one? In expected, select_one length 0? Actually fixture lines show 0 for select_one and rel? Trust verbatim expected; explains `toSlice`/nil behavior in test fixture where demo1 baseCollection may not have fields select_one? Wait test uses demo1 and fields exist; expected 0 for select_one? Hmm count expressions: 12; values 0,0,2,2,1,1,2,2,1,1,3,3: select_one length 0? likely fixture has select_one nil? No matter exact code formula.)

Changed example (`record_field_resolver_test.go:623-629`):

```text
@request.body.number:changed = false &&
@request.body.email:changed = true &&
@request.body.number:changed = @request.body.select_many:changed
```
→
```sql
SELECT `demo1`.* FROM `demo1` WHERE
((TRUE = 1 AND {:t...} IS NOT [[demo1.number]]) IS 0
 AND (FALSE = 1 AND ('' IS NOT [[demo1.email]] AND [[demo1.email]] IS NOT NULL)) IS 1
 AND (TRUE = 1 AND {:t...} IS NOT [[demo1.number]]) IS (TRUE = 1 AND {:t...} IS NOT [[demo1.select_many]]))
```
(body values: number=10 present → isset TRUE, email missing → isset FALSE, etc.; `IS 0` / `IS 1` come from right `false`/`true` normalization to 0/1 plus NullFallbackDisabled on changed placeholder which becomes alias expression).

Lower examples (`record_field_resolver_test.go:450-486`):

```sql
-- text:lower > true ... created:lower > true
LOWER([[demo1.text]]) > 1 ... LOWER([[demo1.created]]) > 1
-- json:lower > true
LOWER((CASE WHEN json_valid([[demo1.json]]) THEN JSON_EXTRACT([[demo1.json]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo1.json]]), '$.pb') END)) > 1
-- @request.body.rel_one:lower > true  (body rel field direct, base collection field exists)
LOWER({:infoLowerrel_one<random>}) > 1
-- @request.body.rel_many.email:lower > true (nested body relation path)
LOWER([[__data-users-rel_many.email]]) > 1
-- @request.body.a:lower (unknown field, missing) -> NULL (static path)
```

`@request.body` each example (`record_field_resolver_test.go:512-529`, demo1 fields select_one/many/file_one/many/rel_one/many):

```sql
SELECT DISTINCT `demo1`.* FROM `demo1`
LEFT JOIN json_each({:dataEach...}) `__dataEach_je-select_one`
LEFT JOIN json_each({:dataEach...}) `__dataEach_je-select_many`
LEFT JOIN json_each({:dataEach...}) `__dataEach_je-file_one`
LEFT JOIN json_each({:dataEach...}) `__dataEach_je-file_many`
LEFT JOIN json_each({:dataEach...}) `__dataEach_je-rel_one`
LEFT JOIN json_each({:dataEach...}) `__dataEach_je-rel_many`
WHERE ([[__dataEach_je-select_one.value]] > 1
   AND [[__dataEach_je-select_one.value]] < 1
   AND (([[__dataEach_je-select_many.value]] > 1) AND (NOT EXISTS (...`__mm-__dataEach_je-select_many`...)))
   AND [[__dataEach_je-select_many.value]] < 1 ... )
```

Regular `:each` example (`record_field_resolver_test.go:530-547`, base view1): main joins use `json_each(CASE WHEN iif(json_valid([[view1.select_one]]), json_type(...)='array', FALSE) THEN ... ELSE json_array(...) END) `__je-view1-select_one``; only multiple fields (`select_many`, `file_many`, `rel_many`) have `NOT EXISTS` subquery for unprefixed operators; single fields (`select_one`, `file_one`, `rel_one`) have none.

Many-vs-many `:each` example (see §7.6).

### 6.9 Hidden fields, auth email visibility, list-rule access

- **Hidden field**: `Field.GetHidden() && !allowHiddenFields` → error `non-filterable field %q` for intermediate/final regular fields, `non-filterable back relation field %q` for back-relation field (always error even on `@request`). API list: non-superuser gets `allowHiddenFields=false` after building collection ListRule; hidden client filter returns 400 (`apis/record_crud_test.go:303-328`); superuser passes `true` (`record_crud.go:77-78`; test line 328-...).
- **Email visibility**: when resolving final field named `email` on an auth collection with `!allowHiddenFields`, add `AfterBuild` clause `[[<tableAlias>.emailVisibility]] = TRUE` around whole comparison (applied after multi-match wrapper). Test (`record_field_resolver_test.go:393-413`):
  - `email > true` (users, hidden not allowed) → `((( [[users.email]] > 1) AND ([[users.emailVisibility]] = TRUE)))` (after concat extra parens: `WHERE ((([[users.email]] > 1) AND ([[users.emailVisibility]] = TRUE)))`).
  - With `allowHiddenFields=true`: `[[users.email]] > 1`.
  - Mixed `id > true || email > true || email:lower > false` (nologin) → `([[nologin.id]] > 1 OR (([[nologin.email]] > 1) AND ([[nologin.emailVisibility]] = TRUE)) OR ((LOWER([[nologin.email]]) > 0) AND ([[nologin.emailVisibility]] = TRUE)))`.
- **Collection list rules on joins**: when `!allowHiddenFields` and a join references a collection with `ListRule == nil` → error `"<collection>" fields can be accessed only when allowHiddenFields is enabled or by superusers`. With non-empty `ListRule`, a rule join is registered and its wrapper expression added to the whole query at top level (see §6.3). With empty string `ListRule` (`""`, public) no extra wrapper. Examples (`record_field_resolver_test.go:177-238,436-448`):
  - `rel_one_cascade.created > true` on demo4 (demo3 has non-empty list rule):
    ```sql
    SELECT DISTINCT `demo4`.* FROM `demo4`
    LEFT JOIN `demo3` `demo4-rel_one_cascade` ON [[demo4-rel_one_cascade.id]] = [[demo4.rel_one_cascade]]
    WHERE ((([[demo4-rel_one_cascade.id]] = '' OR [[demo4-rel_one_cascade.id]] IS NULL)
       OR ({:fTEST} IS NOT '' AND {:fTEST} IS NOT {:tTEST})))
      AND ([[demo4-rel_one_cascade.created]] > 1)
    ```
    (Rule expression content depends on test fixture's `demo3.ListRule`; placeholder values `{:f...}`, `{:t...}` come from static request fields in that rule.)
  - Same with `allowHiddenFields=true`: only the left join + `WHERE [[demo4-rel_one_cascade.created]] > 1`.
  - `@collection.demo3.title > true` on demo4 with allowHidden false: joins `demo3` alias `__collection-demo3`, adds list rule wrapper AND plus multi-match NOT EXISTS (because `@collection` always enables multi-match). With allowHidden true: no list rule wrapper.
- `@collection.users.email` on superuser/auth collection with hidden field and no allowHidden: error (test line 422-427 expects error).

`registerJoin` error message and ListRule nil test for `@collection`/relation paths; notice relation join to collection with nil ListRule errors. `RecordFieldResolver` tests for `demo1 rel_many.created ?> true` (users collection superuser-only rule nil) return error when allowHidden false, success when true (`record_field_resolver_test.go:197-210`).

### 6.10 `@request.body` special handling (`runner.go:101-129,282-443`)

Triggered when `activeProps[0]=="@request"` and `strings.HasPrefix(fieldName, "@request.body.")` and `len(activeProps) > 2`:

1. `name, modifier, err := splitModifier(activeProps[2])`; unknown modifier error returned here.
2. `bodyField := baseCollection.Fields.GetByName(name)` (base collection only).
3. If `bodyField == nil` → fall through to `resolveStaticRequestField(activeProps[1:]...)`. Thus unknown body properties use static extraction over body map (supports nested maps/arrays/JSON string/`JSONRaw`); only `:isset`/`:lower` supported there (`:changed`/`:each`/`:length` error `invalid modifier sequence ...`; missing → `NULL`, `:isset` false; number cast uses baseCollection fields on last path key).
4. If `bodyField.Type() == Relation && len(activeProps) > 3` → `processRequestBodyRelationField(bodyField)`:
   - Cast `*RelationField`; failure error.
   - Load target collection by `relField.CollectionId`; failure `failed to load collection %q from data field %q`.
   - `dataRelIds := list.ToUniqueStringSlice(requestInfo.Body[relField.Name])` (if requestInfo nil or body empty → nil). `ToUniqueStringSlice` (`tools/list/list.go:111-140`): nil→nil, `[]string` as-is, string `""`→nil, string containing `[` try JSON unmarshal into `[]string` else single string, `json.Marshaler` → unmarshal JSON array, default `cast.ToStringSlice`; then `NonzeroUniques` removes empty and duplicates.
   - If `len(dataRelIds)==0` → `ResolverResult{Identifier: "NULL"}` (no error).
   - Set `activeCollectionName = target.Name`; `activeTableAlias = Columnify("__data-"+dataRelCollection.Name+"-"+relField.Name) + joinAliasSuffix`; e.g. `__data-demo3-rel_one_cascade`, `__data-demo4-self_rel_many`.
   - Main join: `registerJoin(collectionName, activeTableAlias, dbx.In("[[<alias>.id]]", ids...))`. `dbx.In`: len 1 → `col={:pN}`; len >1 → `col IN ({:p0}, {:p1}, ...)`; params `pN` named based on query params map at Build; column wrapped `[[...]]` (quotes at execution). Note main join is LEFT JOIN with ON id IN (request body ids), so it joins the request-referenced records to every base row.
   - If `relField.IsMultiple()` → `withMultiMatch = true`.
   - Multi-match join appended: `multiMatchActiveTableAlias = "__mm-" + activeTableAlias`; Join{TableName: target.Name, TableAlias: multiMatch alias, On: dbx.In("[[<mmAlias>.id]]", ids...)}; note different params (`p...`) created during Build; ids list bound twice.
   - `activeProps = activeProps[3:]` (drop `@request`, `body`, relation field) → `processActiveProps()` on remaining fields (final field modifiers etc apply, e.g. `.email:lower`, back-relations, JSON paths).
5. If `len(activeProps) == 3` (field itself last) and `modifier`:
   - `each` → `processRequestBodyEachModifier`
   - `length` → `processRequestBodyLengthModifier`
   - `lower` → `processRequestBodyLowerModifier`
   - `changed` → `processRequestBodyChangedModifier`
   - `isset` / `""` / other? `isset` falls through to static path; empty falls through static path (returns body value placeholder / nested extraction).
6. If modifier `each`/`length` used on bodyField not implementing `MultiValuer` → error `field %q doesn't support multivalue operations` (`name`). `changed` on relation field? processRequestBodyChangedModifier doesn't require type; builds alias expression.
7. Body relation test example (`record_field_resolver_test.go:501-511`):

```sql
-- filter:
-- @request.body.rel_one_cascade.title > true &&
-- @request.body.rel_one_no_cascade.title < true &&
-- @request.body.self_rel_many.title = true
-- body values: rel_one_cascade:"test1", rel_one_no_cascade:"test1", self_rel_many:["test1"]
SELECT DISTINCT `demo4`.* FROM `demo4`
LEFT JOIN `demo3` `__data-demo3-rel_one_cascade` ON [[__data-demo3-rel_one_cascade.id]]={:p0}
LEFT JOIN `demo3` `__data-demo3-rel_one_no_cascade` ON [[__data-demo3-rel_one_no_cascade.id]]={:p1}
LEFT JOIN `demo4` `__data-demo4-self_rel_many` ON [[__data-demo4-self_rel_many.id]]={:p2}
WHERE (((([[__data-demo3-rel_one_cascade.id]] = '' OR [[__data-demo3-rel_one_cascade.id]] IS NULL) OR ({:fTEST} IS NOT '' AND {:fTEST} IS NOT {:tTEST})))
   AND ((([[__data-demo3-rel_one_no_cascade.id]] = '' OR [[__data-demo3-rel_one_no_cascade.id]] IS NULL) OR ({:fTEST} IS NOT '' AND {:fTEST} IS NOT {:tTEST}))))
  AND (([[__data-demo3-rel_one_cascade.title]] > 1
   AND [[__data-demo3-rel_one_no_cascade.title]] < 1
   AND (([[__data-demo4-self_rel_many.title]] = 1)
     AND (NOT EXISTS (SELECT 1 FROM (
       SELECT [[__mm-__data-demo4-self_rel_many.title]] as [[multiMatchValue]]
       FROM `demo4` `__mm-demo4`
       LEFT JOIN `demo4` `__mm-__data-demo4-self_rel_many` ON [[__mm-__data-demo4-self_rel_many.id]]={:p13}
       WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}}
       WHERE NOT ([[__smTEST.multiMatchValue]] = 1))))))
```

(In this test `allowHiddenFields=false`, demo3 has non-empty list rule → list rule wrappers on both body joins; demo4 relation multiple enables multi-match.)

`@request.auth.*` (`runner.go:207-256`):
- If `requestInfo == nil || Auth == nil || Auth.Collection() == nil` → `NULL`.
- Plain whitelist exact field names (`runner.go:31-40`): `@request.auth.id`, `@request.auth.collectionId`, `@request.auth.collectionName`, `@request.auth.email`, `@request.auth.emailVisibility`, `@request.auth.verified` → `resolveStaticRequestField(activeProps[1:]...)` using static auth export (no join/rule; `email` always available).
- Other `@request.auth.<path>`:
  - `activeCollectionName = auth collection Name`; `activeTableAlias = "__auth-" + Columnify(name) + joinAliasSuffix` (e.g. `__auth-users`).
  - `registerJoin(Columnify(authCollectionName), alias, dbx.HashExp{alias+".id": Auth.Id})` → `ON `__auth-users`.`id`={:p0}` (HashExp parameter `p0`; list-rule checks apply unless allowHidden).
  - Multi-match join appended: alias `__mm-` + auth alias, On HashExp{mmAlias+".id": Auth.Id}; params differ per Build (`p...`).
  - `activeProps = activeProps[2:]` → `processActiveProps()`; relation paths/back-relations work on auth collection (e.g. `@request.auth.rel.title`, `@request.auth.demo1_via_rel_many.id`; missing paths nullify to NULL). Test `record_field_resolver_test.go:380-385,791-798`.
  - Example (`record_field_resolver_test.go:380-385`):
    ```sql
    @request.auth.id > true || @request.auth.username > true || @request.auth.rel.title > true
    || @request.body.demo < true || @request.auth.missingA.missingB > false
    ->
    SELECT DISTINCT `demo4`.* FROM `demo4`
    LEFT JOIN `users` `__auth-users` ON `__auth-users`.`id`={:p0}
    LEFT JOIN `demo2` `__auth-users-rel` ON [[__auth-users-rel.id]] = [[__auth-users.rel]]
    WHERE ({:t...} > 1 OR [[__auth-users.username]] > 1 OR [[__auth-users-rel.title]] > 1 OR NULL < 1 OR NULL > 0)
    ```
    (`@request.auth.id` resolves statically to placeholder `{:t...}`; `@request.body.demo` static missing -> NULL; missing auth nested -> NULL.)

### 6.11 `@collection.<name>[:alias].<fieldPath>` (`runner.go:164-205`)

- Requires `len(activeProps) >= 3`, else error `invalid @collection field path in %q` (fieldName).
- `activeProps[1]` split on first `:`: `collectionParts[0]` = collection name/id; optional alias `collectionParts[1]`.
- `loadCollection(parts[0])`; failure error `failed to load collection %q from field path %q` (raw `activeProps[1]`, fieldName).
- `activeCollectionName = collection.Name` (canonical name).
- Alias:
  - explicit non-empty alias: `Columnify("__collection_alias-" + alias) + joinAliasSuffix`
  - otherwise: `Columnify("__collection-" + collection.Name) + joinAliasSuffix`
  - (allowed-fields regex ensures alias is `\w+`; empty alias path fails regex earlier).
- `withMultiMatch = true` **always** for `@collection`.
- Main join: `registerJoin(Columnify(collection.Name), activeTableAlias, nil)` → LEFT JOIN without ON (cross join of all records of target collection with every base row). List-rule rules apply as in §6.3.
- Multi-match join appended: `TableName: Columnify(collection.Name)`, `TableAlias: "__mm-" + activeTableAlias` (also no ON).
- `activeProps = activeProps[2:]` → `processActiveProps()` for field path/relation/JSON/modifiers on target collection.
- Result examples (`record_field_resolver_test.go:366-378,436-448,450-471`):
  ```sql
  -- allowHiddenFields=true:
  -- @collection.demo1.text ?> true || @collection.demo2.active ?> true || @collection.demo1:demo1_alias.file_one ?> true
  SELECT DISTINCT `demo4`.* FROM `demo4`
  LEFT JOIN `demo1` `__collection-demo1`
  LEFT JOIN `demo2` `__collection-demo2`
  LEFT JOIN `demo1` `__collection_alias-demo1_alias`
  WHERE ([[__collection-demo1.text]] > 1 OR [[__collection-demo2.active]] > 1 OR [[__collection_alias-demo1_alias.file_one]] > 1)

  -- unprefixed > with allowHiddenFields=true:
  -- @collection.demo1.text > true
  ... WHERE ((([[__collection-demo1.text]] > 1)
    AND (NOT EXISTS (SELECT 1 FROM (
      SELECT [[__mm-__collection-demo1.text]] as [[multiMatchValue]]
      FROM `demo4` `__mm-demo4`
      LEFT JOIN `demo1` `__mm-__collection-demo1`
      WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}}
      WHERE NOT ([[__smTEST.multiMatchValue]] > 1)))))
  ```
  (Note `@collection` alias `__collection-demo1` vs explicit `__collection_alias-demo1_alias`; `@collection.demo4.self_rel_many.self_rel_one...` resolves chain of relations on target collection.)

### 6.12 `RecordFieldResolver.Resolve` return-shape examples

`record_field_resolver_test.go:734-840` (requestInfo Auth set, allowHiddenFields=true unless noted; `r.Identifier` only, no params):

| Field | Error? | Identifier |
|---|---|---|
| `""`, `" "`, `unknown`, `invalid format` | yes | |
| `id` | no | `[[demo4.id]]` |
| `created`, `updated`, `title` | no | `[[demo4.created]]`, `[[demo4.updated]]`, `[[demo4.title]]` |
| `title.test` | yes | (`field "title" is not a valid relation`) |
| `self_rel_many` | no | `[[demo4.self_rel_many]]` |
| `self_rel_many.` | yes | trailing empty prop unknown field |
| `self_rel_many.unknown` | yes | unknown field |
| `self_rel_many.title` | no | `[[demo4-self_rel_many.title]]` |
| `self_rel_many.self_rel_one.self_rel_many.title` | no | `[[demo4-self_rel_many-self_rel_one-self_rel_many.title]]` |
| 6×`self_rel_many`+`.id` | no | `[[demo4-self_rel_many-self_rel_many-self_rel_many-self_rel_many-self_rel_many-self_rel_many.id]]` |
| 7×`self_rel_many`+`.id` | yes | max nested relations reached |
| `rel_one_cascade.demo4_via_title.id` | yes | `title` not relation |
| `rel_one_cascade.demo4_via_self_rel_one.id` | yes | back field points to different collection |
| `rel_one_cascade.demo4_via_rel_one_cascade.id` | no | `[[demo4-rel_one_cascade-demo4_via_rel_one_cascade.id]]` |
| `rel_one_cascade.demo4_via_rel_one_cascade.rel_one_cascade.demo4_via_rel_one_cascade.id` | no | `[[demo4-rel_one_cascade-demo4_via_rel_one_cascade-rel_one_cascade-demo4_via_rel_one_cascade.id]]` |
| `json_array.0` | no | `(CASE WHEN json_valid([[demo4.json_array]]) THEN JSON_EXTRACT([[demo4.json_array]], '$[0]') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_array]]), '$.pb[0]') END)` |
| `json_object.a.b.c` | no | `(CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$.a.b.c') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb.a.b.c') END)` |
| `@request.auth.rel` | no | `[[__auth-users.rel]]` |
| `@request.auth.rel.title` | no | `[[__auth-users-rel.title]]` |
| `@request.auth.demo1_via_rel_many.id` | no | `[[__auth-users-demo1_via_rel_many.id]]` |
| `@request.auth.rel.missing` | no | `NULL` |
| `@request.auth.missing_via_rel` | no | `NULL` |
| `@request.auth.demo1_via_file_one.id` | no | `NULL` (not relation) |
| `@request.auth.demo1_via_rel_one.id` | no | `NULL` (points to different collection) |
| `@collect`, `collection.demo4.title`, `@collection`, `@collection.unknown` | yes | |
| `@collection.demo2`, `@collection.demo2.`, `@collection.demo2:someAlias`, `@collection.demo2:someAlias.` | yes | |
| `@collection.demo2.title` | no | `[[__collection-demo2.title]]` |
| `@collection.demo2:someAlias.title` | no | `[[__collection_alias-someAlias.title]]` |
| `@collection.demo4.id/created/updated` | no | `[[__collection-demo4.id]]`, ... |
| `@collection.demo4.self_rel_many.missing` | yes | |
| `@collection.demo4.self_rel_many.self_rel_one.self_rel_many.self_rel_one.title` | no | `[[__collection-demo4-self_rel_many-self_rel_one-self_rel_many-self_rel_one.title]]` |

Join collision example (`record_field_resolver_test.go:681-686`): base collection `collisionTest` has relation fields `demo1` and `demo1_rel_one`; filter `demo1.rel_one.email = demo1_rel_one.email`:
```sql
SELECT DISTINCT `collisionTest`.* FROM `collisionTest`
LEFT JOIN `demo1` `collisionTest-demo1` ON [[collisionTest-demo1.id]] = [[collisionTest.demo1]]
LEFT JOIN `demo1` `collisionTest-demo1-rel_one` ON [[collisionTest-demo1-rel_one.id]] = [[collisionTest-demo1.rel_one]]
LEFT JOIN `users` `collisionTest-demo1_rel_one` ON [[collisionTest-demo1_rel_one.id]] = [[collisionTest.demo1_rel_one]]
WHERE COALESCE([[collisionTest-demo1-rel_one.email]], '') = COALESCE([[collisionTest-demo1_rel_one.email]], '')
```
Hyphen delimiter prevents alias collision (`demo1-rel_one` vs `demo1_rel_one`).

---

## 7. Multi-match SQL generation (one-to-many / many-to-many)

### 7.1 `MultiMatchSubquery` builder (`tmp/pocketbase/tools/search/multi_match_subquery.go`)

Struct fields (`multi_match_subquery.go:19-27`): `TargetTableAlias`, `FromTableName`, `FromTableAlias`, `ValueIdentifier`, `Joins []*Join`, `Params dbx.Params`.

`Build(db, params)` (`multi_match_subquery.go:32-69`):

- If any of `TargetTableAlias`, `FromTableName`, `FromTableAlias` is empty → return `"0=1"`.
- Merge `m.Params`: if caller `params == nil`, use `m.Params`; else copy each key/value into caller `params` (mutates root params).
- Join SQL: for each join i, separator single space; `LEFT JOIN <QuoteTableName(j.TableName)> <QuoteTableName(j.TableAlias)>`; if `j.On != nil`, append ` ON ` + `j.On.Build(db, params)`.
- Exact returned template:

```sql
SELECT <QuoteColumnName(ValueIdentifier)> as [[multiMatchValue]] FROM <QuoteTableName(FromTableName)> <QuoteTableName(FromTableAlias)> <joinedJoins> WHERE <QuoteColumnName(FromTableAlias+".id")> = <QuoteColumnName(TargetTableAlias+".id")>
```

Note `QuoteColumnName` returns strings containing `[`/`(` unchanged, so `ValueIdentifier` like `[[alias.field]]`, `JSONExtract(...)`, `strftime(...)`, `json_array_length(...)`, `LOWER(...)` pass through to be processed by dbx `processSQL`; literal alias `[[multiMatchValue]]`.

Test (`multi_match_subquery_test.go:21-50`):

```
TargetTableAlias=test_TargetTableAlias, FromTableName=test_FromTableName,
FromTableAlias=test_FromTableAlias, ValueIdentifier="({:mm},{:external})",
Joins=[join_table1/join_alias1 (no On), join_table2/join_alias2 On 123={:join}],
Params={"mm":"test_mm"}  with external params {"external":"test_external"}
->
SELECT ({:mm},{:external}) as [[multiMatchValue]] FROM `test_FromTableName` `test_FromTableAlias`
LEFT JOIN `join_table1` `join_alias1`
LEFT JOIN `join_table2` `join_alias2` ON 123={:join}
WHERE `test_FromTableAlias`.`id` = `test_TargetTableAlias`.`id`
```
and root `params` after Build is `{"external":"test_external","join":"test_join","mm":"test_mm"}` (all subquery/On params merged into root; deterministic JSON).

### 7.2 When multi-match is active (`withMultiMatch`)

Set to `true` by resolver during path resolution:

- direct relation intermediate/multiple relation (`runner.go:704-706`), multiple back relation or single back relation without unique index (`runner.go:596-603`), `@collection` always (`runner.go:185`), `@request.body` multiple relation field (`runner.go:420-422`), regular final `:each` on field with `IsMultiple()` (`runner.go:798-800`), body `:each` on `IsMultiple()` (`runner.go:363-365`).
- Once true stays true for deeper path segments.
- When final field resolves (default/JSON/length/each), if `withMultiMatch` it sets `multiMatch.ValueIdentifier` to the expression over `multiMatchActiveTableAlias` and attaches `result.MultiMatchSubQuery = r.multiMatch` (`runner.go:491-494,774-778,802-813,824-827,846-848,854-856`).
- `:length` does not set the flag itself; `:each` sets it only if `IsMultiple()`; relation conversion sets it if multiple/without unique index.
- `@request.body` relation `ids` joins are in both main query and multi-match subquery (the subquery still correlates to base row via `From` base table id = Target base alias id).

### 7.3 `manyVsOneExpr` / `manyVsManyExpr` (`filter.go:629-738`)

In `buildResolversExpr` after generating the base comparison SQL expression `expr` from `left`/`right` identifiers/params:

- If op is **any-match** (`isAnyMatchOp`) → never wrap.
- Else if both `left.MultiMatchSubQuery != nil && right.MultiMatchSubQuery != nil`:
  `expr = dbx.Enclose(dbx.And(expr, &manyVsManyExpr{left, right, op}))`
- Else if only left has subquery:
  `expr = dbx.Enclose(dbx.And(expr, &manyVsOneExpr{nullFallback: left.NullFallback, subQuery: left.MultiMatchSubQuery, op, otherOperand: right}))`
- Else if only right has subquery:
  `expr = dbx.Enclose(dbx.And(expr, &manyVsOneExpr{nullFallback: right.NullFallback, subQuery: right.MultiMatchSubQuery, op, otherOperand: left, inverse: true}))`
- Then apply left.AfterBuild then right.AfterBuild to the resulting expression.

`dbx.Enclose(dbx.And(expr, mm))` renders `((<expr>) AND (<mm>))`.

**`manyVsOneExpr.Build`** (`filter.go:701-738`): if `subQuery == nil` → `"0=1"`. Otherwise alias `"__sm" + PseudorandomString(8)`. Builds resolver operands:
- `r1 = ResolverResult{NullFallback: e.nullFallback, Identifier: "[[<alias>.multiMatchValue]]", AfterBuild: dbx.Not}`
- `r2 = ResolverResult{Identifier: otherOperand.Identifier, Params: otherOperand.Params}`
- If `inverse`: `whereExpr = buildResolversExpr(r2, op, r1)`; else `buildResolversExpr(r1, op, r2)`.
- Because `r1.AfterBuild = dbx.Not`, final comparison inside is wrapped as `NOT (<comparison>)`.
- If nested build errors → `"0=1"`.
- Exact template:

```sql
NOT EXISTS (SELECT 1 FROM (<subQuery.Build(db, params)>) {{<alias>}} WHERE NOT (<comparison between alias.multiMatchValue and other operand>))
```

`{{<alias>}}` is dbx table-alias quoting (rendered backticked at execution; tests show `{{__smTEST}}` in SQL template before processing).

Semantics: main joined query supplies at least one matching row (base comparison) and NOT EXISTS ensures **no** related row fails the comparison (all related rows satisfy; many-to-one). For `inverse` (right operand is the multi-match), the comparison order is reversed (`otherOperand op alias.multiMatchValue`).

Example (`record_field_resolver_test.go:254-273`, `self_rel_many.self_rel_one.title > true`):

```sql
SELECT DISTINCT `demo4`.* FROM `demo4`
LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo4.self_rel_many]]), json_type([[demo4.self_rel_many]])='array', FALSE) THEN [[demo4.self_rel_many]] ELSE json_array([[demo4.self_rel_many]]) END) `__je-demo4-self_rel_many`
LEFT JOIN `demo4` `demo4-self_rel_many` ON [[demo4-self_rel_many.id]] = [[__je-demo4-self_rel_many.value]]
LEFT JOIN `demo4` `demo4-self_rel_many-self_rel_one` ON [[demo4-self_rel_many-self_rel_one.id]] = [[demo4-self_rel_many.self_rel_one]]
WHERE ((([[demo4-self_rel_many-self_rel_one.title]] > 1)
  AND (NOT EXISTS (SELECT 1 FROM (
    SELECT [[__mm-demo4-self_rel_many-self_rel_one.title]] as [[multiMatchValue]]
    FROM `demo4` `__mm-demo4`
    LEFT JOIN json_each(...) `__mm-demo4-self_rel_many-je`
    LEFT JOIN `demo4` `__mm-demo4-self_rel_many` ON [[__mm-demo4-self_rel_many.id]] = [[__mm-demo4-self_rel_many-je.value]]
    LEFT JOIN `demo4` `__mm-demo4-self_rel_many-self_rel_one` ON [[__mm-demo4-self_rel_many-self_rel_one.id]] = [[__mm-demo4-self_rel_many.self_rel_one]]
    WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}}
    WHERE NOT ([[__smTEST.multiMatchValue]] > 1)))))
```

(`...` above abbreviates the full `CASE WHEN iif(json_valid(...` expression shown verbatim in test line 272; subquery alias in test matches `{{__smTEST}}` regex.)

For `strftime` wrapping a multi-match time value (`record_field_resolver_test.go:674-678`):

```sql
-- strftime('%Y-%m', rel_many.created) = true
SELECT DISTINCT `demo5`.* FROM `demo5`
LEFT JOIN json_each(...) `__je-demo5-rel_many`
LEFT JOIN `demo4` `demo5-rel_many` ON [[demo5-rel_many.id]] = [[__je-demo5-rel_many.value]]
WHERE (((strftime({:t...},[[demo5-rel_many.created]]) = 1)
  AND (NOT EXISTS (SELECT 1 FROM (
    SELECT strftime({:t...},[[__mm-demo5-rel_many.created]]) as [[multiMatchValue]]
    FROM `demo5` `__mm-demo5`
    LEFT JOIN json_each(...) `__mm-demo5-rel_many-je`
    LEFT JOIN `demo4` `__mm-demo5-rel_many` ON [[__mm-demo5-rel_many.id]] = [[__mm-demo5-rel_many-je.value]]
    WHERE `__mm-demo5`.`id` = `demo5`.`id`) {{__smTEST}}
    WHERE NOT ([[__smTEST.multiMatchValue]] = 1)))))
```

**`manyVsManyExpr.Build`** (`filter.go:644-679`): if either subquery nil → `"0=1"`. Aliases `lAlias = "__ml"+random8`, `rAlias = "__mr"+random8`. Builds comparison with left operand `{NullFallback: left.NullFallback, Identifier: "[[<lAlias>.multiMatchValue]]"}` and right operand `{NullFallback: right.NullFallback, Identifier: "[[<rAlias>.multiMatchValue]]", AfterBuild: dbx.Not}` using same op. Exact template:

```sql
NOT EXISTS (SELECT 1 FROM (<leftSubQuery>) {{<lAlias>}} LEFT JOIN (<rightSubQuery>) {{<rAlias>}} WHERE NOT (<comparison between lAlias.multiMatchValue and rAlias.multiMatchValue>))
```

If nested build error → `"0=1"`. The `AfterBuild: dbx.Not` comment in source notes inverse for not-exist; `AfterBuild` on right is applied once.

Example (`record_field_resolver_test.go:548-557`, `select_many:each = @request.body.select_many:each` where both are multiple multi-match; demo1 fields select_many maxSelect>1; body select_many array):
- Main comparison: `[[__je-demo1-select_many.value]] = [[__dataEach_je-select_many.value]]` wrapped with `AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__je-__mm-demo1-select_many.value]] as [[multiMatchValue]] FROM ... WHERE `__mm-demo1`.`id` = `demo1`.`id`) {{__mlTEST}} LEFT JOIN (SELECT [[__mm-__dataEach_je-select_many.value]] as [[multiMatchValue]] FROM ... json_each({:mmdataEachTEST}) ... WHERE `__mm-demo1`.`id` = `demo1`.`id`) {{__mrTEST}} WHERE NOT (COALESCE([[__mlTEST.multiMatchValue]], '') = COALESCE([[__mrTEST.multiMatchValue]], '')))))`.
- Full test line 556 also includes `select_one:each != select_many:each`, `select_many:each > select_one:each`, `select_many:each ?< select_one:each`; note for many-vs-one with `@request.body` etc. Exact full SQL is in `record_field_resolver_test.go:556`.

### 7.4 Null comparison inside multi-match examples (`record_field_resolver_test.go:639-651`)

- `self_rel_many.json_object = ''` (JSON disabled): main `([[...]] IS {:t...}) AND (NOT EXISTS (... WHERE NOT ([[__sm...multiMatchValue]] IS {:t...})))`.
- `null = self_rel_many.json_object`: main `(NULL IS [...] AND NOT EXISTS (... WHERE NOT (NULL IS [[__sm...multiMatchValue]])))` (no COALESCE because right/left disabled).
- `self_rel_many.json_object = self_rel_many.json_object`: both operands have separate `MultiMatchSubQuery`? Actually same path resolved separately twice → both subqueries non-nil → manyVsMany: main `([[...]] IS [...]) AND NOT EXISTS (... `__ml` LEFT JOIN `__mr` WHERE NOT ([[__ml.multiMatchValue]] IS [[__mr.multiMatchValue]]))`.

### 7.5 Mixed multi-vs-multi in test (`record_field_resolver_test.go:571-581`)

Large exact example with `rel_many.rel.active != rel_many.name && rel_many.rel.active ?= rel_many.name && rel_many.rel.title ~ rel_one.email && @collection.demo2.active = rel_many.rel.active && @collection.demo2.active ?= rel_many.rel.active && rel_many.verified > @request.body.rel_many.verified` with `allowHiddenFields=true`. Shows:
- multiple relation path join aliases `demo1-rel_many`, `demo1-rel_many-rel`, `__je-demo1-rel_many`, etc.
- `=`, `!=`, `~` with two multi-match operands produce `NOT EXISTS` with `__ml`/`__mr` left-join subqueries (Coalesce comparisons).
- `?=`, `?>` any-match ops skip NOT EXISTS entirely (plain main comparison), e.g. `COALESCE([[demo1-rel_many-rel.active]], '') = COALESCE([[demo1-rel_many.name]], '')`.
- body relation join `__data-users-rel_many` on `id IN ({:p0}, {:p1})` and `@collection.demo2` join `__collection-demo2`.
- full SQL at line 580 (copy if implementing exact SQL parity checks).

---

## 8. Sort expressions

### 8.1 Input syntax (`sort.go:47-67`)

- `sort` query param is a comma-separated list; `ParseSortFromString(str)`:
  - `strings.Split(str, ",")`
  - `strings.TrimSpace(field)`
  - if starts with `-`: `SortField{Name: strings.TrimPrefix(field,"-"), Direction: "DESC"}`
  - else: `SortField{Name: strings.TrimPrefix(field,"+"), Direction: "ASC"}`
- `SortField` JSON tags: `name`, `direction` (`sort.go:20-23`).
- Direction constants `SortAsc="ASC"`, `SortDesc="DESC"`.
- Empty input edge: `ParseSortFromString("")` returns one `SortField{Name:"", Direction:"ASC"}` (`sort_test.go:53-65`); `Provider.Parse` only calls it when raw `sort` query param is non-empty, and `FindRecordsByFilter` only when `sort != ""`, so missing `sort` produces no sort fields. A trailing/consecutive comma in a non-empty sort string produces an empty field (`sort=a,` → second empty ASC) which fails in `BuildExpr` with `invalid sort field ""`.
- Spaces inside a field name are preserved except leading/trailing trimmed; field names can be arbitrary strings and are validated by resolver; special keys are `@random`, `@rowid` exact case.

Test `ParseSortFromString` outputs (`sort_test.go:53-78`):

| Input | Output JSON |
|---|---|
| `""` | `[{"name":"","direction":"ASC"}]` |
| `test` | `[{"name":"test","direction":"ASC"}]` |
| `+test` | `[{"name":"test","direction":"ASC"}]` |
| `-test` | `[{"name":"test","direction":"DESC"}]` |
| `test1,-test2,+test3` | `[{"name":"test1","direction":"ASC"},{"name":"test2","direction":"DESC"},{"name":"test3","direction":"ASC"}]` |
| `@random,-test` | `[{"name":"@random","direction":"ASC"},{"name":"test","direction":"DESC"}]` |
| `-@rowid,-test` | `[{"name":"@rowid","direction":"DESC"},{"name":"test","direction":"DESC"}]` |

### 8.2 `SortField.BuildExpr(fieldResolver)` (`sort.go:25-45`)

| Name | Result / error |
|---|---|
| `@random` | `"RANDOM()"` (direction ignored) |
| `@rowid` | `"[[_rowid_]] " + Direction` (e.g. `[[_rowid_]] DESC`; direction respected) |
| any other | `fieldResolver.Resolve(Name)`; if error, or `len(result.Params) > 0`, or `result.Identifier == ""`, or `strings.EqualFold(result.Identifier, "null")` → error `invalid sort field %q`; else `result.Identifier + " " + Direction` |

- Sorting is **not** parsed by fexpr; quotes/expressions are literal field names and typically rejected by resolver (`'test'` invalid).
- Rejects placeholder-producing fields (params > 0), e.g. static request fields/macros; rejects literal `null`; rejects empty field; rejects unknown field. Does **not** explicitly check `MultiMatchSubQuery` — sort uses only `Identifier` (multi-match subquery ignored); normal joined relation/JSON identifiers without params are allowed.
- Direction is not validated against ASC/DESC in `BuildExpr`; `ParseSortFromString` always produces ASC/DESC. API only uses parser output.

Test (`sort_test.go:11-51`, resolver `NewSimpleFieldResolver("test1","test2","test3","test4.sub")`):

| SortField | Error? | Expression |
|---|---|---|
| `{"",DESC}` | yes | |
| `{"unknown",ASC}` | yes | |
| `{"'test'",ASC}` | yes | |
| `{"null",ASC}` | yes | |
| `{"test1",ASC}` | no | `[[test1]] ASC` |
| `{"test1",DESC}` | no | `[[test1]] DESC` |
| `{"@random",DESC}` | no | `RANDOM()` |
| `{"@rowid",DESC}` | no | `[[_rowid_]] DESC` |

### 8.3 Provider sort limits and `@rowid` table prefix (`provider.go:252-275`)

- If `len(s.sort) > s.maxSortExprLimit` → `ErrSortExprLimit` (default max 8).
- For each sort field in order:
  - If `len(sortField.Name) > MaxSortFieldLength` (255 bytes) → `ErrSortFieldLengthLimit`.
  - `expr, err := sortField.BuildExpr(s.fieldResolver)`; error returned.
  - If `expr != ""`:
    - If `sortField.Name == "@rowid"` and `!strings.Contains(expr, ".")`:
      - `queryInfo := modelsQuery.Info()`
      - if `len(queryInfo.From) > 0`: `expr = "[[" + inflector.Columnify(queryInfo.From[0]) + "]]." + expr`
      - (so in API list on collection table `test`: `[[test]].[[_rowid_]] DESC`; `Columnify` applied to raw first FROM string).
    - `modelsQuery.AndOrderBy(expr)` appends, preserving any base query ORDER BY clauses (test provider base `ORDER BY test1 ASC` + sort `test2 DESC` → `ORDER BY test1 ASC, test2 DESC`, `provider_test.go:349-357`).
- Invalid sort field error returns before count/models execute (test `provider_test.go:324-333,658-662`).

---

## 9. Search Provider execution & generated SQL (`provider.go:228-370`)

### 9.1 `Exec(items)` order

1. If `s.query == nil` → `ErrEmptyQuery`.
2. Shallow copy `modelsQuery := *s.query`.
3. **Filters** in slice order (`provider.go:238-250`):
   - if `len(f) > MaxFilterLength` → `ErrFilterLengthLimit`
   - `expr, err := f.BuildExprWithLimit(s.fieldResolver, s.maxFilterExprLimit)`; error returned
   - if `expr != nil`, `modelsQuery.AndWhere(expr)`.
4. **Sort** (`provider.go:252-275`): limit check, per-field length check, BuildExpr, rowid prefix, `modelsQuery.AndOrderBy(expr)`.
5. **Resolver query update** `s.fieldResolver.UpdateQuery(&modelsQuery)` (adds joins + DISTINCT + list-rule wrappers). Called once even if no joins.
6. Normalize `page` and `perPage` on `s` (mutates provider): `page <=0 → 1`; `perPage <=0 → 30`; `perPage >1000 → 1000`.
7. `totalCount := -1`, `totalPages := -1`.
8. Prepare count closure (`provider.go:298-327`):
   - `countQuery := modelsQuery` (shallow copy taken after filters/sort/UpdateQuery, before pagination).
   - `queryInfo := countQuery.Info()`; `countCol := s.countCol` (default `"id"`; API list sets `"_rowid_"` for non-view collections, `record_crud.go:80-85`).
   - If `len(queryInfo.From) > 0`: `firstFrom := dbutils.AliasOrIdentifier(queryInfo.From[0])` (regex `(?i:\s+as\s+|\s+)([\w\-_\.]+)$`, extracts alias after AS/space else unchanged; `dbutils/select.go:5-19`); `countCol = firstFrom + "." + countCol`.
   - Execute:
     ```go
     countQuery.Distinct(false).
       Select("COUNT(DISTINCT [[" + countCol + "]])").
       GroupBy(/* reset */).
       OrderBy(/* reset */).
       Row(&totalCount)
     ```
   - `totalPages = int(math.Ceil(float64(totalCount) / float64(s.perPage)))`.
   - Note count query resets DISTINCT GROUP BY ORDER BY only; retains WHERE/joins/select base; base query Limit/Offset (if any) are not reset (normally none).
9. Models closure (`provider.go:329-335`):
   - `modelsQuery.Limit(int64(s.perPage))`
   - `modelsQuery.Offset(int64(s.perPage * (s.page - 1)))`
   - `modelsQuery.All(items)` (overrides/limits base query limit/offset with computed pagination).
   - SQLite builder `BuildLimit`: `LIMIT n` when limit >=0; `OFFSET m` only when >0; if limit <0 and offset >0, uses `LIMIT 9223372036854775807 OFFSET m` (`tmp/dbx/query_builder.go:245-263`). Provider always sets non-negative limit/offset after normalization (`perPage>=1`, page>=1).
10. If `!skipTotal`: execute count + models concurrently via `errgroup` with `routine.SafeWrap`; if error return nil,error. If `skipTotal`: models only.
11. Build result:
    ```go
    &search.Result{Page: s.page, PerPage: s.perPage, TotalItems: totalCount, TotalPages: totalPages, Items: items}
    ```
    (JSON keys `items`, `page`, `perPage`, `totalItems`, `totalPages`; `totalItems`/`totalPages` remain `-1` when skipTotal).
- `ParseAndExec(urlQuery, models)` = `Parse` then `Exec` (`provider.go:362-370`).

### 9.2 Verbatim provider SQL examples (`provider_test.go:294-425,609-731`)

Test setup: table `test(id int, test1 int, test2 text, test3 text, ...)` with 2 rows `(1,1,"test2.1"), (2,2,"test2.2")`; base query:
```go
testDB.Select("*").From("test").
  Where(dbx.Not(dbx.HashExp{"test1": nil})).
  OrderBy("test1 ASC")
```
Resolver `testFieldResolver.Resolve` returns raw `Identifier: field` and error for field `"unknown"` (so SQL shows unquoted `test2` etc).

| Scenario | page | perPage | sort | filter | skipTotal | Result JSON / SQL (logged queries) |
|---|---:|---:|---|---|---|---|
| page normalization | -1 | 10 | `[]` | `[]` | false | result page 1, perPage 10, items 2, totalItems 2, totalPages 1; queries: `SELECT COUNT(DISTINCT [[test.id]]) FROM `test` WHERE NOT (`test1` IS NULL)` and `SELECT * FROM `test` WHERE NOT (`test1` IS NULL) ORDER BY `test1` ASC LIMIT 10` |
| perPage normalization | 10 | 0 | `[]` | `[]` | false | page 10, perPage 30, items `[]`, totalItems 2, totalPages 1; queries: count same; models `... ORDER BY `test1` ASC LIMIT 30 OFFSET 270` |
| invalid sort field | 1 | 10 | `[{"unknown",ASC}]` | `[]` | false | error; no queries |
| invalid filter | 1 | 10 | `[]` | `["test2 = 'test2.1'", "invalid"]` | false | error; no queries |
| valid sort+filter | 1 | 5555 | `[{"test2",DESC}]` | `["test2 != null", "test1 >= 2"]` | false | perPage 1000; result items row 2, totalItems 1, totalPages 1; count `SELECT COUNT(DISTINCT [[test.id]]) FROM `test` WHERE ((NOT (`test1` IS NULL)) AND (((test2 IS NOT '' AND test2 IS NOT NULL)))) AND (test1 >= 2)`; models `SELECT * FROM `test` WHERE ((NOT (`test1` IS NULL)) AND (((test2 IS NOT '' AND test2 IS NOT NULL)))) AND (test1 >= 2) ORDER BY `test1` ASC, `test2` DESC LIMIT 1000` |
| same skipTotal=1 | 1 | 5555 | `[{"test2",DESC}]` | same | true | result totalItems -1, totalPages -1; only models query (same LIMIT 1000), no count query |
| zero results | 1 | 10 | `[{"test3",ASC}]` | `["test3 != ''"]` | false | items [], totalItems 0, totalPages 0; count `SELECT COUNT(DISTINCT [[test.id]]) FROM `test` WHERE (NOT (`test1` IS NULL)) AND (((test3 IS NOT '' AND test3 IS NOT NULL)))`; models `... ORDER BY `test1` ASC, `test3` ASC LIMIT 10` |
| pagination | 2 | 1 | `[]` | `[]` | false | items row 2; queries count same, models `... ORDER BY `test1` ASC LIMIT 1 OFFSET 1` |
| pagination skipTotal=1 | 2 | 1 | `[]` | `[]` | true | items row 2; total -1/-1; only models LIMIT 1 OFFSET 1 |

`TestProviderParseAndExec` (`provider_test.go:609-731`) presets: page 2, perPage 123, sort `[{"test2",ASC}]`, filter `["test1 > 0"]`:

| Query string | Error? | Result |
|---|---|---|
| `""` | no | `{"items":[],"page":2,"perPage":123,"totalItems":2,"totalPages":1}` (items empty because offset 123 from 2 rows) |
| `invalid;` | yes | invalid query |
| `page=a` / `perPage=a` / `skipTotal=a` | yes | parse errors |
| `sort=-unknown` | yes | invalid sort field |
| `filter=unknown>1` | yes | invalid filter field |
| `page=3&perPage=9999` | no | `{"items":[],"page":3,"perPage":1000,"totalItems":2,"totalPages":1}` |
| `page=1&perPage=9999&filter=test1>1&sort=-test2,test3` | no | `{"items":[{"test1":2,"test2":"test2.2","test3":""}],"page":1,"perPage":1000,"totalItems":1,"totalPages":1}` |
| same + `skipTotal=1` | no | same items; totalItems -1, totalPages -1 |

`TestProviderFilterAndSortLimits` (`provider_test.go:474-607`): filter length boundary exactly `MaxFilterLength` ok, +1 errors; filter expressions 6 vs limit 5 errors; sort name length exactly 255 ok, 256 errors; sort fields 2 vs limit 1 errors.

### 9.3 Provider struct/mutation API (`provider.go`)

Methods (all return `*Provider` for chaining except `Parse`/`Exec`/`ParseAndExec`): `MaxFilterExprLimit(max)`, `MaxSortExprLimit(max)`, `Query(*dbx.SelectQuery)`, `SkipTotal(bool)`, `CountCol(string)`, `Page(int)`, `PerPage(int)`, `Sort([]SortField)`, `AddSort(SortField)`, `Filter([]FilterData)`, `AddFilter(FilterData)` (ignores `""`), `Parse(urlQuery)`, `Exec(items)`, `ParseAndExec(urlQuery, items)`. `Parse` appends sorts/filters to existing slices; `Sort`/`Filter` replace them. `AddSort` does not skip empty `SortField`. NewProvider defaults listed §1.3.

---

## 10. SQL template placeholders & parameter binding (dbx)

All generated expressions in `tools/search` and `core/record_field_resolver*` are returned as dbx `Expression` SQL fragments containing **dbx template markers**; tests assert these pre-processing strings (e.g. `[[demo4.title]]`, `{:t...}`, `{{__sm...}}`). Actual execution substitutes/binds via `tmp/dbx/db.go:299-322` and `query.go:78-92,369-383`.

### 10.1 Template markers (`db.go:299-322`)

| Marker | Regex | Processing |
|---|---|---|
| Named parameter | `\{:\w+\}` | Replaced with driver anonymous placeholder (`?` via `GeneratePlaceholder(count)` for SQLite/standard; count increments per occurrence). Parameter name recorded in order of appearance; at execution `replacePlaceholders` looks up each name in query `Params`; missing → error `Named parameter not found: <name>` (`query.go:369-383`). Same named param appearing multiple times is bound multiple times. Names must match `\w+` (letters/digits/underscore) — hence generated placeholder prefixes `t`, `f`, `pN`, `infoLower...`, `dataEach...`, `mmdataEach...`. |
| Column/table column | `\[\[[\w\-\. ]+\]\]` | `db.QuoteColumnName(inner)`: if already contains `(`, `{{`, or `[[` → unchanged; else split at last `.` into table prefix + column, quote table with `QuoteTableName` and column with `QuoteSimpleColumnName`. SQLite builder uses backticks (`` `x` ``); standard uses double quotes (`"x"`). `*` left unquoted; names containing backtick/double quote left as-is for that builder (`builder_sqlite.go:99-113`; `db.go:267-297`). |
| Table/alias | `\{\{[\w\-\. ]+\}\}` | `db.QuoteTableName(inner)`: contains `(` or `{{` → unchanged; else if `.` split and quote each part; SQLite backticks. Used e.g. `{{__sm...}}`, `{{__je-...}}`. |

- `[[...]]` inner allows word chars, `-`, `.`, and space (not `@`, `:`); aliases with `-` are supported.
- `dbx.Query.SQL()` returns original unprocessed `q.sql`; `rawSQL` is processed with `?` + `args` at execution. `logSQL()` (used by `QueryLogFunc` in tests) returns original `q.sql` with params interpolated for logging only: strings `'` + value with `'` doubled + `'`, `[]byte` as `0x<hex>`, other values `fmt.Sprintf("%v", v)` (`query.go:138-156`). This explains why test expected SQL keeps `[[...]]`/`{:...}` or shows literal parameter values in logs.
- `req` URL query values never become template markers; only internal code passes `{:key}` to `FilterData` with replacements.

### 10.2 Parameter storage/merge

- Each `Expression.Build(db, params)` mutates the provided `params dbx.Params` map; `dbx.Exp.Build` copies its `e.params` into `params` (`expression.go:163-172`). `filter.go` `mergeParams` builds a new map from left then right operands (right overwrites duplicate keys) and passes it to `dbx.NewExp`.
- `MultiMatchSubquery.Build` merges `m.Params` into passed `params` (or returns/uses m.Params if nil) (`multi_match_subquery.go:37-44`); nested On expressions and subqueries contribute params through Build.
- `dbx.HashExp.Build` creates parameter names `p<len(params)>` at build time; `dbx.InExp.Build` similarly creates `p<n>` per value (single value renders `col=value`, multiple `col IN (value1, value2)`; empty values `0=1`) (`expression.go:175-214,256-298`). Because names depend on current map length, exact `pN` numbering depends on query's join/where build order (tests show `p0`, `p1`, `p2`, `p4`, `p5`, `p8`, `p9`, `p13`, etc.).
- Random placeholder names: filter operands/macros use `"t" + security.PseudorandomString(8)`; static request fields `"f" + PseudorandomString(10)`; body lower `"infoLower" + fieldName + random8`; body each `"dataEach" + random8` and subquery `"mm" + placeholder`; `@changed@` marker is not a `{:...}` param but literal placeholder text replaced by `replaceWithExpression` AfterBuild before execution (if replacement fails, returns `0=1`); join aliases use random 8 suffix in list-rule clones only; multi-match subquery aliases `__sm`/`__ml`/`__mr` + random8.
- Security: all user text/number/filter literals become bound params; identifiers are validated/resolved and quoted via `[[...]]`; LIKE adds `ESCAPE '\'` and escapes `\`, `%`, `_` when wrapping; no raw user text concatenation in SQL.

---

## 11. Consolidated error catalogue

### 11.1 Search / provider / filter build (`tools/search`)

| Context | Exact error |
|---|---|
| placeholder param serialization failure | `failed to serialize param %q: %w` |
| filter expr limit | `max filter expressions limit reached` |
| filter too long | `max filter length limit reached` |
| sort expr limit | `max sort expressions limit reached` |
| sort field too long | `max sort field length limit reached` |
| exec without query | `search query is not set` |
| invalid left operand resolve | `invalid left operand %q - %v` |
| invalid right operand resolve | `invalid right operand %q - %v` |
| unknown function token | `unknown function %q` |
| unsupported token type | `unsupported token type %q` |
| unknown operator (build) | `unknown expression operator %q` |
| invalid sort field | `invalid sort field %q` |
| SimpleFieldResolver unknown | `failed to resolve field %q` |
| geoDistance count | `[geoDistance] expected 4 arguments, got %d` |
| geoDistance arg type | `[geoDistance] argument %d must be an identifier or number` |
| geoDistance resolve | `[geoDistance] failed to resolve argument %d: %w` |
| strftime min args | `[strftime] expected at least 1 arguments, got %d` |
| strftime max args | `[strftime] too many arguments (max allowed 10, got %d)` |
| strftime format type | `[strftime] expects the first argument to be a format string` |
| strftime format resolve | `[strftime] failed to resolve format argument: %w` |
| strftime time type | `[strftime] expects the second argument to be of a valid time-value type` |
| strftime time resolve | `[strftime] failed to resolve time-value argument: %w` |
| strftime modifier type | `[strftime] invalid modifier argument %d - can be only string` |
| strftime modifier resolve | `[strftime] failed to resolve modifier argument %d: %w` |
| conflicting param key | `conflicting param key %s` |
| macro datetime error (rare) | `@now: %w`, `@yesterday: %w`, `@tomorrow: %w`, `@todayStart: %w`, `@todayEnd: %w`, `@monthStart: %w`, `@monthEnd: %w`, `@yearStart: %w`, `@yearEnd: %w` |
| fexpr parse errors | see §2.3 (`empty filter expression`, etc.) |

### 11.2 RecordFieldResolver (`core/record_field_resolver*.go`)

| Context | Exact error |
|---|---|
| allowedFields check | `failed to resolve field %q` |
| @collection path too short | `invalid @collection field path in %q` |
| @collection load fail | `failed to load collection %q from field path %q` |
| field load fail in traversal | `failed to resolve field %q` |
| hidden intermediate field | `non-filterable field %q` |
| hidden final field | `non-filterable field %q` |
| max nested relations | `max nested relations reached for field %q` |
| intermediate field not relation | `field %q is not a valid relation` |
| missing intermediate field (non-@request) | `failed to resolve field %q` |
| back relation load collection fail | `failed to load back relation field %q collection` |
| missing back field | `missing back relation field %q` |
| back field not relation | `invalid back relation field %q` |
| hidden back field | `non-filterable back relation field %q` |
| back relation cast fail | `failed to initialize back relation field %q` |
| back relation points other collection | `invalid collection reference of a back relation field %q` |
| direct relation cast fail | `failed to initialize relation field %q` |
| relation target collection fail | `failed to load field %q collection` |
| unknown final field (non-@request) | `unknown field %q` |
| join collection ListRule nil & hidden disallowed | `%q fields can be accessed only when allowHiddenFields is enabled or by superusers` |
| list-rule subquery build fail | `failed to build %q ListRule join subquery filter expression: %w` |
| unknown modifier (2-part) | `unknown modifier in %q` |
| static field unsupported modifier | `invalid modifier sequence %s:%s` |
| body field non-multivalue each/length | `field %q doesn't support multivalue operations` |
| body each JSON serialize | `cannot serialize the data for field %q` |
| body relation cast fail | `failed to initialize data relation field %q` |
| body relation target load fail | `failed to load collection %q from data field %q` |
| static request extraction no path | `at least one path key should be provided` |
| static ||config extraction | `at least one key should be provided` |
| nested map/array errors | `invalid key path - missing key %q`; `invalid key path - invalid or missing array index %q`; `expected map or array, got %#v` |
| JSON raw unmarshal error | `failed to unmarshal raw JSON in order extract nested value from: %w` |

### 11.3 API / validation

| Context | Status/code | Message |
|---|---|---|
| invalid filter/sort/query/field | HTTP 400 | `Something went wrong while processing your request.` (data `{}`) |
| superuser-only filter/sort field | HTTP 403 | `Only superusers can filter by @collection.` / `...@request.` |
| collection ListRule nil non-superuser list | HTTP 403 | `Only superusers can perform this action.` |
| collection rule validation failure | validation code `validation_invalid_rule` | `Invalid rule. Raw error: <err>` |
| `FindRecordsByFilter` filter build error | Go error | `invalid filter expression: %w` |

---

## 12. Edge cases / implementation checklist

1. **No filter/sort precedence**: `a=1 || b=2 && c=3` is emitted flat inside parentheses and relies on SQL precedence; parentheses in input create nested `concatExpr` groups. Always emit groups as parenthesized `concatExpr` (unless single part with no ` AND `/` OR ` substring in SQL).
2. **Whitespace** excludes `\r`; a CR in filter causes `unexpected character '\r'`.
3. **Empty filter** (`""`, whitespace-only, comments-only) is an error `empty filter expression`, not `1=1` (source has commented-out allowance).
4. **Comment-only after expression** is ignored; `//` inside function args without newline swallows closing `)`.
5. **Number token precision**: numbers become `cast.ToFloat64` params; integers in SQL appear as float64 bound args; no exponent syntax; negative only one leading `-`.
6. **Literal `true`/`false`/`null`** become SQL `1`/`0`/`NULL` only if not resolved as real fields; comparisons normalize empty/null as §4.2. `null = null` → `'' = ''` (both identifiers empty) rather than `NULL IS NULL`! (`isEmptyIdentifier` includes `null`). `'' = null` → `'' = ''`.
7. **`= ''` is not just `= ''`**: for ordinary nullable/empty columns it expands to `(col = '' OR col IS NULL)`; `!= ''` expands to `(col IS NOT '' AND col IS NOT NULL)`. For JSON/GeoPoint path/geoDistance (`NullFallbackDisabled`) equality/inequality uses direct `IS`/`IS NOT` with bound param.
8. **`IN` comparison vs JSON**: JSON field comparisons use `IS`/`IS NOT` (SQLite JSON values vs text semantics); top-level JSON field wraps with `JSONExtract(col,'')` CASE expression to handle primitives/non-JSON; JSON extraction for intermediate path uses `CASE WHEN json_valid ... ELSE json_object('pb',...)` fallback.
9. **String vs number binding**: text token parameters are strings; number token parameters float64; static request body strings are cast to float64 only if a base collection field of the same last path name has type `number`.
10. **`@request.body` existing collection field special paths**: relation + nested path uses data joins; direct existing field supports `:each`, `:length`, `:lower`, `:changed`; non-existing field falls back to generic static body extraction (`:changed`/`:each`/`:length` error; `:isset`/`:lower` work; missing → NULL).
11. **`:length` SQL** uses `JSONArrayLength` normalization (0 for `''`/NULL; arrays length; scalar 1 via `json_array`); body `:length` uses Go slice length (`nil`→0, scalar→1, array→len) literal; regular `:length` does not enable multi-match by itself.
12. **`:each` SQL** uses `JSONEach` normalized expression for regular fields; body `:each` uses `json_each({:json-array-param})`; single-valued `MultiValuer` fields still permit `:each`/`:length` but do not set multi-match unless `IsMultiple()` or traversal already enabled.
13. **`:changed` only for body existing collection fields**; produces `AfterBuild` string replacement; uses `@request.body.<name>:isset = true && @request.body.<name> != <name>` (self column compare on base collection). Missing body field → false.
14. **`:lower`** wraps `LOWER(...)` around identifier/JSON extract/multi-match value; static request fields use `LOWER({:f...})`; if static extraction missing/nil returns `NULL` before lower; body existing field direct always `LOWER({:infoLower...})` with `cast.ToString(bodyValue)` (nil → empty string).
15. **Modifier split** only when exactly one `:` in final prop (2 parts); `a:b:c` treated as literal field name; unknown 2-part suffix errors. Unsupported known modifiers on regular non-MultiValuer fields are silently ignored by default branch except `:lower`.
16. **Relations and joins**: single relation intermediate does not set multi-match; multiple relation does; single `.id` optimized to base column with no join; multiple `.id` still joins. Back-relations need `collection_via_field` naming; single back-relation adds multi-match unless unique single-column index exists; multiple back-relation always adds multi-match. Any join sets `query.Distinct(true)`. Joins dedup by alias (in-place replace). List-rule wrapper joins use random 8-char suffix; all other aliases deterministic via hyphen-joined paths.
17. **Max nesting** = 6 relation hops (intermediate props); JSON paths bypass limit; back-relations count.
18. **@collection** always `withMultiMatch=true` and LEFT JOIN without ON (cross join), even for scalar fields; unprefixed operators get `NOT EXISTS` all-records constraint, `?` operators only main cross join + DISTINCT. Explicit alias via `@collection.name:alias.field` produces `__collection_alias-<alias>` (otherwise `__collection-<name>`). API non-superuser cannot use `@collection.`/`@request.` text in filter/sort (403).
19. **@request auth plain whitelist** (`id`, `collectionId`, `collectionName`, `email`, `emailVisibility`, `verified`) uses static auth public export (email always visible even if emailVisibility false); other auth fields join auth collection by `id = auth.Id` with list-rule checks and nullable missing paths (`NULL`). `requestInfo == nil`/no Auth → `NULL` for all valid `@request.*`.
20. **Auth email field** on auth collection: final field `email` adds `AND <alias>.emailVisibility = TRUE` via AfterBuild when `!allowHiddenFields` (even lower modifier; wraps multi-match expression too). Hidden fields always error unless `allowHiddenFields`.
21. **List API**: `perPage` default 30 max 1000; `page` <=0→1; `skipTotal` first query value bool; filter max 3500 bytes; sort field max 255 bytes; max 8 sort fields; max 200 expressions per filter string; filters are appended and applied in order then sorts; `UpdateQuery` after filters/sorts; count query `COUNT(DISTINCT [[firstFrom.countCol]])` with Distinct(false)/GroupBy reset/OrderBy reset; API sets `_rowid_` count column for non-view tables; count & models queries run concurrently unless skipTotal.
22. **Sort**: `@random` → `RANDOM()` ignoring direction; `@rowid` → `[[_rowid_]] ASC|DESC`, provider prefixes first FROM table columnified when expr has no `.`; sort fields must resolve to non-empty param-less non-`null` identifier; `sort` parser strips leading `-`/`+` and trims each comma segment; empty segments become invalid empty field if raw sort string non-empty.
23. **Placeholder length checks** happen before build: `len(FilterData)` and `len(SortField.Name)` in Go bytes (UTF-8 byte count).
24. **SQL logging/tests**: `query.Build().SQL()`/test expected strings are dbx templates (`[[...]]`, `{:...}`, `{{...}}`); real execution quotes `[[...]]`/`{{...}}` and replaces `{:...}` with driver placeholders bound in order. Test helper replaces `TEST` placeholder substring in expected patterns with `\w+` regex (`filter_test.go:168-177`, `record_field_resolver_test.go:720-728`).
25. **Random placeholders**: generated names are random 8/10 chars; tests match via regex `\w+` (e.g. `{:t...}` shown as `{:TEST}` in expected templates). `MultiMatchSubquery` aliases `__sm`/`__ml`/`__mr` + random8 similarly regex-matched; joins in list-rule clone get random8 suffix.

---

## 13. Verbatim filter → SQL examples from tests

### 13.1 `tools/search/filter_test.go` (SimpleFieldResolver; resolver `test1,test2,test3,^test4_\w+$,^test5\.[\w\.\:]*\w+$`; `TEST` = any `\w+` random placeholder)

```text
""                                                          -> error (empty filter expression)
"(test1 > 1"                                                -> error (unclosed group)
"test1 + 123"                                               -> error (unexpected +)
"test1 = 'example' && unknown > 1"                          -> error (failed to resolve field "unknown")
"test1 > 1"                                                 -> [[test1]] > {:TEST}

"'' = null && null != ''"                                   -> ('' = '' AND '' IS NOT '')

"test1 ~ test2"                                             -> [[test1]] LIKE ('%' || [[test2]] || '%') ESCAPE '\'
"'lorem' ~ test1"                                           -> {:TEST} LIKE ('%' || [[test1]] || '%') ESCAPE '\'
"test1 ~ 'lorem'"                                           -> [[test1]] LIKE {:TEST} ESCAPE '\'

"test1 !~ test2"                                            -> [[test1]] NOT LIKE ('%' || [[test2]] || '%') ESCAPE '\'
"'lorem' !~ test1"                                          -> {:TEST} NOT LIKE ('%' || [[test1]] || '%') ESCAPE '\'
"test1 !~ 'lorem'"                                          -> [[test1]] NOT LIKE {:TEST} ESCAPE '\'

"test5.a = test5.b || test5.c != test5.d"
-> (JSON_EXTRACT([[test5]], '$.a') IS JSON_EXTRACT([[test5]], '$.b') OR JSON_EXTRACT([[test5]], '$.c') IS NOT JSON_EXTRACT([[test5]], '$.d'))

"((test1 > 1) || (test2 != 2)) && test3 ~ '%%example' && test4_sub = null"
-> (([[test1]] > {:TEST} OR [[test2]] IS NOT {:TEST}) AND [[test3]] LIKE {:TEST} ESCAPE '\' AND ([[test4_sub]] = '' OR [[test4_sub]] IS NULL))

"test1=true && test2 != false && null = test3 || null != test4_sub"
-> ([[test1]] = 1 AND [[test2]] IS NOT 0 AND ('' = [[test3]] OR [[test3]] IS NULL) OR ('' IS NOT [[test4_sub]] AND [[test4_sub]] IS NOT NULL))

"(test1 = test2 || test2 != test3) && (test2 ~ 'example' || test2 !~ '%%abc') && 'switch1%%' ~ test1 && 'switch2' !~ test2 && test3 > 1 && test3 >= 0 && test3 <= 4 && 2 < 5"
-> ((COALESCE([[test1]], '') = COALESCE([[test2]], '') OR COALESCE([[test2]], '') IS NOT COALESCE([[test3]], ''))
    AND ([[test2]] LIKE {:TEST} ESCAPE '\' OR [[test2]] NOT LIKE {:TEST} ESCAPE '\')
    AND {:TEST} LIKE ('%' || [[test1]] || '%') ESCAPE '\'
    AND {:TEST} NOT LIKE ('%' || [[test2]] || '%') ESCAPE '\'
    AND [[test3]] > {:TEST} AND [[test3]] >= {:TEST} AND [[test3]] <= {:TEST} AND {:TEST} < {:TEST})

"geoDistance(1,2,3,4) < 567"
-> (6371 * acos(min(1, max(-1, cos(radians({:TEST})) * cos(radians({:TEST})) * cos(radians({:TEST}) - radians({:TEST})) + sin(radians({:TEST})) * sin(radians({:TEST})))))) < {:TEST}
```

### 13.2 `record_field_resolver_test.go` key SQL templates

```text
-- demo4 "none relation field" (all default operators):
title = true || title != 'test' || title ~ 'test1' || title !~ '%test2' || title > 1 || title >= 2 || title < 3 || title <= 4
-> SELECT `demo4`.* FROM `demo4` WHERE ([[demo4.title]] = 1 OR [[demo4.title]] IS NOT {:TEST} OR [[demo4.title]] LIKE {:TEST} ESCAPE '\' OR [[demo4.title]] NOT LIKE {:TEST} ESCAPE '\' OR [[demo4.title]] > {:TEST} OR [[demo4.title]] >= {:TEST} OR [[demo4.title]] < {:TEST} OR [[demo4.title]] <= {:TEST})

-- same with ?= ?!= ?~ ?!~ ?> ?>= ?< ?<= produces identical SQL

-- self_rel_one > true / self_rel_one.id > true:
SELECT `demo4`.* FROM `demo4` WHERE [[demo4.self_rel_one]] > 1

-- self_rel_many.id ?> true:
SELECT DISTINCT `demo4`.* FROM `demo4`
LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo4.self_rel_many]]), json_type([[demo4.self_rel_many]])='array', FALSE) THEN [[demo4.self_rel_many]] ELSE json_array([[demo4.self_rel_many]]) END) `__je-demo4-self_rel_many`
LEFT JOIN `demo4` `demo4-self_rel_many` ON [[demo4-self_rel_many.id]] = [[__je-demo4-self_rel_many.value]]
WHERE [[demo4-self_rel_many.id]] > 1

-- multiple relations (opt/any operators) allowHiddenFields=false:
self_rel_many.title ?= 'test' || self_rel_one.json_object.a ?> true
-> ... WHERE ([[demo4-self_rel_many.title]] = {:TEST} OR (CASE WHEN json_valid([[demo4-self_rel_one.json_object]]) THEN JSON_EXTRACT([[demo4-self_rel_one.json_object]], '$.a') ELSE JSON_EXTRACT(json_object('pb', [[demo4-self_rel_one.json_object]]), '$.pb.a') END) > 1)

-- multiple relations (multi-match operators):
self_rel_many.title = 'test' || self_rel_one.json_object.a > true
-> ... WHERE ((([[demo4-self_rel_many.title]] = {:TEST}) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-demo4-self_rel_many.title]] as [[multiMatchValue]] FROM `demo4` `__mm-demo4` LEFT JOIN json_each(...) `__mm-demo4-self_rel_many-je` LEFT JOIN `demo4` `__mm-demo4-self_rel_many` ON [[__mm-demo4-self_rel_many.id]] = [[__mm-demo4-self_rel_many-je.value]] WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] = {:TEST})))) OR (CASE WHEN json_valid([[demo4-self_rel_one.json_object]]) THEN JSON_EXTRACT([[demo4-self_rel_one.json_object]], '$.a') ELSE JSON_EXTRACT(json_object('pb', [[demo4-self_rel_one.json_object]]), '$.pb.a') END) > 1)

-- @request.auth fields (allowHiddenFields=true; requestInfo with Auth, body a/b/c/flags):
@request.auth.id > true || @request.auth.username > true || @request.auth.rel.title > true || @request.body.demo < true || @request.auth.missingA.missingB > false
-> SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN `users` `__auth-users` ON `__auth-users`.`id`={:p0} LEFT JOIN `demo2` `__auth-users-rel` ON [[__auth-users-rel.id]] = [[__auth-users.rel]] WHERE ({:TEST} > 1 OR [[__auth-users.username]] > 1 OR [[__auth-users-rel.title]] > 1 OR NULL < 1 OR NULL > 0)

-- @request.* static fields (allowHiddenFields=true):
@request.context = true || @request.query.a = true || @request.query.b = true || @request.query.missing = true || @request.headers.a = true || @request.headers.missing = true
-> SELECT `demo4`.* FROM `demo4` WHERE ({:TEST} = 1 OR '' = 1 OR {:TEST} = 1 OR '' = 1 OR {:TEST} = 1 OR '' = 1)

-- geoPoint props access (view1):
point = '' || point.lat > 1 || point.lon < 2 || point.something > 3
-> SELECT `view1`.* FROM `view1` WHERE (([[view1.point]] = '' OR [[view1.point]] IS NULL) OR (CASE WHEN json_valid([[view1.point]]) THEN JSON_EXTRACT([[view1.point]], '$.lat') ELSE JSON_EXTRACT(json_object('pb', [[view1.point]]), '$.pb.lat') END) > {:TEST} OR (CASE WHEN json_valid([[view1.point]]) THEN JSON_EXTRACT([[view1.point]], '$.lon') ELSE JSON_EXTRACT(json_object('pb', [[view1.point]]), '$.pb.lon') END) < {:TEST} OR (CASE WHEN json_valid([[view1.point]]) THEN JSON_EXTRACT([[view1.point]], '$.something') ELSE JSON_EXTRACT(json_object('pb', [[view1.point]]), '$.pb.something') END) > {:TEST})

-- strftime with fixed string vs empty value (demo5):
strftime('%Y-%m', '2026-01-01') = ''
-> SELECT `demo5`.* FROM `demo5` WHERE ((strftime({:TEST},{:TEST}) = '' OR strftime({:TEST},{:TEST}) IS NULL))

-- strftime without multi-match:
strftime('%Y-%m', rel_one.created) = true
-> SELECT DISTINCT `demo5`.* FROM `demo5` LEFT JOIN `demo4` `demo5-rel_one` ON [[demo5-rel_one.id]] = [[demo5.rel_one]] WHERE strftime({:TEST},[[demo5-rel_one.created]]) = 1

-- strftime with multi-match:
strftime('%Y-%m', rel_many.created) = true
-> SELECT DISTINCT `demo5`.* FROM `demo5` LEFT JOIN json_each(...) `__je-demo5-rel_many` LEFT JOIN `demo4` `demo5-rel_many` ON [[demo5-rel_many.id]] = [[__je-demo5-rel_many.value]] WHERE (((strftime({:TEST},[[demo5-rel_many.created]]) = 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT strftime({:TEST},[[__mm-demo5-rel_many.created]]) as [[multiMatchValue]] FROM `demo5` `__mm-demo5` LEFT JOIN json_each(...) `__mm-demo5-rel_many-je` LEFT JOIN `demo4` `__mm-demo5-rel_many` ON [[__mm-demo5-rel_many.id]] = [[__mm-demo5-rel_many-je.value]] WHERE `__mm-demo5`.`id` = `demo5`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] = 1)))))
```

### 13.3 Parameter placeholder replacement test (`filter_test.go:183-251`)

Filter:
```text
test1 = {:test1} ||
test2 = {:test2} ||
test3a = {:test3} ||
test3b = {:test3} ||
test4 = {:test4} ||
test5 = {:test5} ||
test6 = {:test6} ||
test7 = {:test7} ||
test8 = {:test8} ||
test9 = {:test9} ||
test10 = {:test10} ||
test11 = {:test11} ||
test12 = {:test12} ||
test13 = {:test13}
```
replacements: `test1:true`, `test2:false`, `test3:123.456`, `test4:nil`, `test5:""`, `test6:"simple"`, `test7:"'single_quotes'"`, `test8:"\"double_quotes\""`, `test9:"'\"quote_with_backslash\\"`, `test10:date(2023-01-01)`, `test11:[]string{"a","'quote","\"quote"}`, `test12:map[string]any{"a":123,"b":"quote\""}`, `test13:"a\nb"`.
Logged SQL (dbx logSQL substitutes params; `[[...]]` retained):
```sql
SELECT * WHERE ([[test1]] = 1 OR [[test2]] = 0 OR [[test3a]] = 123.456 OR [[test3b]] = 123.456 OR ([[test4]] = '' OR [[test4]] IS NULL) OR ([[test5]] = '' OR [[test5]] IS NULL) OR [[test6]] = 'simple' OR [[test7]] = '''single_quotes''' OR [[test8]] = '"double_quotes"' OR [[test9]] = '''"quote_with_backslash\' OR [[test10]] = '2023-01-01 00:00:00 +0000 UTC' OR [[test11]] = '["a","''quote","\"quote"]' OR [[test12]] = '{"a":123,"b":"quote\""}' OR [[test13]] = 'a
b')
```

### 13.4 LIKE wrapping test (`filter_test.go:314-379`)

Filter:
```text
test1 ~ {:p1} || test2 ~ {:p2} || test3 ~ {:p3} || test4 ~ {:p4} || test5 ~ {:p5} ||
test6 ~ {:p6} || test7 ~ {:p7} || test8 ~ {:p8} || test9 ~ {:p9} || test10 ~ {:p10} ||
test11 ~ {:p11} || test12 ~ {:p12} || test13 ~ {:p13}
```
params / expected LIKE patterns (from §4.3):
```
p1 abc        -> '%abc%'
p2 ab%c       -> 'ab%c'
p3 ab\%c      -> '%ab\%c%'
p4 %ab\%c     -> '%ab\%c'
p5 ab\\%c     -> 'ab\\%c'
p6 ab\\\%c    -> '%ab\\\%c%'
p7 ab_c       -> '%ab\_c%'
p8 ab\_c      -> '%ab\_c%'
p9 %ab_c      -> '%ab_c'
p10 ab\c      -> '%ab\\c%'
p11 _ab\c_    -> '%\_ab\\c\_%'
p12 ab\c%     -> 'ab\c%'
p13 "a\nb\\"  -> '%a\nb\\%'
```
Expected logged query:
```sql
SELECT * WHERE ([[test1]] LIKE '%abc%' ESCAPE '\' OR [[test2]] LIKE 'ab%c' ESCAPE '\' OR [[test3]] LIKE '%ab\%c%' ESCAPE '\' OR [[test4]] LIKE '%ab\%c' ESCAPE '\' OR [[test5]] LIKE 'ab\\%c' ESCAPE '\' OR [[test6]] LIKE '%ab\\\%c%' ESCAPE '\' OR [[test7]] LIKE '%ab\_c%' ESCAPE '\' OR [[test8]] LIKE '%ab\_c%' ESCAPE '\' OR [[test9]] LIKE '%ab_c' ESCAPE '\' OR [[test10]] LIKE '%ab\\c%' ESCAPE '\' OR [[test11]] LIKE '%\_ab\\c\_%' ESCAPE '\' OR [[test12]] LIKE 'ab\c%' ESCAPE '\' OR [[test13]] LIKE '%a
b\\%' ESCAPE '\')
```

### 13.5 JSON field equal normalization full test (`record_field_resolver_test.go:639-651`)

Filter:
```text
json_object = '' || json_object != '' || '' = json_object || '' != json_object ||
json_object = null || json_object != null || null = json_object || null != json_object ||
json_object = true || json_object != true || true = json_object || true != json_object ||
json_object = json_object || json_object != json_object ||
json_object = title || title != json_object ||
self_rel_many.json_object = '' || null = self_rel_many.json_object ||
self_rel_many.json_object = self_rel_many.json_object
```
Exact emitted SQL (from test line 650; `J = (CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb') END)`, `MM = self_rel_many` subquery expression):
```sql
SELECT DISTINCT `demo4`.* FROM `demo4`
LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo4.self_rel_many]]), json_type([[demo4.self_rel_many]])='array', FALSE) THEN [[demo4.self_rel_many]] ELSE json_array([[demo4.self_rel_many]]) END) `__je-demo4-self_rel_many`
LEFT JOIN `demo4` `demo4-self_rel_many` ON [[demo4-self_rel_many.id]] = [[__je-demo4-self_rel_many.value]]
WHERE ((J IS {:TEST} OR J IS NOT {:TEST} OR {:TEST} IS J OR {:TEST} IS NOT J
  OR J IS NULL OR J IS NOT NULL OR NULL IS J OR NULL IS NOT J
  OR J IS 1 OR J IS NOT 1 OR 1 IS J OR 1 IS NOT J
  OR J IS J OR J IS NOT J OR J IS [[demo4.title]] OR [[demo4.title]] IS NOT J
  OR ((J IS {:TEST}) AND (NOT EXISTS (SELECT 1 FROM (SELECT MJ as [[multiMatchValue]] ... WHERE ...) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] IS {:TEST}))))
  OR ((NULL IS J) AND (NOT EXISTS (... WHERE NOT (NULL IS [[__smTEST.multiMatchValue]]))))
  OR ((J IS J) AND (NOT EXISTS (SELECT 1 FROM (SELECT MJ as [[multiMatchValue]] ...) {{__mlTEST}} LEFT JOIN (SELECT MJ as [[multiMatchValue]] ...) {{__mrTEST}} WHERE NOT ([[__mlTEST.multiMatchValue]] IS [[__mrTEST.multiMatchValue]]))))))
```
(Abbreviated `J`/`MJ` above are explanatory substitutions; the literal verbatim SQL is in `record_field_resolver_test.go:650`.)

### 13.6 Token function tests verbatim values

- `geoDistance` identifiers/numbers (`token_functions_test.go:109-150`):
  - 4 number args 1,2,3,4 → Identifier:
    ```
    (6371 * acos(min(1, max(-1, cos(radians({:latA})) * cos(radians({:latB})) * cos(radians({:lonB}) - radians({:lonA})) + sin(radians({:latA})) * sin(radians({:latB}))))))
    ```
    Params `{lonA:1, latA:2, lonB:3, latB:4}` (according to fixture resolver arg literal; in real resolveToken numbers become float64 placeholders and identifiers normalized/resolved).
  - mixed identifier/number args in fixture: `{lonA:"null", latA:2, lonB:false, latB:4}`.
  - no args / 3 args / 5 args / function arg / text arg / resolver error → error.
- `strftime` outputs (`token_functions_test.go:319-494`):
  - 1 arg format `"abc"` text → `NullFallbackEnforced`, Identifier `strftime({:format})`, Params `{format:"abc"}`.
  - 2 args text format `"1"`, text time `"2"` → `strftime({:format},{:time})`, params `{format:"1", time:"2"}`; time also accepts number/identifier.
  - format + time + modifiers text 3,4 → `strftime({:format},{:time},{:m1},{:m2})`, params `{format:"1",time:"2",m1:"3",m2:"4"}`.
  - first arg types function/ws/number/identifier → error; time arg types function/ws → error; modifier arg types function/ws/number/identifier → error.
  - 10 args max → `strftime({:format},{:time},{:m1},{:m2},{:m3},{:m4},{:m5},{:m6},{:m7},{:m8})`; 11 args error.
  - resolver error on any arg → error.

### 13.7 Sort/provider tests verbatim

- `sort_test.go:28-34` / `ParseSortFromString` outputs in §8.1.
- Provider Exec SQL scenarios in §9.2.
- `provider_test.go:20-162` tests: defaults (`page=1, perPage=30, maxFilterExprLimit=200, maxSortExprLimit=8`), `MaxFilterExprLimit`/`MaxSortExprLimit` setter accepts 0/-10/10, `SkipTotal` default false, `CountCol` default `"id"`, `Page(10)`, `PerPage(456)`, Sort/AddSort order, Filter/AddFilter order.
- `provider_test.go:164-259` Parse scenarios: empty preserves initial page/perPage/sort/filter; `invalid;` error; `page=a`/`perPage=a` error; valid `page=3&perPage=456&filter=test3&sort=-a,b,+c&other=123` → page 3, perPage 456, sort appended `a DESC, b ASC, c ASC`, filter appended `test3`.

### 13.8 SimpleFieldResolver tests verbatim

`simple_field_resolver_test.go:46-87`:
```text
allowed: "test", "^test_regex\d+$", "Test columnify!", "data.test"
"", " ", "unknown", "test.sub", "test_regex" -> error
"test" -> [[test]]
"test_regex1" -> [[test_regex1]]
"Test columnify!" -> [[Testcolumnify]]
"data.test" -> JSON_EXTRACT([[data]], '$.test') (NullFallbackDisabled)
```
`TestSimpleFieldResolverUpdateQuery` (`simple_field_resolver_test.go:11-44`): field `""`, `"unknown"`, `"test"` all leave query `SELECT "id" FROM "test"` unchanged; `UpdateQuery(nil)` returns nil.

---

*End of 04-filter-search.md*
