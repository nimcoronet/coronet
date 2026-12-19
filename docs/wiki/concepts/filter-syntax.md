# Filter syntax
Source: `src/coronet/tools/fexpr.nim`, `src/coronet/tools/search.nim`, `src/coronet/core/resolver.nim`

Filters are used by the `filter` query parameter of search/list endpoints (records, collections, logs, etc.), by collection API rules, and by the Nim helpers `findRecordsByFilter` / `findFirstRecordByFilter` / `buildFilterExpr` / `buildRuleFilter`. Coronet ports PocketBase's `fexpr` parser (v0.7.0), `tools/search` filter compiler, and `RecordFieldResolver`. The same compiler also builds `sort` expressions.

## Limits, defaults and query parameters

| Item | Value | Notes |
|---|---|---|
| `filter` max length | 3500 bytes | Checked per filter string before parsing (`max filter length limit reached`). |
| Max expressions per filter | 200 leaf comparisons | Includes nested groups (`max filter expressions limit reached`). |
| `sort` max fields | 8 | `max sort expressions limit reached`. |
| Sort field max length | 255 bytes | `max sort field length limit reached`. |
| `page` | default 1 | `<= 0` normalized to 1. |
| `perPage` | default 30, max 1000 | `<= 0` → 30, `> 1000` → 1000. |
| `skipTotal` | default `false` | Truthy parse: `1,t,T,TRUE,true,True`; falsy: `0,f,F,FALSE,false,False`; anything else is an error. When true, `totalItems` and `totalPages` are `-1`. |
| Unsupported filter syntax | HTTP list endpoints | Return `400` with `message: "Something went wrong while processing your request."` and `data: {}`; Nim helper functions raise `ValueError` with the detailed message. |

Search provider query parsing (`Provider.Parse`) reads only the first value of each query parameter and the five parameters `skipTotal`, `page`, `perPage`, `sort`, `filter` (in that order); unknown parameters are ignored. Raw query parsing rejects `;` (`invalid semicolon separator in query`), malformed `%` escapes (`invalid URL escape`), invalid ints (`invalid int value: <raw>`), and invalid bools (`invalid bool value: <raw>`). A raw HTTP `filter` does **not** perform `{:placeholder}` substitution (see [Escaping and placeholders](#escaping-and-placeholders)).

## Lexical grammar and expression structure

```
filter      = ws? group (ws? join ws? group)* ws?
group       = expression | "(" ws? filter? ws? ")"
expression  = operand ws? sign ws? operand
operand     = identifier | text | number | function
join        = "&&" | "||"
sign        = "=" | "!=" | "~" | "!~" | "<" | "<=" | ">" | ">="
            | "?=" | "?!=" | "?~" | "?!~" | "?<" | "?<=" | "?>" | "?>="
identifier  = (letter | "@" | "_" | "#") (letter | digit | "_" | "." | ":")*
text        = "'" (...) "'" | '"' (...) '"'
number      = "-"? digit+ ("." digit+)?
function    = identifier "(" args? ")"
comment     = "//" ... newline
```

- **Whitespace** is only space, tab (`\t`), and newline (`\n`); `\r` is an unexpected character. `//` starts a comment to end of line and is ignored like whitespace; a single `/` gives `invalid comment`.
- **Identifiers/paths** may contain letters, digits, `_`, `.` and `:` after the first character, must not end in `.` or `:`, and may not be a single `@`, `_`, or `#`. Field paths are split by `.`; modifiers use a trailing `:<modifier>`. Each field access is resolved against `RecordFieldResolver` and must match its allowed-field patterns (below).
- **Numbers** have an optional leading `-`, digits, and at most one decimal point. No exponent notation (`1e5` scans as number `1` followed by identifier `e5`), no leading dot, no trailing dot, no `-` after digits. Number literals are bound as floating-point SQL parameters.
- **Text** uses single or double quotes. Escapes: `\n` (LF), `\t` (TAB), `\r` (CR), `\\`, `\'`, `\"`; any other backslash sequence keeps the backslash literally (`\x` → `\x`). Unterminated text errors `invalid quoted text "<literal>"`.
- **Functions**: the `(` must immediately follow the function name (no whitespace between name and `(`); otherwise the name is an identifier and `(` starts a group. Arguments are identifiers (a nested function if followed by `(`), numbers, or text — not expressions/groups/operators inside the argument list. Empty argument lists are allowed (`f()`); one trailing comma is allowed; consecutive commas error (`unexpected comma in function "..."`). Nesting is limited to 3 levels (`max nested function arguments reached (max: 3)`). Unknown function at resolution → `unknown function "<name>"`.
- **Groups** `(...)` are parsed recursively; an empty group `()` errors (`empty filter expression`). `scanGroup` preserves quoted strings and nested parentheses while finding the matching `)`; a missing close errors `invalid formatted group - missing N closing bracket(s)`.
- **Joins** are `&&` and `||`; maximal runs of `&`/`|` must be exactly one of those, else `invalid join operator "<literal>"`. Signs are scanned as maximal runs of `=? !><~` and must be one of the 16 operators, else `invalid sign operator "<literal>"`.
- **No parser precedence**: the parser produces a flat sequence of expression groups with the join token before each item (the first item defaults to `&&`). The SQL emitter joins items in order with `AND`/`OR`, wrapping a sequence in parentheses if needed; SQLite's own precedence (`AND` binds tighter than `OR`) then applies. Use parentheses to make grouping explicit.
- Parser state errors: `expected left operand (identifier, function, text or number), got "<lit>" (<kind>)`; `expected a sign operator, got "<lit>" (<kind>)`; `expected right operand (identifier, function text or number), got "<lit>" (<kind>)` (the missing comma is in the source message); `expected && or ||, got "<lit>" (<kind>)`; `empty filter expression`; `invalid or incomplete filter expression`.

## Operators

| Operator | SQL / behavior |
|---|---|
| `=` | Equality with empty/NULL normalization (see below). |
| `!=` | Inequality with empty/NULL normalization. |
| `~` | `LIKE` substring match with `ESCAPE '\'`. A text/param right operand is auto-wrapped in `%...%` unless it contains an unescaped `%` (see [LIKE escaping](#like-escaping)). If the right operand is a column (no params), SQL uses `(% || R || %)`. SQLite `LIKE` is case-insensitive for ASCII. |
| `!~` | `NOT LIKE`, same wrapping/escaping as `~`. |
| `<`, `<=`, `>`, `>=` | Plain SQLite comparison of the resolved identifiers/params. |
| `?=`, `?!=`, `?~`, `?!~`, `?<`, `?<=`, `?>`, `?>=` | Any-match variants: use exactly the same SQL comparator/equality/LIKE logic as the unprefixed operator, but they **omit the multi-match `NOT EXISTS` constraint**. On ordinary (non-multi-match) fields they are identical to the unprefixed operator. On multi-match resolution paths (relations to other fields, non-unique back-relations, `@collection.*`, `:each` on multiple fields, `@request.body.<relation>` paths) the unprefixed operator requires **all** matched values to satisfy the condition, while the `?` operator matches when **any** joined value satisfies it. |

### Equality and NULL/empty normalization

For `=`/`!=` (`resolveEqualExpr`):

- If either side requires `NullFallbackDisabled` (JSON fields and JSON paths, `geoDistance()` results, `@request.body.*:changed`, JSON paths from `SimpleFieldResolver`), the comparison is direct: `L IS R` for `=`, `L IS NOT R` for `!=`.
- Empty identifiers (`NULL`, `''`, `""`) and empty parameters are treated as empty values:
  - both sides empty → `'' = ''` / `'' IS NOT ''`;
  - at least one side known non-empty (identifier `1`/`0`/`true`/`false`, or a non-empty bound parameter; `strftime()` results use `NullFallbackEnforced` and are never "known non-empty") → direct `L = R` / `L IS NOT R` with an empty side replaced by `''`;
  - left empty only → `('' = R OR R IS NULL)` / `('' IS NOT R AND R IS NOT NULL)`;
  - right empty only → `(L = '' OR L IS NULL)` / `(L IS NOT '' AND L IS NOT NULL)`;
  - otherwise → `COALESCE(L, '') = COALESCE(R, '')` / `COALESCE(L, '') IS NOT COALESCE(R, '')`.
- `true`/`false` resolve to SQL `1`/`0` (when no field has that name; those names are reserved field names). `null` resolves to `NULL`.
- Practical consequences: `field = null` and `field = ''` both match empty text fields (or SQL NULL), and `field != null` matches non-empty values; a numeric `0` is not equal to `''` in SQLite (use `number = 0`). On a JSON field, `jsonField = null` becomes `JSON_EXTRACT(jsonField, '$') IS NULL` and does not treat `""` as NULL.

### LIKE escaping

For `~`/`!~`:

- Right operand with no bound params (e.g. a column): `L LIKE ('%' || R || '%') ESCAPE '\'` (or `NOT LIKE`), with no wrapping/escaping.
- Right operand with params: SQL `L LIKE R ESCAPE '\'`; every right-side param is converted to a string (null → `""`, numbers compact, text as-is) and:
  - if it contains an **unescaped** `%` (a `%` not immediately preceded by a single `\`; two backslashes mean the `%` is unescaped), the value is used **unchanged** (no wrapping, no escaping) — this lets callers pass their own LIKE pattern;
  - otherwise every unescaped character from the set `\`, `%`, `_` is escaped with a preceding backslash, then the result is wrapped as `%<escaped>%`.
- Examples: `'abc'` → `%abc%`; `'ab%c'` → `ab%c` (unchanged); `'ab_c'` → `%ab\_c%`; `'ab\_c'` → `%ab\_c%`; `'ab\c'` → `%ab\\c%`; `'a\nb\'` → `%a\nb\\%`.

### Any-of (`?`) and multi-match in practice

- Relation path to another field: for a single relation `author.name = 'A'` and back relations with a single-column unique index, there is one joined row; `?` has no effect. For a multiple relation `tags_rels.name = 'A'` means every related record's name is `'A'` (the query includes a `NOT EXISTS` subquery requiring no related row fails the condition); `tags_rels.name ?= 'A'` means at least one related record has name `'A'`.
- Back-relations `collection_via_field`: a single back-relation without a single-column unique index, and any multiple back-relation, enable multi-match; `?` gives any-match semantics.
- `@collection.<collection>.*`: always uses a cross join over all rows of the target collection and enables multi-match; unprefixed comparisons require all target rows to match, `?` comparisons match if any target row matches. Use `?` for ordinary existence checks.
- `:each` on a multiple `select`/`relation`/`file` field enables multi-match; `field:each = 'x'` requires every element to be `'x'`, `field:each ?= 'x'` requires at least one element to be `'x'`.
- On a direct multi-valued field without `:each` (e.g. `tags` select multiple or `rels` relation multiple), Coronet resolves the column itself (the stored JSON string for arrays), so `tags = 'a'` compares the JSON text to `'a'` (false for `["a","b"]`) and `tags ?= 'a'` behaves identically; use `tags:each ?= 'a'` for element checks and `tags:length` for length. `tags ~ 'a'` / `tags ?~ 'a'` performs LIKE on the stored JSON text.
- `:length` on a multiple field does not by itself enable multi-match; `:length ?= 2` / `:length = 2` compare the array length.

## Field paths and relations

- A plain identifier `field` resolves to the column on the base collection; `relation.field` traverses a single relation with a LEFT JOIN; for a single non-multiple relation whose next path segment is exactly `id`, the resolver optimizes to the relation column itself (`rel.id` is equivalent to `rel`, no join).
- Multiple relations use `json_each(...)` over the normalized column to join each related row; when the next path segment is a relation or field, joins chain with aliases like `<table>-<field>`, `__je-<alias>`, etc. Filtering through a multiple relation joins rows and (for unprefixed operators) adds a `NOT EXISTS` multi-match subquery.
- Back relations use `collection_via_field` syntax (e.g. `comments_via_post.text ~ 'hello'`). The referenced collection must contain a `relation` field named `field` whose `collectionId` points to the current collection. Expansion also supports deprecated `collection(field)`, filters do not.
- `json` and `geoPoint` fields: path segments after the field are extracted with `JSON_EXTRACT` (empty/non-array JSON is wrapped for extraction, empty string/null handled). Numeric path segments use array indices (`JSON_EXTRACT(col, '$[0]')`); other segments use object keys (`$.a.b`). A top-level `json` field without a subpath is also JSON-extracted and uses `NullFallbackDisabled`. JSON path depth is not limited by the relation-depth limit.
- Relation traversal depth is limited to 6 relation hops (`max nested relations reached for field "<name>"`).
- Missing/unknown fields error (`unknown field "<name>"` / `failed to resolve field "<field>"`), except under `@request.*` where missing paths resolve to `NULL` (not errors). Hidden fields error `non-filterable field "<name>"` when hidden fields are not allowed; back-relation hidden fields error `non-filterable back relation field "<name>"`.
- When a join is made to a collection other than the base collection and hidden fields are not allowed, the joined collection's `listRule` is enforced as described in [API rules](api-rules.md) (`listRule = null` errors; non-empty listRule adds `id='' || (rule)` to the query; distinct is used).

## `@request.*` fields

Allowed-field regexes in `RecordFieldResolver` (defaults; replaceable via `setAllowedFields`):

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

- If there is no request info (e.g. `findRecordsByFilter`), every resolvable `@request.*` path resolves to `NULL`.
- `@request.context` and `@request.method` are exact paths (no modifiers allowed by the allowed-field regex). Context values: `default`, `password`, `otp`, `oauth2`, `realtime`, `protectedFile`, `expand`, `batch`.
- `@request.query.<name>` and `@request.headers.<name>`: values from the request as strings; header keys are normalized to lowercase with `-` → `_` (e.g. `X-Token` → `x_token`). Missing paths or paths into a scalar resolve to `NULL` (or `FALSE` for `:isset`). If the last path key matches a `number` field on the base collection, a numeric string value is cast to a float.
- `@request.auth.*`: see above; plain fields are static, other paths join the auth collection. Missing paths resolve to `NULL`; hidden-field errors are not nullified.
- `@request.body.*`: parsed request body with special handling when the first body path segment names a field of the base collection (see below).

### `@request.body` special handling

When the path starts with `@request.body.` and has more than two segments:

1. Split the modifier on the body field name (unknown modifier → `unknown modifier in "<combined>"`).
2. If the base collection has no field with that name: fall through to static request extraction over the body object. Nested object/array paths work by dot segments (array indices must be non-negative decimal integers); values are JSON types or strings (numbers/bools preserved, objects/arrays converted to deterministic JSON strings); missing paths → `NULL`. Only `:lower` and `:isset` are allowed here; any other recognized modifier (e.g. `:changed`, `:each`, `:length`) errors `invalid modifier sequence <name>:<modifier>`. A string value at the last key matching a `number` field on the base collection is parsed as float.
3. If the base collection has the named field:
   - **Relation field with a further path** (`@request.body.rel.field...`): the body value's ids (string or string array; missing/empty → `NULL`) are used to LEFT JOIN the target collection (`ON id IN (<ids>)`), then the remaining path resolves on the target collection (including relations, JSON paths and modifiers). The join joins every base row with the referenced request record(s); if the relation field is multiple, multi-match is enabled. When hidden fields are not allowed, the target collection's list rule is enforced.
   - **Direct field with a modifier** (path length 3):
     - `:changed` — builds a boolean expression `@request.body.<name>:isset = true && @request.body.<name> != <name>` (the submitted body key must exist and the submitted value must differ from the current record column). Works for any existing collection field; the `!=` comparison uses `NullFallbackDisabled`. If the key is absent, the expression is false. Use like `@request.body.title:changed = true`.
     - `:lower` — `LOWER(<body value cast to string>)`; missing key behaves as `""` (not `NULL`).
     - `:length` — allowed only for multi-value fields (`select`, `relation`, `file`); otherwise errors `field "<name>" doesn't support multivalue operations`. Returns an integer literal: missing/`null` → 0, scalar/string → 1, array → length.
     - `:each` — allowed only for multi-value fields; otherwise the same `doesn't support multivalue operations` error. Joins `json_each` over the body value normalized to an array (scalar wrapped; missing/`null` → empty array). If the field is multiple, enables multi-match.
     - `:isset` or no modifier — falls through to static request extraction: the submitted body value (missing → `NULL`; number-field strings parsed as float) or `TRUE`/`FALSE` presence check for `:isset`.
4. On the REST record endpoints, `@request.body` is the processed request data described in [Records](records.md): modifiers applied to base fields, hidden fields stripped for non-superusers, generated filenames for file uploads, unknown keys retained. On other endpoints it is the raw parsed JSON/form body.

## `@collection.*` fields

Syntax: `@collection.<collectionNameOrId>[:alias].<fieldPath>`.

- The collection may be referenced by name or id (loaded from the cache/app). An optional `:alias` allows referencing the same collection multiple times in one filter; aliases become join aliases `__collection_alias-<alias>`, the default alias is `__collection-<collectionName>`.
- Resolution adds a `LEFT JOIN <targetCollection> <alias>` with **no ON clause** (a cross join of every target row with each base row) and always enables multi-match. The field path is then resolved on the target collection, supporting its fields, relations, JSON paths and modifiers.
- Without a `?` operator, the comparison must hold for every row of the target collection (enforced with a `NOT EXISTS` subquery over the cross join); with a `?` operator, it matches when at least one row of the target collection satisfies it. Typical existence checks:
  - `@collection.comments.post ?= id` — any comment references this record;
  - `@collection.roles.role ?= 'admin'` — at least one role record has role `admin`;
  - `@collection.members:author.role ?= 'admin'` — reference the members collection under an alias.
- Path must contain at least collection + field (`@collection.name.field`); insufficient parts error `invalid @collection field path in "<field>"`; missing collection errors `failed to load collection "<name>" from field path "<field>"`.
- In API client filters/sorts, `@collection.` is forbidden for non-superusers (`403`); internal rules may use it. When hidden fields are not allowed, hidden fields in the target collection error and its `listRule` is enforced on the join.

## Modifiers

Modifiers are written as a suffix `:<name>` on a field path. `splitModifier` recognizes exactly `each`, `isset`, `length`, `lower`, `changed`. More than one colon (e.g. `field:a:b`) is not split (treated as part of the field name); an unrecognized two-part suffix errors `unknown modifier in "<field>:<modifier>"` at resolution time.

| Modifier | Supported on | Behavior |
|---|---|---|
| `:lower` | Regular final fields (any type), static request fields (`@request.query.*`, `@request.headers.*`, `@request.body.*` static paths), direct existing `@request.body.<field>`, and final fields reached through relations/body relations. | Wraps the resolved identifier/value in SQL `LOWER(...)`. For static request values: `NULL` stays `NULL`, otherwise `LOWER(:param)`. For direct `@request.body.<existingField>`: `LOWER(:param)` with the stringified body value (missing → `""`). On regular fields, the auth `email` visibility guard is applied around the lowered expression. SQLite's `LOWER` folds ASCII case only. |
| `:length` | `select`, `relation`, `file` fields (single or multiple) and `@request.body.<existingMultiField>`. | Regular field: `json_array_length(...)` over the normalized array expression (`''`/NULL → 0, scalar JSON → 1, array → length). Body field: integer literal count of the submitted value (`nil`/missing → 0, scalar → 1, array → length). On a non-multi-value regular field the modifier is ignored (falls through to default resolution); on a non-multi-value body field it errors `field "<name>" doesn't support multivalue operations`. |
| `:each` | `select`, `relation`, `file` fields and `@request.body.<existingMultiField>`. | Regular field: joins `json_each` over the normalized array expression and resolves to the joined `value`. Works on single-valued multi fields (array of one) but only multiple fields enable multi-match, so unprefixed operators require all elements and `?` operators any element. Body field: joins `json_each` over the deterministic JSON of the submitted value normalized to an array; multiple body fields enable multi-match. Errors as above for non-multi-value body fields; ignored on non-multi regular fields. |
| `:isset` | Static request extraction paths (`@request.query.*`, `@request.headers.*`, `@request.body.*` unknown/direct-field fallthrough). | Returns SQL `TRUE` if the key path exists in the static request data (even if its value is `null`/empty), else `FALSE`, with no params. On regular record fields and joined paths the modifier is ignored (falls through to default resolution). |
| `:changed` | Direct `@request.body.<existingCollectionField>` only (path length 3 with an existing base collection field). | Boolean expression: body key is present **and** its submitted value differs from the record's current column value (`@request.body.<name>:isset = true && @request.body.<name> != <name>`), with `NullFallbackDisabled`. Compare with `= true`/`= false` or combine with other expressions. Missing body key → false. On a non-collection body path it errors `invalid modifier sequence <name>:changed`; on nested paths (e.g. `@request.body.rel.title:changed`) the modifier is ignored after relation traversal. |

## Identifier macros

All 16 macros are case-sensitive exact identifiers, evaluated from the current UTC time when the expression is compiled (each becomes a bound parameter):

| Macro | Value type / format |
|---|---|
| `@now` | string `yyyy-MM-dd HH:mm:ss.mmmZ` (UTC PocketBase datetime). |
| `@yesterday` | string, current time minus 24 hours (UTC PB format). |
| `@tomorrow` | string, current time plus 24 hours (UTC PB format). |
| `@second` | integer 0–59 (UTC). |
| `@minute` | integer 0–59 (UTC). |
| `@hour` | integer 0–23 (UTC). |
| `@day` | integer day of month (1–31, UTC). |
| `@month` | integer month 1–12 (UTC). |
| `@weekday` | integer Sunday = 0 … Saturday = 6 (UTC). |
| `@year` | integer year (UTC). |
| `@todayStart` | string `yyyy-MM-dd 00:00:00.000Z` (UTC start of today). |
| `@todayEnd` | string `yyyy-MM-dd 23:59:59.999Z` (UTC end of today). |
| `@monthStart` | string first day of current UTC month, `00:00:00.000Z`. |
| `@monthEnd` | string last day of current UTC month, `23:59:59.999Z`. |
| `@yearStart` | string Jan 1 of current UTC year, `00:00:00.000Z`. |
| `@yearEnd` | string Dec 31 of current UTC year, `23:59:59.999Z`. |

Examples: `created >= @todayStart && created <= @todayEnd`, `created >= @yesterday`.

## Functions

Only two token functions are registered (`tokenFunctions`):

### `geoDistance(lonA, latA, lonB, latB)`

- Requires exactly 4 arguments, else `[geoDistance] expected 4 arguments, got <n>`.
- Each argument must be an identifier or number token (text is rejected: `[geoDistance] argument <i> must be an identifier or number`, 0-based index). Resolution failures are wrapped `[geoDistance] failed to resolve argument <i>: <error>`.
- Emits the great-circle distance in kilometres:
  `6371 * acos(min(1, max(-1, cos(radians(latA)) * cos(radians(latB)) * cos(radians(lonB) - radians(lonA)) + sin(radians(latA)) * sin(radians(latB)))))`
  (arguments in the signature order `lonA, latA, lonB, latB`), with `NullFallbackDisabled`. Multi-match subqueries/afterBuild on arguments are not propagated; merged params are preserved.
- Example: `geoDistance(location.lon, location.lat, 13.4, 52.5) < 10` or with numeric fields.

### `strftime(format, [timeValue, modifier...])`

- Accepts 1–10 arguments: `< 1` → `[strftime] expected at least 1 arguments, got <n>`; `> 10` → `[strftime] too many arguments (max allowed 10, got <n>)`.
- Argument 0 must be text, else `[strftime] expects the first argument to be a format string`; resolution errors wrap as `[strftime] failed to resolve format argument: <error>`.
- With only 1 argument: emits `strftime(<format>)` with `NullFallbackEnforced`.
- Argument 1 (when present) must be text, identifier, or number, else `[strftime] expects the second argument to be of a valid time-value type`; resolution errors wrap as `[strftime] failed to resolve time-value argument: <error>`.
- Arguments 2+ are SQLite modifiers and must each be text, else `[strftime] invalid modifier argument <i> - can be only string` (0-based modifier index); resolution errors wrap similarly. All identifiers are joined with commas: `strftime(formatIdent,timeIdent,modifier1,...)`. Duplicate parameter keys with conflicting values error `conflicting param key <key>`; merged parameters are bound.
- Result uses `NullFallbackEnforced`. If the resolved time-value has a multi-match subquery, the subquery's value identifier is rewritten to the full `strftime(...)` expression and attached to the result.
- Examples: `strftime('%Y-%m', created) = '2026-12'`, `strftime('%Y-%m', created, '+1 years', '+5 months') = '2027-05'`, `strftime('%Y', created)`.

## Sorting

`sort` is a comma-separated list of fields; each entry is trimmed:

- Leading `-` → descending (`DESC`); leading `+` is stripped and ascending (`ASC`); no prefix → ascending.
- `@random` → SQL `RANDOM()`.
- `@rowid` → rowid expression (`_rowid_`) with the requested direction; the search provider qualifies it with the query's table alias when appropriate.
- Any other name is resolved with the same `RecordFieldResolver` (relations, JSON paths, modifiers supported). `buildSortExpr` rejects a field if resolution fails, produces params, produces an empty identifier, or resolves to literal `NULL` → error `invalid sort field "<name>"`.
- A field producing joins (e.g. relation paths) triggers `resolver.updateQuery` (joins + `DISTINCT`).
- Limits: at most 8 sort fields and 255 bytes per field name. In the HTTP API, any sort error becomes `400` generic; non-superusers using `@collection.`/`@request.` in sort get `403`, and hidden sort fields give `400`.

## Escaping and placeholders

### Text escaping

Inside quoted strings, escape a quote (`\'` or `\"`), backslash (`\\`), or use `\n`, `\t`, `\r`. Other backslashes are literal. Example:

```
title = 'It\'s ok' && note = "line1\nline2"
```

### LIKE escaping

For `~`/`!~`, escape LIKE wildcards in literal values with a backslash: `%` → `\%`, `_` → `\_`, `\` → `\\`. Recall that a right-hand param containing an unescaped `%` is treated as a raw LIKE pattern (no auto-wrapping/escaping); to search for a literal percent sign, escape it as `\%` so no unescaped `%` is present and the auto-wrapper escapes it to `\%` and wraps with `%`. Examples: `title ~ '100\%'` matches `100%` anywhere; `title ~ '%foo%'` uses the explicit pattern as-is.

### Placeholders (`{:name}`)

Placeholder replacement is available only through the Nim APIs (`buildFilterExpr` / `buildFilterExprWithLimit` with replacements, or `findRecordsByFilter(..., params = ...)`), not through HTTP `filter` query parameters. Replacement happens on the raw filter string before parsing:

- `{:key}` is replaced with the serialized value:
  - `Params` (`DbValue`): `dvNull` → `null`; `dvInt` → decimal integer; `dvFloat` → Go-style compact number; `dvText` → Go double-quoted string with escapes; `dvBlob` → `""`.
  - `JsonNode`: `JNull` → `null`; `JBool` → `true`/`false`; `JInt` → decimal; `JFloat` → compact number; `JString` → Go double-quoted string; `JArray`/`JObject` → deterministic compact JSON (sorted object keys) inside a Go double-quoted string.
- Because replacement inserts text into the filter before lexing, strings become quoted text tokens and are later bound as SQL parameters (never concatenated into SQL).
- In an HTTP `filter` parameter without replacements, `{:x}` is parsed as filter text and fails lexing with `unexpected character '{'`.

## Error summary

Nim helpers surface `ValueError` with detailed messages; HTTP list endpoints collapse filter/sort/resolution failures to a generic `400` (except the `403` superuser-field guards and the collection `listRule = null` `403`). Common detailed messages:

| Cause | Message |
|---|---|
| Empty filter | `empty filter expression` |
| Incomplete parse | `invalid or incomplete filter expression` |
| Left/right operand resolution | `invalid left operand "<lit>" - <error>` / `invalid right operand "<lit>" - <error>` |
| Unknown field | `unknown field "<name>"` or `failed to resolve field "<field>"` (wrapped in left/right operand) |
| Hidden field | `non-filterable field "<name>"` (or `non-filterable back relation field "<name>"`) |
| Unknown modifier | `unknown modifier in "<field>:<modifier>"` |
| Modifier on wrong static field | `invalid modifier sequence <name>:<modifier>` |
| Multi-value operation on non-multi body field | `field "<name>" doesn't support multivalue operations` |
| Relation depth | `max nested relations reached for field "<name>"` |
| Missing relation collection | `failed to load field "<name>" collection` |
| Bad relation target | `field "<name>" is not a valid relation` |
| Back relation errors | `failed to load back relation field "<name>" collection`, `missing back relation field "<name>"`, `invalid back relation field "<name>"`, `invalid collection reference of a back relation field "<name>"` |
| `@collection` path | `invalid @collection field path in "<field>"`, `failed to load collection "<name>" from field path "<field>"` |
| Function arity/type/unknown | see `geoDistance`/`strftime` sections and `unknown function "<name>"` |
| Filter length/expressions/sort limits | `max filter length limit reached`, `max filter expressions limit reached`, `max sort expressions limit reached`, `max sort field length limit reached`, `invalid sort field "<name>"` |

## Examples

`curl` filter examples on `GET /api/collections/posts/records`:

```bash
# Published posts by title substring, newest first
curl -G http://127.0.0.1:8090/api/collections/posts/records \
  --data-urlencode 'filter=published = true && title ~ "nim" && created >= @yesterday' \
  --data-urlencode 'sort=-created'

# Any tag equals "news" (tags is a multiple select)
curl -G http://127.0.0.1:8090/api/collections/posts/records \
  --data-urlencode 'filter=tags:each ?= "news"'

# Back-relation + nested relation + JSON path
curl -G http://127.0.0.1:8090/api/collections/posts/records \
  --data-urlencode 'filter=comments_via_post.author.verified = true && meta.stats.views > 10'

# geoDistance function
curl -G http://127.0.0.1:8090/api/collections/places/records \
  --data-urlencode 'filter=geoDistance(lon, lat, 13.4, 52.5) < 5'
```

JS SDK:

```js
import PocketBase from 'pocketbase';

const pb = new PocketBase('http://127.0.0.1:8090');
const list = await pb.collection('posts').getList(1, 20, {
  filter: 'published = true && (author = @request.auth.id || tags:each ?= "featured")',
  sort: '-created',
});
```

Complete Nim program using `findRecordsByFilter` with placeholder params:

```nim
import std/[json, options, os]
import coronet/core/[types, app, collections, collections_db, records, resolver, fields]

proc main() =
  let dir = "tmp/coronet_filter_example"
  removeDir(dir)
  let pbApp = newApp(AppConfig(dataDir: dir))
  pbApp.bootstrap()
  defer: pbApp.close()

  var posts = newCollection(CollectionTypeBase, "posts")
  posts.fields.add TextField(id: "text_title", name: "title")
  posts.fields.add NumberField(id: "num_views", name: "views")
  posts.listRule = some("")
  saveCollection(pbApp, posts)
  posts = pbApp.findCollection("posts")

  let r = newRecord(posts)
  r.set("title", %"Hello")
  r.set("views", %3)
  saveRecord(pbApp, r)

  let found = findRecordsByFilter(pbApp, posts, "views >= {:min}", "-views", 10, 0,
    %*{"min": 2})
  echo found.len # 1

main()
```

## See also

- [API rules](api-rules.md)
- [Records](records.md)
- [Fields (all 14 types)](fields.md)
- [Collections](collections.md)
- [Records API](../api/records.md)
- [Overview: errors, pagination, fields, expand, rate limits](../api/overview.md)
- [Tools (security, cron, datetime, ...)](../library/tools.md)
