# 04 — Filter & Sort Expression Language and SQL Compilation

PocketBase implementation reference for the REST API `filter` / `sort` language, `search.Provider`, and `RecordFieldResolver`.

**Scope sources read (citations use `path:line`):**

- `tmp/pocketbase/tools/search/filter.go`, `filter_test.go`
- `tmp/pocketbase/tools/search/sort.go`, `sort_test.go`
- `tmp/pocketbase/tools/search/provider.go`, `provider_test.go`
- `tmp/pocketbase/tools/search/identifier_macros.go`, `identifier_macros_test.go`
- `tmp/pocketbase/tools/search/token_functions.go`, `token_functions_test.go`
- `tmp/pocketbase/tools/search/multi_match_subquery.go`, `multi_match_subquery_test.go`
- `tmp/pocketbase/tools/search/simple_field_resolver.go`, `simple_field_resolver_test.go`
- `tmp/pocketbase/core/record_field_resolver.go`, `record_field_resolver_runner.go`, `record_field_resolver_replace_expr.go`, `record_field_resolver_test.go`
- `tmp/pocketbase/tools/dbutils/json.go`, `json_test.go`
- `tmp/pocketbase/tools/inflector/inflector.go`, `singularize.go`, `inflector_test.go`, `singularize_test.go`
- `tmp/dbx/db.go`, `query.go`, `expression.go`, `select.go`, `query_builder.go`
- `tmp/pocketbase/apis/record_crud.go`, `record_helpers.go`, `record_crud_test.go`
- `tmp/pocketbase/core/record_query.go`, `event_request.go`, `collection_validate.go`
- `tmp/pocketbase/tools/router/error.go`, `event.go`

> Note on `fexpr`: the prompt said the fexpr parser source was not available, but the local Go module cache contains the exact version pinned by `tmp/pocketbase/go.mod:6`: `ganigeorgiev.com/fexpr v0.7.0` at `/home/naman/go/pkg/mod/ganigeorgiev.com/fexpr@v0.7.0/`. The grammar below was verified against that source (`scanner.go`, `parser.go`) and its tests. Citations for it use `fexpr@v0.7.0/<file>:<line>`.

> Note on SQL shown in Go tests: tests assert `query.Build().SQL()` or query log SQL, which is the **pre-dbx-processSQL** SQL. It still contains `[[identifier]]`, `{{table}}`, and `{:param}` tokens. At execution dbx rewrites those (see §4.10). Examples below preserve the test SQL verbatim, including `[[...]]` and `{:...}`.

---

## 1. Public Surface and REST API Integration

### 1.1 List endpoint and query params

| Item | Value |
|---|---|
| Endpoint | `GET /api/collections/{collection}/records` (`{collection}` = collection name or ID) `tmp/pocketbase/apis/record_crud.go:36-38` |
| Other endpoints using the same filter parser internally | View/Update/Delete/Create rules, manage rules, relation expand rules, realtime subscription filters, logs, collection rule validation (`tmp/pocketbase/core/record_query.go:340-425`, `tmp/pocketbase/core/record_query.go:590-640`, `tmp/pocketbase/apis/record_helpers.go:160-180`, `tmp/pocketbase/apis/realtime.go:861-880`) |
| Query param `page` | int, default `1`; values `<= 0` normalize to `1` `tmp/pocketbase/tools/search/provider.go:48,283-285` |
| Query param `perPage` | int, default `30`; `<= 0` → `30`, `> 1000` → `1000` `provider.go:18,27-28,288-292` |
| Query param `sort` | comma-separated fields, optional `-`/`+` prefix; appended to existing provider sorts `provider.go:215-219`, `sort.go:53-67` |
| Query param `filter` | single filter expression string; appended via `AddFilter` (empty ignored) `provider.go:221-223` |
| Query param `skipTotal` | bool (`strconv.ParseBool`); when true skips count query and returns `totalItems = -1`, `totalPages = -1` `provider.go:191-197,295-296,337-357` |
| Parsing | `url.ParseQuery(urlQuery)`, `params.Get(...)` uses the **first** value if duplicated `provider.go:185-226`; invalid query syntax / int / bool returns error → API 400 |
| Max filter length | `MaxFilterLength = 3500` bytes per individual `FilterData` `provider.go:30-31,240-242`; checked before parse |
| Max filter expressions | `DefaultFilterExprLimit = 200` per individual filter string `provider.go:21-22,98`, `filter.go:40-45,51-55,132-136` |
| Max sort expressions | `DefaultSortExprLimit = 8` total sort fields `provider.go:24-25,99,253-255` |
| Max sort field length | `MaxSortFieldLength = 255` bytes per sort field `Name` `provider.go:33-34,256-259` |
| Count column | default `"id"`; list API sets `"_rowid_"` for non-view collections `provider.go:92,128-135`, `record_crud.go:82-85` |

`Parse` only sets `page`/`perPage`/`skipTotal` when the raw param string is non-empty; `sort`/`filter` are appended to pre-existing provider values. `ParseAndExec` = `Parse` then `Exec` `provider.go:164-177,364-370`.

### 1.2 Result JSON shape

`search.Result` `tmp/pocketbase/tools/search/provider.go:55-62`:

```json
{
  "items": [
    { "id": "al1h9ijdeojtsjy", "title": "Example" }
  ],
  "page": 1,
  "perPage": 30,
  "totalItems": 2,
  "totalPages": 1
}
```

- `items` is the caller's slice (list API: `[]*core.Record`), `[]` when none.
- When `skipTotal=true`: `totalItems: -1`, `totalPages: -1` and only the models query runs `provider.go:294-296,337-357`; test expected JSON `tmp/pocketbase/tools/search/provider_test.go:367,685`.
- `page > totalPages` is not clamped; returns empty `items` with requested `page` and computed `totalPages` (`max(ceil(totalItems/perPage), 0)`) `provider_test.go:670-674`.
- Normalization happens in `Exec` and mutates the provider fields (`s.page`, `s.perPage`) `provider.go:282-292`.

### 1.3 API error responses and statuses

List API wraps provider errors with `firstApiError(err, e.BadRequestError("", err))` `tmp/pocketbase/apis/record_crud.go:87-91`; `firstApiError` picks the first `*router.ApiError` `tmp/pocketbase/apis/record_helpers.go:548-575`. Since search/filter errors are plain errors, the returned `BadRequestError` has empty message → default message:

```json
{
  "status": 400,
  "message": "Something went wrong while processing your request.",
  "data": {}
}
```

`BadRequestError("")` default message is `"Something went wrong while processing your request."` `tmp/pocketbase/tools/router/error.go:75-82,119-131`; plain error raw data produces `"data":{}` via `safeErrorsData` `error.go:145-170`. Tests assert status `400` and `"data":{}` for invalid filter/sort/page/perPage/skipTotal `apis/record_crud_test.go:165-176`, `provider_test.go:634-668`.

| Condition | HTTP status | Notes |
|---|---|---|
| Invalid filter syntax/field / invalid sort field / bad page/perPage/skipTotal or query string | `400` | See error catalog §4.11 |
| `filter` or `sort` query value contains substring `@collection.` or `@request.` and caller is NOT superuser | `403` | `checkForSuperuserOnlyRuleFields` `apis/record_helpers.go:523-548`; message `"Only superusers can filter by @collection."` or `"Only superusers can filter by @request."`; tests `apis/record_crud_test.go:53-76` |
| Collection `ListRule == nil` and no superuser auth | `403` | `record_crud.go:49-50` |
| Hidden field referenced in client filter by non-superuser | `400` | `non-filterable field "..."`; test `apis/record_crud_test.go:303-323` |
| ListRule validation on save with invalid expression | validation error code `validation_invalid_rule`, message `"Invalid rule. Raw error: " + err.Error()` | `core/collection_validate.go:467-496` |

No special filter-error codes such as `validation_required` exist for `filter`/`sort` query params; those are generic 400s.

### 1.4 API events/hooks

- The search package itself fires no hooks/events.
- List API fires `OnRecordsListRequest` only after the search/provider execution succeeds, then `OnRecordEnrich` per returned record `apis/record_crud.go:93-128`. Failing filter/sort tests expect zero events `"*": 0` `apis/record_crud_test.go:165-176`.
- `OnRecordsListRequest` can mutate `event.Result`/records before JSON output.

### 1.5 Provider `Exec` ordering and generated queries

`Provider.Exec` order `provider.go:230-360`:

1. Clone base `*dbx.SelectQuery` shallowly.
2. For each FilterData in order: check `len(f) > MaxFilterLength` → `ErrFilterLengthLimit`; `BuildExprWithLimit` (limit is per filter) → error; `modelsQuery.AndWhere(expr)`.
3. If `len(s.sort) > maxSortExprLimit` → `ErrSortExprLimit`; for each sort field check `len(Name) > MaxSortFieldLength` → `ErrSortFieldLengthLimit`; `BuildExpr`; `AndOrderBy(expr)`. Special `@rowid` gets prefixed with first FROM table when its SQL doesn't contain `.`: `expr = "[[" + inflector.Columnify(queryInfo.From[0]) + "]]." + expr` `provider.go:252-275`.
4. Call `fieldResolver.UpdateQuery(&modelsQuery)` exactly once (adds LEFT JOINs / Distinction / list-rule where) `provider.go:277-280`; tests assert one call `provider_test.go:452-454`.
5. Normalize `page` / `perPage`.
6. Count query (unless skipTotal) and models query:
   - count: shallow clone, `Distinct(false)`, `Select("COUNT(DISTINCT [[<firstFromAliasOrName>.<countCol>]])")`, reset `GroupBy()`/`OrderBy()`, `.Row(&totalCount)`; `totalPages = ceil(totalCount / perPage)` `provider.go:299-327`.
   - models: `Limit(perPage)`, `Offset(perPage*(page-1))`, `.All(items)` `provider.go:330-335`.
   - Both queries execute concurrently when not skipTotal `provider.go:337-349`.

Verbatim provider test SQL (`testFieldResolver` returns raw identifiers without `[[ ]]`) `provider_test.go:304-321,353-384`:

```sql
-- filters: test2 != null, test1 >= 2; sort: test2 DESC; base where: NOT (test1 IS NULL)
SELECT COUNT(DISTINCT [[test.id]]) FROM `test` WHERE ((NOT (`test1` IS NULL)) AND (((test2 IS NOT '' AND test2 IS NOT NULL)))) AND (test1 >= 2)
SELECT * FROM `test` WHERE ((NOT (`test1` IS NULL)) AND (((test2 IS NOT '' AND test2 IS NOT NULL)))) AND (test1 >= 2) ORDER BY `test1` ASC, `test2` DESC LIMIT 1000
```

```sql
-- zero results, sort test3 ASC, filter test3 != ''
SELECT COUNT(DISTINCT [[test.id]]) FROM `test` WHERE (NOT (`test1` IS NULL)) AND (((test3 IS NOT '' AND test3 IS NOT NULL)))
SELECT * FROM `test` WHERE (NOT (`test1` IS NULL)) AND (((test3 IS NOT '' AND test3 IS NOT NULL))) ORDER BY `test1` ASC, `test3` ASC LIMIT 10
```

Note `AndWhere(nil)` / `And(...)` skip nil and single expressions without adding extra parentheses (`tmp/dbx/expression.go:236-254`; `tmp/dbx/select.go:144-151`).

---

## 2. Filter Grammar (`fexpr` v0.7.0)

### 2.1 EBNF

```ebnf
(* Whole filter *)
Filter        = { WS | Comment } , Expression , { WS | Comment } , { Join , { WS | Comment } , Expression , { WS | Comment } } ;

Expression    = Primary ;
(* Parser accepts Group tokens at top level in place of a complete Expression;
   groups recursively contain a full Filter. *)
Primary       = Group | Operand ;
Group         = "(" , FilterBody , ")" ;          (* nested groups recursively parsed *)
FilterBody    = Filter ;                           (* empty/comment-only group is invalid *)

Operand       = Expr ;
Expr          = OperandToken , SignOp , OperandToken ;
OperandToken  = Identifier | Text | Number | Function ;

SignOp        = "=" | "!=" | "~" | "!~" | "<" | "<=" | ">" | ">="
              | "?=" | "?!=" | "?~" | "?!~" | "?<" | "?<=" | "?>" | "?>=" ;
Join          = "&&" | "||" ;

(* Lexical *)
Identifier    = ( Letter | "_" | "@" | "#" ) , { Letter | Digit | "_" | "." | ":" } ;
Letter        = "a".."z" | "A".."Z" ;
Digit         = "0".."9" ;
Text          = "'" , { TextChar | Escape } , "'"
              | '"' , { TextChar | Escape } , '"' ;
Escape        = "\\" , ( "n" | "t" | "r" | "\\" | "'" | '"' | ANY ) ;
Number        = [ "-" ] , Digit , { Digit } , [ "." , Digit , { Digit } ] ;
Function      = Identifier , "(" , [ Arg , { "," , Arg } , [ "," ] ] , ")" ;
Arg           = OperandToken ;                     (* nested Function allowed up to depth 3 *)
Comment       = "//" , { any char except "\n" } ;  (* until newline or EOF *)
WS            = ( " " | "\t" | "\n" ) , { " " | "\t" | "\n" } ;
```

Exact parser/lexer sources: `fexpr@v0.7.0/scanner.go:1-722`, `fexpr@v0.7.0/parser.go:1-130`.

### 2.2 Lexer token rules (exact)

| Token | Recognizer | Validation / edge cases | Source |
|---|---|---|---|
| Whitespace | runs of `' '`, `'\t'`, `'\n'` ONLY | `\r` is NOT whitespace → `unexpected character '\r'`; ignored by parser | `scanner.go:141-163,611-612` |
| Comment | starts `/`; requires second `/`; consumes until `\n` or EOF; literal trimmed | single `/` → `ErrInvalidComment` (`"invalid comment"`); `//` allowed; comment-only input parses to `ErrEmpty`; comment inside function args without newline swallows `)` to EOF → incomplete | `scanner.go:294-315,655-658`; `parser.go:8-10,63-65` |
| Group | starts `(`; scans nested parentheses with depth counter; preserves quotes by `scanText(true)` so parens inside strings don't count | missing `)` → `invalid formatted group - missing %d closing bracket(s)`; bits inside recursively parsed by `Parse(t.Literal)`; empty `()` → recursive `ErrEmpty` (error) | `scanner.go:431-483`; `parser.go:67-80`; `parser_test.go:129-145` |
| Identifier | start `a-z A-Z _ @ #`; continue `a-z A-Z 0-9 _ . :` | must not end in `.` or `:` and must not be a single special start rune (`@`, `_`, `#`); invalid examples: `@`, `test.`, `test:`; `#` alone invalid; `@test.123:c` valid; unicode letters are NOT identifier starts (ASCII only) | `scanner.go:318-364,660-673,714-722`; `scanner_test.go:31-42` |
| Function | identifier immediately followed by `(` | function name validated as identifier; args separated by `,`; single trailing comma allowed; zero args `()` allowed; allowed arg tokens: Identifier/Number/Text or nested Function; whitespace/comments skipped (comments need newline); nested function depth max 3 total calls (`a(b(c(1)))` ok, `a(b(c(d(1))))` error `max nested function arguments reached (max: 3)`); function literal = name, `Token.Meta = []Token` args | `scanner.go:334-343,488-580`; `scanner_test.go:112-128` |
| Number | start `-` or digit; continue digits, single `.`, `-` only at index 0 | invalid: `-` alone, leading `.`, trailing `.` (e.g. `123.abc` yields number `123.` error); `.123` → unexpected `.` then number `123`; `12-3` → number `12` then number `-3`; `1e5` → number `1` then identifier `e5`; no scientific notation; resolved via `cast.ToFloat64` | `scanner.go:167-209,630-633`; `scanner_test.go:44-52` |
| Text | `'...'` or `"..."`; backslash escapes next rune | `\n`→LF, `\t`→TAB, `\r`→CR, `\\`→`\`, `\'`→`'`, `\"`→`"`; any other `\x` preserved as `\x` (backslash + char); both quote types may be escaped inside either string; unclosed → `invalid quoted text %q`; no backticks; empty `''`/`""` valid | `scanner.go:212-290`; `scanner_test.go:54-63`; `parser_test.go:60-100` |
| Sign operator | contiguous run of chars in `= ? ! > < ~` | must equal one of the 16 operators; `=!=` is scanned as one invalid run `invalid sign operator "=!=`; `!` alone invalid; no spaces required around operator | `scanner.go:367-396,635-643,676-699` |
| Join operator | contiguous run of `&` or `\|` | must equal exactly `&&` or `\|\|`; `&&\|\|` → `invalid join operator "&&\|\|"`; spaces not required | `scanner.go:399-428,646-648,701-711` |
| Unexpected | any other rune | error `unexpected character %q` | `scanner.go:130-137` |

Operator literals `scanner.go:27-45`:
`=`, `!=`, `~`, `!~`, `<`, `<=`, `>`, `>=`, `?=`, `?!=`, `?~`, `?!~`, `?<`, `?<=`, `?>`, `?>=`.
Join literals: `&&`, `||`.

### 2.3 Parser semantics / AST

- Parser is a 4-state flat machine: `stepBeforeSign → stepSign → stepAfterSign → StepJoin → stepBeforeSign` (`parser.go:33-118`).
- **No operator precedence in the AST.** `&&` and `||` produce a flat `[]ExprGroup`; each `ExprGroup` carries the join operator connecting it to the previous item (`Join` on following item; first item default `&&` is ignored when building) `parser.go:41-129`.
- Left/right operands may only be `Identifier`, `Text`, `Number`, or `Function` (`parser.go:83-104`).
- Errors: `ErrEmpty = "empty filter expression"`, `ErrIncomplete = "invalid or incomplete filter expression"`, grammar errors from parser like `expected left operand (identifier, function, text or number), got %q (%s)`, `expected a sign operator, got %q (%s)`, `expected right operand (identifier, function text or number), got %q (%s)`, `expected && or ||, got %q (%s)` (`parser.go:8-10,82-123`).
- Group tokens are handled before the step switch (`parser.go:67-80`): recursively parsed and appended as `ExprGroup{Join: join, Item: []ExprGroup}`; empty recursive result is skipped (but recursive Parse of empty text returns `ErrEmpty` first, so `()` errors). As a quirk, because this branch runs regardless of parser state, a group appearing where a right operand was expected (`a = (b = 1)`) is appended as a group and the dangling `a =` is dropped; do not rely on this; normal usage puts groups at expression boundaries. Standard accepted examples: `(a=1 && b=2) || (a=3 && b=4)`, `((a=1))`, nested arbitrary depth.
- Comments and whitespace are ignored completely and never appear in AST.
- Function calls can appear as left or right operands (`test() = 12`, `(a.b.c(1) = d.e.f(2)) || 1=2`) `parser_test.go:113-115`.

### 2.4 Cache and expression limits (`filter.go`)

- Module cache `parsedFilterData` (store with preallocated map) keyed by `raw + "/" + strconv.Itoa(maxExpressions)`, capped at 500 entries, stores parsed `[]fexpr.ExprGroup` only (not resolver results) `filter.go:29-31,94-114`.
- `BuildExpr` uses `DefaultFilterExprLimit` (200); `BuildExprWithLimit` accepts custom limit `filter.go:40-55`.
- Limit counts leaf `fexpr.Expr` nodes across nested groups; decremented before resolving each leaf; when `<= 0` returns `ErrFilterExprLimit = "max filter expressions limit reached"` `filter.go:119-145`; `provider.go:41`.
- Limit 0 rejects even `1=1`; negative behaves same. Tests `filter_test.go:285-312`: limit 6 accepts `(1=1 || 1=1) && (1=1 || (1=1 || 1=1)) && (1=1)`, limit 5 rejects.
- Empty AST after parse (`len(data)==0`) returns `fexpr.ErrEmpty` `filter.go:119-122`.

---

## 3. Placeholder Replacement `{:name}` in Filter Strings

`FilterData.BuildExpr(resolver, replacements...)` / `BuildExprWithLimit(..., replacements...)` performs **raw string substitution before fexpr parsing** `filter.go:56-92`.

| Value type of replacement map value | Rendered text | Source |
|---|---|---|
| `nil` | `null` | `filter.go:67-68` |
| `bool, float64/32, int/int64/int32/int16/int8, uint/uint64/uint32/uint16/uint8` | `cast.ToString(v)` (`true`/`false`, numeric literal) | `filter.go:69-70` |
| other value; `cast.ToStringE(v)` succeeds (e.g. `string`, `time.Time` via Stringer fmt `%v`) | `strconv.Quote(casted)` (Go double-quoted, escapes `\n`, `\t`, `\"`, `\\`, etc.) | `filter.go:71-83` |
| `cast.ToStringE` fails (slice/map/struct) | deterministic JSON (`json.Marshal(v, Deterministic(true))`), then `strconv.Quote(string(json))`; if JSON marshal fails returns `failed to serialize param %q: %w` | `filter.go:74-83`; test `filter_test.go:253-283` |

- For every key/value, replacement pair is `"{:" + key + "}"` → rendered replacement; all pairs are applied via `strings.NewReplacer` simultaneously in one pass (`filter.go:60-91`). Multiple `dbx.Params` maps are iterated in argument order; duplicate old strings resolve first registered pair (Go `strings.NewReplacer` semantics).
- Only keys matching `\w+` are normally useful (fexpr rejects `{` otherwise; dbx placeholder regex `\{:\w+\}`).
- Because the rendered value is re-parsed by fexpr as a text literal, strings are safely isolated from expression syntax. Test with exact substitutions `filter_test.go:206-250`:

| Param | Value | Resulting bound SQL literal (as seen in query log) |
|---|---|---|
| `test1` | `true` | `1` |
| `test2` | `false` | `0` |
| `test3` | `123.456` | `123.456` |
| `test4` | `nil` | `null` → equality renders `([[test4]] = '' OR [[test4]] IS NULL)` |
| `test5` | `""` | `''` → `([[test5]] = '' OR [[test5]] IS NULL)` |
| `test6` | `"simple"` | `'simple'` |
| `test7` | `'single_quotes'` | `'''single_quotes'''` (SQL single quotes doubled in log) |
| `test8` | `"double_quotes"` | `'"double_quotes"'` |
| `test9` | `"'\"quote_with_backslash\\"` | `'''"quote_with_backslash\'` |
| `test10` | `time.Date(2023,1,1,...)` | `'2023-01-01 00:00:00 +0000 UTC'` |
| `test11` | `[]string{"a", "'quote", "\"quote"}` | `'["a","''quote","\"quote"]'` |
| `test12` | `map[string]any{"a":123,"b":"quote\""}` | `'{"a":123,"b":"quote\""}'` |
| `test13` | `"a\nb"` | `'a\nb'` (actual newline in SQL log) |

- Provider/API path does not accept user `{:params}` (API calls `BuildExprWithLimit` with no replacements, and `{` is an invalid fexpr char); only internal calls like `FindRecordsByFilter(..., params...)` pass replacements `core/record_query.go:356-405`.

---

## 4. Filter Compilation Pipeline (`tools/search`)

### 4.1 `BuildExprWithLimit` flow

1. Apply placeholder replacements (§3).
2. Parse via `fexpr.Parse(raw)`; parse error returned directly; cache parsed AST `filter.go:94-116`.
3. `buildParsedFilterExpr(data, resolver, &maxExpressions)`:
   - Recursively build groups.
   - Expression items: check/decrement expression limit, then `resolveTokenizedExpr(item, resolver)`.
   - Join each built part with SQL `OR` when `group.Join == fexpr.JoinOr`, otherwise `AND`: `if group.Join == fexpr.JoinOr { op = "OR" } else { op = "AND" }` (`filter.go:151-159`). First item join is ignored.
   - Result is `concatExpr{separator: " "}` `filter.go:119-165`.
4. `concatExpr.Build`: filters nil/empty parts; if only 1 non-empty part and it does **not** contain substring `" AND "` or `" OR "` (case-insensitive) returns that part unchanged; otherwise returns `"(" + parts joined by single space + ")"` `filter.go:589-625`. Consequence: single simple comparison has no added parens; top-level/multi-condition gets one pair around whole flat sequence; nested groups add their own parens.
5. Resolvers build SQL strings with `dbx.Expression`; params merged into final query at `Build`/execute time (§4.10).

### 4.2 Token resolution

`resolveTokenizedExpr` resolves left then right (`filter.go:167-179`):

- On left/right resolve error **or** `Identifier == ""`: returns `invalid left operand %q - %v` / `invalid right operand %q - %v` using token literal and err (`<nil>` if err nil and identifier empty).
- Then `buildResolversExpr(lResult, expr.Op, rResult)`.

`resolveToken` `filter.go:273-332`:

| Token | Resolution |
|---|---|
| `TokenIdentifier` | 1) exact key in `identifierMacros` → placeholder `"{:t<8 random chars>}"`, param value macro result. 2) `fieldResolver.Resolve(literal)`. 3) If resolver returned error OR empty identifier: check `normalizedIdentifiers` case-insensitively: `"null"`→`"NULL"`, `"true"`→`"1"`, `"false"`→`"0"` (no params, `NullFallbackAuto`). 4) Otherwise return resolver result/err. |
| `TokenText` | placeholder `"{:t<8 random>}"`, `Params[random] = literal` (unescaped string from scanner). |
| `TokenNumber` | placeholder `"{:t<8 random>}"`, `Params[random] = cast.ToFloat64(literal)`. |
| `TokenFunction` | lookup exact `token.Literal` in `TokenFunctions`; unknown → `unknown function %q`; `args, _ := token.Meta.([]fexpr.Token)`; invokes function with callback resolving each arg via `resolveToken(arg, fieldResolver)`. |

- Placeholder random suffix uses `security.PseudorandomString(8)`; names are `t` + 8 chars for operand literals/macros; static request values use `f` + 10 chars (`record_field_resolver.go:377`); body modifiers use `infoLower<field><8>`, `dataEach<8>`, `mmdataEach<8>`, `@changed@<field><8>` (`runner.go:292,312,348,368`). Names must be `\w+` for dbx.
- Macros are checked **before** field resolver (so a field named `@now` cannot override macro).
- Normalized literals only used as fallback if resolver fails/empty; a real field named `true`/`null` wins if resolver resolves it.
- Resolver results (see §5): `Identifier`, `NullFallback` (`Auto=0`, `Disabled=1`, `Enforced=2`), `Params`, optional `MultiMatchSubQuery`, optional `AfterBuild` `simple_field_resolver.go:13-45`.

### 4.3 Operator → base SQL templates

`buildResolversExpr` `filter.go:181-262`. `mergeParams(a,b)` returns new map with left then right (right overwrites duplicate keys) `filter.go:478-490`.

| Operators (regular + `?` any variants) | Base SQL | Params |
|---|---|---|
| `=`, `?=` | `resolveEqualExpr(true, left, right)` (see §4.4) | merged |
| `!=`, `?!=` | `resolveEqualExpr(false, left, right)` | merged |
| `~`, `?~` | if `len(right.Params) == 0`: `left LIKE ('%' \|\| right \|\| '%') ESCAPE '\'` with left.Params; else `left LIKE right ESCAPE '\'` with `merge(left.Params, wrapLikeParams(right.Params))` | see §4.5 |
| `!~`, `?!~` | same with `NOT LIKE` | see §4.5 |
| `<`, `?<` | `left < right` | merged |
| `<=`, `?<=` | `left <= right` | merged |
| `>`, `?>` | `left > right` | merged |
| `>=`, `?>=` | `left >= right` | merged |
| unknown (custom AST impossible) | error `unknown expression operator %q` | |

`ESCAPE '\'` in SQL (single backslash character). Note `?` variants use identical base comparison SQL; the only difference is skipping multi-match wrapping (§4.7) — joins are still registered by the resolver, so optional/any semantics come from LEFT JOIN + DISTINCT rows.

### 4.4 Equality / null / empty string normalization (`resolveEqualExpr`)

`filter.go:340-459`. This is critical to match exact SQL.

Let:

- `equal=true`: `equalOp="="`, `nullEqualOp="IS"`, `concatOp="OR"`, `nullExpr="IS NULL"`.
- `equal=false`: `equalOp="IS NOT"`, `nullEqualOp="IS NOT"`, `concatOp="AND"`, `nullExpr="IS NOT NULL"`.
- `isEmptyIdentifier(r)`: `strings.ToLower(r.Identifier)` in `{"", "null", "''", "\"\"", "``"}` (`filter.go:452-459`).
- `hasEmptyParamValue(r)`: any param value is `nil` or string `""` (`filter.go:424-437`).
- `isLeftEmpty = isEmptyIdentifier(left) || (left.NullFallback == Auto && len(left.Params) == 1 && hasEmptyParamValue(left))`; same right (`filter.go:366-370`).
- `isKnownNonEmptyIdentifier(r)`: false if `r.NullFallback == Enforced`; true if lower identifier in `{"1","0","false","true"}`; else `len(r.Params) > 0 && !hasEmptyParamValue(r) && !isEmptyIdentifier(r)` (`filter.go:439-450`).

Algorithm order (first matching branch wins):

1. **Disabled null fallback**: if `left.NullFallback == Disabled || right.NullFallback == Disabled`:
   ```sql
   <left.Identifier> IS/IS NOT <right.Identifier>
   ```
   using `nullEqualOp` (`IS` for `=`, `IS NOT` for `!=`), merged params. (JSON extract operands and geoDistance use Disabled; note `= ''` becomes `IS {:param}` when right is a text literal because right is placeholder with param `""`, while `= null` becomes `IS NULL`.)
2. **Both empty**: `'' <equalOp> ''` → `'' = ''` or `'' IS NOT ''`, merged params.
3. **At least one known non-empty**: replace an empty side's identifier with `''`; emit `<leftIdentifier> <equalOp> <rightIdentifier>` with `equalOp` (`=` or `IS NOT`), merged params. (So non-empty vs `null`/empty becomes `= ''` or `IS NOT ''`, not null-safe branch.)
4. **Left empty only**:
   - equal: `('' = <right> OR <right> IS NULL)`
   - not equal: `('' IS NOT <right> AND <right> IS NOT NULL)`
   (merged params; exactly formatted as `('' %s %s %s %s %s)`)
5. **Right empty only**:
   - equal: `(<left> = '' OR <left> IS NULL)`
   - not equal: `(<left> IS NOT '' AND <left> IS NOT NULL)`
6. **Fallback**:
   ```sql
   COALESCE(<left>, '') = COALESCE(<right>, '')
   -- or
   COALESCE(<left>, '') IS NOT COALESCE(<right>, '')
   ```

Examples (verbatim tests):

| Filter | SQL | Source |
|---|---|---|
| `'' = null && null != ''` | `('' = '' AND '' IS NOT '')` | `filter_test.go:56-61` |
| `test4_sub = null` (in complex expr) | `([[test4_sub]] = '' OR [[test4_sub]] IS NULL)` | `filter_test.go:126-130` |
| `test2 != null` | `(test2 IS NOT '' AND test2 IS NOT NULL)` | `provider_test.go:350-356` |
| `test2 != false` | `[[test2]] IS NOT 0` | `filter_test.go:131-136` |
| `null = test3` | `('' = [[test3]] OR [[test3]] IS NULL)` | `filter_test.go:131-136` |
| `null != test4_sub` | `('' IS NOT [[test4_sub]] AND [[test4_sub]] IS NOT NULL)` | `filter_test.go:131-136` |
| `test1 = test2` (both columns, Auto) | `COALESCE([[test1]], '') = COALESCE([[test2]], '')` | `filter_test.go:138-142` |
| `test1 = 'lorem'` (non-empty param) | `[[test1]] = {:t...}` | branch 3 |
| `test5.a = test5.b` (simple JSON resolver Disabled) | `JSON_EXTRACT([[test5]], '$.a') IS JSON_EXTRACT([[test5]], '$.b')` | `filter_test.go:98-103` |
| `json_object = ''` (Record resolver JSON field Disabled) | `(CASE WHEN json_valid(...) THEN JSON_EXTRACT(...,'$') ELSE ... END) IS {:t...}` (param value `""`) | `record_field_resolver_test.go:639-650` |
| `json_object = null` | `<JSON extract expr> IS NULL` | `record_field_resolver_test.go:639-650` |
| `json_object != true` | `<JSON extract expr> IS NOT 1` | `record_field_resolver_test.go:639-650` |
| `strftime('%Y-%m', '2026-01-01') = ''` | `((strftime({:t...},{:t...}) = '' OR strftime({:t...},{:t...}) IS NULL))` | `record_field_resolver_test.go:659-665` |
| `strftime('%Y-%m', rel_one.created) = true` | `strftime({:t...},[[demo5-rel_one.created]]) = 1` | `record_field_resolver_test.go:666-672` |

Note in `record_field_resolver_test.go:639-650` `json_object = json_object` emits `... IS ...` because both sides Disabled, not COALESCE.

### 4.5 `~` / `!~` LIKE wrapping and escaping

`filter.go:193-206,492-567`.

- **Right operand has params** (text/number/macro/static field/function result): call `wrapLikeParams(right.Params)`:
  - For each param value: `vStr := cast.ToString(v)`.
  - If `!containsUnescapedChar(vStr, '%')`: escape unescaped chars `\`, `%`, `_` by prefixing `\` (existing preceding `\` is not doubled), then wrap as `"%" + escaped + "%"`.
  - If `vStr` already contains an **unescaped** `%`: leave the string completely unchanged (no added `%`, no escaping of `_`/`\`).
  - `containsUnescapedChar`: `%` is considered escaped only when immediately preceded by `\`; `\\` resets escape state so `\\%` counts as unescaped `%` (`filter.go:551-567`).
  - `escapeUnescapedChars` scans right-to-left inserting `\` before any escape char not already preceded by `\`, including beginning-of-string (`filter.go:512-549`).
- **Right operand has no params** (a column identifier or `NULL`): SQL concatenates with `%`:
  `left LIKE ('%' || right || '%') ESCAPE '\'` (or `NOT LIKE`). Note right identifier may be `NULL`; SQL semantics then yield NULL.
- **SQL comparison does not use COALESCE**; `NULL LIKE ...` is NULL/false-ish in SQLite.

Verbatim wrapping test table (`filter_test.go:332-379`; actual query log SQL):

| Right param value | Rendered SQLite LIKE pattern |
|---|---|
| `abc` | `'%abc%'` |
| `ab%c` | `'ab%c'` |
| `ab\%c` | `'%ab\%c%'` |
| `%ab\%c` | `'%ab\%c'` |
| `ab\\%c` (`ab` + two backslashes + `%c`) | `'ab\\%c'` |
| `ab\\\%c` | `'%ab\\\%c%'` |
| `ab_c` | `'%ab\_c%'` |
| `ab\_c` | `'%ab\_c%'` |
| `%ab_c` | `'%ab_c'` |
| `ab\c` | `'%ab\\c%'` |
| `_ab\c_` | `'%\_ab\\c\_%'` |
| `ab\c%` | `'ab\c%'` |
| `a<LF>b\` | `'%a<LF>b\\%'` |

All with suffix `ESCAPE '\'`. Verbatim full expected query: `filter_test.go:375-376`.

Other verbatim LIKE examples (`filter_test.go:63-97`):

```sql
-- test1 ~ test2
[[test1]] LIKE ('%' || [[test2]] || '%') ESCAPE '\'
-- 'lorem' ~ test1
{:t...} LIKE ('%' || [[test1]] || '%') ESCAPE '\'
-- test1 ~ 'lorem'   (param value "%lorem%")
[[test1]] LIKE {:t...} ESCAPE '\'
-- test1 !~ test2
[[test1]] NOT LIKE ('%' || [[test2]] || '%') ESCAPE '\'
-- 'lorem' !~ test1
{:t...} NOT LIKE ('%' || [[test1]] || '%') ESCAPE '\'
-- test1 !~ 'lorem'
[[test1]] NOT LIKE {:t...} ESCAPE '\'
-- test3 ~ '%%example' (contains unescaped %, passed unchanged "%%example")
[[test3]] LIKE {:t...} ESCAPE '\'
```

### 4.6 Multi-match (one-to-many) EXISTS subqueries

Resolver marks multi-match when a field path crosses a multiple relation / multi-valued field / `@collection` / body relation etc. `ResolverResult.MultiMatchSubQuery` is a `*MultiMatchSubquery` (`multi_match_subquery.go:19-27`).

`buildResolversExpr` multi-match augmentation (`filter.go:221-251`):

- Skipped entirely when `op` is any of the `?` operators (`?= ?!= ?~ ?!~ ?< ?<= ?> ?>=`) `filter.go:461-476`.
- Both left and right have `MultiMatchSubQuery` → `dbx.Enclose(dbx.And(baseExpr, &manyVsManyExpr{...}))` → SQL `((baseExpr) AND (NOT EXISTS (...)))` (parentheses per dbx).
- Only left has it → `manyVsOneExpr{nullFallback: left.NullFallback, subQuery: left.MultiMatchSubQuery, op, otherOperand: right, inverse:false}`.
- Only right has it → `manyVsOneExpr{nullFallback: right.NullFallback, subQuery: right.MultiMatchSubQuery, op, otherOperand: left, inverse:true}`.

**`manyVsOneExpr.Build`** `filter.go:690-738`:

```sql
NOT EXISTS (SELECT 1 FROM (<subQuery>) {{__sm<8 random>}} WHERE NOT (<comparison>))
```

where `r1 = {NullFallback: nullFallback, Identifier: "[[<alias>.multiMatchValue]]", AfterBuild: dbx.Not}`, `r2 = {Identifier: other.Identifier, Params: other.Params}`.
- `inverse=false`: `comparison = buildResolversExpr(r1, op, r2)`
- `inverse=true`: `comparison = buildResolversExpr(r2, op, r1)`
- `AfterBuild: dbx.Not` wraps comparison as `NOT (<sql>)` inside WHERE.
- Effect: ordinary op `=` requires **all** related rows to satisfy, combined with main joined row condition ensuring at least one; `?=` means "at least one" (no EXISTS wrapper, LEFT JOIN row expansion + DISTINCT).

**`manyVsManyExpr.Build`** `filter.go:629-679`:

```sql
NOT EXISTS (SELECT 1 FROM (<leftSubQuery>) {{__ml<8>}} LEFT JOIN (<rightSubQuery>) {{__mr<8>}} WHERE NOT (<comparison of __ml.multiMatchValue vs __mr.multiMatchValue>))
```

- Aliases `__ml` + 8 random, `__mr` + 8 random.
- Arguments to `buildResolversExpr`: left identifier `[[__ml.multiMatchValue]]`, right identifier `[[__mr.multiMatchValue]]` with `AfterBuild: dbx.Not`, NullFallbacks preserved from operands.
- If either subquery missing → `0=1`; nested build error → `0=1`.

**`MultiMatchSubquery.Build`** `multi_match_subquery.go:32-69`:

If any of `TargetTableAlias`, `FromTableName`, `FromTableAlias` empty → `0=1`. Otherwise:

```sql
SELECT <QuoteColumnName(ValueIdentifier)> as [[multiMatchValue]]
FROM <QuoteTableName(FromTableName)> <QuoteTableName(FromTableAlias)>
LEFT JOIN <QuoteTableName(j.TableName)> <QuoteTableName(j.TableAlias)> [ON <j.On.Build>] ...
WHERE <QuoteColumnName(FromTableAlias+".id")> = <QuoteColumnName(TargetTableAlias+".id")>
```

- Each join rendered `LEFT JOIN ...`; joins separated by single space; `ON` omitted if nil; it **mutates parent params** by merging `m.Params` (or uses `m.Params` if params nil) `multi_match_subquery.go:37-44`.
- Test exact output `multi_match_subquery_test.go:21-50`:

```sql
SELECT ({:mm},{:external}) as [[multiMatchValue]] FROM `test_FromTableName` `test_FromTableAlias` LEFT JOIN `join_table1` `join_alias1` LEFT JOIN `join_table2` `join_alias2` ON 123={:join} WHERE `test_FromTableAlias`.`id` = `test_TargetTableAlias`.`id`
```

params become `{"external":"test_external","join":"test_join","mm":"test_mm"}`.

**Verbatim one-to-many examples** (from `record_field_resolver_test.go`):

- Base setup for multi-match subquery (demo4 base alias `demo4`, subquery FROM `__mm-demo4` target `demo4.id`):
  - filter `self_rel_many.self_rel_one > true` → main: `(([[demo4-self_rel_many.self_rel_one]] > 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-demo4-self_rel_many.self_rel_one]] as [[multiMatchValue]] FROM `demo4` `__mm-demo4` LEFT JOIN json_each(...) `__mm-demo4-self_rel_many-je` LEFT JOIN `demo4` `__mm-demo4-self_rel_many` ON [[__mm-demo4-self_rel_many.id]] = [[__mm-demo4-self_rel_many-je.value]] WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] > 1))))` (`record_field_resolver_test.go:253-259`).
  - `?` variant `self_rel_many.self_rel_one ?> true` has only `LEFT JOIN ... WHERE [[demo4-self_rel_many.self_rel_one]] > 1` with no NOT EXISTS `record_field_resolver_test.go:246-252`.
  - many-vs-many `select_many:each ?< select_one:each` → no EXISTS, direct comparison `[[__je-demo1-select_many.value]] < [[__je-demo1-select_one.value]]` `record_field_resolver_test.go:549-556`.
  - many-vs-many `select_many:each = @request.body.select_many:each` → `(([[__je-demo1-select_many.value]] = [[__dataEach_je-select_many.value]]) AND (NOT EXISTS (SELECT 1 FROM (...) {{__mlTEST}} LEFT JOIN (...) {{__mrTEST}} WHERE NOT (COALESCE([[__mlTEST.multiMatchValue]], '') = COALESCE([[__mrTEST.multiMatchValue]], '')))))` `record_field_resolver_test.go:549-556`.

### 4.7 `AfterBuild` transformations

Applied after operator SQL and multi-match wrapping: `if left.AfterBuild != nil { expr = left.AfterBuild(expr) }`, then right `filter.go:253-259`.

Used by:

1. **Auth email visibility**: when resolving `email` on an auth collection with `!allowHiddenFields`, `result.AfterBuild = func(expr) { return dbx.Enclose(dbx.And(expr, dbx.NewExp("[[<alias>.emailVisibility]] = TRUE"))) }` `runner.go:829-838` → `((<expr>) AND ([[alias.emailVisibility]] = TRUE))`.
   - `email > true` (users, allowHidden=false) → `((( [[users.email]] > 1) AND ([[users.emailVisibility]] = TRUE)))` (full query in `record_field_resolver_test.go:393-399`).
   - mixed `id > true || email > true || email:lower > false` → each email branch wrapped individually; `record_field_resolver_test.go:407-413`.
2. **`:changed` modifier**: `ResolverResult.Identifier` is a unique sentinel placeholder `@changed@<name><8 random>`, `NullFallback: Disabled`, no params; `AfterBuild` returns `&replaceWithExpression{placeholder, old: expr, new: aliasExpr}`, which does `strings.ReplaceAll(old.Build(...), placeholder, new.Build(...))` `runner.go:282-307`, `record_field_resolver_replace_expr.go:22-31`. `aliasExpr` is built recursively from `FilterData("@request.body.<name>:isset = true && @request.body.<name> != <name>")`.
   - Test `@request.body.number:changed = false && @request.body.email:changed = true && @request.body.number:changed = @request.body.select_many:changed` (`record_field_resolver_test.go:622-630`):
     ```
     ((TRUE = 1 AND {:TEST} IS NOT [[demo1.number]]) IS 0 AND
      (FALSE = 1 AND ('' IS NOT [[demo1.email]] AND [[demo1.email]] IS NOT NULL)) IS 1 AND
      (TRUE = 1 AND {:TEST} IS NOT [[demo1.number]]) IS (TRUE = 1 AND {:TEST} IS NOT [[demo1.select_many]]))
     ```
     (number/select_many present in body → isset TRUE; email missing → isset FALSE; equality with `false` normalized `0` and `true` `1`; NullFallback Disabled on changed sentinel makes `IS`/`IS NOT` direct.)
3. **`strftime` multi-match**: `Result.MultiMatchSubQuery` gets its `ValueIdentifier` rewritten to `strftime(...)` over the subquery value expression (see §4.9).

### 4.8 Identifier macros (`@now`, etc.)

`identifier_macros.go:15-135`; exact tested values with `timeNow = 2023-02-03 04:05:06.000000007 UTC` `identifier_macros_test.go:15-32`. All use `timeNow().UTC()`; DateTime formatting `"2006-01-02 15:04:05.000Z"` (millisecond precision, UTC) `tmp/pocketbase/tools/types/datetime.go:11-12,100-106`.

| Macro | Value / SQL param value | Test expected |
|---|---|---|
| `@now` | `types.ParseDateTime(nowUTC).String()` | `"2023-02-03 04:05:06.000Z"` |
| `@yesterday` | UTC now `AddDate(0,0,-1)` formatted | `"2023-02-02 04:05:06.000Z"` |
| `@tomorrow` | UTC now `AddDate(0,0,1)` formatted | `"2023-02-04 04:05:06.000Z"` |
| `@second` | `nowUTC.Second()` int | `6` |
| `@minute` | `nowUTC.Minute()` int | `5` |
| `@hour` | `nowUTC.Hour()` int | `4` |
| `@day` | `nowUTC.Day()` int | `3` |
| `@month` | `int(nowUTC.Month())` | `2` |
| `@weekday` | `int(nowUTC.Weekday())` Go weekday (Sunday=0) | `5` for Fri 2023-02-03 |
| `@year` | `nowUTC.Year()` int | `2023` |
| `@todayStart` | `time.Date(y,m,d,0,0,0,0,UTC)` formatted | `"2023-02-03 00:00:00.000Z"` |
| `@todayEnd` | `time.Date(y,m,d,23,59,59,999999999,UTC)` formatted | `"2023-02-03 23:59:59.999Z"` |
| `@monthStart` | `time.Date(y,m,1,0,0,0,0,UTC)` formatted | `"2023-02-01 00:00:00.000Z"` |
| `@monthEnd` | `time.Date(y,m,1,23,59,59,999999999,UTC).AddDate(0,1,-1)` formatted | `"2023-02-28 23:59:59.999Z"` |
| `@yearStart` | `time.Date(y,1,1,0,0,0,0,UTC)` formatted | `"2023-01-01 00:00:00.000Z"` |
| `@yearEnd` | `time.Date(y,12,31,23,59,59,999999999,UTC)` formatted | `"2023-12-31 23:59:59.999Z"` |

Macros resolve to a placeholder with a param (`filter.go:278-289`); DateTime parse failure unlikely → error `"<macro>: %w"`. Tests: `filter_test.go:104-124` (14 macros in one expression → each `[[col]] > {:t...}` with random param; nested groups parens).

### 4.9 Filter functions (`TokenFunctions`)

Only two registered functions: `geoDistance`, `strftime` `token_functions.go:13-185`.

#### `geoDistance(lonA, latA, lonB, latB)`

- Exactly 4 args, else `[geoDistance] expected 4 arguments, got %d`.
- Each arg token must be `TokenIdentifier` or `TokenNumber`, else `[geoDistance] argument %d must be an identifier or number` (0-based index).
- Resolve each via callback; error wrapped `[geoDistance] failed to resolve argument %d: %w`.
- Result `NullFallback: Disabled`; identifier template (exact):
  ```sql
  (6371 * acos(min(1, max(-1, cos(radians(<latA>)) * cos(radians(<latB>)) * cos(radians(<lonB>) - radians(<lonA>)) + sin(radians(<latA>)) * sin(radians(<latB>))))))
  ```
  Params merged in arg order `lonA, latA, lonB, latB`; arg order is `(lonA, latA, lonB, latB)` despite SQL naming.
- Does **not** propagate arg `MultiMatchSubQuery`/AfterBuild; comment notes no match-all constraint for multiple relation args (at-least-one semantics when such filter passes) `token_functions.go:17-27`.
- Test `geoDistance(1,2,3,4) < 567` → `(6371 * acos(min(1, max(-1, cos(radians({:TEST})) * cos(radians({:TEST})) * cos(radians({:TEST}) - radians({:TEST})) + sin(radians({:TEST})) * sin(radians({:TEST})))))) < {:TEST}` `filter_test.go:143-148`.
- Exec tests expected distances `17.89`, `0.00`, `0.00` for given coords `token_functions_test.go:181-240`; clamping `min(1,max(-1,...))` avoids acos domain rounding errors (`token_functions.go:52-59`).

#### `strftime(format, [timeValue, modifier1, ...])`

- Arg count: `<1` → `[strftime] expected at least 1 arguments, got %d`; `>10` → `[strftime] too many arguments (max allowed 10, got %d)`.
- Arg 0 must be `TokenText`, else `[strftime] expects the first argument to be a format string`; resolve; error `[strftime] failed to resolve format argument: %w`.
- If only 1 arg: `formatArgResult.NullFallback = Enforced; formatArgResult.Identifier = "strftime(" + formatIdentifier + ")"`; return. Test `strftime({:format})` `token_functions_test.go:315-326`.
- Arg 1 allowed token types `Text`, `Identifier`, `Number`, else `[strftime] expects the second argument to be of a valid time-value type`; resolve error `[strftime] failed to resolve time-value argument: %w`.
- Args 2+ must each be `TokenText`, else `[strftime] invalid modifier argument %d - can be only string` (0-based modifier index); resolve error `[strftime] failed to resolve modifier argument %d: %w`.
- Build result `NullFallback: Enforced`, `Params: {}`; identifiers `[format, time, modifiers...]`, each param merged via `concatUniqueParams` (error `conflicting param key %s` if same key with different value) `token_functions.go:187-198`.
- Identifier: `"strftime(" + strings.Join(identifiers, ",") + ")"` (no spaces). Tests 4-arg → `strftime({:format},{:time},{:m1},{:m2})` with params; 10 args limit accepted; 11 rejected `token_functions_test.go:444-513`.
- Multi-match propagation: if `timeValueArgResult.MultiMatchSubQuery != nil`: set `identifiers[1] = subquery.ValueIdentifier`; assign `result.MultiMatchSubQuery = subquery`; set `subquery.ValueIdentifier = "strftime(" + join(identifiers) + ")"`; merge result params into subquery params (`concatUniqueParams`) `token_functions.go:171-181`. Test `strftime('%Y-%m', rel_many.created) = true` generates subquery selecting `strftime({:TEST},[[__mm-demo5-rel_many.created]]) as [[multiMatchValue]]` and outer main comparison `strftime({:TEST},[[demo5-rel_many.created]]) = 1` `record_field_resolver_test.go:674-679`.
- SQLite `strftime` semantics apply; exec test `strftime('%Y-%m', '2026-01-02 01:02:03.456Z', '+1 years', '+5 months')` → `"2027-06"` `token_functions_test.go:543-585`.

### 4.10 Parameter binding and SQL token rewriting (dbx)

`tmp/dbx/db.go:299-322`, `tmp/dbx/query.go:369-383`:

| Syntax in generated SQL | Meaning at query finalization |
|---|---|
| `{:name}` (`regexp \{:\w+\}`) | replaced by driver placeholder (sqlite: `?`) in order of appearance; `name` looked up in bound `Params` map; missing → execution error `Named parameter not found: <name>` |
| `[[identifier]]` (`[[\w\-\. ]+]`) | `db.QuoteColumnName(identifier)`; contains `(`/`{{`/`[[` → unchanged; splits last `.` into table prefix quoted via QuoteTableName and simple column quoted (sqlite backticks, base builder double quotes); `*` left unquoted |
| `{{table}}` (`{{\w\-\. }+}`) | `db.QuoteTableName(table)`; contains `(`/`{{` → unchanged; splits `.` schema parts (sqlite backticks) |

- `Query.Build`/`SelectQuery.Build` builds original SQL (`q.sql`) and computes `rawSQL` via `processSQL`; `Query.SQL()` returns original pre-rewrite SQL; tests inspect this `q.sql`. Query logs (`logSQL`) substitute params textually into `q.sql` for logging only (strings wrapped `'...'` with `'` doubled) `query.go:95-100,138-156`.
- Expression `.Build(db, params)` doesn't do placeholders; `dbx.Exp.Build` copies `e.params` into the root `params` map `expression.go:163-172`; `MultiMatchSubquery.Build` also merges into root params; later builds can overwrite same key (random names avoid collisions; `HashExp`/`InExp` use `p<len(params)>` keys at build time).
- `SelectQuery.AndWhere(e)` wraps `And(s.where,e)`; `AndOrExp.Build` skips nil/empty, returns single part bare, otherwise `"(" + parts joined ") AND (" + ")"`; `NotExp` → `NOT (<sql>)`; `Enclose` → `(<sql>)`; `InExp` empty → `0=1`; single value → `col={:pN}` (or `<>`), multiple → `col IN ({:pN}, ...)`; `HashExp` keys sorted alphabetically, nil → `col IS NULL`, slice → `IN`, default `col={:pN}` `expression.go:53-298,360-421`. `SelectQuery` `AndOrderBy` appends; `BuildOrderBy` regex extracts trailing ` ASC`/` DESC` and quotes column expression accordingly; `BuildOrderByAndLimit` emits `LIMIT n` / `OFFSET m`; if `limit < 0 && offset > 0` uses `LIMIT 9223372036854775807` `query_builder.go:221-263`.

### 4.11 Search/filter error catalog

Errors returned from `search` / `fexpr` / resolvers (plain Go errors; API wraps as generic 400, see §1.3):

| Error string | Origin |
|---|---|
| `search query is not set` / `EmptyQuery` | Provider.Exec with nil query `provider.go:39,231-233` |
| `max sort expressions limit reached` | `provider.go:40,253-255` |
| `max filter expressions limit reached` | `provider.go:41`, `filter.go:132-136` |
| `max filter length limit reached` | `provider.go:42,240-242` |
| `max sort field length limit reached` | `provider.go:43,256-259` |
| `empty filter expression` (`fexpr.ErrEmpty`) | empty/whitespace/comment-only filter `filter.go:120-122`, `parser.go:8` |
| `invalid or incomplete filter expression` | parser incomplete `parser.go:9,121-127` |
| `invalid comment` | single `/` `scanner.go:294-315`, `parser.go:10` |
| `unexpected character %q` | scanner `scanner.go:137` |
| `invalid quoted text %q` | unterminated string `scanner.go:280-287` |
| `invalid identifier %q` | ends `.`/`:`, lone `@`/`_`/`#` `scanner.go:356-363,714-722` |
| `invalid number %q` | lone `-`, leading/trailing `.` `scanner.go:199-208` |
| `invalid sign operator %q` | bad run of sign chars `scanner.go:388-395` |
| `invalid join operator %q` | bad run of `&`/`\|` `scanner.go:420-427` |
| `invalid formatted group - missing %d closing bracket(s)` | missing `)` `scanner.go:477-481` |
| `expected left operand (identifier, function, text or number), got %q (%s)` / `expected a sign operator, got %q (%s)` / `expected right operand (identifier, function text or number), got %q (%s)` / `expected && or \|\|, got %q (%s)` | `parser.go:84-111` |
| `max nested function arguments reached (max: 3)` | function depth `scanner.go:334-343` |
| `invalid function name %q` | function name invalid `scanner.go:339-341` |
| `expected comma after the last argument in function %q` / `unexpected comma in function %q` / `unsupported argument character %q in function %q` / `invalid or incomplete function %q (expected ')')` | `scanner.go:532-576` |
| `failed to serialize param %q: %w` | placeholder replacement JSON fallback `filter.go:76-80` |
| `invalid left operand %q - %v` / `invalid right operand %q - %v` | `filter.go:169-176` |
| `unknown expression operator %q` | `filter.go:217-219` |
| `unknown function %q` | `filter.go:319-323` |
| `unsupported token type %q` | `filter.go:331` |
| `failed to resolve field %q` | SimpleFieldResolver not allowed `simple_field_resolver.go:89-91`; Record resolver allowed check `runner.go:73-75`, load collection failure `runner.go:452-455`, missing prop `runner.go:508-511` |
| `the runner was already used` | internal runner reuse `runner.go:68-71` |
| `invalid @collection field path in %q` | `runner.go:164-167` |
| `failed to load collection %q from field path %q` | `runner.go:172-175` |
| `failed to load back relation field %q collection` / `missing back relation field %q` / `invalid back relation field %q` / `failed to initialize back relation field %q` / `invalid collection reference of a back relation field %q` | `runner.go:514-551` |
| `%q fields can be accessed only when allowHiddenFields is enabled or by superusers` | registerJoin ListRule nil `record_field_resolver.go:409-420` |
| `failed to build %q ListRule join subquery filter expression: %w` | `record_field_resolver.go:182-185` |
| `non-filterable field %q` / `non-filterable back relation field %q` | `runner.go:464-466,537-539,757-759` |
| `field %q is not a valid relation` / `failed to initialize relation field %q` / `failed to load field %q collection` | `runner.go:642-656` |
| `max nested relations reached for field %q` | `runner.go:499-501` |
| `unknown field %q` | finalize `runner.go:749-755` |
| `failed to initialize data relation field %q` / `failed to load collection %q from data field %q` | `runner.go:385-394` |
| `field %q doesn't support multivalue operations` | body `:length`/`:each` on non MultiValuer `runner.go:322-326,336-340` |
| `cannot serialize the data for field %q` | body `:each` json marshal error `runner.go:343-346` |
| `unknown modifier in %q` / `invalid modifier sequence %s:%s` | `record_field_resolver.go:574-592`, `runner.go:366-369` |
| `[geoDistance] ...` / `[strftime] ...` / `conflicting param key %s` | §4.9 |
| `invalid sort field %q` | `sort.go:37-44` |
| `invalid key path - missing key %q` / `invalid key path - invalid or missing array index %q` / `expected map or array, got %#v` / `at least one key should be provided` / `at least one path key should be provided` | static request path extraction `record_field_resolver.go:306-309,453-572` (logged/debug and converted to NULL/FALSE for `@request.*` fields) |

### 4.12 Filter test examples (verbatim, `filter_test.go`)

Resolvers used: `search.NewSimpleFieldResolver("test1","test2","test3", "^test4_\\w+$", "^test5\\.[\\w\\.\\:]*\\w+$")`. In expected patterns below `{:TEST}` and `{{...TEST}}` stand for `{:t<8 alnum>}` / `{{<alias>8 alnum}}`; the test replaces substring `TEST` with regex `\w+` (`filter_test.go:164-178`).

| Filter input | Expected SQL pattern verbatim |
|---|---|
| `test1 > 1` | `[[test1]] > {:TEST}` |
| `'' = null && null != ''` | `('' = '' AND '' IS NOT '')` |
| `test1 ~ test2` | `[[test1]] LIKE ('%' \|\| [[test2]] \|\| '%') ESCAPE '\'` |
| `'lorem' ~ test1` | `{:TEST} LIKE ('%' \|\| [[test1]] \|\| '%') ESCAPE '\'` |
| `test1 ~ 'lorem'` | `[[test1]] LIKE {:TEST} ESCAPE '\'` |
| `test1 !~ test2` | `[[test1]] NOT LIKE ('%' \|\| [[test2]] \|\| '%') ESCAPE '\'` |
| `test5.a = test5.b \|\| test5.c != test5.d` | `(JSON_EXTRACT([[test5]], '$.a') IS JSON_EXTRACT([[test5]], '$.b') OR JSON_EXTRACT([[test5]], '$.c') IS NOT JSON_EXTRACT([[test5]], '$.d'))` |
| `((test1 > 1) \|\| (test2 != 2)) && test3 ~ '%%example' && test4_sub = null` | `(([[test1]] > {:TEST} OR [[test2]] IS NOT {:TEST}) AND [[test3]] LIKE {:TEST} ESCAPE '\' AND ([[test4_sub]] = '' OR [[test4_sub]] IS NULL))` |
| `test1=true && test2 != false && null = test3 \|\| null != test4_sub` | `([[test1]] = 1 AND [[test2]] IS NOT 0 AND ('' = [[test3]] OR [[test3]] IS NULL) OR ('' IS NOT [[test4_sub]] AND [[test4_sub]] IS NOT NULL))` |
| `(test1 = test2 \|\| test2 != test3) && (test2 ~ 'example' \|\| test2 !~ '%%abc') && 'switch1%%' ~ test1 && 'switch2' !~ test2 && test3 > 1 && test3 >= 0 && test3 <= 4 && 2 < 5` | `((COALESCE([[test1]], '') = COALESCE([[test2]], '') OR COALESCE([[test2]], '') IS NOT COALESCE([[test3]], '')) AND ([[test2]] LIKE {:TEST} ESCAPE '\' OR [[test2]] NOT LIKE {:TEST} ESCAPE '\') AND {:TEST} LIKE ('%' \|\| [[test1]] \|\| '%') ESCAPE '\' AND {:TEST} NOT LIKE ('%' \|\| [[test2]] \|\| '%') ESCAPE '\' AND [[test3]] > {:TEST} AND [[test3]] >= {:TEST} AND [[test3]] <= {:TEST} AND {:TEST} < {:TEST})` |
| `geoDistance(1,2,3,4) < 567` | `(6371 * acos(min(1, max(-1, cos(radians({:TEST})) * cos(radians({:TEST})) * cos(radians({:TEST}) - radians({:TEST})) + sin(radians({:TEST})) * sin(radians({:TEST})))))) < {:TEST}` |

---

## 5. Field Resolution

### 5.1 `SimpleFieldResolver`

`simple_field_resolver.go:60-124`; tests `simple_field_resolver_test.go:46-87`.

- `NewSimpleFieldResolver(allowedFields ...string)`: each entry is an exact string, or regex if both begins `^` and ends `$` (`tools/list/list.go:43-76`). Empty `allowedFields` list → all fields allowed.
- `Resolve(field)`:
  1. If `!ExistInSliceWithRegex(field, allowedFields)` → error `failed to resolve field %q`.
  2. `parts := strings.Split(field, ".")`.
  3. Single part (`len==1`): `Identifier = "[[" + inflector.Columnify(parts[0]) + "]]"`, NullFallback Auto, no params.
  4. Multi part: treated as JSON path: start `"$"`; for each `parts[1:]`, if `strconv.Atoi(part)` succeeds append `[`+Columnify(part)+`]`, else append `.`+Columnify(part); `Identifier = "JSON_EXTRACT([[" + Columnify(parts[0]) + "]], '<jsonPath>')"`; `NullFallback = Disabled`; no params.
- `UpdateQuery` no-op. Tests: `""`, `" "`, `"unknown"`, `"test.sub"` (when only `"test"` allowed) error; `"test"` → `[[test]]`; regex `^test_regex\d+$` matches `test_regex1`; `"Test columnify!"` → `[[Testcolumnify]]`; `"data.test"` → `JSON_EXTRACT([[data]], '$.test')` `simple_field_resolver_test.go:49-85`.

### 5.2 `RecordFieldResolver` construction and allowed fields

`NewRecordFieldResolver(app, baseCollection, requestInfo, allowHiddenFields)` `record_field_resolver.go:84-127`:

Default allowed fields (exactly 8 regexes; `runner.go:73-75` checks with `ExistInSliceWithRegex`):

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

(`\w` in Go regexp = ASCII `[0-9A-Za-z_]`; `@` escaped though Go allows unescaped.) `SetAllowedFields` clones slice; `AllowedFields` returns clone; test count 8 `record_field_resolver_test.go:17-53`.

Request static data map built in constructor `record_field_resolver.go:109-124`:

- `context` = `requestInfo.Context`
- `method` = `requestInfo.Method`
- `query` = `requestInfo.Query` (map[string]string)
- `headers` = `requestInfo.Headers` (map[string]string; HTTP header names normalized via `inflector.Snakecase(k)` e.g. `X-Token`→`x_token`, only first value `event_request.go:127-141`)
- `body` = `requestInfo.Body` (map[string]any from `BindBody`; JSON body supports nested objects/arrays; `types.JSONRaw` values supported by extractor)
- `auth` = `nil` if no auth; else `requestInfo.Auth.Clone().Unhide(all collection field names...).IgnoreEmailVisibility(true).PublicExport()` (password/tokenKey still removed by PublicExport; original record restored/unmodified; test `record_field_resolver_test.go:843-976`).

`allowHiddenFields` controls hidden field access (`field.GetHidden()`), hidden relations/back-relations, auth email check, and list-rule application in `registerJoin`.

### 5.3 `@request.*` static fields and modifiers

Path handling `runner.go:89-133,207-256,306-391,453-592`:

- If `requestInfo == nil`: **any** `@request.*` resolves to `Identifier: "NULL"` (no error) `runner.go:90-93`.
- `@request.context`, `@request.method`: exact allowed names; missing → NULL; value placeholder.
- `@request.query.<path>`, `@request.headers.<path>`, `@request.body.<path>`:
  - `path = activeProps[1:]` starts with category key, then nested keys split on `.` (so body/raw JSON maps/arrays can be traversed; numeric key = array index).
  - Last path segment `splitModifier` splits `name:modifier` (`a:b:c` with >1 colon is treated as no modifier, not error; exactly one colon and invalid modifier → `unknown modifier in %q`).
  - `extractNestedVal` errors are only debug-logged; value becomes `nil` (`record_field_resolver.go:319-322`).
  - `:isset`: extraction error → `FALSE`; success (including key existing with `nil` value or empty string) → `TRUE`; identifiers are raw SQL `FALSE`/`TRUE`, no params (`record_field_resolver.go:324-329`; tests `record_field_resolver_test.go:488-500`: `@request.body.a:isset` TRUE for `a:nil`, `c` missing FALSE; query `a=""` exists TRUE).
  - Other unsupported modifiers (`each`, `length`, `changed` in static path; or unknown) → error `invalid modifier sequence %s:%s` using name and modifier (`record_field_resolver.go:368-370`); `@request.body.a:changed` with non-collection field errors this way `record_field_resolver_test.go:616-621`. (Known modifier names are validated by `splitModifier`; only `isset` and `lower` are implemented for static paths.)
  - Value normalization (`record_field_resolver.go:334-364`):
    - `nil` → `Identifier: "NULL"`, no params (`record_field_resolver.go:373-375`).
    - `string` → if base collection has a field with the **last path property name** and that field's `Type() == FieldTypeNumber`, `strconv.ParseFloat` success → float64 (multipart/form-data numeric strings); otherwise string unchanged.
    - `bool`, ints, uints, floats → unchanged.
    - default (maps, slices, structs, `types.JSONRaw` etc) → `cast.ToStringE(v)`; if error, deterministic JSON marshal → string; both errors ignored → `val` remains `""`.
  - Result identifier: placeholder `{:f<10 random>}` with param value; if modifier `lower`: identifier `LOWER({:f...})` with original param; if value nil returns `NULL` before lower handling (test `@request.body.a:lower` missing → `NULL`) `record_field_resolver.go:377-390`.
  - Test static values `record_field_resolver_test.go:881-921`: `@request.context` param `"ctx"`; `@request.method` `"get"`; `@request.query.a` `"123"`; `@request.query.a.missing` NULL; `@request.headers.missing` NULL; `@request.body.b` 456; `@request.body.number` 10 (number field "number" normalization from string `"10"`); `@request.body.number_unknown` `"20"` (no field → no numeric cast); `@request.body.c` param `"{\"sub\":1}"`; `@request.body.raw_json_simple` param `"123"`; `.a` NULL; `raw_json_obj.a` 123; `raw_json_arr1.1` 456; `raw_json_arr1.3` NULL; `raw_json_arr2.0.a` 123. Errors expected for `@request`, `@request.invalid format`, `@request.invalid_format2!`, `@request.missing`, `@request.query` (no subkey), `@request.headers`, `@request.body`, `@request.auth` (allowed-field regex mismatch, not NULL).
- `@request.auth.*` (`runner.go:207-256`):
  - If `requestInfo == nil || Auth == nil || Auth.Collection() == nil` → `NULL` (no error).
  - Exact "plain" fields bypass join: `@request.auth.id`, `@request.auth.collectionId`, `@request.auth.collectionName`, `@request.auth.email`, `@request.auth.emailVisibility`, `@request.auth.verified` (`runner.go:33-40`). They use static request `auth` map (email always returned regardless of emailVisibility due to `IgnoreEmailVisibility(true)`).
  - Any other field: joins auth collection into main query with alias `__auth-<Columnify(collectionName)>` + resolver suffix (usually empty; random 8 in list-rule clone), `ON [[alias.id]] = Auth.Id` via `dbx.HashExp{alias+".id": Auth.Id}`; appends join to multiMatch subquery with alias `__mm-<activeTableAlias>` and same ON HashExp; sets active collection/alias, drops first two props (`@request`, `auth`), continues `processActiveProps` for relation/field traversal. Test SQL `@request.auth.username` etc `record_field_resolver_test.go:380-385`.
  - Missing relation/field under `@request.auth` returns `NULL` because `nullifyMisingField=true` for any `@request.*` in finalize/intermediate missing/back-relation failures (test `record_field_resolver_test.go:791-798`). Hidden field errors still error unless allowHiddenFields.
- Path lookup root `@request.auth` join registerJoin applies ListRule rules / hidden checks same as other joins when `!allowHiddenFields`.

### 5.4 `@request.body.*` collection-field special handling

Condition: `r.activeProps[0]=="@request"`, prefix `"@request.body."`, and `len(activeProps) > 2`; then `activeProps[2]` split by `splitModifier` (modifier validated here; `bodyField := baseCollection.Fields.GetByName(name)`) `runner.go:101-129`.

- If `bodyField == nil`: falls through to static request field resolution (supports nested arbitrary body data; foreach/ length modifiers rejected by static path; :isset/:lower supported; :changed errors).
- If `bodyField.Type() == FieldTypeRelation && totalProps > 3`: `processRequestBodyRelationField(bodyField)`:
  - Load relation target collection by `relField.CollectionId`; error `failed to load collection %q from data field %q`.
  - `dataRelIds = list.ToUniqueStringSlice(requestInfo.Body[relField.Name])`; if empty → `Identifier: "NULL"` (no error) `runner.go:396-402`.
  - Main join: collection target table, alias `__data-<Columnify(collectionName)>-<relField.Name>` + resolver suffix, `ON [[alias.id]] IN (ids...)` (via `dbx.In` with string `[[alias.id]]`; values param `pN`; single id uses `=`). This join registers list-rule join for target collection if needed.
  - If `relField.IsMultiple()`: `withMultiMatch = true`.
  - Multi-match join: alias `__mm-<activeTableAlias>` (i.e. `__mm-__data-...`), ON same `IN` ids (its own params); `multiMatchActiveTableAlias` updated.
  - Drop `activeProps[0:3]` and process remaining path via `processActiveProps`. Example `@request.body.rel_many.email:lower` joins users via ids and applies lower to joined email (`record_field_resolver_test.go:450-471`).
  - Body relation test `record_field_resolver_test.go:502-511`: `@request.body.rel_one_cascade.title`, `@request.body.rel_one_no_cascade.title`, `@request.body.self_rel_many.title = true` produce aliases `__data-demo3-rel_one_cascade`, `__data-demo3-rel_one_no_cascade`, `__data-demo4-self_rel_many`, list-rule wrappers for demo3 (nonempty rule) at top-level, and multi-match NOT EXISTS for `self_rel_many.title`.
- If `totalProps == 3` (last prop) and `bodyField != nil`, switch on modifier:
  - `:each` → requires `bodyField` implements `MultiValuer` (RelationField, SelectField, FileField; all implement regardless of `IsMultiple()`) else error `field %q doesn't support multivalue operations`.
    - `bodyItems := toSlice(body[name])`: nil → `[]`; non-slice/array value → `[value]`; slice/array → elements (`runner.go:258-280`).
    - `bodyItemsRaw := json.Marshal(bodyItems, deterministic)`; marshal error → `cannot serialize the data for field %q` with `activeProps[2]`.
    - placeholder `dataEach<8 random>`; `cleanFieldName = Columnify(fieldName)`; `jeTable = "json_each({:<placeholder>})"`; `jeAlias = "__dataEach_je-" + cleanFieldName + joinAliasSuffix`; `registerJoin(jeTable, jeAlias, nil)`.
    - Identifier `[[<jeAlias>.value]]`, `Params[placeholder] = bodyItemsRaw`.
    - If `multiValuer.IsMultiple()`: `withMultiMatch = true`.
    - If `withMultiMatch`: placeholder2 `mm`+placeholder; `jeAlias2 = "__mm-" + jeAlias`; append join `{TableName: "json_each({:placeholder2})", TableAlias: jeAlias2}`; `multiMatch.Params[placeholder2] = bodyItemsRaw`; `multiMatch.ValueIdentifier = "[[jeAlias2.value]]"`; `result.MultiMatchSubQuery = multiMatch`.
    - Tests `record_field_resolver_test.go:512-529` (all body each fields; select_many/file_many/rel_many produce NOT EXISTS; single select_one/file_one/rel_one do not unless already multi-match).
  - `:length` → requires `MultiValuer`; `Identifier = strconv.Itoa(len(toSlice(body[name])))` (literal integer, no params, no joins/multi-match). Test `select_one` (string) len 1, `select_many` (2 items) len 2, nil 0 etc `record_field_resolver_test.go:583-598`: `@request.body.select_one:length > 1` renders `0`? Wait in that test body has `select_one` key? RequestInfo body in TestUpdate has `"select_many": []string{...}` but no `"select_one"` → nil → toSlice nil = [] → len 0; yes `select_one` literal `0`; `rel_one` body "test" scalar→len 1; `rel_many` len 2; `file_one` len 1; `file_many` len 3. Match expected `0 > ... AND 0 > ... AND 2 < ...`.
  - `:lower` → `rawValue := cast.ToString(body[name])`; `Identifier = "LOWER({:infoLower" + fieldName + "<8 random>})"`, `Params[placeholder] = rawValue`; no joins/multi-match.
  - `:changed` → as §4.7: alias filter `@request.body.<name>:isset = true && @request.body.<name> != <name>`; sentinel placeholder `@changed@<name><8>`; `NullFallback: Disabled`; `AfterBuild` replace sentinel with aliasExpr.
  - `:isset` / no modifier: not in switch → falls to `resolveStaticRequestField` (static lookup `body.<name>`; `:isset` TRUE/FALSE; no modifier value placeholder/type normalization). Note for relation/select/file value may be serialized via default cast/JSON.
  - Multiple/unknown modifiers handled by `splitModifier` error before lookup.

### 5.5 Collection field traversal, joins, aliases, max depth

`processActiveProps` `runner.go:448-741`:

- `prepare` `runner.go:139-162`: `activeProps = strings.Split(fieldName, ".")`; initial collection = baseCollection; initial alias = `Columnify(baseCollection.Name)` unless `baseCollectionAlias` set (used for recursive list-rule resolver); `nullifyMisingField = activeProps[0] == "@request"`; initializes `multiMatch`:
  - `TargetTableAlias: activeTableAlias`
  - `FromTableName: Columnify(activeCollectionName)`
  - `FromTableAlias: "__mm-" + activeTableAlias`
  - `Params: {}`, `withMultiMatch=false`, `multiMatchActiveTableAlias = "__mm-" + activeTableAlias`.
- Loop over `for i, prop := range activeProps`:
  - Load collection `activeCollectionName` (name or ID; base short-circuit) each step; error `failed to resolve field %q` prop.
  - If `i == totalProps-1`: finalize (below).
  - `field := collection.Fields.GetByName(prop)` (exact name, no modifier parsing for intermediate props).
  - Hidden check: if `field != nil && field.GetHidden() && !allowHiddenFields` → `non-filterable field %q` prop.
  - **JSON or GeoPoint intermediate field**: if `field != nil && (Type==JSON || Type==GeoPoint)`, treat remaining `activeProps[i+1:]` as JSON path and return immediately:
    - Build path string: for each `p` with index `j`:
      - if `strconv.Atoi(p)==nil`: write `"[" + Columnify(p) + "]"` (no dot)
      - else: if `j > 0` write `"."`; write `Columnify(p)`.
    - `Identifier = dbutils.JSONExtract(activeTableAlias + "." + Columnify(prop), jsonPathStr)`, `NullFallback = Disabled`.
    - If `withMultiMatch`: `multiMatch.ValueIdentifier = dbutils.JSONExtract(multiMatchActiveTableAlias + "." + Columnify(prop), jsonPathStr)`; `result.MultiMatchSubQuery = multiMatch`.
    - No maxNestedRels check applies (JSON path depth unlimited; test `json_object.a.b.c...`).
  - **Max nested relations**: `if i >= maxNestedRels` (6) → `max nested relations reached for field %q` prop. Applies after JSON shortcut, before relation/back-relation handling. Allows up to 6 intermediate relation hops; 7th errors `runner.go:499-501`; test `record_field_resolver_test.go:774-776,788-789`.
  - **Back relation** when `field == nil`:
    - Match `viaRegex = ^(\w+)_via_(\w+)$` on prop; if no match: if `nullifyMisingField` → `NULL`, else `failed to resolve field %q` prop.
    - `backCollection` = load `parts[1]`; failure → if nullify NULL else `failed to load back relation field %q collection`.
    - `backField = backCollection.Fields.GetByName(parts[2])`; nil → if nullify NULL else `missing back relation field %q`; non-relation → if nullify NULL else `invalid back relation field %q`.
    - Hidden back field and `!allowHiddenFields` → error `non-filterable back relation field %q` (not nullified).
    - Cast `*RelationField`; failure error.
    - `backRelField.CollectionId != collection.Id` → if nullify NULL else `invalid collection reference of a back relation field %q`.
    - Join aliases:
      - `cleanProp = Columnify(prop)`, `cleanBackFieldName = Columnify(backRelField.Name)`
      - `newTableAlias = activeTableAlias + "-" + cleanProp + joinAliasSuffix`
      - `newCollectionName = Columnify(backCollection.Name)`
      - `isBackRelMultiple = backRelField.IsMultiple()`
      - single: `registerJoin(newCollectionName, newTableAlias, ON "[[newAlias.backField]] = [[activeAlias.id]]")`
      - multiple: `jeAlias = "__je-" + newTableAlias`; `registerJoin(newCollectionName, newTableAlias, ON "[[activeAlias.id]] IN (SELECT [[jeAlias.value]] FROM <dbutils.JSONEach(newAlias.backField)> {{jeAlias}})")` (JSONEach expression is `json_each(CASE WHEN ... )`; `{{jeAlias}}` quotes alias).
      - Set active collection/alias to new.
    - Multi-match duplicate joins:
      - `newTableAlias2 = multiMatchActiveTableAlias + "-" + cleanProp + joinAliasSuffix`
      - single: append `Join{TableName: newCollectionName, TableAlias: newTableAlias2, On: "[[newAlias2.backField]] = [[multiMatchActiveAlias.id]]"}`
      - multiple: `jeAlias2 = "__je-" + newTableAlias2`; append `Join{newCollectionName, newTableAlias2, On: "[[multiMatchActiveAlias.id]] IN (SELECT [[jeAlias2.value]] FROM <JSONEach(newAlias2.backField)> {{jeAlias2}})"}`
      - update `multiMatchActiveTableAlias = newTableAlias2`.
    - `withMultiMatch`:
      - if `isBackRelMultiple` → true
      - else if `!withMultiMatch` → true unless `dbutils.FindSingleColumnUniqueIndex(backCollection.Indexes, backRelField.Name)` finds a unique index on that single column (`tmp/pocketbase/tools/dbutils/index.go:203-214`); i.e. non-unique single back-relation triggers multi-match EXISTS, unique-index single back-relation does not.
    - Continue loop.
  - **Direct relation** (`field != nil` intermediate):
    - Must be `FieldTypeRelation` else `field %q is not a valid relation` prop.
    - Cast `*RelationField`; load target collection by `relField.CollectionId`, error `failed to load field %q collection`.
    - **`id` optimization**: if `!relField.IsMultiple() && i == totalProps-2 && activeProps[i+1] == "id"`: return `finalizeActivePropsProcessing(collection, relField.Name, i)` — `self_rel_one.id` resolves to stored column `[[alias.self_rel_one]]` with **no join and no multi-match**. Test `record_field_resolver_test.go:162-168`; only final prop exactly `"id"` and single relation.
    - `cleanFieldName = Columnify(relField.Name)`; `prefixedFieldName = activeTableAlias + "." + cleanFieldName`; `newTableAlias = activeTableAlias + "-" + cleanFieldName + joinAliasSuffix`; `newCollectionName = relCollection.Name`.
    - Main joins:
      - single: `registerJoin(Columnify(newCollectionName), newTableAlias, ON "[[newAlias.id]] = [[prefixedFieldName]]")`
      - multiple: `jeAlias = "__je-" + newTableAlias`; `registerJoin(dbutils.JSONEach(prefixedFieldName), jeAlias, nil)` then `registerJoin(Columnify(newCollectionName), newTableAlias, ON "[[newAlias.id]] = [[jeAlias.value]]")`. (For `json_each(...)` table, dbx QuoteTableName leaves expression intact; alias is quoted; `registerJoin`'s list-rule lookup ignores it because it isn't a collection name.)
    - Set active collection/alias.
    - Multi-match joins:
      - if `relField.IsMultiple()` → `withMultiMatch = true`.
      - `newTableAlias2 = multiMatchActiveTableAlias + "-" + cleanFieldName` (**note: no joinAliasSuffix here**, unlike main join `runner.go:708`).
      - `prefixedFieldName2 = multiMatchActiveTableAlias + "." + cleanFieldName`.
      - single: append `Join{TableName: Columnify(newCollectionName), TableAlias: newTableAlias2, On: "[[newAlias2.id]] = [[prefixedFieldName2]]"}`
      - multiple: `jeAlias2 = multiMatchActiveTableAlias + "-" + cleanFieldName + "-je"`; append `Join{TableName: dbutils.JSONEach(prefixedFieldName2), TableAlias: jeAlias2}` (On nil) and `Join{TableName: Columnify(newCollectionName), TableAlias: newTableAlias2, On: "[[newAlias2.id]] = [[jeAlias2.value]]"}`.
      - update `multiMatchActiveTableAlias = newTableAlias2`.
  - Fallback after loop → error `failed to resolve field %q` fieldName.

**Join registration and list rules** `record_field_resolver.go:401-447`:

- `registerJoin(tableName, tableAlias, on)`:
  - If `!allowHiddenFields`: try `loadCollection(tableName)` (only matches collection names/IDs; JSON each expressions ignored as c nil); if collection found:
    - if `c.ListRule == nil` → error `"%q fields can be accessed only when allowHiddenFields is enabled or by superusers"` (c.Name) — **superuser-only collection cannot be joined by non-superuser** (test `record_field_resolver_test.go:198-210,422-427`).
    - else `registerRuleJoin(c, tableAlias)`.
  - Replace existing join in `r.joins` with same `TableAlias` in place, else append. (Join reuse: same relation path uses same alias → single join in SQL; test `record_field_resolver_test.go:226-231`.)
- `registerRuleJoin` stores `{collection, tableAlias}`, replacing same alias.
- `UpdateQuery` `record_field_resolver.go:135-158`:
  - If `len(r.joins) > 0`: `updateQueryWithDeduplicateConstraint(query)` → `query.Distinct(true)` (**always DISTINCT**; GROUP BY code commented out) `record_field_resolver.go:210-242`; then for each join in registration order `query.LeftJoin(join.TableName + " " + join.TableAlias, join.On)`.
  - For each list-rule join: `updateQueryWithCollectionListRule`:
    - Skip if `allowHiddenFields || c == nil || c.ListRule == nil || *c.ListRule == ""`.
    - Clone resolver: `joins = []*Join{}`, `baseCollection = c`, `baseCollectionAlias = tableAlias`, `allowHiddenFields = true`, `joinAliasSuffix = PseudorandomString(8)` (fresh suffix avoids collision with main join aliases).
    - Build `FilterData("id='' || (\n" + *c.ListRule + "\n)")` with clone resolver. Error → `failed to build %q ListRule join subquery filter expression: %w` c.Name.
    - `query.AndWhere(expr)` binds rule expression at top query level (security/performance comment `record_field_resolver.go:187-194`; `id='' || rule` ensures missing LEFT JOIN relation alias (`id` NULL/empty) passes, preventing `a.name != '' || b.name != ''` from failing when one relation is empty `record_field_resolver.go:172-182`).
    - Apply clone joins: if any, `r.updateQueryWithDeduplicateConstraint(query)` (Distinct true on original resolver) and `query.LeftJoin` each clone join.
    - Note clone `allowHiddenFields=true` → list-rule expression's own joins do not recursively apply list rules / hidden restrictions.
  - Tests list-rule examples `record_field_resolver_test.go:183-238,436-448`: non-empty rule `demo3` produces top-level `(id='' OR rule)` wrapper; with `allowHiddenFields=true` no wrapper (test lines 191-196,443-448); superuser-only list rule demo1/rel_many errors without allowHidden and works with allowHidden (lines 198-210).

**Finalize last prop** `runner.go:743-860`:

- `splitModifier(prop)` → `name, modifier`.
- `field := collection.Fields.GetByName(name)`; nil → if `nullifyMisingField` NULL else `unknown field %q` name.
- Hidden field and `!allowHiddenFields` → `non-filterable field %q` name.
- `isMultiValuer, multvaluer := field.(MultiValuer)`; `cleanFieldName = Columnify(field.GetName())`.
- `:length && isMultiValuer` → `Identifier = dbutils.JSONArrayLength(activeAlias+"."+cleanFieldName)`; if `withMultiMatch` set `multiMatch.ValueIdentifier` analog using `multiMatchActiveTableAlias` and `result.MultiMatchSubQuery = multiMatch`; return (NullFallback Auto, no params).
- `:each && isMultiValuer` → `jePair = activeAlias+"."+cleanFieldName`; `jeAlias = "__je-" + activeAlias + "-" + cleanFieldName + joinAliasSuffix`; `registerJoin(dbutils.JSONEach(jePair), jeAlias, nil)`; result `Identifier = "[[jeAlias.value]]"`; if `multvaluer.IsMultiple()` set `withMultiMatch=true`; if `withMultiMatch`: `jePair2 = multiMatchActiveTableAlias+"."+cleanFieldName`; `jeAlias2 = "__je-" + multiMatchActiveTableAlias + "-" + cleanFieldName + joinAliasSuffix`; append Join `{TableName: dbutils.JSONEach(jePair2), TableAlias: jeAlias2}`; `multiMatch.ValueIdentifier = "[[jeAlias2.value]]"`; `result.MultiMatchSubQuery = multiMatch`; return.
- **Default**:
  - `Identifier = "[[" + activeAlias + "." + cleanFieldName + "]]"`.
  - If `withMultiMatch`: `multiMatch.ValueIdentifier = "[[" + multiMatchActiveTableAlias + "." + cleanFieldName + "]]"`; `result.MultiMatchSubQuery = multiMatch`.
  - Email visibility (auth collection): if `field.GetName()=="email" && !allowHiddenFields && collection.IsAuth()` set `AfterBuild` AND `[[activeAlias.emailVisibility]] = TRUE`.
  - If `field.Type() == JSON`: `NullFallback = Disabled`; `Identifier = dbutils.JSONExtract(activeAlias+"."+cleanFieldName, "")` (path `$` / `$.pb`); if withMultiMatch `multiMatch.ValueIdentifier = dbutils.JSONExtract(multiMatchActiveTableAlias+"."+cleanFieldName, "")`. (Top-level GeoPoint is **not** JSONExtract here; plain column with Auto fallback.)
  - If `modifier == "lower"`: `Identifier = "LOWER(" + Identifier + ")"`; if withMultiMatch `multiMatch.ValueIdentifier = "LOWER(" + ValueIdentifier + ")"`.
  - Note modifiers `isset`/`changed`/unknown-on-non-MultiValuer are ignored in default (only `lower` is applied; `length`/`each` branches fall through if field is not `MultiValuer`, leaving field identifier unchanged). Known modifier validation still rejects unknown names in `splitModifier`.
  - Return.

### 5.6 JSON / GeoPoint path and dbutils SQL helpers

`tmp/pocketbase/tools/dbutils/json.go:8-51`; tests `json_test.go:9-65`. Exact helper outputs (with input `a.b`):

```sql
-- JSONEach("a.b")
json_each(CASE WHEN iif(json_valid([[a.b]]), json_type([[a.b]])='array', FALSE) THEN [[a.b]] ELSE json_array([[a.b]]) END)

-- JSONArrayLength("a.b")
json_array_length(CASE WHEN iif(json_valid([[a.b]]), json_type([[a.b]])='array', FALSE) THEN [[a.b]] ELSE (CASE WHEN [[a.b]] = '' OR [[a.b]] IS NULL THEN json_array() ELSE json_array([[a.b]]) END) END)

-- JSONExtract("a.b", "")   (empty path)
(CASE WHEN json_valid([[a.b]]) THEN JSON_EXTRACT([[a.b]], '$') ELSE JSON_EXTRACT(json_object('pb', [[a.b]]), '$.pb') END)
-- JSONExtract("a.b", "[1].a[2]")
(CASE WHEN json_valid([[a.b]]) THEN JSON_EXTRACT([[a.b]], '$[1].a[2]') ELSE JSON_EXTRACT(json_object('pb', [[a.b]]), '$.pb[1].a[2]') END)
-- JSONExtract("a.b", "a.b[2].c")
(CASE WHEN json_valid([[a.b]]) THEN JSON_EXTRACT([[a.b]], '$.a.b[2].c') ELSE JSON_EXTRACT(json_object('pb', [[a.b]]), '$.pb.a.b[2].c') END)
```

- `JSONExtract` prefixes path with `.` if non-empty and not starting `[`; `'pb'` object wrapping handles non-JSON columns; `JSONArrayLength` returns 0 for `''`/NULL; non-array scalar becomes `json_array(value)` length 1; `JSONEach` wraps scalar as single-element array; empty string/NULL becomes `json_array(NULL)`? Note `JSONEach` ELSE json_array([[col]]) with NULL yields `[null]` per SQLite `json_array(NULL)`? Actually SQLite json_array(NULL) gives `[null]`; document exact SQL only to avoid speculation.
- Path building in RecordFieldResolver `runner.go:470-497` and tests `record_field_resolver_test.go:784-790`:
  - `json_array.0` → path `[0]` → `JSON_EXTRACT([[demo4.json_array]], '$[0]')`, fallback `$.pb[0]`.
  - `json_object.a.b.c` → `$.a.b.c` / `$.pb.a.b.c`.
  - `json_object.a.b.c...o.p` unlimited depth → `$.a.b.c.e.f.g.h.i.j.k.l.m.n.o.p`.
- GeoPoint test `point.lat`, `point.lon`, `point.something` → same JSONExtract wrapper with paths `lat`/`lon`/`something`; top-level `point = ''` plain `[[view1.point]]` with empty normalization `([[view1.point]] = '' OR [[view1.point]] IS NULL)` `record_field_resolver_test.go:652-658`.
- RecordFieldResolver JSON field top-level `json_object` → `JSONExtract(...)` with `$`; test `record_field_resolver_test.go:639-650`.

### 5.7 `@collection.<collection>[:alias].<fieldPath>`

`processCollectionField` `runner.go:164-205`; allowed regex requires at least one field after collection (`@collection.demo2` invalid). Tests `record_field_resolver_test.go:800-815`.

- `activeProps[1]` split on first `:` (`SplitN(...,2)`): `collectionNameOrId`, optional alias (empty alias treated absent but regex requires `:\w+`). Load collection by name or id; failure → `failed to load collection %q from field path %q` using raw `activeProps[1]` and full fieldName.
- Alias:
  - explicit alias: `Columnify("__collection_alias-" + alias) + joinAliasSuffix`
  - no alias: `Columnify("__collection-" + collection.Name) + joinAliasSuffix`
  - examples: `@collection.demo2.title` → `[[__collection-demo2.title]]`; `@collection.demo2:someAlias.title` → `[[__collection_alias-someAlias.title]]`.
- `activeCollectionName = collection.Name`; `withMultiMatch = true` **always** for `@collection`.
- Main join: `registerJoin(Columnify(collection.Name), activeTableAlias, nil)` → `LEFT JOIN <table> <alias>` with **no ON**. List-rule/hidden check applies via registerJoin (`allowHiddenFields=true` test skips; non-superuser list rule wrapper applied; superuser-only collection errors unless allowHidden).
- Multi-match join appended: `Join{TableName: Columnify(collection.Name), TableAlias: "__mm-" + activeTableAlias}` (no ON; table alias prefix).
- `activeProps = activeProps[2:]`; continue `processActiveProps` on remaining fields (supports relation paths inside collection).
- Tests:
  - `@collection.demo1.text ?> true || @collection.demo2.active ?> true || @collection.demo1:demo1_alias.file_one ?> true` (allowHidden true) → joins `demo1` `__collection-demo1`, `demo2` `__collection-demo2`, `demo1` `__collection_alias-demo1_alias`, direct WHERE conditions `record_field_resolver_test.go:366-371`.
  - multi-match (`>`) `@collection.demo1.text > true || ...` → each branch gets `(cond AND NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-__collection-demo1.text]] ... FROM demo4 __mm-demo4 LEFT JOIN demo1 __mm-__collection-demo1 WHERE __mm-demo4.id = demo4.id) {{__smTEST}} WHERE NOT (...)))` `record_field_resolver_test.go:372-378`.
  - nonempty ListRule wrapper on `@collection.demo3.title > true` `record_field_resolver_test.go:435-441`.
  - body/system filter with auth collection hidden email `record_field_resolver_test.go:415-434`.
- API non-superuser query string containing `@collection.` → 403 (see §1.3).

### 5.8 Inflector helpers

`tmp/pocketbase/tools/inflector/inflector.go`:

- `Columnify(str)` = remove all chars not matching `[\w.\*\-\_\@\#]` regex `[^\w\.\*\-\_\@\#]+` (`inflector.go:9,24-26`). Keeps letters/digits/underscore, `.`, `*`, `-`, `_`, `@`, `#`; removes spaces/`!`/`?`/`(` etc. Tests `inflector_test.go:31-51`: `"   "`→`""`, `"Test."`→`"Test."`, `" test "`→`"test"`, `"@test!abc"`→`"@testabc"`, `"#test?abc"`→`"#testabc"`, `"123test(123)#"`→`"123test123#"`, `"test1--test2"` unchanged.
- `Snakecase(str)` used only for normalizing request header keys via `event_request.go:139`: splits on non-word/underscore, lowercases, inserts `_` before uppercase transitions (`HelloWorld`→`hello_world`, `X-Token`→`x_token`, `testABR`→`test_abr`) `inflector.go:58-85`; tests `inflector_test.go:118-159`.
- `Singularize` exists (`singularize.go:13-89`, tests `singularize_test.go`) but is not used by filter/sort compiler; `Sentenize` used for API error message capitalization/punctuation (`inflector.go:28-43`, `router/error.go:128-130`).

### 5.9 Relational SQL examples verbatim (`core/record_field_resolver_test.go`)

Test setup uses `app.RecordQuery(collection)` (e.g. `SELECT \`demo4\`.* FROM \`demo4\``); resolver `NewRecordFieldResolver(app, collection, requestInfo, allowHiddenFields)`; `FilterData(rule).BuildExpr(r)`, `r.UpdateQuery(query)`, `query.AndWhere(expr).Build().SQL()`. `{:fTEST}` matches `f<10>` params from static request fields; `{:pN}` are `HashExp`/`In` params; `{{__smTEST}}` random 8 alias suffix; `TEST` marker regex `\w+`.

| Filter / context | Generated SQL fragment (verbatim expectation) | Test line |
|---|---|---|
| `title = true \|\| title != 'test' \|\| title ~ 'test1' \|\| title !~ '%test2' \|\| title > 1 \|\| title >= 2 \|\| title < 3 \|\| title <= 4` | `SELECT \`demo4\`.* FROM \`demo4\` WHERE ([[demo4.title]] = 1 OR [[demo4.title]] IS NOT {:TEST} OR [[demo4.title]] LIKE {:TEST} ESCAPE '\' OR [[demo4.title]] NOT LIKE {:TEST} ESCAPE '\' OR [[demo4.title]] > {:TEST} OR [[demo4.title]] >= {:TEST} OR [[demo4.title]] < {:TEST} OR [[demo4.title]] <= {:TEST})` | 142-147 |
| All `?` operators `title ?= ...` | identical SQL shape to regular operators | 149-154 |
| `self_rel_one > true` | `SELECT \`demo4\`.* FROM \`demo4\` WHERE [[demo4.self_rel_one]] > 1` (no join) | 156-161 |
| `self_rel_one.id > true` | same `[[demo4.self_rel_one]] > 1` (id optimization no join) | 162-168 |
| `self_rel_many.id ?> true` | `SELECT DISTINCT \`demo4\`.* FROM \`demo4\` LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo4.self_rel_many]]), json_type([[demo4.self_rel_many]])='array', FALSE) THEN [[demo4.self_rel_many]] ELSE json_array([[demo4.self_rel_many]]) END) \`__je-demo4-self_rel_many\` LEFT JOIN \`demo4\` \`demo4-self_rel_many\` ON [[demo4-self_rel_many.id]] = [[__je-demo4-self_rel_many.value]] WHERE [[demo4-self_rel_many.id]] > 1` | 170-175 |
| `self_rel_one.created > true` (empty list rule) | `SELECT DISTINCT \`demo4\`.* FROM \`demo4\` LEFT JOIN \`demo4\` \`demo4-self_rel_one\` ON [[demo4-self_rel_one.id]] = [[demo4.self_rel_one]] WHERE [[demo4-self_rel_one.created]] > 1` | 177-182 |
| `rel_one_cascade.created > true` (nonempty demo3 list rule) | `SELECT DISTINCT \`demo4\`.* FROM \`demo4\` LEFT JOIN \`demo3\` \`demo4-rel_one_cascade\` ON [[demo4-rel_one_cascade.id]] = [[demo4.rel_one_cascade]] WHERE ((([[demo4-rel_one_cascade.id]] = '' OR [[demo4-rel_one_cascade.id]] IS NULL) OR ({:fTEST} IS NOT '' AND {:fTEST} IS NOT {:tTEST}))) AND ([[demo4-rel_one_cascade.created]] > 1)` | 183-189 |
| same with `allowHiddenFields=true` | no list-rule wrapper; `... WHERE [[demo4-rel_one_cascade.created]] > 1` | 190-196 |
| `rel_many.created ?> true` on demo1 (superuser-only ListRule) without allowHidden | error (`""` expectation) | 197-203 |
| same with allowHidden | `SELECT DISTINCT \`demo1\`.* FROM \`demo1\` LEFT JOIN json_each(...) \`__je-demo1-rel_many\` LEFT JOIN \`users\` \`demo1-rel_many\` ON [[demo1-rel_many.id]] = [[__je-demo1-rel_many.value]] WHERE [[demo1-rel_many.created]] > 1` | 204-210 |
| `self_rel_one.self_rel_one.title > true` | two joins aliases `demo4-self_rel_one`, `demo4-self_rel_one-self_rel_one` | 211-217 |
| `self_rel_one.rel_one_cascade.created > true` | joins plus list-rule wrapper using `demo4-self_rel_one-rel_one_cascade` | 218-224 |
| `self_rel_one.rel_one_cascade.created > true && self_rel_one.rel_one_cascade.updated > true` | joins reused; one list-rule wrapper; `... AND (([[demo4-self_rel_one-rel_one_cascade.created]] > 1 AND [[demo4-self_rel_one-rel_one_cascade.updated]] > 1))` | 225-231 |
| `self_rel_many.self_rel_one > true` (multi-match) | main `WHERE ((([[demo4-self_rel_many.self_rel_one]] > 1) AND (NOT EXISTS (...)) ))`; full SQL at test lines 253-259 | 253-259 |
| `self_rel_many.self_rel_one.title > true` | join through multiple then single; multi-match subquery with `SELECT [[__mm-demo4-self_rel_many-self_rel_one.title]] as [[multiMatchValue]] ...` | 267-273 |
| `self_rel_many.self_rel_one.self_rel_many.self_rel_one.title > true` | repeated multi joins and aliases; full SQL long line 279-286 | 274-287 |
| `self_rel_many.title ?= 'test' \|\| self_rel_one.json_object.a ?> true` | `... LEFT JOIN ... WHERE ([[demo4-self_rel_many.title]] = {:TEST} OR (CASE WHEN json_valid([[demo4-self_rel_one.json_object]]) THEN JSON_EXTRACT([[demo4-self_rel_one.json_object]], '$.a') ELSE JSON_EXTRACT(json_object('pb', [[demo4-self_rel_one.json_object]]), '$.pb.a') END) > 1)` | 288-294 |
| same regular ops `self_rel_many.title = 'test' \|\| self_rel_one.json_object.a > true` | first branch gets NOT EXISTS subquery around `[[demo4-self_rel_many.title]] = {:TEST}`; JSON branch unchanged | 295-301 |
| `demo4_via_rel_one_cascade.id = true` (back single, no unique idx) | `SELECT DISTINCT \`demo3\`.* FROM \`demo3\` LEFT JOIN \`demo4\` \`demo3-demo4_via_rel_one_cascade\` ON [[demo3-demo4_via_rel_one_cascade.rel_one_cascade]] = [[demo3.id]] WHERE ((([[demo3-demo4_via_rel_one_cascade.id]] = 1) AND (NOT EXISTS (...))) )` | 302-308 |
| `demo4_via_rel_one_unique.id = true` (unique index) | same join but `WHERE [[demo3-demo4_via_rel_one_unique.id]] = 1` no NOT EXISTS | 309-315 |
| `demo4_via_rel_many_cascade.id ?= true` | `... LEFT JOIN \`demo4\` \`demo3-demo4_via_rel_many_cascade\` ON [[demo3.id]] IN (SELECT [[__je-demo3-demo4_via_rel_many_cascade.value]] FROM json_each(...) {{__je-demo3-demo4_via_rel_many_cascade}}) WHERE [[...id]] = 1` | 316-322 |
| `demo4_via_rel_many_cascade.id = true` | same join + NOT EXISTS multi-match; full line 328 | 323-329 |
| `demo4_via_rel_many_unique.id = true` | same as multi-match (unique multiple still multi-match) line 335 | 330-336 |
| `view1_via_rel_one.rel_many.created ?> true` | without allowHidden error (view list rule superuser only); with allowHidden joins `view1` then `users` through relation + json_each | 337-350 |
| recursive back relations | joins chain `demo4_via_rel_many_cascade`, `rel_one_cascade`, `demo4_via_rel_many_cascade`; list-rule wrapper on rel_one_cascade alias | 351-364 |
| `@collection.demo1.text ?> true \|\| @collection.demo2.active ?> true \|\| @collection.demo1:demo1_alias.file_one ?> true` | `SELECT DISTINCT \`demo4\`.* FROM \`demo4\` LEFT JOIN \`demo1\` \`__collection-demo1\` LEFT JOIN \`demo2\` \`__collection-demo2\` LEFT JOIN \`demo1\` \`__collection_alias-demo1_alias\` WHERE ([[__collection-demo1.text]] > 1 OR [[__collection-demo2.active]] > 1 OR [[__collection_alias-demo1_alias.file_one]] > 1)` | 365-371 |
| `@request.auth.id > true \|\| @request.auth.username > true \|\| @request.auth.rel.title > true \|\| @request.body.demo < true \|\| @request.auth.missingA.missingB > false` (allowHidden true) | `SELECT DISTINCT \`demo4\`.* FROM \`demo4\` LEFT JOIN \`users\` \`__auth-users\` ON \`__auth-users\`.\`id\`={:p0} LEFT JOIN \`demo2\` \`__auth-users-rel\` ON [[__auth-users-rel.id]] = [[__auth-users.rel]] WHERE ({:TEST} > 1 OR [[__auth-users.username]] > 1 OR [[__auth-users-rel.title]] > 1 OR NULL < 1 OR NULL > 0)` | 379-385 |
| `@request.context = true \|\| @request.query.a = true \|\| @request.query.b = true \|\| @request.query.missing = true \|\| @request.headers.a = true \|\| @request.headers.missing = true` | `SELECT \`demo4\`.* FROM \`demo4\` WHERE ({:TEST} = 1 OR '' = 1 OR {:TEST} = 1 OR '' = 1 OR {:TEST} = 1 OR '' = 1)` (query "a" exists value "" → `'' = 1`; missing → `'' = 1` from NULL/empty normalization? static `@request.query.missing` Identifier "NULL" vs right `1`: left empty, right known nonempty → `'' = 1`) | 386-392 |
| `email > true` (users auth, allowHidden false) | `... WHERE ((([[users.email]] > 1) AND ([[users.emailVisibility]] = TRUE)))` | 393-399 |
| `email > true` allowHidden true | `... WHERE [[users.email]] > 1` | 400-406 |
| `id > true \|\| email > true \|\| email:lower > false` | `... WHERE ([[nologin.id]] > 1 OR (([[nologin.email]] > 1) AND ([[nologin.emailVisibility]] = TRUE)) OR ((LOWER([[nologin.email]]) > 0) AND ([[nologin.emailVisibility]] = TRUE)))` | 407-413 |
| `@collection.nologin.email > true \|\| @request.auth.email > true` (allowHidden false) | `SELECT DISTINCT \`demo4\`.* FROM \`demo4\` LEFT JOIN \`nologin\` \`__collection-nologin\` WHERE ((((([[__collection-nologin.email]] > 1) AND (NOT EXISTS (...))) ) AND ([[__collection-nologin.emailVisibility]] = TRUE)) OR {:TEST} > 1)` (full line 419) | 414-420 |
| `@collection.users.email ...` without allowHidden (superuser-only rule) | error | 421-427 |
| `select_one:each > true && select_one:each ?< true && select_many:each > true ...` view1 | all `LEFT JOIN json_each(CASE...` for select_one/select_many/file_one/file_many/rel_one/rel_many; multi-match NOT EXISTS only for `_many` (full line 546) | 530-547 |
| `@request.body.select_one:each...` | joins `json_each({:dataEachTEST}) \`__dataEach_je-select_one\`` etc; multi-match subquery join `json_each({:mmdataEachTEST}) \`__mm-__dataEach_je-select_many\``; full line 528 | 512-529 |
| `select_one:each != select_many:each && select_many:each > select_one:each && select_many:each ?< select_one:each && select_many:each = @request.body.select_many:each` | full many-vs-many SQL line 556 (note `NOT EXISTS` with `{{__mlTEST}} LEFT JOIN (...) {{__mrTEST}} WHERE NOT (COALESCE(...) = COALESCE(...))`) | 548-557 |
| `@request.body.self_rel_one.self_rel_many:length > 1 && ...` | `json_array_length(CASE WHEN iif(json_valid([[__data-demo4-self_rel_one.self_rel_many]]), ...` full line 613; multi-match for `rel_many_cascade.files:length` etc | 600-614 |
| `@request.body.number:changed = false && @request.body.email:changed = true && @request.body.number:changed = @request.body.select_many:changed` | full line 629 (see §4.7) | 623-630 |
| `json_object.a.b = '' && self_rel_many:length != 2 && json_object.a.b > 3 && self_rel_many:length <= 4` | `... WHERE ((CASE ... END) IS {:TEST} AND json_array_length(...) IS NOT {:TEST} AND (CASE ... END) > {:TEST} AND json_array_length(...) <= {:TEST})` | 631-637 |
| collision test `demo1.rel_one.email = demo1_rel_one.email` (collection collisionTest fields `demo1`, `demo1_rel_one`) | unique aliases `collisionTest-demo1`, `collisionTest-demo1-rel_one`, `collisionTest-demo1_rel_one`; `WHERE COALESCE([[collisionTest-demo1-rel_one.email]], '') = COALESCE([[collisionTest-demo1_rel_one.email]], '')` | 680-686 |

Resolve-only identifier tests `TestRecordFieldResolverResolveCollectionFields` (`record_field_resolver_test.go:734-841`) include exact output map:

| Field | Identifier |
|---|---|
| `id`, `created`, `updated`, `title` (demo4) | `[[demo4.id]]`, `[[demo4.created]]`, `[[demo4.updated]]`, `[[demo4.title]]` |
| `self_rel_many` | `[[demo4.self_rel_many]]` |
| `self_rel_many.title` | `[[demo4-self_rel_many.title]]` |
| `json_array.0` | `(CASE WHEN json_valid([[demo4.json_array]]) THEN JSON_EXTRACT([[demo4.json_array]], '$[0]') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_array]]), '$.pb[0]') END)` |
| `json_object.a.b.c` | `... '$ .a.b.c'` / `'$.pb.a.b.c'` |
| `rel_one_cascade.demo4_via_title.id` | error (back field not relation) |
| `rel_one_cascade.demo4_via_rel_one_cascade.id` | `[[demo4-rel_one_cascade-demo4_via_rel_one_cascade.id]]` |
| `@request.auth.rel`, `.rel.title`, `.demo1_via_rel_many.id` | `[[__auth-users.rel]]`, `[[__auth-users-rel.title]]`, `[[__auth-users-demo1_via_rel_many.id]]` |
| `@request.auth.rel.missing`, `.missing_via_rel`, `.demo1_via_file_one.id`, `.demo1_via_rel_one.id` | `NULL` |
| `@collection.demo2.title` | `[[__collection-demo2.title]]` |
| `@collection.demo2:someAlias.title` | `[[__collection_alias-someAlias.title]]` |
| `@collection.demo4.self_rel_many.self_rel_one.self_rel_many.self_rel_one.title` | `[[__collection-demo4-self_rel_many-self_rel_one-self_rel_many-self_rel_one.title]]` |

---

## 6. Sorting

### 6.1 Syntax parsing (`ParseSortFromString`)

`sort.go:47-67`; tests `sort_test.go:53-78`.

- Split input on `,`; `strings.TrimSpace` each segment.
- If starts with `-`: `SortField{Name: strings.TrimPrefix(field,"-"), Direction: "DESC"}` (`SortDesc = "DESC"`).
- Else: `SortField{Name: strings.TrimPrefix(field,"+"), Direction: "ASC"}` (`SortAsc = "ASC"`).
- No validation here; `""` yields one `SortField{Name:"", Direction:"ASC"}`. Provider `Parse` only invokes parser when `sort` param non-empty (`provider.go:215-219`); direct `Filter`/`Sort` API can still receive empty.
- JSON shape of `SortField`: `{"name":"test","direction":"ASC"}`; test exact: `""` → `[{"name":"","direction":"ASC"}]`; `"+test"`, `"test"` → ASC; `"-test"` → DESC; `"@random,-test"` keeps direction ASC for @random; `"-@rowid,-test"` DESC/name. `sort= -created , title` trims spaces.

### 6.2 `SortField.BuildExpr`

`sort.go:26-45`; tests `sort_test.go:11-51`.

| Field / condition | Result |
|---|---|
| `Name == "@random"` | `"RANDOM()"` (direction ignored; test `@random` DESC → `RANDOM()`) `sort.go:28-30` |
| `Name == "@rowid"` | `"[[_rowid_]] " + Direction` (resolver bypassed) `sort.go:33-35`; test DESC → `[[_rowid_]] DESC` |
| other | `fieldResolver.Resolve(Name)`; error if `err != nil` OR `len(result.Params) > 0` OR `result.Identifier == ""` OR `strings.EqualFold(result.Identifier,"NULL")`; otherwise `result.Identifier + " " + Direction` `sort.go:37-44`. |
| invalid examples | `""` (resolver error), `"unknown"`, `"'test'"`, `"null"` → `invalid sort field %q` |
| valid examples | `test1` ASC → `[[test1]] ASC`; `test1` DESC → `[[test1]] DESC`; `test4.sub` with SimpleFieldResolver allows JSON path? test resolver includes literal `"test4.sub"` → JSON_EXTRACT identifier expr + ASC; no params. |

- Direction is not validated; API parser produces only `ASC`/`DESC` uppercase. Programmatic `SortField` can pass arbitrary string.
- Because `Params` must be empty, sorting by `@request.*` fields (static values become params) or macros is invalid; sorting by `@collection.*` or relation/json fields (no params) is allowed by `RecordFieldResolver` (API blocks `@collection.`/`@request.` for non-superusers at `checkForSuperuserOnlyRuleFields`).
- Sort resolution can register joins via `RecordFieldResolver.Resolve`; `Provider.Exec` calls `UpdateQuery` after sorts so joins/DISTINCT are applied. `SortField.BuildExpr` ignores `MultiMatchSubQuery`/`AfterBuild`/`NullFallback`; it only uses `Identifier`, `Params`, error, and rejects identifier equality `NULL`.
- `@rowid` in provider: special check `if sortField.Name == "@rowid" && !strings.Contains(expr, ".")` prefixes first FROM table: `[[<Columnify(queryInfo.From[0])>]].[[_rowid_]] <Direction>` (`provider.go:264-273`). `Provider.CountCol("_rowid_")` used by list API non-view (`record_crud.go:82-85`).
- Test `sort_test.go:31-34`: `@random` with DESC → `RANDOM()` (direction ignored); `@rowid` DESC → `[[_rowid_]] DESC`.
- Provider test sort example: base `OrderBy("test1 ASC")` + sort `test2 DESC` → `ORDER BY \`test1\` ASC, \`test2\` DESC LIMIT ...` `provider_test.go:353-357`. `sort=created` API test returns records ordered; `sort=-bool` etc `apis/record_crud_test.go:145-163`.

---

## 7. Edge Cases / Gotchas Checklist for Nim Implementation

1. **Language is not SQL with precedence**; it is a flat list of comparisons with `&&`/`||` joins; parentheses groups are recursively parsed separate AST slices. `&&`/`||` SQL precedence applies naturally after concatenation (AND tighter than OR), but no AST reordering occurs.
2. **Empty/whitespace/comment-only filter is an error** (`empty filter expression`), not `1=1` (code comment notes allowing empty was considered but disabled `filter.go:102-108`).
3. **`null`, `true`, `false`** are recognized only as fallback identifiers (case-insensitive) when field resolver fails/empty; mapped to SQL `NULL`, `1`, `0`; comparison normalization treats `NULL`/empty identifiers as empty string-equivalent. `true`/`false` SQL literals are `1`/`0`, not SQLite TRUE/FALSE keywords (except emailVisibility/auth/isset produce `TRUE`/`FALSE` raw).
4. **Empty string vs NULL**: `= null` and `= ''` both match NULL/empty normalized values via `(col = '' OR col IS NULL)` when both sides Auto and not known-nonempty; `!=` uses `IS NOT` with `AND` null checks to avoid SQL NULL three-valued trap. JSON/extract/geoDistance disable this fallback and use direct `IS`/`IS NOT` (so `json = ''` uses `IS {:param ""}`; `json = null` uses `IS NULL`). COALESCE fallback only when both sides non-empty unknown values (e.g. column vs column).
5. **LIKE auto-escaping**: if right param contains an unescaped `%`, value is passed **verbatim** (no wrapping, no `_` or `\` escaping); otherwise `\`, `%`, `_` are escaped and `%...%` added. Right identifier/no-param wraps via SQL concatenation `('%' || col || '%')`. Always `ESCAPE '\'`.
6. **Placeholder replacement happens before lexing**; values become quoted text tokens and therefore participate in expression normalization like literal text. Invalid JSON param only errors if cast fails and json.Marshal fails.
7. **Random placeholders/aliases** must be unique within one compile/query; tests regex-match random portions; SQL identifiers in `[[...]]` and table names `{{...}}` resolved by dbx at processSQL time; `{:param}` names must be `\w+`.
8. **`?` operators** skip NOT EXISTS multi-match wrappers but still register relation joins and DISTINCT; multi-valued field direct predicates operate against LEFT JOIN expand rows (at least one match semantics). Non-`?` op on multi-match operand enforces all related rows satisfy via `NOT EXISTS (... WHERE NOT (...))` AND main joined row satisfies; both sides multi-match -> many-vs-many set comparison `NOT EXISTS (left subquery LEFT JOIN right subquery WHERE NOT (left.multiMatchValue OP right.multiMatchValue))`.
9. **`:each` on a multi-valued field triggers multi-match**, `:length` returns `json_array_length(...)` normalized 0 for NULL/empty string, 1 for scalar, n for array; `:each` uses `json_each(CASE...)` and exposes `.value`; top-level `:each` on single-valued `Select/File/Relation` still implements `MultiValuer` but no multi-match unless `IsMultiple()` or already crossing multi relation.
10. **`:lower`** wraps identifier in SQL `LOWER(...)`; JSON lower wraps JSONExtract; multi-match ValueIdentifier also wrapped; email auth AfterBuild applied after lower and multi-match wrapping.
11. **`:changed` only for `@request.body.<existing collection field>`**; builds `isset = true && body != field` expression; sentinel replaced by `AfterBuild` in final comparison; not supported for static/unknown body fields.
12. **`:isset`** for request fields is TRUE if key exists even value nil/empty; FALSE if missing; raw `TRUE`/`FALSE` identifiers; for collection fields in finalize it is silently ignored (falls default).
13. **Hidden fields / hidden relations** error `non-filterable field` (or back relation variant) unless `allowHiddenFields`; auth `email` gets `AfterBuild` `emailVisibility = TRUE` guard when hidden access disabled.
14. **Superuser-only collections** (`ListRule == nil`) cannot be joined via relation/back relation/@collection/@request.auth unless `allowHiddenFields`; error message `... can be accessed only when allowHiddenFields is enabled or by superusers`. API additionally blocks client strings containing `@collection.`/`@request.` for non-superusers (simple substring check).
15. **List rules on joined collections** are applied once per joined table alias at top WHERE: `id='' || (rule)` wrapped, plus clone joins; no recursion for list-rule's own joins (clone `allowHiddenFields=true`). Empty string ListRule `""` adds no condition; nil ListRule errors unless allowHidden.
16. **Join alias naming**: `activeAlias` starts Columnify(collection.Name); direct relation appends `-<CleanFieldName>` + `joinAliasSuffix`; multiple relation json_each alias `__je-<newAlias>`; back relation appends `-<cleanProp>` + suffix, multiple uses `__je-<newAlias>`; @collection `__collection-<name>` or `__collection_alias-<alias>` + suffix; @request.auth `__auth-<name>` + suffix; body relation `__data-<collection>-<field>` + suffix; body each `__dataEach_je-<field>` + suffix; `multiMatch` subquery FROM `__mm-<baseAlias>`; all multi joins prepend `__mm-` to main alias patterns (direct relation omits suffix here!). Collision across similar names handled by `-` separator; `joinAliasSuffix` random 8 only for cloned list-rule resolver.
17. **Max nested relation depth 6** intermediate hops; max function nesting depth 3; max filter length 3500 bytes; max 200 filter expressions per filter; max 8 sort fields; max sort field name 255 bytes; perPage clamp 1..1000/default 30; page <=0→1.
18. **JSON field top-level** uses dbutils JSONExtract with `$` and `NullFallbackDisabled`; GeoPoint top-level is plain column Auto; JSON/GeoPoint intermediate paths use dbutils JSONExtract with path and Disabled; array indices become `[n]`; `SimpleFieldResolver` uses raw `JSON_EXTRACT([[col]], '$.path')` without json_valid wrapper and Disabled.
19. **Request body special handling only if field exists on base collection** (path starts `@request.body.` and len>2); unknown body fields fall back to generic static extraction (dot path over maps/arrays/JSONRaw) with only `:isset`/`:lower` supported; body value for known number field numeric-string cast to float; others via cast/JSON string.
20. **Request auth plain fields** bypass join and static auth export includes all schema fields (unhidden) and email regardless of emailVisibility; other auth fields join collection with `ON alias.id = Auth.Id` (param) and may trigger list-rule/hidden rules.
21. **Header keys** are snakecased when building `RequestInfo.Headers`; filters reference `@request.headers.x_token` not `X-Token`; query keys are not normalized; first duplicate query/header value wins.
22. **Sort invalid conditions** include resolver error, non-empty Params, empty Identifier, identifier equal fold `NULL`. `@random` ignores direction; `@rowid` is literal `[[_rowid_]]` with direction and prefixed by first FROM table in provider when missing dot. Empty sort string direct parse yields invalid sort field `""`; API ignores empty `sort` param.
23. **SQL bracket placeholders**: tests' expected SQL is pre-dbx-rewrite; final execution turns `[[x]]` into driver-quoted identifier (splitting last dot), `{{x}}` into quoted table, `{:x}` into `?` bound param; `q.SQL()` and query logs keep original tokens (logs substitute params for readability only). Missing param name errors `Named parameter not found: <name>` at execution.
24. **API errors** from filter/sort are not field-specific validation errors; HTTP 400 with generic message and `data:{}`; hidden field or invalid expressions all 400; `@collection.`/`@request.` in query params for non-superuser 403; collection rule validation gives `validation_invalid_rule`.
25. **No events fired** on failed list queries; successful list fires `OnRecordsListRequest` then `OnRecordEnrich` per record; simulated timing random throttle (0–500ms) after empty result when non-superuser has non-empty list rule and non-empty filter and rate limit key fails (`record_crud.go:104-120`) — note this is API side effect after query, not filter SQL.

---

## Appendix A — Exact SQL helper templates

| Helper | Definition |
|---|---|
| `MultiMatchSubquery.Build` | `SELECT <QuoteColumnName(ValueIdentifier)> as [[multiMatchValue]] FROM <QuoteTableName(FromTableName)> <QuoteTableName(FromTableAlias)> <joins> WHERE <QuoteColumnName(FromTableAlias+".id")> = <QuoteColumnName(TargetTableAlias+".id")>`; each join `LEFT JOIN <QuoteTableName(TableName)> <QuoteTableName(TableAlias)> [ON <On>]`, space-separated; params merged into parent `multi_match_subquery.go:32-69` |
| `manyVsOne.Build` | `NOT EXISTS (SELECT 1 FROM (<subQuery>) {{__sm<8>}} WHERE <NOT comparison>)`; if missing subQuery `0=1` `filter.go:701-738` |
| `manyVsMany.Build` | `NOT EXISTS (SELECT 1 FROM (<left>) {{__ml<8>}} LEFT JOIN (<right>) {{__mr<8>}} WHERE NOT (<comparison>))`; if either missing `0=1`; build error `0=1` `filter.go:644-679` |
| `replaceWithExpression.Build` | if placeholder/old/new nil → `0=1`; else `strings.ReplaceAll(old.Build(...), placeholder, new.Build(...))` `record_field_resolver_replace_expr.go:22-31` |
| `concatExpr.Build` | skip nil/empty; single part without ` AND `/` OR ` (case-insensitive) returned bare; else `(` + join with single space + `)` `filter.go:599-625` |
| `JSONExtract(col,path)` | `(CASE WHEN json_valid([[col]]) THEN JSON_EXTRACT([[col]], '$<path-prefixed>') ELSE JSON_EXTRACT(json_object('pb', [[col]]), '$.pb<path-prefixed>') END)`; prefix `.` if path nonempty and not `[` `dbutils/json.go:34-51` |
| `JSONEach(col)` | `json_each(CASE WHEN iif(json_valid([[col]]), json_type([[col]])='array', FALSE) THEN [[col]] ELSE json_array([[col]]) END)` `dbutils/json.go:10-17` |
| `JSONArrayLength(col)` | `json_array_length(CASE WHEN iif(json_valid([[col]]), json_type([[col]])='array', FALSE) THEN [[col]] ELSE (CASE WHEN [[col]] = '' OR [[col]] IS NULL THEN json_array() ELSE json_array([[col]]) END) END)` `dbutils/json.go:25-32` |
| `JSONEach` multi-match body | `json_each({:dataEach<8>})` / `json_each({:mmdataEach<8>})` with aliases `__dataEach_je-<field><suffix>` / `__mm-__dataEach_je-<field><suffix>` `runner.go:336-383` |
| List rule join expression | `FilterData("id='' \|\| (\n" + *ListRule + "\n)")` built with clone resolver (baseCollection=list rule collection, baseCollectionAlias=join alias, allowHiddenFields=true, joinAliasSuffix=random 8) `record_field_resolver.go:160-208` |
| `HashExp` param names | `p<len(params)>` at build time, keys sorted; nil → `IS NULL`; `[]interface{}` → InExp; default `col={:pN}` `expression.go:175-214` |
| `InExp` params | single value `col={:pN}` (or `<>`), multiple `col IN ({:pN}, ...)`, empty `0=1` (NotIn empty `""`) `expression.go:264-298` |

---

## Appendix B — Quick DSL / compile checklist (implementation order)

1. Read `filter` raw string; apply placeholder replacements if any (none from API).
2. Lex with exact fexpr rules (ASCII identifiers, single/double quotes with `\n\t\r\\\'\"` escapes, numbers with optional leading `-`/one dot, 16 sign ops, `&&`/`||`, comments `//` to newline, groups balanced with quote awareness, functions with args/commas/max depth 3).
3. Parse flat joined expressions/groups; reject empty/incomplete.
4. Count leaves ≤ maxExpressions (default 200), enforce filter length ≤ 3500 before parse.
5. Resolve each leaf: macros first → resolver identifiers (or normalized null/true/false) → text/number placeholders; functions invoke `TokenFunctions` with recursive arg resolution.
6. Build base SQL per operator; normalize equality per §4.4; wrap LIKE params per §4.5; wrap multi-match unless `?` op; apply AfterBuild.
7. Concat with AND/OR and parens per §4.1; keep params map; resolve sorts separately via `SortField.BuildExpr`.
8. Apply resolver joins/DISTINCT/list-rule where in `UpdateQuery`; count query and paginated model query; return result shape.

---

*End of filter/search reference.*
