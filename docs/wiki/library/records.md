# Working with records
Source: `src/nimbase/core/records.nim`, `src/nimbase/core/resolver.nim`, `src/nimbase/core/expand.nim`, `src/nimbase/core/types.nim`, `src/nimbase/core/filesystem.nim`, `src/nimbase/core/fields.nim`

Library code works with records through the `Record` type and the procs in
`nimbase/core/records` (re-exported by `import nimbase`). The same save, delete,
validation and hook paths are used by the REST API. Relation expansion lives in
`nimbase/core/expand`, which is not re-exported by `import nimbase`.

## Record model

```nim
type
  Record* = ref object
    collection*: Collection
    data*: JsonNode             ## canonical JSON values for all collection fields
    original*: JsonNode         ## snapshot when loaded/last saved; nil for new records
    expand*: JsonNode           ## relation expansion map (nil = none)
    isNew*: bool
    ignoreEmailVisibility*: bool
    customVisibility*: Table[string, bool]
    customData*: JsonNode
    newFiles*: Table[string, seq[UploadedFile]]
    deletedFiles*: Table[string, seq[string]]
    plainPassword*: string      ## last plain password set (never persisted)
    passwordChanged*: bool
```

| Proc | Behaviour |
|---|---|
| `newRecord*(c: Collection): Record` | Creates a record with `isNew = true`, `original = nil` and a zero value (`prepareValue(record, nil)`) for every field of `c` |
| `recordFromRow*(c: Collection, row: Row): Record` | Loads every field through `fromDbValue`, sets `original = data.copy()`; `isNew` becomes true only when the resulting `id` is empty |
| `get*(r: Record, key: string): JsonNode` | Returns the canonical value for `key`, falling back to `original` for missing `data` keys; `"expand"` returns `r.expand` (or `JNull`); missing keys return `JNull` |
| `getString*(r, key): string` | Lenient string conversion: strings as-is, ints/floats/bools formatted, null/array/object become `""` |
| `getInt*(r, key): int` / `getFloat*(r, key): float` | Lenient numeric conversion (strings parsed; empty/invalid → 0; booleans 0/1; NaN/Inf-aware floats) |
| `getBool*(r, key): bool` | JSON bool, non-zero number, or strings in `["1","t","T","TRUE","true","True"]` |
| `getStrings*(r, key): seq[string]` | Normalizes a string, array, or scalar to a deduplicated list of non-empty strings (a string containing a JSON array of strings is parsed as an array) |
| `id*(r): string` | `data["id"]` when it is a string, otherwise `""` |
| `isSuperuser*(r): bool` | True when `r.collection.name == "_superusers"` |
| `email*(r): string` / `verified*(r): bool` / `tokenKey*(r): string` | Convenience accessors for the auth fields |
| `isFieldChanged*(r, name): bool` | True for new records or when current data differs from `original` (deep JSON comparison) |

### `set` and field modifiers

```nim
proc set*(r: Record, key: string, value: JsonNode)
```

`set` normalizes values through the field's `prepareValue` and supports
PocketBase-style modifier keys:

| Key | Applies to | Effect |
|---|---|---|
| `expand` | any record | If `value` is a JSON object, replaces `r.expand` with a copy; otherwise ignored |
| `password` | any record | Calls `setPassword` with the string form of `value` (uses the first `PasswordField` in the collection or `"password"`) |
| `name` | all fields | Replaces the field value with `prepareValue(collection.getField(name), value)`. Unknown keys are ignored. Autodate fields ignore direct sets (no-op) |
| `name:autogenerate` | `text` | Appends `generateRandomByPattern(field.autogeneratePattern)` (if non-empty) to the string form of `value` and stores the result |
| `name+` / `name-` | `number` | Adds/subtracts the numeric value of `value` to the current value |
| `+name` | select, relation, file | Prepends the incoming values (deduplicated) before the existing list |
| `name+` | select, relation, file | Appends the incoming values (deduplicated) after the existing list |
| `name-` | select, relation, file | Removes the incoming values from the existing list |
| `name` | select, relation, file | Replaces the list with the incoming unique non-empty strings |

For single-value select/relation/file fields the resulting list keeps its last value
(or the field's empty value when the list is empty). File modifiers also prune
`newFiles` entries whose generated filename is no longer present in the field. An
unknown/missing field is silently ignored.

### Passwords

| Proc | Behaviour |
|---|---|
| `setPassword*(r: Record, plain: string)` | Hashes `plain` with bcrypt at the field's `cost` (default 10 when `cost == 0`; an empty password stores `""`), writes the hash to the first `PasswordField` (or `"password"`), sets `plainPassword = plain` and `passwordChanged = true` |
| `validatePassword*(r: Record, plain: string): bool` | Verifies `plain` against the stored bcrypt hash of the first `PasswordField` (or `"password"`); returns false for missing/malformed hashes |
| `refreshTokenKey*(r: Record)` | Generates a tokenKey using the field's `autogeneratePattern` (or 50 random alphanumerics) and stores it |

For auth collections, saving a record where the password hash or email changed
refreshes `tokenKey` automatically (when `tokenKey` itself was not changed); changing
`tokenKey` or deleting an auth record triggers auth-proxy cleanup hooks. The RPC/API
form layer (`passwordConfirm`, `oldPassword`, email/verified guards) is implemented in
the HTTP API, not in `setPassword`/`saveRecord`.

### Files

```nim
proc addNewFiles*(r: Record, fieldName: string, files: seq[UploadedFile], mode = "replace")
proc removeFiles*(r: Record, fieldName: string, names: seq[string])
proc recordFileKey*(r: Record, filename: string): string
```

- `addNewFiles` requires an existing `FileField` named `fieldName` (raises
  `ValueError("invalid or missing file field: ...")`). `mode` is case-insensitive
  `"replace"` (default), `"append"` or `"prepend"`; anything else raises
  `ValueError("invalid file mode: ...")`.
- Stored filenames are generated from the upload's name: the last 300 chars are kept,
  the extension is sanitized (max 20 chars, falling back to a MIME-detected extension),
  the base is snake-cased, shortened to 100 chars or padded with random chars if
  under 3, and the result is `<base>_<10 random [a-z0-9]><ext>`. `UploadedFile.fieldName`
  is filled with `fieldName` when empty.
- Single-file fields keep the last entry of the resulting list; multi-file fields
  (`maxSelect > 1`) keep every entry, deduplicated by name. The field value is updated
  and pending uploads are stored in `r.newFiles[fieldName]`.
- `removeFiles` removes names from the field value, drops matching pending uploads,
  and records removed existing filenames in `r.deletedFiles[fieldName]` for deletion
  after a successful save.
- On `saveRecord`, pending uploads are written to `app.filesystem` at key
  `<collectionId>/<recordId>/<filename>` inside the save transaction. Uploading requires
  a non-empty record id (`ValueError("uploading files requires the record to have a
  valid nonempty id")`) and a configured filesystem (`ValueError("filesystem is not
  configured")`). If the write fails or an enclosing transaction rolls back, uploaded
  files from that call are deleted. Files no longer referenced after a successful
  commit are deleted (including thumbnails prefix
  `<collectionId>/<recordId>/thumbs_<filename>/`); `deleteRecord` deletes the entire
  `<collectionId>/<recordId>` prefix after commit.

### Serialization

```nim
proc recordToJson*(r: Record, showHidden = false): JsonNode
```

PocketBase public export:

- Adds `collectionId` and `collectionName` unless `customVisibility` sets either key
  to `false`.
- Iterates `collection.fields` in order. A field is included when
  `customVisibility[name]` is set to `true`, or `showHidden` is true, or the field is
  not hidden; `customVisibility[name] = false` hides even non-hidden fields.
- A `password` field serializes `r.plainPassword` (the bcrypt hash is never included).
  For auth collections, `password` and `tokenKey` are deleted unconditionally after
  the loop, even if `showHidden` or custom visibility asked for them.
- For auth collections, `email` is deleted when `emailVisibility` is false unless
  `r.ignoreEmailVisibility` is true.
- `customData` keys (except keys starting with `@pbInternal`, and except
  `collectionId`, `collectionName`, `expand`) are merged at the end unless hidden by
  `customVisibility[k] = false`.
- `expand` is added when `r.expand` is a non-empty object and not hidden by
  `customVisibility["expand"] = false`.

`recordJson(r)` in `nimbase/core/expand` is the API-facing variant: it uses
`recordToJson`, always removes auth `password`/`tokenKey`, and keeps an initialized
(possibly empty) `expand` map.

## Validation, save and delete

### `validateRecord`

```nim
proc validateRecord*(app: App, r: Record)
```

Runs `app.onRecordValidate` (with a final callback that validates every field with
`validateValue`). Field failures are collected into a `ValidationError` whose
`errors` object is keyed by field name and contains `fieldError(code, message,
params?)`. A tagged `onRecordValidate` handler that does not call `next()` skips
per-field validation.

### `saveRecord`

```nim
proc saveRecord*(app: App, r: Record, validate = true, requestInfo: RequestInfo = nil)
```

Raises `ValueError` for a nil record/collection or nil app. Flow:

1. For new records (`r.isNew`), `preCreateAutogen` fills empty text fields with
   `autogeneratePattern` values (invalid pattern becomes
   `ValueError("failed to autogenerate \"<field>\" value: ...")`) and generates an
   empty auth `tokenKey`.
2. Runs the record model hook chain: `onRecordCreate` for new records or
   `onRecordUpdate` for existing records, then (inside the final chain) validation
   when `validate = true`, then `onRecordCreateExecute`/`onRecordUpdateExecute`, then
   `performSaveExecute`. `validate = false` skips both `onRecordValidate` and field
   validation (but not field `onRecordSave` callbacks or unique-index normalization).
3. `performSaveExecute`:
   - forces `verified = true` for records in `_superusers`;
   - calls each field's `onRecordSave` (autodate writes `created`/`updated`;
     text autogenerates; others are no-ops);
   - rejects primary-key changes (`ValueError("primary key change is not allowed")`);
   - for auth updates, refreshes `tokenKey` when email or password changed;
   - rejects an auth record id that already exists in another auth collection with
     `ValidationError` (`id`: `validation_invalid_auth_id`, `"Invalid or duplicated auth
     record id."`);
   - computes old/new file differences;
   - inside `app.db.transaction`: uploads pending files, then
     `INSERT INTO <collection> (...) VALUES (...)` for creates or an `UPDATE` of every
     non-primary-key field for updates (a collection with only a PK runs a no-op
     UPDATE to check existence);
   - a SQLite unique constraint failure is converted to `ValidationError` with
     `validation_not_unique` / `"Value must be unique."` on fields detected in the
     index error message; other `DbError`s propagate.
4. On success: sets `isNew = false`, snapshots `original = data.copy()`, clears
   `plainPassword`, `passwordChanged`, `newFiles`, `deletedFiles`. Deletion of replaced
   files and `onRecordAfterCreateSuccess`/`onRecordAfterUpdateSuccess` are registered
   with `db.onTxComplete`: they run after the outermost transaction commits (or
   immediately when not in a transaction). If the outermost transaction rolls back,
   the new uploads are deleted, `isNew` is restored to true for creates, and the
   corresponding after-error hook fires with `ValueError("the transaction was rolled
   back")`.
5. On any save error: for creates `r.isNew` is set back to true, the matching
   `onRecordAfterCreateError`/`onRecordAfterUpdateError` hook is fired (errors from
   error hooks are swallowed), and the original exception is re-raised.

Hook `onRecordCreate`/`onRecordUpdate`/`Execute` handlers that omit `next()` skip
validation/writes without raising; `saveRecord` then still fires the after-success
hook (see [Hooks reference](hooks.md)).

### `deleteRecord` and `truncateCollection`

```nim
proc deleteRecord*(app: App, r: Record, requestInfo: RequestInfo = nil)
proc truncateCollection*(app: App, c: Collection)
```

- `deleteRecord` raises `ValueError` for nil/invalid app or record, and
  `ValueError("view records cannot be deleted")` for view records.
- Runs `onRecordDelete` → `onRecordDeleteExecute`; the final callback rejects new/id-less
  records with `ValueError("the model can be deleted only if it is existing and has a
  non-empty primary key")`, then inside a transaction deletes the row and cascades
  relation references.
- Cascade: for every collection with a `RelationField` pointing at the deleted
  collection (collections sorted by name), finds records referencing the deleted id
  (JSON arrays handled via `json_each`), removes the id from each relation field, and:
  - if the field has `cascadeDelete = true` and no ids remain, recursively calls
    `deleteRecord` on the referring record;
  - if the field is `required` and no ids remain (and cascade did not delete it),
    raises `ValueError("the record cannot be deleted because it is part of a required
    reference in record <id> (<collection> collection)")`;
  - otherwise saves the referring record with `validate = false`.
- On success (after outermost commit) deletes the record's whole storage prefix
  `<collectionId>/<recordId>` and fires `onRecordAfterDeleteSuccess`. On failure it
  fires `onRecordAfterDeleteError` and re-raises. Rollback of an enclosing transaction
  fires the after-error hook instead and keeps files.
- `truncateCollection` raises a `ValidationError` (with empty `errors` and message
  `"view collections cannot be truncated since they don't store their own records"`)
  for view collections. Otherwise it loops inside a transaction selecting up to 500
  records at a time and deleting each through `deleteRecord`, so hooks, cascades and
  file cleanup run. Nil `c` returns silently; nil app/db returns silently.

## Finders

| Proc | Behaviour |
|---|---|
| `findRecordById*(app, collectionNameOrId, id): Record` | Returns the record or `nil`; unknown collection or missing row returns `nil` |
| `findRecordsByIds*(app, collectionNameOrId, ids): seq[Record]` | Returns existing records in the order of `ids`, omitting missing ids; empty inputs return `@[]` |
| `findFirstRecordByData*(app, collectionNameOrId, field, value: JsonNode): Record` | Finds the first row whose field equals `value` (prepared/normalized through the field and compared with its DB value); returns `nil` if missing/unknown field/error |
| `findAuthRecordByEmail*(app, collectionNameOrId, email): Record` | Case-insensitive (`COLLATE NOCASE`) email lookup in an auth collection; returns `nil` otherwise |
| `findRecordsByFilter*(app, c, filter, sort = "", limit = 0, offset = 0, params: JsonNode = nil): seq[Record]` | Loads records matching a PocketBase filter; `limit = 0` means no limit; `sort` is a comma list with optional `-` prefix for descending; `params` replaces `{:name}` placeholders with JSON values (string values Go-quoted). Invalid filters raise `ValueError("invalid filter expression: ...")`; no API rules, enrichment or expansion are applied automatically |
| `findFirstRecordByFilter*(app, c, filter, params: JsonNode = nil): Record` | First record matching `filter` (limit 1), or `nil` |
| `countRecords*(app, c: Collection, whereSql = "", params: Params = @[]): int` | `COUNT(*)` with optional raw SQL where clause (a leading `where ` is used as-is; otherwise wrapped in parentheses). Returns 0 on nil inputs or SQL error |

`findRecordsByFilter` uses `RecordFieldResolver` with the default allowed field
patterns and hidden fields allowed, but does not check collection API rules. Use the
rule helpers below or the HTTP API for rule enforcement.

### Filter/sort and rule helpers

```nim
proc newRecordFieldResolver*(app: App, baseCollection: Collection,
                             requestInfo: RequestInfo,
                             allowHiddenFields: bool): RecordFieldResolver
proc allowedFields*(r: RecordFieldResolver): seq[string]
proc setAllowedFields*(r: RecordFieldResolver, newAllowedFields: seq[string])
proc allowHiddenFields*(r: RecordFieldResolver): bool
proc setAllowHiddenFields*(r: RecordFieldResolver, allowHiddenFields: bool)

proc buildRuleFilter*(app, c, rule: string, requestInfo: RequestInfo):
  tuple[expr: string, params: Params, resolver: RecordFieldResolver]
proc ruleWhere*(...) # alias of buildRuleFilter
proc recordMatchesRule*(app: App, c: Collection, recordId, rule: string,
                        requestInfo: RequestInfo): bool
proc canAccessRecord*(app: App, r: Record, requestInfo: RequestInfo,
                      rule: Option[string]): bool
```

- Filter syntax is PocketBase's; see [Filter syntax](../concepts/filter-syntax.md).
  Supported modifiers include `:each`, `:isset`, `:length`, `:lower`, and `:changed`
  (the resolver implements the same runner as PocketBase); `params` replace
  `{:name}` placeholders before parsing.
- `buildRuleFilter`/`ruleWhere` create a resolver with `allowHiddenFields = true`,
  compile `rule` to SQL (`expr`, `params`), and return the resolver so the caller can
  add relation joins to a `SelectQuery` with `resolver.updateQuery(query)`. An empty
  rule returns `("", @[], resolver)`.
- `recordMatchesRule` executes a `SELECT 1 ... WHERE id = :recordId` filtered by the
  rule; returns false for nil app/db/collection or a missing record, true for an
  empty rule when the record exists.
- `canAccessRecord`: superuser auth (`requestInfo.auth.isSuperuser`) returns true;
  `rule.isNone()` returns false (locked, superuser only); `some("")` returns true;
  otherwise checks `recordMatchesRule` and swallows errors as false.

## Relation expansion

Import explicitly: `import nimbase/core/expand`.

```nim
const MaxExpandDepth* = 6
type ExpandFetchFunc* = proc (relField: RelationField,
                              relIds: seq[string]): seq[Record] {.closure.}
proc recordJson*(r: Record): JsonNode
proc normalizeExpands*(paths: seq[string]): seq[string]
proc expandRecords*(app: App, records: seq[Record], expands: seq[string],
                    fetchFunc: ExpandFetchFunc = nil):
                    Table[string, string] {.discardable.}
proc expandRecord*(app: App, record: Record, expands: seq[string],
                   fetchFunc: ExpandFetchFunc = nil):
                   Table[string, string] {.discardable.}
```

- `normalizeExpands` removes spaces, trims leading/trailing dots, drops empty entries
  and drops paths that are strict prefixes of another path, preserving order.
- Paths are dot-separated relation fields (`author`, `author.team`). A back-relation
  is written `<childCollection>_via_<relationField>` (the deprecated syntax
  `<childCollection>(<relationField>)` is also accepted). The relation field must point
  back to the base collection.
- `expandRecords` expands the input records in place. Without `fetchFunc`, related
  records are loaded with `findRecordsByIds`; a custom `fetchFunc` can enforce API
  rules/visibility (the REST API provides one). Nested expansion recurses up to depth
  6. Expanded relation objects/arrays are stored under `record.expand[fieldName]`,
  merging previously expanded data by record id. Failed paths are returned in the
  table (path → error message) and do not abort other paths.
- `expandRecord` is a convenience wrapper over `expandRecords(@[record], ...)` returning
  an empty table for a nil record.

## Complete example

```nim
import std/[json, options, tables, strutils]
import nimbase
import nimbase/core/expand

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-records"))
app.bootstrap()

# Create a collection to work with (see collections.md for details).
let c = newCollection(CollectionTypeBase, "posts")
c.addField(TextField(name: "title", required: true, max: 200))
c.addField(SelectField(name: "tags", values: @["news", "tech"], maxSelect: 3))
c.addField(NumberField(name: "views"))
c.addField(AutodateField(name: "created", onCreate: true))
c.addField(AutodateField(name: "updated", onCreate: true, onUpdate: true))
c.listRule = some("")
c.viewRule = some("")
saveCollection(app, c)

# New record with zero values for every field.
var post = newRecord(app.findCollection("posts"))
post.set("title", %"Hello")
post.set("tags", %*["news"])
post.set("views+", %2)
post.set("views+", %3)
saveRecord(app, post)
echo post.id, " views=", post.getInt("views")

# Field access and modifiers on a loaded record.
var loaded = findRecordById(app, "posts", post.id)
doAssert not loaded.isNil
loaded.set("tags+", %"tech")       # append
loaded.set("views-", %1)           # decrement
saveRecord(app, loaded)

# Password helpers on an auth collection.
let authCol = app.findCollection("users")
let user = newRecord(authCol)
user.set("email", %"alice@example.com")
user.setPassword("secret123")
saveRecord(app, user)
echo "password valid: ", user.validatePassword("secret123")

# Query with filters, sorting and placeholders.
let found = findRecordsByFilter(app, app.findCollection("posts"),
  "title = {:title}", sort = "-views", limit = 10, offset = 0,
  params = %*{"title": "Hello"})
echo "found: ", found.len

let first = findFirstRecordByFilter(app, app.findCollection("posts"),
  "views >= 1", %*{})
echo "first: ", (if first.isNil: "none" else: first.id)

# Expand relation fields (none on this collection: returns failure paths).
let failures = expandRecords(app, found, @["author"])
echo "expand failures: ", failures.len

# Serialise publicly (hidden fields omitted, expand included when non-empty).
echo $recordToJson(found[0])

# Delete removes cascades and stored files through the hook chain.
deleteRecord(app, loaded)
truncateCollection(app, app.findCollection("posts"))
echo "count: ", countRecords(app, app.findCollection("posts"))
app.close()
```

## See also

- [Records concept](../concepts/records.md)
- [Records API](../api/records.md)
- [Filter syntax](../concepts/filter-syntax.md)
- [API rules](../concepts/api-rules.md)
- [Fields (all 14 types)](../concepts/fields.md)
- [Working with collections](collections.md)
- [Hooks reference](hooks.md)
- [Filesystem](filesystem.md)
