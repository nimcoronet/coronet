# Records
Source: `src/coronet/core/records.nim`, `src/coronet/core/expand.nim`, `src/coronet/apis/records_crud.nim`, `src/coronet/core/request.nim`, `src/coronet/tools/picker.nim`

A record is one row of a collection's record table (or one row returned by a view collection). `Record.data` is a canonical JSON object holding every field of the collection; `Record.original` is a snapshot of the last loaded/saved data; `Record.expand` holds expanded relation records. This page covers the record model, setters/modifiers, validation, save/delete lifecycle, file handling, serialization, expansion, finders and the REST record endpoints.

## Record object model

| `Record` field | Type | Meaning |
|---|---|---|
| `collection` | `Collection` | Owning collection (schema). |
| `data` | `JsonNode` | JObject with canonical values for every field in the collection. |
| `original` | `JsonNode` | JObject snapshot of `data` when loaded or last saved; `nil` for new records. |
| `expand` | `JsonNode` | JObject mapping relation field names to expanded record JSON or arrays; `nil` when not expanded. |
| `isNew` | bool | `true` for records not yet persisted. |
| `ignoreEmailVisibility` | bool | When true, an auth record's `email` is serialized even if `emailVisibility` is false (self, manager, superuser). |
| `customVisibility` | `Table[string, bool]` | Per-field serialization visibility override (e.g. superusers unhide all non-secret fields). |
| `customData` | `JsonNode` | Extra keys merged into exported JSON (e.g. set by `onRecordEnrich`). |
| `newFiles` | `Table[string, seq[UploadedFile]]` | Pending file uploads per file field (already assigned stored names). |
| `deletedFiles` | `Table[string, seq[string]]` | Persisted file names to delete after a successful save. |
| `plainPassword` | string | Last plain password set, used only for validation; never persisted. |
| `passwordChanged` | bool | Whether `plainPassword` changed since load. |

- `newRecord(c)` creates `isNew = true` and initializes `data[f.name]` to `f.prepareValue(record, nil)` (the field's zero value: `""`, `0`, `false`, `[]`, `null`, or `{"lon":0,"lat":0}`).
- `recordFromRow(c, row)` builds a record from a SQLite row using each field's `fromDbValue`, sets `original = data.copy()`, and sets `isNew = (id == "")`.

### Accessors

| Proc | Behavior |
|---|---|
| `get(r, key)` | JSON value for `key`; special key `"expand"` returns `r.expand` or `JNull`. Falls back to `original`, returns `JNull` when missing. |
| `getString(r, key)` | String conversion: string as-is, int/float/bool stringified, `null` → `""`, arrays/objects → `""`. |
| `getInt(r, key)` | Int conversion: int; float truncated (0 if NaN/out of int64 range); bool 1/0; string parsed as int then float else 0; null/array/object 0. |
| `getFloat(r, key)` | Same conversion rules as number field (`null`/invalid → 0, bool 1/0, numeric strings parsed, NaN/Inf recognized). |
| `getBool(r, key)` | bool; int/float ≠ 0; string in `1`, `t`, `T`, `TRUE`, `true`, `True`; else false. |
| `getStrings(r, key)` | Unique non-empty string slice using `jsonToUniqueStrings` rules. |
| `r.id` | `data["id"]` string or `""`. |
| `isFieldChanged(r, name)` | Always true for new records; otherwise compares current value to `original` structurally. |
| `email(r)`, `verified(r)`, `tokenKey(r)` | Convenience accessors for auth system fields. |

## System and special fields

- **`id`**: the primary key is a `text` field with `primaryKey: true` and default `autogeneratePattern: "[a-z0-9]{15}"`. On create, if `id` is empty, `preCreateAutogen` generates a 15-character `[a-z0-9]` value from the field's autogenerate pattern (or the collection's custom pattern). A client may supply a valid id; validation enforces the field's min/max/pattern and PK rules (including no PK changes on update).
- **Auth collections** have system fields `password`, `tokenKey`, `email`, `emailVisibility`, `verified`:
  - `tokenKey` is generated on create if empty (from its `autogeneratePattern`, normally 50 `[a-zA-Z0-9]` characters; fallback random 50). On update, if the password hash or email changed while `tokenKey` itself was not changed, `saveRecord` regenerates `tokenKey` (`refreshTokenKey`).
  - `password` is bcrypt-hashed by `setPassword` (cost from field `cost` if > 0, otherwise 10); empty plain input stores `""`. `validatePassword(plain)` uses bcrypt verify against the stored hash.
  - Superuser records (`_superusers`) are always forced to `verified = true` on save (both in `performSaveExecute` and the record compat hook), and the installer record `__pbinstaller@example.com` is removed once another superuser is created.
  - Auth record ids must be unique across **all** auth collections: on save, if the id exists in another auth collection, a `ValidationError` on field `id` with code `validation_invalid_auth_id` and message `Invalid or duplicated auth record id.` is raised.
- **`created`/`updated`** are ordinary `autodate` fields when a collection defines them; their values are maintained by the field's `onRecordSave` hook (see [Fields](fields.md)).

## Setting fields and modifiers

`record.set(key, value)` normalizes the value according to the field type and applies modifiers. Unknown keys are ignored. Special keys:

- `"expand"`: if value is a JSON object, sets/merges `record.expand` as a copy (does not set a field).
- `"password"` (or the collection's password field name): calls `setPassword` with the stringified value.

Modifier behavior (see [Fields](fields.md) for the full table):

- `number`: `<name>+` adds and `<name>-` subtracts the supplied numeric delta from the current value.
- `select`, `relation`, `file`: `<name>` replaces; `+<name>` prepends incoming values; `<name>+` appends; `<name>-` removes supplied values. Values are unique, empty dropped; single-value fields keep the last resulting element.
- `text`: `<name>:autogenerate` casts the value to a string and appends a random value generated from the field's `autogeneratePattern`.
- `password`: `<name>` sets and bcrypt-hashes the plain value, updating `plainPassword` and `passwordChanged`.
- `autodate`: `<name>` is a no-op (raw data can still be modified directly by hooks).
- All other types accept `<name>` only.

### API request binding

At the REST record endpoints (`POST`/`PATCH`), request bodies are parsed as follows:

- Accepted non-empty `Content-Type`s (raw header prefix, case-sensitive): `application/json`, `multipart/form-data`, `application/x-www-form-urlencoded`, `text/xml`, `application/xml`. JSON must be an object; malformed JSON/form → `400` generic `Something went wrong while processing your request.` (the parser's invalid-formatting message is replaced). Unsupported content type with a body → `400` `Unsupported Content-Type.` A non-empty XML body gets the generic `400` on record endpoints (the request-info map cannot decode XML), though other struct endpoints parse XML. Empty body → `{}` regardless of header.
- Multipart fields are strings (repeated keys become arrays); a multipart field named `@jsonPayload` is parsed as a JSON object and merged into the data. Uploaded files are collected per form field name (`field`, `+field`, `field+`).
- Modifier keys in the data are resolved against a fresh copy of the record: keys are sorted by length ascending (so base keys run before longer modifiers), each accepted key is applied through `record.set`, the modifier key is removed, and the resulting base field value is written back into the request data. For password fields the plain value is carried through the data for form validation.
- Hidden fields are stripped from the submitted data and pending uploads for non-superusers (except the auth `password` field). On PATCH, only submitted fields (plus unknown keys) are in the data.
- Auth forms (`passwordConfirm`, `oldPassword`, email/verified guards) are handled in `apis/records_crud.nim`:
  - On create, an auth record requires `password` and `passwordConfirm` (even for superusers); they must match (`validation_required` / `validation_values_mismatch` on `passwordConfirm`). (The OAuth2 context can synthesize a random password and disable these validators.)
  - On create/update without manager access (`manageRule` match or superuser), changing `email` or `verified` from the original value → `validation_values_mismatch` on that field (on create the original `verified` is false, so setting `verified: true` is rejected).
  - On update, a non-manager changing the password must supply a valid `oldPassword` (bcrypt-verified); missing → `validation_required`, wrong → `validation_invalid_old_password` (`Missing or invalid old password.`) on `oldPassword`.
- The request data is also stored as `info.body` for API rules (`@request.body`); on create/update this is the processed data (modifiers resolved, hidden fields stripped, generated file names for uploads) and unknown submitted keys are retained.

## Validation

Field validation is invoked by `saveRecord` unless `validate = false` (through `validateRecordInternal`):

1. `onRecordValidate` hook chain runs; its final callback validates all fields (`validateFields`).
2. `validateFields` iterates every collection field, calls `field.validateValue(app, record)`, and collects the first error per field into a JObject keyed by field name. If any errors exist it raises `ValidationError(errors)`.

The API converts a `ValidationError` during create/update into `400` with message `Failed to create record.` / `Failed to update record.` and `data` = the field errors object (each value `{code, message, params?}`). `validateRecord(app, r)` exposes the hook+validation chain directly.

`errorJson` applies PocketBase's `sentenize` to every top-level error `message` and every nested `message` in `data` (trim, uppercase first char, append `.` unless ending `.?!`; internal `"Invalid or expired OTP"` returns `"Invalid or expired OTP."`).

## Save lifecycle (`saveRecord`)

`saveRecord(app, r, validate = true, requestInfo = nil)` creates (when `r.isNew`) or updates a record:

1. **Pre-create autogeneration** (new records only): every `TextField` with a non-empty `autogeneratePattern` and empty value gets a generated random value; an auth record's `tokenKey` is generated when empty.
2. **Create/update hook chain**:
   - Fires `onRecordCreate` (new) or `onRecordUpdate` (existing). Each hook receives a `RecordEvent` and must call `e.next()` to continue; hooks may replace `e.record`.
   - Final callback: runs `onRecordValidate` → per-field validation (if `validate = true`) → fires `onRecordCreateExecute` / `onRecordUpdateExecute`.
   - Final callback of the execute hook runs `performSaveExecute`.
3. **`performSaveExecute`:**
   - Forces superuser `verified = true`; calls every field's `onRecordSave` (autodate timestamps; text autogen on new records); rejects primary-key changes (`primary key change is not allowed`); refreshes auth `tokenKey` when hash/email changed; enforces cross-auth-collection id uniqueness; computes old file names to delete after commit (old persisted names no longer present, plus `deletedFiles` entries not present in the new value); ensures pending upload names appear in file field data.
   - Inside one SQLite transaction: uploads pending files to the filesystem under `<collectionId>/<recordId>/<filename>` (requires a non-empty record id and configured filesystem), then `INSERT`s all fields (create) or `UPDATE`s all fields except the primary key/id (update). If any step fails, newly uploaded files in that call are deleted from storage.
   - Unique-index SQLite errors are translated to a `ValidationError`: for each collection field whose lowercased `table.field` appears in the error's unique-constraint column list, field error `validation_not_unique` (`Value must be unique.`); if no field matches, re-raise the DB error.
4. **On error:** fires `onRecordAfterCreateError` or `onRecordAfterUpdateError` with the error, resets `isNew = true` for creates, and re-raises.
5. **On success (deferred until outermost transaction commits):**
   - Clears per-save state (`plainPassword = ""`, `passwordChanged = false`, `newFiles`, `deletedFiles`), sets `isNew = false` and `original = data.copy()`.
   - Registers an outer-transaction completion callback: on commit, deletes replaced/removed storage files (and `thumbs_<filename>/` for each deleted file) and fires `onRecordAfterCreateSuccess` / `onRecordAfterUpdateSuccess`. On outer rollback, deletes files uploaded by this save, resets `isNew = true` for creates, and fires the corresponding `onRecordAfter*Error` hook instead. Outside a transaction this runs immediately.

`validate = false` skips the validation hook chain and field validation, but still runs create/update hooks, `performSaveExecute`, and after hooks (used by cascade reference updates).

## Deletion and cascade (`deleteRecord`)

- View collection records cannot be deleted: `ValueError("view records cannot be deleted")` (API returns 400 `Unsupported collection type.`).
- Hook chain: `onRecordDelete` → final callback verifies the record is existing with a non-empty id (`ValueError("the model can be deleted only if it is existing and has a non-empty primary key")`) → `onRecordDeleteExecute` → final callback loads relation references and runs a transaction:
  1. Deletes the row from the collection table.
  2. For every collection (sorted by collection name) with a `relation` field targeting this collection, loads referencing records (in batches of up to 8000; single column equality or `json_each` for multiple). For each referencing record, removes one occurrence of the deleted id from the relation value:
     - If `cascadeDelete` is true and the resulting relation is empty → recursively `deleteRecord` the referencing record.
     - Else if `required` is true and the relation is now empty → raises `ValueError("the record cannot be deleted because it is part of a required reference in record <id> (<collection> collection)")`, rolling back the whole delete.
     - Otherwise saves the referencing record with the remaining ids using `saveRecord(..., validate = false)`.
- On error: fires `onRecordAfterDeleteError` and re-raises. On success: the storage removal of prefix `<collectionId>/<recordId>` and `onRecordAfterDeleteSuccess` are deferred to outermost transaction commit; on outer rollback `onRecordAfterDeleteError` fires and files are kept.
- The REST delete handler maps any non-API failure to `400` `Failed to delete record. Make sure that the record is not part of a required relation reference.`; success returns `204` with an empty body.
- `truncateCollection(app, c)` (see [Collections](collections.md)) deletes all records through `deleteRecord` in batches of 500 inside one transaction, so hooks, cascades, and file cleanup run.

## Serialization

### `recordToJson(r, showHidden = false)` and `recordJson(r)`

Public record export (`recordToJson`):

1. `collectionId` and `collectionName` are added first (unless `customVisibility` disables them).
2. Fields are emitted in collection field order. Visibility: `customVisibility[field]` if present; else `true` if `showHidden`; else `not field.hidden`. Hidden fields are skipped.
3. A `password` field is emitted as `r.plainPassword` (empty after save/load; the bcrypt hash is never emitted). Other fields emit `get(r, field)`.
4. `customData` keys are merged afterwards, skipping keys starting with `@pbInternal`, keys `collectionId`/`collectionName`/`expand`, and any key whose `customVisibility` is explicitly `false`. `customData` keys matching real field names overwrite those entries.
5. Auth collections always delete `password` and `tokenKey` from the output, even if `customVisibility` unhid them.
6. If an auth record has `emailVisibility = false` and `ignoreEmailVisibility` is false, `email` is deleted from the output.
7. `expand` is added only when `r.expand` is a non-empty JSON object and not hidden by `customVisibility["expand"]`.

`recordJson(r)` is used by the REST API: it wraps `recordToJson`, unconditionally removes auth `password`/`tokenKey`, and emits `expand` whenever `r.expand` is an initialized JSON object — including an empty `{}` (for example after a successful `?expand=` request with no matching relations). `customVisibility["expand"] = false` suppresses it.

API responses apply `?fields=` **once** inside `e.json()` (record handlers do not pre-pick): comma-separated dot paths, `*` wildcard, and `:excerpt(max, withEllipsis?)` (strips HTML/collapses whitespace, truncates to `max` runes, appends `...` when truthy in `castToBool`: `1`, `t`, `T`, `TRUE`, `true`, `True`). Paginated results (exact keys `page`, `perPage`, `totalItems`, `totalPages`, `items`) apply the picker to `items` only. Invalid picker syntax/modifier → `400` default message on every JSON route.

### Enrichment and email visibility

Before serialization, list/view/create/update responses run `onRecordEnrich` hooks and `defaultEnrichRecords`:

- `autoResolveRecordsFlags`:
  - If the requester is a superuser, every non-secret field gets `customVisibility[field] = true` (except auth `password`/`tokenKey`), and `ignoreEmailVisibility = true`.
  - For auth collections: if the requester is viewing their own record, that record gets `ignoreEmailVisibility = true`. If the collection's `manageRule` is non-empty and matches a record for the requester, that record also gets `ignoreEmailVisibility = true`.
- Expand paths from `?expand=` are processed (see below).

### Expansion (`?expand=`)

`expandRecords` expands relation paths on records in place and returns a table of failed paths → error messages; the API logs failures as warnings and omits those expansions rather than failing the request.

- Paths are comma-separated; `normalizeExpands` removes spaces, trims leading/trailing dots, drops empty entries, drops duplicate paths, and removes a path if a longer path starts with it plus a dot (e.g. `author,author.mentor` → only `author.mentor`).
- Each path segment is either:
  - a direct `relation` field of the current collection; or
  - a back relation written `collection_via_field` (e.g. `comments_via_post`), requiring a `relation` field on the named collection that points back to the current collection and references its id. Expansion also accepts the legacy `collection(field)` syntax; filters only support `_via_`.
  - Nested paths use dots (`author.mentor`, max depth 6; deeper paths are not expanded).
- Single relations expand to a record JSON object, multiple relations to an array; expanded records are serialized with `recordJson`, and nested expansion populates their own `expand` object. If a relation has no valid related records, the owning record gets/keeps an empty `expand` map (API emits `"expand": {}` when expansion was processed).
- API expansion fetch uses request context `expand` (`@request.context = 'expand'`):
  - Superusers bypass rule checks.
  - Non-superuser: expanding a hidden relation field is rejected for that path (`only superusers can expand hidden field "<name>"`); a target collection with `viewRule = null` is rejected (`only superusers can view collection "<name>" records`); a non-empty `viewRule` filters the fetched related records; enrich hooks and email visibility rules run on the expanded records too.
- `recordToJson` (without `recordJson`) emits `expand` only if non-empty.

## Registration in hooks and broadcast

Record saves/deletes fire the record hooks listed above; realtime record-change events are derived from record after-success hooks registered by the realtime API (see [Realtime](realtime.md) and [Hooks reference](../library/hooks.md)). `onRecordsListRequest`, `onRecordViewRequest`, `onRecordCreateRequest`, `onRecordUpdateRequest`, and `onRecordDeleteRequest` fire around the corresponding API operations. A request hook that does not call `e.next()` can stop processing/write its own response; hooks are described in [Hooks reference](../library/hooks.md).

## Record REST endpoints

All record routes are under `/api/collections/{collection}/records`; `{collection}` is the collection id or case-insensitive name. Create/update body limit is computed dynamically: 32 MiB + per-field allowances (`file`: `maxSize or 5 MiB` × `maxSelect or 1`; `json`: `maxSize or 1 MiB`; `editor`: `maxSize or 5 MiB`). The route-level `pbBodyLimit` has the same id as the global 32 MiB middleware and replaces it in place, so this computed limit is effective (larger than 32 MiB accepted when computed larger); exceeding it → `413` `Request entity too large.`. Missing collection: POST/PATCH body-limit middleware returns `404` `Missing or invalid collection context.`; GET/DELETE handlers return `404` `Missing collection context.`. View collections reject create/update/delete with `400` `Unsupported collection type.`.

| Method & path | Rules & behavior |
|---|---|
| `GET /api/collections/{collection}/records` | Requires `listRule` not `null` for non-superusers (`403` `Only superusers can perform this action.`). Non-empty `listRule` is applied as a WHERE filter; client `filter`/`sort` then run with hidden fields disallowed for non-superusers (hidden field in filter/sort → `400` generic). Non-superusers may not use `@collection.`/`@request.` in `filter`/`sort` (`403` `Only superusers can filter by @collection.` / `@request.`). Query params: `page` (default 1, `<=0` → 1), `perPage` (default 30, `<=0` → 30, max 1000), `sort`, `filter`, `skipTotal` (`true` → `totalItems`/`totalPages` are `-1`), `expand`, `fields`. Invalid query/filter/sort → `400` generic (`Something went wrong while processing your request.`, `data: {}`). Response: `{page, perPage, totalItems, totalPages, items: [...]}` (empty items `[]`). |
| `GET /api/collections/{collection}/records/{id}` | `viewRule = null` → `403` for non-superusers; non-empty rule filters by id and rule; no match/nonexistent → `404` `The requested resource wasn't found.`; empty rule → find by id only. Hidden fields are omitted for non-superusers; email visibility applies. Supports `expand` and `fields`. |
| `POST /api/collections/{collection}/records` | `createRule = null` → `403`; non-empty rule is evaluated against a dummy single-row CTE built from the submitted/processed record (empty id replaced with a temporary id, `verified` forced false in the dummy if present) and `@request.body`; failure → `400` `Failed to create record.` with `data: {}`. If `manageRule` matches, the form runs with manager access. Success `200` with record JSON (after enrich/expand). Multipart uploads supported. |
| `PATCH /api/collections/{collection}/records/{id}` | `updateRule = null` → `403`; record must exist (`404`) and, for a non-superuser with a non-empty rule, must match the rule (`404` if not, concealing existence); the rule sees the new request body. Manager access is granted when `manageRule` matches. Success `200` with record JSON (after enrich/expand). |
| `DELETE /api/collections/{collection}/records/{id}` | `deleteRule = null` → `403`; non-superuser with expression rule must match (`404` if missing/mismatch); empty rule deletes any existing id. Success `204`; required relation failure → `400` `Failed to delete record. Make sure that the record is not part of a required relation reference.` Last superuser deletion guard → `400` `You can't delete the only existing superuser.` |

Additional endpoint behaviors:

- Body validation errors for create/update have `message` `Failed to create record.` / `Failed to update record.` and `data` containing the field errors object.
- On create, `?fields=`/`expand` are applied to the response; on update same. `expand` on list/view/create/update can also be requested; failed expansions are omitted from `expand` (request still succeeds).
- Non-superusers cannot filter/sort by hidden fields (400) or by `@collection.`/`@request.` (403).
- Rate limits configured in settings apply per collection action (`list`, `view`, `create`, `update`, `delete`) and can return `429` `Too Many Requests.` (see [Settings](settings.md)).
- List requests with a non-superuser non-empty `listRule`, a non-empty `filter`, and zero results apply a randomized timing delay (throttled to 3 attempts per 3 seconds per collection/IP; up to 500 ms delay) to reduce timing leak of rule matching.
- After record creation/deletion, relation references, file cleanup, and auth proxy records (`_authOrigins`, `_mfas`, `_externalAuths`, `_otps`) are handled by the compat hooks in `records_crud.nim`; e.g. verifying an auth record deletes its `_externalAuths` and refreshes `tokenKey`; changing password deletes `_authOrigins`/`_mfas`; deleting an auth record deletes all four proxy-record types.

## Finders and library functions

```nim
proc newRecord*(c: Collection): Record
proc recordFromRow*(c: Collection, row: Row): Record
proc get*(r: Record, key: string): JsonNode
proc getString*(r: Record, key: string): string
proc getInt*(r: Record, key: string): int
proc getFloat*(r: Record, key: string): float
proc getBool*(r: Record, key: string): bool
proc getStrings*(r: Record, key: string): seq[string]
proc set*(r: Record, key: string, value: JsonNode)
proc setPassword*(r: Record, plain: string)
proc validatePassword*(r: Record, plain: string): bool
proc refreshTokenKey*(r: Record)
proc isFieldChanged*(r: Record, name: string): bool
proc addNewFiles*(r: Record, fieldName: string, files: seq[UploadedFile], mode = "replace")
proc removeFiles*(r: Record, fieldName: string, names: seq[string])
proc recordToJson*(r: Record, showHidden = false): JsonNode
proc validateRecord*(app: App, r: Record)
proc saveRecord*(app: App, r: Record, validate = true, requestInfo: RequestInfo = nil)
proc deleteRecord*(app: App, r: Record, requestInfo: RequestInfo = nil)
proc truncateCollection*(app: App, c: Collection)
proc findRecordById*(app: App, collectionNameOrId, id: string): Record
proc findRecordsByIds*(app: App, collectionNameOrId: string, ids: seq[string]): seq[Record]
proc findFirstRecordByData*(app: App, collectionNameOrId, field: string, value: JsonNode): Record
proc findAuthRecordByEmail*(app: App, collectionNameOrId, email: string): Record
proc countRecords*(app: App, c: Collection, whereSql = "", params: Params = @[]): int
```

- `findRecordById`, `findFirstRecordByData`, `findAuthRecordByEmail` return `nil` when not found (never raise for missing). `findAuthRecordByEmail` compares `email` case-insensitively (`COLLATE NOCASE`). `findFirstRecordByData` prepares the value with the field's `prepareValue`/`toDbValue` and matches `field = value`.
- `findRecordsByIds` returns records in the order of the supplied ids, omitting ids that do not exist.
- `countRecords` counts rows in the collection table; `whereSql` may start with `WHERE` or is wrapped in parentheses; `params` are bound parameters.
- `findRecordsByFilter(app, c, filter, sort = "", limit = 0, offset = 0, params = nil)` / `findFirstRecordByFilter` use the same filter compiler with hidden fields allowed and no request info; filter build errors are wrapped as `invalid filter expression: <error>`. See [Filter syntax](filter-syntax.md).

### Complete Nim example

```nim
import std/[json, options, os]
import coronet/core/[types, app, collections, collections_db, records, fields]

proc main() =
  let dir = "tmp/coronet_records_example"
  removeDir(dir)
  let pbApp = newApp(AppConfig(dataDir: dir))
  pbApp.bootstrap()
  defer: pbApp.close()

  var posts = newCollection(CollectionTypeBase, "posts")
  posts.fields.add TextField(id: "text_title", name: "title", required: true)
  posts.fields.add NumberField(id: "num_views", name: "views")
  posts.listRule = some("")
  saveCollection(pbApp, posts)
  posts = pbApp.findCollection("posts")

  let r = newRecord(posts)
  r.set("title", %"Hello")
  r.set("views+", %2)
  saveRecord(pbApp, r)

  echo r.id.len > 0             # true
  echo r.getInt("views")        # 2
  let found = findRecordById(pbApp, "posts", r.id)
  echo found.getString("title") # "Hello"
  deleteRecord(pbApp, found)

main()
```

## See also

- [Collections](collections.md)
- [Fields (all 14 types)](fields.md)
- [API rules](api-rules.md)
- [Filter syntax](filter-syntax.md)
- [Authentication](authentication.md)
- [Files and thumbnails](files-and-thumbnails.md)
- [Realtime](realtime.md)
- [Records API](../api/records.md)
- [Records HTTP overview](../api/overview.md)
- [Working with records (Nim library)](../library/records.md)
- [Hooks reference](../library/hooks.md)
