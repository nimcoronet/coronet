# Collections
Source: `src/coronet/core/collections.nim`, `src/coronet/core/collections_db.nim`, `src/coronet/core/tablesync.nim`, `src/coronet/apis/collections.nim`, `src/coronet/core/migrations.nim`

A collection defines a record table (or view), its fields, indexes, API rules and type-specific options. Collections are stored as rows in the `_collections` table of `data.db`, cached in `App.collectionsById` / `App.collectionsByName`, and managed through the superuser-only `/api/collections` API or the equivalent Nim functions.

## Collection types

| `type` | Meaning | Record storage | Default fields |
|---|---|---|---|
| `base` | Ordinary record table | SQLite table named after the collection | `id` |
| `auth` | Authentication record table | SQLite table named after the collection | `id`, `password`, `tokenKey`, `email`, `emailVisibility`, `verified` (+ unique indexes on `tokenKey` and `email`) |
| `view` | Read-only SQL view over other tables | SQLite view (`CREATE VIEW`) | None at construction; inferred from `viewQuery` |

`newCollection(kind, name, id = "")` treats an unknown/empty `kind` as `base`. `validateCollection` rejects an empty or unknown type on an existing model (`validation_required` / `validation_in_invalid`).

## Collection JSON shape

`collectionToJson(c, includeSecrets = false)` produces the API shape (the default redacts secrets). Common keys:

| Key | Type | Default | Description |
|---|---|---|---|
| `id` | string | `pbc_<crc32>` | 1–100 characters, `^\w+$` (`A-Za-z0-9_`). Immutable on update. |
| `name` | string | `""` | Collection name and record table/view name. 1–255 characters, `^\w+$`, no `_via_`, unique case-insensitively. Immutable for system collections. |
| `type` | string | `"base"` | `base`, `auth`, or `view`. Immutable on update. |
| `system` | bool | `false` | System flag. Immutable on update; system collections cannot be deleted/renamed or have rules changed. |
| `fields` | array | type-dependent | Field objects (see [Fields](fields.md)). |
| `indexes` | string[] | `[]` | Raw `CREATE [UNIQUE] INDEX ...` SQL strings. Not allowed on view collections. |
| `listRule`, `viewRule`, `createRule`, `updateRule`, `deleteRule` | string or `null` | `null` | API rule expressions. `null` = superuser-only, `""` = public, non-empty = filter expression (see [API rules](api-rules.md)). View collections must keep `createRule`/`updateRule`/`deleteRule` null. |
| `created`, `updated` | string | now | PocketBase date strings (`yyyy-MM-dd HH:mm:ss.fffZ`, UTC). `updated` changes on every save. |

Type-specific keys:

- `view`: `viewQuery` (string, required non-empty).
- `auth`: `authRule` (string or null; default `""`), `manageRule` (string or null; default `null`), plus the auth option objects flattened into the collection JSON:
  - `authAlert`: `{enabled, emailTemplate: {subject, body}}` (default `enabled: true`, default template).
  - `oauth2`: `{providers: [...], mappedFields: {id, name, username, avatarURL}, enabled}` (default `enabled: false`, `providers: []`, all mapped fields `""`).
  - `passwordAuth`: `{enabled, identityFields}` (default `enabled: true`, `identityFields: ["email"]`).
  - `mfa`: `{enabled, duration, rule}` (default disabled, duration 600, rule `""`).
  - `otp`: `{enabled, duration, length, emailTemplate}` (default disabled, duration 180, length 8, default OTP template).
  - `authToken`, `passwordResetToken`, `emailChangeToken`, `verificationToken`, `fileToken`: `{secret, duration}`. Defaults: durations `432000`, `1800`, `1800`, `86400`, `180` seconds; `secret` is 50 random alphanumeric characters. `secret` is omitted from default API serialization (present only with `includeSecrets = true`, e.g. internal/DB export).
  - `verificationTemplate`, `resetPasswordTemplate`, `confirmEmailChangeTemplate`: `{subject, body}` with PocketBase default subjects/bodies.

OAuth2 provider object keys: `pkce` (null or bool), `name`, `clientId`, `clientSecret` (omitted from default serialization when empty/redacted), `authURL`, `tokenURL`, `userInfoURL`, `displayName`, `extra` (object).

### Storage vs API JSON

- In `_collections`, rules are nullable `TEXT` columns (SQL `NULL` = none). Type-specific options live in the `options` JSON column: `{}` for base collections, `{"viewQuery": ...}` for views, and `authRule`, `manageRule`, and all auth option keys (`authAlert`, `oauth2`, `passwordAuth`, `mfa`, `otp`, token configs, templates; missing keys stored as JSON `null`) for auth collections. The API flattens these into the collection JSON.
- `collectionFromRow` reads the row back, restoring `authOptions` from `options` and filling missing auth defaults via `normalizeAuthOptionsObject`.
- `includeSecrets = false` redacts token `secret` fields and provider `clientSecret` fields without mutating the cached collection; `includeSecrets = true` emits them.
- `copyCollection` deep-copies fields (via JSON), indexes, authOptions, and all metadata.

## IDs and defaults

- Default collection id: `"pbc_" & decimal(CRC32("type" & "name"))`. Example: `collectionChecksumId("auth", "_superusers") == "pbc_3142635823"`. If a client supplies an `id`, it is kept.
- While a new collection still has its autogenerated id, `saveCollection`/`validateCollection` recomputes it from the final `type` + `name` and appends `2`, `3`, … up to a unique id; old id substrings in index names are replaced with the new id. A manually supplied id is never changed.
- `_collections` DDL (exact PocketBase schema): columns `id` (`TEXT PRIMARY KEY DEFAULT ('r'||lower(hex(randomblob(7)))) NOT NULL`), `system` (`BOOLEAN DEFAULT FALSE NOT NULL`), `type` (`TEXT DEFAULT "base" NOT NULL`), `name` (`TEXT UNIQUE NOT NULL`), `fields` (`JSON DEFAULT "[]" NOT NULL`), `indexes` (`JSON DEFAULT "[]" NOT NULL`), `listRule`, `viewRule`, `createRule`, `updateRule`, `deleteRule` (`TEXT DEFAULT NULL`), `options` (`JSON DEFAULT "{}" NOT NULL`), `created`, `updated` timestamp text. Index `idx__collections_type` on `type`.
- `generateId()` returns 15 random characters from `[a-z0-9]` (used for default record ids).

### Default fields per type

`newCollection` and `normalizeCollection` call `initDefaultFields`:

- `base`: ensures `id`.
- `auth`: ensures `id`, `password`, `tokenKey`, `email`, `emailVisibility`, `verified`, plus unique indexes:
  - ``CREATE UNIQUE INDEX `idx_tokenKey_<id-or-name>` ON `<name>` (`tokenKey`)``
  - ``CREATE UNIQUE INDEX `idx_email_<id-or-name>` ON `<name>` (`email`) WHERE `email` != ''``
  Index names are `idx_<field>_<collectionId or name>`, truncated to 64 characters.
- `view`: no default fields (they are inferred from `viewQuery`).

Details of the forced system fields:

| Field | If missing | If present and correct type |
|---|---|---|
| `id` | Adds `TextField` with id `text3208210256`, `system`, `primaryKey`, `required`, `min: 15`, `max: 15`, `pattern: "^[a-z0-9]+$"`, `autogeneratePattern: "[a-z0-9]{15}"` | Keeps options, forces `system = true`, `required = true`, `primaryKey = true`, `hidden = false`; sets `pattern` to `^[a-z0-9]+$` only if it is empty. |
| `password` | Adds `PasswordField` with id `password901924565`, `system`, `hidden`, `required`, `min: 8` | Forces `system = true`, `hidden = true`, `required = true`. |
| `tokenKey` | Adds `TextField` with id `text2504183744`, `system`, `hidden`, `required`, `min: 30`, `max: 60`, `autogeneratePattern: "[a-zA-Z0-9]{50}"` | Forces `system = true`, `hidden = true`, `required = true`. |
| `email` | Adds `EmailField` with id `email3885137012`, `system`, `required: true`, `hidden: false` | Forces `system = true`, `hidden = false`. |
| `emailVisibility` | Adds `BoolField` with id `bool1547992806`, `system` | Forces `system = true`. |
| `verified` | Adds `BoolField` with id `bool256245529`, `system` | Forces `system = true`. |

A missing `id` field is prepended; missing auth system fields are appended. `normalizeCollection` also clears `oauth2.mappedFields.{id,name,username,avatarURL}` values that do not match an existing field name, and rewrites the table name in each index expression to the collection's current name (invalid index expressions are left untouched for validation to reject).

Core collection creation does **not** automatically add `created`/`updated` autodate fields (the built-in collections from the initial migration add them explicitly).

## Creating and updating collections from JSON

- `collectionFromJson(node)` with no `base` reads minimal `type`/`name`/`id`, creates `newCollection(...)`, applies all submitted keys, and normalizes. Unknown field types or non-object/array `fields` raise `ValueError`.
- `collectionFromJson(node, base)` (PATCH) deep-copies `base` and applies only submitted keys:
  - Rules: present key with string sets the rule; present key with `null` clears it to none; absent key is unchanged.
  - `fields`: if present, replaces the whole list using patch semantics. A field item with an `id` matching an existing field and the same or omitted `type` is merged onto a copy of that field (only submitted keys override; options preserve unspecified values; `required` is overlaid if present). Any other item is parsed as a new field (empty `id` gets a generated id and replaces by name; explicit id replaces by id). Omitting `fields` preserves the existing fields.
  - `indexes`: present replaces the list.
  - Auth options: submitted known auth option keys are deep-merged into the existing `authOptions`; nested objects merge recursively; `oauth2.providers` merges by provider `name` (an existing provider keeps omitted fields/secrets and applies submitted keys; new providers are appended), `oauth2.mappedFields` merges keys; `providers: []` clears the provider list; omitting `providers` preserves it. This lets PATCH preserve secrets that the API omits in responses.
  - Timestamps: submitted `created`/`updated` strings are normalized when parseable.
- `normalizeCollection` rebuilds the field list through `addFieldToList` semantics, re-adds forced system fields/indexes, clears missing OAuth2 mapped fields and normalizes index table names.

## View collections

A view collection is backed by a SQLite view. Its fields are always derived from `viewQuery`; submitted `fields` are overwritten during validation and save.

- `viewQuery` validation (`validateViewQuery` → `dryRunViewResult(app, query, 10)`) requires a non-empty query, rejects multiple statements (`multiple statements are not supported`, ignoring a trailing semicolon and surrounding comments), rejects `*` wildcard columns (`wildcard columns (*) are not supported - manually type the collection field names you want the view query to have`), and requires an `id` column (`missing required id column (you can use `(ROW_NUMBER() OVER()) as id` if you don't have one)`). Query errors are reported as `validation_invalid_view_query` with message `Invalid query - <error, truncated to 500 chars>.` (sentenized). The API dry-run endpoint uses sample size 10 and also rejects rows with empty ids (`the query could return records with empty or invalid ids`) or duplicate ids (`the query could return records with non-unique ids`), wrapping other query errors as `failed to retrieve query records: <error>`.
- Field inference rules:
  - A column aliased `id` becomes the default view id `TextField` (`system`, `required`, `primaryKey`, `pattern: "^[a-z0-9]+$"`, no min/max/autogenerate default).
  - `count(...)` columns become `NumberField` with `onlyInt: true`; `total(...)` columns become `NumberField`.
  - `CAST(... AS type)` with `real`/`decimal`/`numeric` → number, `int`/`integer` → integer-only number, `text` → text, `boolean`/`bool` → bool; other cast types or unknown expressions fall back to a JSON field.
  - A column referencing `collection.field` (or `field` from the first table) clones the source field (new id `_clone_<4 random chars>`, name set to the output alias); a source `id` column becomes a single `RelationField` pointing at that collection.
  - Other/unknown columns become `JsonField` with `maxSize: 1`.
- On save, the query is normalized: if the `id` result column is not `TEXT`, the query is wrapped as `SELECT CAST(`id` as TEXT) `id`,... FROM (<query>)`; otherwise it is used as-is. The SQLite view is created as `CREATE VIEW `<name>` AS SELECT * FROM (<query>)`.
- View collections cannot have indexes (`validation_indexes_not_supported`: `View collections don't support indexes.`) or non-null `createRule`/`updateRule`/`deleteRule` (`validation_nil`: `Must be blank.`).
- When a collection's fields change, `saveCollection` tries to re-infer and resave dependent views (errors are ignored). `deleteCollection` re-validates remaining views when integrity checks are on.

## Indexes and table synchronization

- Collection `indexes` are raw `CREATE [UNIQUE] INDEX` strings. On save, index names' table names are normalized to the collection name.
- Validation (`validateIndexes`):
  - View with any index → `indexes` `validation_indexes_not_supported` (`View collections don't support indexes.`).
  - Per index (nested `indexes.<i>`): unparseable expression → `validation_invalid_index_expression` (`Invalid CREATE INDEX expression.`); duplicate index name (case-insensitive) → `validation_duplicated_index_name` (`The index name already exists.`); name used by another collection/table (queried from `sqlite_master`, excluding old/new table names) → `validation_existing_index_name` (`The index name is already used in <usedTableName> collection.`, `usedTableName` param); duplicate definition → `validation_duplicated_index_definition` (`The index definition already exists.`).
  - Updating an existing collection: every old unique index involving a system field must still be present in the new index list (schema/name/table/where ignored; collation/sort ignored) → otherwise `indexes` `validation_invalid_unique_system_field_index` (`Unique index definition on system fields (<fieldName>) is invalid or missing.`, `fieldName` param).
  - Auth collections must have a single-column unique index on `tokenKey` and `email` (WHERE clauses ignored) → missing yields `indexes` `validation_missing_required_unique_index` (`Missing required unique index for field "<fieldName>".`, `fieldName` param).
- Table sync (`syncRecordTable`):
  - Create: `CREATE TABLE <name> (columns sorted alphabetically by field name)` using each field's column type, then create indexes. Invalid/broken index creation → `indexes.<i>` `validation_invalid_index_expression` (`Failed to create index <name> - <error>.`).
  - Update: drops old indexes when fields/indexes/name changed, renames the table if the name changed case-insensitively, drops removed columns (`failed to drop column <name> - <error>`), adds new columns under temporary names and renames them, renames columns under temporary names then to final names, recreates indexes.
  - Changing a `select`/`relation`/`file` field between single and multiple (`maxSelect <= 1` vs `> 1`): all views are dropped, the old column is renamed, the new column added, values converted (`''`/array normalization; multiple → single keeps the last array element via `json_extract(col, '$[#-1]')`), the old column dropped, and views recreated from their captured SQL.
  - Deleting a collection drops its table/view and its row; views that depend on it are re-validated.

## Validation

`validateCollection(app, c, original)` raises `ValidationError` whose `errors` JObject is keyed by collection JSON keys (nested field errors under `fields.<index>.<option>`, index errors under `indexes.<index>`). Validation runs in this order (first error per key wins for some checks, all collected otherwise):

### Base fields

| Key | Rules / codes |
|---|---|
| `id` | New: required (`validation_required`, `Cannot be blank.`), length 1–100 (`validation_length_out_of_range`, `The length must be between 1 and 100.`), `^\w+$` (`validation_match_invalid`, `Must be in a valid format.`), unique (`validation_invalid_or_existing_id`, `The model id is invalid or already exists.`). Existing: empty → `validation_required`; changed → `validation_values_mismatch` (`Values don't match.`). |
| `system` | Existing collection flag change → `validation_collection_system_flag_change` (`System collection state cannot be changed.`). |
| `type` | Empty → `validation_required`; not `base`/`auth`/`view` → `validation_in_invalid` (`Must be in list.`); existing type change → `validation_collection_type_change` (`Collection type cannot be changed.`). |
| `name` | Empty → `validation_required`; length > 255 → `validation_length_out_of_range` (`The length must be between 1 and 255.`, min 1/max 255); contains `_via_` → `validation_found_via` (`The value cannot contain "_via_".`); not `^\w+$` → `validation_match_invalid`; system collection rename → `validation_collection_system_name_change` (`System collection name cannot be changed.`); uniqueness checks: case-insensitive duplicate → `validation_collection_name_exists` (`Collection name must be unique (case insensitive).`), matches an existing collection id → `validation_collection_name_id_duplicate` (`The name must not match an existing collection id.`), new/renamed name matches an existing SQLite table/view → `validation_collection_name_invalid` (`The name shouldn't match with an existing internal table.`). |
| `fields` | Duplicate id/name, min fields, system field deletion/rename, type change, reserved auth names, per-field settings (see below). |
| Rules (`listRule`, `viewRule`, `createRule`, `updateRule`, `deleteRule`) | Non-empty expression is parsed and resolved with the record field resolver (`validation_invalid_rule`, `Invalid rule. Raw error: <err>.`); rule changes on a system collection → `validation_collection_system_rule_change` (`System collection API rule cannot be changed.`); view `createRule`/`updateRule`/`deleteRule` set (any string, even `""`) → `validation_nil` (`Must be blank.`). |
| `indexes` | See above. |
| `viewQuery` | View only: empty → `validation_required`; invalid → `validation_invalid_view_query` (`Invalid query - <error>.`). |

`validateRuleExpr` mirrors PocketBase `collectionValidator.checkRule`: it builds a `RecordFieldResolver` for the collection with an empty `RequestInfo` and hidden fields allowed, then compiles the whole rule with `buildRuleFilter` (`fexpr.parse` + `buildFilterExpr`). Errors are returned as `validation_invalid_rule` with the sentenized message `Invalid rule. Raw error: <error>.`. Because the full expression is resolved, save-time validation rejects unknown fields, traversal through non-relation fields, bad `@request.*`/`@collection.*` paths or unknown collections, unknown modifiers, and unknown function names or wrong arity (for example `geoDistance` must receive 4 arguments). With the empty `RequestInfo`, `@request.auth.*` and `@request.*` values that resolve to `NULL` do not fail (matching PocketBase). The same check runs for `authRule`, `manageRule` and enabled `mfa.rule`.

### Fields list validation

Checked in this order; stops at the first failing group:

1. **Duplicates:** duplicate field id (first repeated id) → `fields.<i>.id` `validation_duplicated_field_id` (`Duplicated or invalid field id "<id>"`); duplicate field name case-insensitively → `fields.<i>.name` `validation_duplicated_field_name` (`Duplicated or invalid field name <name>`, `fieldName` param).
2. **Minimum fields (`checkMinFields`):**
   - No fields → `fields` `validation_required` (`Cannot be blank.`).
   - `id` missing or not a primary-key `TextField` → `fields` `validation_missing_primary_key` (`Missing or invalid "id" PK field.`).
   - Auth collections: `password` must be a `PasswordField` (missing → `fields` `validation_missing_password_field`, `System "password" field is required.`; not system+hidden → error keyed `password` `validation_must_be_system_and_hidden`, `The field must be marked as "System" and "Hidden".`); `tokenKey` must be a `TextField` (missing → `validation_missing_tokenKey_field`, `System "tokenKey" field is required.`; not system+hidden → `validation_must_be_system_and_hidden`); `email` must be an `EmailField` (missing → `validation_missing_email_field`, `System "email" field is required.`; not system → `validation_must_be_system`, `The field must be marked as "System".`); same for `emailVisibility` (`validation_missing_emailVisibility_field`) and `verified` (`validation_missing_verified_field`), both `BoolField`s requiring `system`.
   - Error shape: an error returned directly by `checkMinFields` becomes the `fields` error object itself (e.g. `data.fields.code == "validation_missing_password_field"`); the "must be system/hidden" errors are returned as an object keyed by field name inside the `fields` error object (e.g. `data.fields.password.code == "validation_must_be_system_and_hidden"`).
3. **System fields (existing non-view collections):** every original `system` field must still exist by id with the same name → `fields` `validation_system_field_change` (`System fields cannot be deleted or renamed.`).
4. **Field type changes (existing non-view collections):** a field with the same id but a different `typeName` → `fields.<i>` `validation_field_type_change` (`Field type cannot be changed.`).
5. **Reserved auth field names:** a field named `passwordConfirm` or `oldPassword` on an auth collection → `fields.<i>.name` `validation_reserved_field_name` (`The field name is reserved and cannot be used.`).
6. **Field settings:** each field's `validateSettings(app, c)` errors are stored under `fields.<i>`.

For view collections, validation skips system-field/type-change checks and overwrites `c.fields` with `inferViewFields` (ignoring inference errors here; `viewQuery` validation reports them).

### Auth option validation

`validateAuthOptions` runs for auth collections. Struct-level errors are returned early before the extra MFA/passwordAuth checks.

| Area | Rules / errors |
|---|---|
| `authRule` | If set and non-empty, must parse/validate (`authRule` `validation_invalid_rule`); if changed on a system collection → `validation_collection_system_rule_change`. `null` and `""` allowed. |
| `manageRule` | If set, cannot be empty (`manageRule` `validation_nil_or_not_empty_required`, `Cannot be blank.`); must validate (`validation_invalid_rule`); system rule change → `validation_collection_system_rule_change`. `null` allowed. |
| `authAlert` | Always validates `emailTemplate.subject` and `.body` non-empty (`validation_required`, `Cannot be blank.`), nested under `authAlert.emailTemplate`. |
| `passwordAuth` | When `enabled`: `identityFields` after removing empty/duplicate entries must be non-empty (`passwordAuth.identityFields` `validation_required`, `Cannot be blank.`). After struct-level checks pass: each identity field must exist on the collection (`passwordAuth.identityFields` `validation_missing_field`, `Invalid or missing field <name>`, `fieldName` param) and have a single-column unique index (`validation_missing_unique_constraint`, `The field <name> doesn't have a UNIQUE constraint.`, `fieldName` param). |
| `oauth2` | When `enabled`: each provider validated under `oauth2.providers.<i>`: empty `name` → `validation_required`; duplicate name → `validation_duplicated_provider` (`The provider <name> is already registered.`, `name` param); unknown name not in the built-in provider list (`apple`, `bitbucket`, `box`, `discord`, `facebook`, `gitea`, `gitee`, `github`, `gitlab`, `google`, `instagram2`, `kakao`, `lark`, `linear`, `livechat`, `mailcow`, `microsoft`, `monday`, `notion`, `oidc`, `oidc2`, `oidc3`, `patreon`, `planningcenter`, `spotify`, `strava`, `trakt`, `twitch`, `twitter`, `vk`, `wakatime`, `yandex`) → `validation_missing_provider` (`Invalid or missing provider with name <name>.`, `name` param); empty `clientId`/`clientSecret` → `validation_required`; non-empty `authURL`/`tokenURL`/`userInfoURL` must start with `http://`/`https://`, have a non-empty host, and contain no whitespace → `validation_is_url` (`Must be a valid URL.`). |
| `otp` | When `enabled`: `duration` required (`validation_required`), 10–86400 (`validation_min_greater_equal_than_required` / `validation_max_less_equal_than_required` with threshold 10/86400); `length` required, at least 4 (no maximum). `emailTemplate.subject` and `.body` are validated **always** (even when disabled) → `otp.emailTemplate.subject`/`body` `validation_required`. |
| `mfa` | When `enabled`: `duration` required, 10–86400 under `mfa.duration`. After struct-level checks pass: if enabled, at least two of `passwordAuth`, `oauth2`, `otp` must be enabled → `mfa.enabled` `validation_mfa_not_enough_auths` (`MFA requires at least 2 auth methods to be enabled.`); if `rule` non-empty, validate expression (`mfa.rule` `validation_invalid_rule`) and reject changes on system collections (`validation_collection_system_rule_change`). |
| Token configs (`authToken`, `passwordResetToken`, `emailChangeToken`, `verificationToken`, `fileToken`) | Always validated: `secret` required and length 30–255 (`validation_required`; `validation_length_out_of_range`, `The length must be between 30 and 255.`); `duration` required, min 10, max 94670856 (`validation_required`, `validation_min_greater_equal_than_required`, `validation_max_less_equal_than_required`), nested under the token name. |
| Static templates (`verificationTemplate`, `resetPasswordTemplate`, `confirmEmailChangeTemplate`) | `subject` and `body` required (`validation_required` under `<name>.subject`/`.body`). |

## Persistence, lifecycle and deletion

### `saveCollection(app, c)`

1. Loads the original row (by `id`, or by case-insensitive `name` if needed) when `c.created` is non-empty.
2. If new: fills missing id with checksum id, recomputes generated id for final type/name (collision suffix), sets `created`/`updated` to now. Existing: preserves `created` and updates `updated`.
3. Runs `normalizeCollection`.
4. Fires `onCollectionValidate` (final callback is `validateCollection(app, c, original)`).
5. On existing auth collections, if the string value of `authRule` changed (`nil` and `""` both stringify to `""`, so no rotation for `null` ↔ `""`), regenerates `authOptions.authToken.secret` with 50 random alphanumerics.
6. Fires `onCollectionCreate` or `onCollectionUpdate`; the final callback runs a transaction:
   - View: infer fields (`inferViewFields`), drop old view if updating, save normalized view SQL, assign inferred fields.
   - New: insert `_collections` row. Existing: update row.
   - Non-view: `syncRecordTable(app, c, original)` creates/alters the record table and indexes.
   - Reloads the collection caches.
7. Fires `onCollectionAfterCreateSuccess` or `onCollectionAfterUpdateSuccess`.
8. Resaves dependent view collections whose inferred fields changed (errors ignored).

Any validation/DB error reloads the cache and is re-raised.

### `deleteCollection(app, c)`

- Raises plain `ValueError` (not `ValidationError`, matching PocketBase's plain delete error) for the refusals below.
- Refuses system collections: `[<name>] system collections cannot be deleted`.
- Refuses a collection that does not exist in `_collections`: `the model can be deleted only if it is existing and has a non-empty primary key`.
- Refuses collections referenced by relation fields in other collections: `[<name>] failed to delete due to existing relation references: <collect names sorted, joined ", ">`.
- In a transaction: drops the view/table, re-validates remaining view collections and fails with `[<name>] failed to delete due to existing view dependency: <error>` if any becomes invalid, then deletes the `_collections` row and reloads the cache.
- Fires `onCollectionDelete` (final callback delete) and `onCollectionAfterDeleteSuccess` (on error the collection hooks do not have a separate error variant in the hook set; `deleteCollection` reloads cache and re-raises).
- The API handler catches failures and answers 400 with a message constructed as `Failed to delete collection` plus ` probably due to existing reference in <sorted collection names>` when relation references exist, then `.`.

### `truncateCollection(app, c)`

- View collections raise a `ValidationError` with message `view collections cannot be truncated since they don't store their own records` (API: 400 `View collections cannot be truncated since they don't store their own records.`).
- Repeatedly selects up to 500 records in batches inside one transaction and calls `deleteRecord` for each (so record delete hooks, cascades, and file cleanup run), until empty. Any failure rolls back the transaction; the API maps it to 400 `Failed to truncate collection (most likely due to required cascade delete record references).`

### `importCollections(app, data, deleteMissing)`

Accepts `{"collections": [...], "deleteMissing": bool}` (or a bare array in the internal function). For each item: looks up an existing collection by `id` (or `name` if id missing); existing items are patched via `collectionFromJson(node, base = freshCopy)`, and unless `deleteMissing` is true any old field not present in the submitted fields is re-added (matching by id, or by name+same type to preserve the old id). New items are created via `collectionFromJson`. Imported collections are stable-sorted with non-view collections before views, then by `created`/`updated`. In one transaction: if `deleteMissing`, deletes existing non-system collections not in the import (without reference checks/hooks); saves every imported collection with validation disabled; then validates every imported collection against its original state (after all saves) inside the same transaction. Validation failures are rolled back and formatted into `collections` `validation_collections_import_failure` with a message listing each collection's raw validation messages; other errors become `failed to save collection "<name>": <error>` wrapped into the same code.

## Built-in system collections and tables

`runSystemMigrations` creates `_collections`, `_params` (`id`, `value` JSON, `created`, `updated`), `_migrations` (in `data.db`), and `_logs` in `auxiliary.db`. It also creates these system collections:

| Collection | Type | Fields / rules |
|---|---|---|
| `_superusers` | auth, system | System id/auth fields + `created`/`updated` system autodates; `authRule = ""`; `authToken.duration` 86400; `oauth2` disabled/empty. All fields system. |
| `users` | auth, id `_pb_users_auth_` | Standard auth fields + `name` (`text`, max 255) + `avatar` (`file`, maxSelect 1, mimeTypes image/jpeg, image/png, image/svg+xml, image/gif, image/webp) + `created`/`updated` autodates (not system). Rules: list/view/update/delete `id = @request.auth.id`; create `""`. OAuth2 mapped fields `name`→`name`, `avatarURL`→`avatar`. |
| `_mfas` | base, system | `collectionRef`, `recordRef`, `method`, `created`, `updated`; list/view owner rule (`@request.auth.id != '' && recordRef = @request.auth.id && collectionRef = @request.auth.collectionId`); index on `(collectionRef, recordRef)`. |
| `_otps` | base, system | `collectionRef`, `recordRef`; `password` (password, system, hidden, required, cost 8); `sentTo` (text, optional, hidden); `created`, `updated`; same owner list/view rule; index on `(collectionRef, recordRef)`. |
| `_authOrigins` | base, system | `collectionRef`, `recordRef`, `fingerprint`, `created`, `updated`; same owner list/view/delete rule; unique index `(collectionRef, recordRef, fingerprint)`. |
| `_externalAuths` | base, system | `collectionRef`, `recordRef`, `provider`, `providerId`, `created`, `updated`; same owner list/view/delete rule; unique indexes `(collectionRef, recordRef, provider)` and `(collectionRef, provider, providerId)`. |

## Collections HTTP API

All `/api/collections` routes — including `/meta/*` and `/import` — are behind `requireSuperuser`: missing/invalid auth → `401` `The request requires valid record authorization token.`, authenticated non-superuser → `403` `The authorized record is not allowed to perform this action.`

| Method & path | Behavior |
|---|---|
| `GET /api/collections` | Paginated list (`page`/`perPage`/`filter`/`sort`/`skipTotal` from the search provider). Filter/sort fields are restricted to `id`, `created`, `updated`, `name`, `system`, `type`. Any provider error → 400 generic. |
| `GET /api/collections/{collection}` | View by id or case-insensitive name; 404 when missing. |
| `POST /api/collections` | Creates from JSON; invalid body formatting → 400 `Failed to load the collection type data due to invalid formatting.` or `Failed to load the submitted data due to invalid formatting.`; validation → 400 `Failed to create collection.` with `data` = validation errors; other errors → 400 `Failed to create collection. Raw error: \n<error>`; success returns **200** with collection JSON. |
| `PATCH /api/collections/{collection}` | Loads existing by id or name (`findCollectionFresh`), applies PATCH semantics, requires the (possibly changed) id to still exist (else 404), saves; validation → 400 `Failed to update collection.` with data errors; other errors → 400 `Failed to update collection. Raw error: \n<error>`; success 200 with collection JSON. |
| `DELETE /api/collections/{collection}` | Deletes; success **204**; failure 400 with message `Failed to delete collection...` as described above. |
| `DELETE /api/collections/{collection}/truncate` | Deletes all records through `deleteRecord`; success 204; view/other failure 400 as described above. |
| `PUT /api/collections/import` | Body `{collections: [...], deleteMissing?: bool}`. Missing/empty/non-array `collections` → 400 `An error occurred while validating the submitted data.` with `collections: validation_required`; invalid formatting → 400 `An error occurred while loading the submitted data.`; validation → 400 `Failed to import collections.` with `data` errors; other failure → 400 `Failed to import collections.` with `collections: validation_collections_import_failure`; success 204. |
| `POST /api/collections/meta/dry-run-view` | Body `{query: string}`; query required (empty → 400 `An error occurred while validating the submitted data.` with `query: validation_required`) and max 5000 chars (`validation_length_too_long`, `The length must be no more than 5000.`); returns 200 `{fields: [...], sample: [up to 10 records]}`; invalid query → 400 `Invalid view query. Raw error: \n<error>`. |
| `GET /api/collections/meta/scaffolds` | Returns 200 with `{base, auth, view}` template collection JSON (ids empty; auth has freshly generated token secrets, redacted in JSON). |
| `GET /api/collections/meta/oauth2-providers` | Returns 200 with the built-in provider metadata array (`name`, `displayName`, `logo`). |

`collectionCreate`/`collectionUpdate` responses and all other 2xx JSON responses support the global `?fields=` picker (see [Records](records.md) for the picker syntax).

### Examples

Create a base collection via the JS SDK:

```js
import PocketBase from 'pocketbase';

const pb = new PocketBase('http://127.0.0.1:8090');
await pb.collection('_superusers').authWithPassword('admin@example.com', '1234567890');

const posts = await pb.collections.create({
  name: 'posts',
  type: 'base',
  fields: [
    { name: 'title', type: 'text', required: true },
    { name: 'views', type: 'number' },
  ],
  listRule: '',
  viewRule: '',
  createRule: '',
  updateRule: '',
  deleteRule: '',
});
console.log(posts.id);
```

Import collections with `deleteMissing` via curl:

```bash
curl -X PUT http://127.0.0.1:8090/api/collections/import \
  -H "Authorization: Bearer $SUPERUSER_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"collections": [/* collection objects */], "deleteMissing": true}'
```

## See also

- [Fields (all 14 types)](fields.md)
- [Records](records.md)
- [API rules](api-rules.md)
- [Filter syntax](filter-syntax.md)
- [Collections API](../api/collections.md)
- [Working with collections (Nim library)](../library/collections.md)
- [Database layer](../internals/database.md)
- [Migrations](../library/migrations.md)
