# Working with collections
Source: `src/coronet/core/collections.nim`, `src/coronet/core/collections_db.nim`, `src/coronet/core/fields.nim`, `src/coronet/core/tablesync.nim`, `src/coronet/core/migrations.nim`, `src/coronet/core/types.nim`

A `Collection` defines a SQLite table (base/auth) or view (view), its fields, API
rules and indexes. Library code builds or patches a `Collection`, then persists it
through `saveCollection`; the same save path performs validation, fires collection
hooks, creates/syncs the table or view and reloads the collection cache.

## Collection model

```nim
type Collection* = ref object
  id*, name*, kind*: string      # kind: "base" | "auth" | "view" ("type" in JSON)
  system*: bool
  fields*: seq[Field]
  indexes*: seq[string]
  listRule*, viewRule*, createRule*, updateRule*, deleteRule*: Option[string]
  created*, updated*: string     # PocketBase datetime strings
  viewQuery*: string             # view collections
  authRule*, manageRule*: Option[string]  # auth collections
  authOptions*: JsonNode         # auth collections (JObject, defaults filled)
```

Constants in `coronet/core/types`:

- Collection types: `CollectionTypeBase = "base"`, `CollectionTypeAuth = "auth"`,
  `CollectionTypeView = "view"`.
- System collection names: `CollectionNameSuperusers = "_superusers"`,
  `CollectionNameExternalAuths = "_externalAuths"`, `CollectionNameMFAs = "_mfas"`,
  `CollectionNameOTPs = "_otps"`, `CollectionNameAuthOrigins = "_authOrigins"`.
- Field type names: `"text"`, `"number"`, `"bool"`, `"email"`, `"url"`, `"editor"`,
  `"date"`, `"autodate"`, `"select"`, `"json"`, `"file"`, `"relation"`, `"password"`,
  `"geoPoint"`.

Accessors: `isAuth(c)`, `isView(c)`, `isBase(c)`, `isSuperusers(c)`,
`getField(c, name)` (case sensitive, nil if missing), `getFieldById(c, id)`.

Rule meaning: `none(string)` = locked to superusers only; `some("")` = public access;
`some("<filter>")` = the filter must match the target record/request. For view
collections `createRule`, `updateRule` and `deleteRule` must be `none(string)` (JSON
`null`); any `some(...)`, including `some("")`, is rejected with `validation_nil`.

### Collection construction and field list helpers

```nim
proc newCollection*(kind, name: string, id = ""): Collection
proc normalizeCollection*(c: Collection)
proc copyCollection*(c: Collection): Collection
proc addField*(c: Collection, f: Field)
proc getIndex*(c: Collection, name: string): string
proc removeIndex*(c: Collection, name: string)
proc addIndex*(c: Collection, name: string, unique: bool,
               columnsExpr: string, whereExpr = "")
```

- `newCollection(kind, name, id = "")` creates a collection with empty fields and
  indexes, then adds the type's default system fields:
  - base: `id` (text primary key; `system = true`, `required = true`, pattern
    `^[a-z0-9]+$`, min/max 15, autogenerate `[a-z0-9]{15}`, id `text3208210256`).
  - auth: the base `id` plus `password` (system hidden required, min 8), `tokenKey`
    (system hidden required, min 30, max 60, autogenerate `[a-zA-Z0-9]{50}`, unique
    index), `email` (EmailField system required, unique index `WHERE email != ''`),
    `emailVisibility` (BoolField system) and `verified` (BoolField system).
  - view: no default fields.
  - `kind` not one of `base`/`auth`/`view` is coerced to `"base"` by `newCollection`.
  - If `id` is empty, it is set to `"pbc_" & crc32(kind & name)` (a tracker remembers
    generated ids so a later name change before saving can recompute the id, appending
    a numeric suffix on DB collisions via `updateGeneratedIdIfExists`).
  - Auth collections get `authRule = some("")`, `manageRule = none(string)` and
    `authOptions = defaultAuthOptions()` (random token secrets of 50 chars, default
    templates and options).
- `normalizeCollection(c)` rebuilds the field list through `addField` semantics,
  re-adds/forces the default system fields and type options (auth `id` field forced to
  `system/required/primaryKey`, password/tokenKey forced hidden/system, email unique
  indexes, `unsetMissingOAuth2MappedFields`), and normalizes index table names to
  `c.name` (rebuilding SQL when it differs).
- `addField` follows PocketBase's `FieldsList.Add`: a field with an empty id gets
  `<type><crc32(name)>` (numeric suffix on collision); if its name matches an existing
  field, it replaces that field in place and keeps the existing id; otherwise a field
  with an explicit id replaces the field with that id or is appended.
- `copyCollection` makes a deep copy (fields via JSON round-trip, `authOptions` copy,
  indexes seq copy, rules and timestamps copied). It does not validate.
- `getIndex(name)` finds an index by case-insensitive index name (returns the raw
  `CREATE INDEX` string or `""`); `removeIndex` removes the first case-insensitive
  match; `addIndex` removes any existing index with the same name and appends
  `CREATE [UNIQUE ]INDEX \`name\` ON \`<c.name>\` (<columnsExpr>)[ WHERE <whereExpr>]`.

### JSON conversion

```nim
proc collectionToJson*(c: Collection, includeSecrets = false): JsonNode
proc collectionFromJson*(node: JsonNode, base: Collection = nil): Collection
proc collectionFromRow*(r: Row): Collection
proc collectionToDbParams*(c: Collection): Params
proc defaultAuthOptions*(): JsonNode
proc optJson*(opt: Option[string]): JsonNode
```

`collectionToJson` returns the PocketBase API shape: `id`, `listRule`, `viewRule`,
`createRule`, `updateRule`, `deleteRule` (strings or `null`), `name`, `type`, `fields`,
`indexes`, `created`, `updated`, `system`, plus `viewQuery` for views,
`authRule`/`manageRule` and the `authOptions` sections for auth (`authAlert`, `oauth2`,
`passwordAuth`, `mfa`, `otp`, `authToken`, `passwordResetToken`, `emailChangeToken`,
`verificationToken`, `fileToken`, `verificationTemplate`, `resetPasswordTemplate`,
`confirmEmailChangeTemplate`).

- By default (`includeSecrets = false`) token configs contain only `duration` and
  OAuth2 providers omit `clientSecret`.
- With `includeSecrets = true`, non-empty token `secret` and provider `clientSecret`
  are included.
- Missing authOptions default values are filled when serializing; OAuth2 provider
  `pkce` is emitted as bool or null, `extra` as object.

`collectionFromJson(node, base = nil)`:

- `base == nil`: builds a new collection from the node's minimal `type`/`name`/`id`
  (through `newCollection`), applies all keys, then `normalizeCollection`. It performs
  only structural parsing; unknown field types raise `ValueError` from
  `newFieldByType`/`fieldFromJson` (`"unknown field type: ..."`, `"invalid field
  definition"`).
- `base != nil` (PATCH semantics): returns `copyCollection(base)` and overlays keys
  present in `node`. For `fields`, the node's `fields` array/object is applied with
  `fieldsPatchFromJson`: items with an `id` matching a base field (and, when supplied,
  the same `type`) are merged over a copy of that field (unspecified options keep base
  values); all other items are parsed as new fields. The resulting field list contains
  only fields present in the patch (omitted base fields are dropped). Auth options are
  deep-merged, and OAuth2 providers with the same `name` keep base provider keys not
  overridden by the patch. This path does **not** call `normalizeCollection`.
- Rules: JSON `null` → `none(string)`; string → `some(string)`; other kinds ignored
  (existing value kept).

`collectionFromRow` reconstructs from `_collections` (fields/indexes JSON strings,
rules from nullable columns, options JSON with auth defaults normalized).
`collectionToDbParams` returns named SQL parameters for all `_collections` columns.

Auth option accessors in `coronet/core/collections`:

| Proc | Returns |
|---|---|
| `tokenDuration*(c, tokenName: string): int64` | `authOptions[tokenName].duration` or `0` |
| `tokenSecret*(c, tokenName: string): string` | `authOptions[tokenName].secret` or `""` |
| `passwordAuthEnabled*(c): bool` | `authOptions.passwordAuth.enabled` (false when not auth/absent) |
| `identityFields*(c): seq[string]` | `authOptions.passwordAuth.identityFields` |
| `otpEnabled*(c): bool` | `authOptions.otp.enabled` |
| `mfaEnabled*(c): bool` | `authOptions.mfa.enabled` |
| `oauth2Enabled*(c): bool` | `authOptions.oauth2.enabled` |

`defaultAuthOptions()` token defaults: `authToken.duration = 432000`,
`passwordResetToken = 1800`, `emailChangeToken = 1800`, `verificationToken = 86400`,
`fileToken = 180`; each with a fresh 50-char `secret`. `authAlert.enabled = true`;
`passwordAuth.enabled = true`, `identityFields = ["email"]`; `mfa.enabled = false`,
`duration = 600`; `otp.enabled = false`, `duration = 180`, `length = 8`;
`oauth2.enabled = false`, `providers = []`, mapped fields id/name/username/avatarURL
empty strings. Default email template subject/body constants (`DefaultVerificationBody`,
`DefaultResetPasswordBody`, etc.) are exported from `collections.nim`.

## Fields

All field types derive from `Field`:

```nim
type Field* = ref object of RootObj
  id*, name*: string
  system*, hidden*, presentable*, required*: bool
  help*: string
```

The concrete types in `core/types.nim` add their options:

| Type | Options (Nim field → JSON key) | Defaults | Stored as / multiple |
|---|---|---|---|
| `TextField` | `min`, `max` (`int`), `pattern`, `autogeneratePattern` (`string`), `primaryKey` (`bool`) | `min = 0`, `max = 0`, strings `""`, `primaryKey = false` | text; single |
| `NumberField` | `min`, `max` (`Option[float]`), `onlyInt` (`bool`) | `none` (JSON null), `false` | NUMERIC; single |
| `BoolField` | — | — | boolean; single |
| `EmailField` | `exceptDomains`, `onlyDomains` (`seq[string]`) | `@[]`, `@[]` | text; single |
| `UrlField` | `exceptDomains`, `onlyDomains` (`seq[string]`) | `@[]`, `@[]` | text; single |
| `EditorField` | `maxSize` (`int`), `convertURLs` (`bool`) | `0` (5 MiB), `false` | text; single |
| `DateField` | `min`, `max` (`string`, PB datetime) | `""`, `""` | text; single |
| `AutodateField` | `onCreate`, `onUpdate` (`bool`) | `false`, `false` when constructed in code (UI/DSL default `onCreate = true`) | text; single |
| `SelectField` | `values` (`seq[string]`), `maxSelect` (`int`) | `@[]`, `0` | single text if `maxSelect <= 1`, JSON array if `> 1` |
| `JsonField` | `maxSize` (`int`) | `0` (1 MiB) | JSON; single |
| `FileField` | `maxSelect`, `maxSize` (`int`), `mimeTypes`, `thumbs` (`seq[string]`), `protected` (`bool`) | `0`, `0` (5 MiB), `@[]`, `@[]`, `false` | single text if `maxSelect <= 1`, JSON array if `> 1` |
| `RelationField` | `collectionId` (`string`), `cascadeDelete` (`bool`), `minSelect`, `maxSelect` (`int`) | `""`, `false`, `0`, `0` | single text if `maxSelect <= 1`, JSON array if `> 1` |
| `PasswordField` | `pattern` (`string`), `min`, `max`, `cost` (`int`) | `""`, `0`, `0` (default max 71), `0` (bcrypt cost 10) | text (bcrypt hash); single |
| `GeoPointField` | — | — | JSON `{"lon":0,"lat":0}`; single |

Common options serialized for every field: `id`, `name`, `type`, `system`, `hidden`,
`presentable`, `help`; `required` is serialized for all types except `autodate`
(which serializes only `id,name,type,system,hidden,presentable,onCreate,onUpdate` plus
type options). Default field ids are `<type><crc32(name)>` via `defaultFieldId`.

### Field methods

```nim
method typeName*(f: Field): string {.base.}
method columnType*(f: Field): string {.base.}
method isMultiple*(f: Field): bool {.base.}
method zeroValue*(f: Field): JsonNode {.base.}
method prepareValue*(f: Field, record: Record, raw: JsonNode): JsonNode {.base.}
method toDbValue*(f: Field, record: Record, value: JsonNode): DbValue {.base.}
method fromDbValue*(f: Field, record: Record, v: DbValue): JsonNode {.base.}
method validateValue*(f: Field, app: App, record: Record): JsonNode {.base.}
method validateSettings*(f: Field, app: App, collection: Collection): JsonNode {.base.}
method optionsToJson*(f: Field, node: JsonNode) {.base.}
method optionsFromJson*(f: Field, node: JsonNode) {.base.}
method onRecordSave*(f: Field, app: App, record: Record) {.base.}
```

`validateValue` returns `nil` or a `fieldError` node (JSON object with `code`,
`message`, optional `params`); `validateSettings` returns `nil` or an object keyed by
option name (some settings errors return a direct field error object). Field registry:
`registerFieldType(name, factory)`, `newFieldByType(typeName)` (raises
`ValueError("unknown field type: ...")`), `fieldTypes()`, `fieldToJson`,
`fieldFromJson`, `fieldsToJson`, `fieldsFromJson`, `registerBuiltinFields`.

### Field normalization and validation

- `text`: `prepareValue` converts any scalar to string (`""` for null/array/object);
  validation: required/PK empty → `validation_required`; rune length below `min` →
  `validation_min_text_constraint`; above `max` (0 means 5000) →
  `validation_max_text_constraint`; non-empty `pattern` tested with the `regex`
  package → `validation_invalid_format` ("Invalid value format."). Primary-key fields
  reject forbidden characters (`validation_forbidden_pk_character`), reserved DOS
  names (`validation_reserved_pk`, e.g. `CON`, `NUL`, `COM1`), existing case-insensitive
  PK on new records (`validation_pk_invalid`), and PK changes (`validation_pk_change`).
  Settings: `min < 0`/`max > MaxSafeJSONInt` range errors; `max != 0 and max < min`
  `validation_min_greater_equal_than_required`; PK requires non-empty `pattern`, not
  hidden (`validation_empty`), required (`validation_required`), name `"id"`
  (`validation_in_invalid` when not id), and only one PK (`validation_unsupported_composite_pk`);
  invalid regex → `validation_invalid_regex`; `autogeneratePattern` is tested by
  generating 10 samples and running value validation (`validation_invalid_autogenerate_pattern`,
  `validation_invalid_autogenerate_pattern_value`). `onRecordSave` generates an empty
  text with `autogeneratePattern` on create.
- `number`: `prepareValue` converts JSON numbers/strings/bools/null to a number
  (integral values within ±1e15 become JSON ints); validation rejects non-numbers
  (`validation_unsupported_value_type`), NaN/Inf (`validation_not_a_number`), zero when
  required (`validation_required`), non-integers when `onlyInt`
  (`validation_only_int_constraint`), and out-of-range values
  (`validation_min_number_constraint`, `validation_max_number_constraint`). Settings:
  onlyInt non-integer bounds use `validation_only_int_constraint`; `max < min` uses
  `validation_min_number_constraint`.
- `bool`: `prepareValue` accepts JSON bool/number/string (`"1","t","T","TRUE","true","True"`
  true); non-bool data fails validation with `validation_unsupported_value_type`;
  required rejects false (`validation_required`).
- `email`: string conversion; validation rejects malformed emails with
  `validation_is_email` ("Must be a valid email address.") and domains not allowed by
  `onlyDomains`/`exceptDomains` with `validation_email_domain_not_allowed`. Settings
  reject invalid domains (`validation_is_domain`, "Must be a valid domain.") and
  setting both `onlyDomains` and `exceptDomains` (`validation_empty`, "Must be blank."
  on the conflicting option).
- `url`: validation requires http/https URL with non-empty authority and no whitespace
  (`validation_invalid_url`, "Must be a valid url."); domain allow/block list applies
  to the URL authority (`validation_url_domain_not_allowed`). Settings use the same
  `validation_is_domain`/`validation_empty` checks as email.
- `editor`: stores text; validation enforces required and byte size `maxSize` (0 =
  5 MiB) with `validation_content_size_limit`; `convertURLs` is stored but not applied
  to the content by the field. Settings require `maxSize >= 0`.
- `date`: `prepareValue` parses to a PB datetime string (or `""` on empty/invalid);
  validation checks required, and `min`/`max` with
  `validation_min_greater_equal_than_required`/`validation_max_less_equal_than_required`
  (Go time strings in messages). Settings reject unparsable min/max with
  `validation_date_invalid` ("Must be a valid date.").
- `autodate`: no value validation. `onRecordSave` writes `$nowPb()` to `created` when
  `isNew and onCreate` and to `updated` when not new and `onUpdate`, but only if the
  stored timestamp equals `original`'s (a handler may set it explicitly). Settings:
  system field `onCreate`/`onUpdate` cannot be changed (`validation_values_mismatch`);
  both false raises `validation_required` on both `onCreate` and `onUpdate`.
- `select`: `jsonToUniqueStrings` normalization (non-empty unique strings; single keeps
  last, multiple array). Validation: required empty, `validation_too_many_values` over
  `maxSelect` (0/1 single), `validation_invalid_value` for values not in `values`.
  Settings require non-empty `values` (`validation_required`), `maxSelect >= 0` and
  `maxSelect <= max(1, values.len)` (`validation_max_less_equal_than_required`).
- `json`: `prepareValue` parses strings starting with digit/`-`/`"`/`[`/`{` or equal to
  `null`/`true`/`false` as JSON; otherwise keeps the string. Validation enforces
  `maxSize` (0 = 1 MiB) serialized JSON length (`validation_json_size_limit`) and
  required non-empty (null, empty string, empty array/object, false? only those
  listed; 0 is not empty) (`validation_required`). Settings require `maxSize >= 0`.
- `file`: stores unique file names (single string or array). Validation checks new
  names against existing DB names/pending uploads (`validation_invalid_file` with
  `invalidFiles`), max count (`validation_too_many_files`), required empty, pending
  filename length 1–150 (`validation_length_out_of_range`), filename format
  (`validation_match_invalid`), pending content size `maxSize` (0 = 5 MiB) per file
  (`validation_file_size_limit`, params `file`, `maxSize`), and MIME allowlist
  (`validation_invalid_mime_type`; `mimeTypes` patterns support exact values, `type/*`,
  `type/`, or bare parent like `image`; upload MIME is detected from content with
  fallback to declared type). Settings check `maxSelect`/`maxSize` ranges and each
  thumb size format `^(\d+)x(\d+)(t|b|f)?$`, rejecting `0x0` variants with
  `validation_not_in_invalid` and bad formats with `validation_match_invalid`.
- `relation`: stores unique record ids; validation checks required, `minSelect`
  (`validation_not_enough_values`), max count (`validation_too_many_values`), target
  collection cache presence (`validation_missing_rel_collection`), and that all ids
  exist in the target table (`validation_missing_rel_records`, "Failed to find all
  relation records with the provided ids."). Settings require non-empty `collectionId`
  (`validation_required`), forbid changing the target on an existing field
  (`validation_field_relation_change`), require target collection existence
  (`validation_field_relation_missing_collection`), forbid a non-view collection
  relating to a view collection (`validation_relation_field_non_view_base_collection`),
  and check `minSelect`/`maxSelect` bounds (`validation_min_greater_equal_than_required`,
  and `validation_required` on `maxSelect` when `minSelect > 0` and `maxSelect == 0`).
- `password`: stores the bcrypt hash string; `prepareValue` stringifies. Validation
  rejects non-string (`validation_unsupported_value_type`), required empty hash
  (`validation_required`), and when `passwordChanged` with non-empty plain password:
  rune length `< min` (`validation_min_text_constraint`), `> max` (0 = 71,
  `validation_max_text_constraint` message `"Must be less than N character(s)."`),
  or pattern mismatch (`validation_invalid_format`). Settings: non-zero `min` must be
  1–71, non-zero `max` must be `>= min` and `<= 71` (codes
  `validation_min_greater_equal_than_required` / `validation_max_less_equal_than_required`),
  non-zero `cost` must be 4–31, invalid `pattern` → `validation_invalid_regex`.
- `geoPoint`: `prepareValue` accepts null/empty/JSON-object string/object with
  `lon`/`lat` (invalid becomes `{0,0}`); validation requires a JSON object, required
  rejects `{0,0}`, latitude must be −90..90 (`validation_invalid_latitude`), longitude
  −180..180 (`validation_invalid_longitude`). No extra settings beyond common.

Common field settings checks (`checkCommonSettings`): `id` required length 1–100;
`name` required, length 1–100, matches `^[A-Za-z0-9_]+$`, not in `["null","true","false","_rowid_","collectionId","collectionName","expand"]`,
cannot contain `_via_`; `help` length must not exceed 300 (error message says 1..300;
autodate omits `help` and `required`). Duplicate field ids or case-insensitive names
produce `validation_duplicated_field_id` / `validation_duplicated_field_name` with a
positional key (`"0"`, `"1"`, ...).

## Saving, validation and deleting collections

```nim
proc validateCollection*(app: App, c: Collection, original: Collection)
proc saveCollection*(app: App, c: Collection)
proc deleteCollection*(app: App, c: Collection)
proc reloadCollections*(app: App)
proc findCollection*(app: App, nameOrId: string): Collection
proc allCollections*(app: App): seq[Collection]
proc importCollections*(app: App, data: JsonNode, deleteMissing: bool)
```

`findCollection` looks up by exact id first, then case-insensitive name; returns
`nil` if absent. `allCollections` returns cached collections sorted by `created` then
`name`. `reloadCollections` clears both caches and reloads `_collections` rows ordered
by `rowid` (no-op if `_collections` does not exist yet).

`saveCollection` (`saveCollectionImpl(validate = true, resaveDependents = true)`):

1. Raises `ValueError("collection cannot be nil")` / `ValueError("database is not
   initialized")` for invalid inputs.
2. Loads existing `orig` by id or name when `c.created` is non-empty; `wasNew` is
   determined by `c.created.len == 0`.
3. For new collections: generates/updates id, sets `created` and `updated = $nowPb()`;
   for existing collections sets `updated = $nowPb()` (and fills `created` from
   `orig` if missing). Then `normalizeCollection(c)` and ensures auth options exist.
4. If `validate`: triggers `onCollectionValidate` with final `validateCollection`.
5. On an existing auth collection whose `authRule` changed, rotates
   `authOptions.authToken.secret` to a new 50-char random string.
6. Triggers `onCollectionCreate` (new) or `onCollectionUpdate` (existing) with final
   execution inside a transaction:
   - view: infer fields from `viewQuery`, delete the old view (if any), save the new
     view with ID normalization, replace `c.fields`;
   - insert or update the `_collections` row;
   - non-view: `syncRecordTable(app, c, orig)` creates or migrates the table/indexes;
   after the transaction `reloadCollections(app)` runs. If the hook stopped the chain,
   `saved` remains false and the function returns.
7. Fires `onCollectionAfterCreateSuccess` or `onCollectionAfterUpdateSuccess`.
8. Re-saves dependent views whose inferred fields changed (errors are swallowed).

`validateCollection(app, c, original)` raises `ValidationError` with a JObject of
errors (it loads `original` from DB by id when nil and `created` is non-empty;
`origIsNew` when original is nil/`created` empty). Validation checks:

| Area | Rules / error codes |
|---|---|
| id | Required, length 1–100, format `^[A-Za-z0-9_]+$`, not already in `_collections` (`validation_invalid_or_existing_id`); existing collection id cannot change (`validation_values_mismatch`); it may not match an existing internal table name when creating/renaming (`validation_collection_name_invalid`) |
| system | `system` flag cannot change on update (`validation_collection_system_flag_change`) |
| type | Required, one of `base`/`auth`/`view` (`validation_in_invalid`, "Must be in list."), cannot change on update (`validation_collection_type_change`) |
| name | Required, length 1–255, no `_via_` (`validation_found_via`), format `^[A-Za-z0-9_]+$`, system collection name cannot change (`validation_collection_system_name_change`), unique case-insensitively (`validation_collection_name_exists`, "Collection name must be unique (case insensitive)."), not equal to an existing collection id (`validation_collection_name_id_duplicate`), not matching an existing internal table when creating/renaming (`validation_collection_name_invalid`) |
| fields | Non-empty (`validation_required`, "Cannot be blank."); must have a text `id` PK (`validation_missing_primary_key`); duplicate ids/names; auth system fields required with exact types/flags (`validation_missing_password_field`, `validation_missing_tokenKey_field`, `validation_missing_email_field`, `validation_missing_emailVisibility_field`, `validation_missing_verified_field`, `validation_must_be_system`, `validation_must_be_system_and_hidden`); existing system fields cannot be deleted or renamed (`validation_system_field_change`); field type cannot change (`validation_field_type_change`, per-index errors); auth collections reject field names `passwordConfirm`/`oldPassword` (`validation_reserved_field_name`); per-field settings errors keyed by field position |
| indexes | Views cannot have indexes (`validation_indexes_not_supported`); each must parse (`validation_invalid_index_expression`), unique index name within collection (`validation_duplicated_index_name`), not used by another table (`validation_existing_index_name` with `usedTableName`), duplicate definition (`validation_duplicated_index_definition`), existing unique indexes on system fields must remain (`validation_invalid_unique_system_field_index`), auth requires single-column unique indexes on `tokenKey` and `email` (`validation_missing_required_unique_index`) |
| rules | Each rule is parsed and fully resolved with `RecordFieldResolver` + `buildRuleFilter` using an empty `RequestInfo` and hidden fields allowed (`validation_invalid_rule`, "Invalid rule. Raw error: ..."): unknown fields, bad `@request.*`/`@collection.*` paths, non-relation traversal, bad modifiers and unknown functions/arity all fail at save time; system collections cannot change existing rules (`validation_collection_system_rule_change`, "System collection API rule cannot be changed."); view `createRule`/`updateRule`/`deleteRule` must be `none`/JSON null (`validation_nil`, "Must be blank."); `authRule`/`manageRule` add rule checks plus `manageRule` empty string is rejected (`validation_nil_or_not_empty_required`) |
| viewQuery | Views need it (`validation_required`) and it must pass `validateViewQuery` (`validation_invalid_view_query`, "Invalid query - ..." truncated to 500 chars) |
| auth options | `authRule`/`manageRule` as above; email templates require non-empty subject and body (`validation_required`); passwordAuth enabled requires at least one identity field (`identityFields`: `validation_required`); enabled oauth2 providers require `name`, `clientId`, `clientSecret` (`validation_required`), one of PocketBase's 32 provider names (`apple`, `bitbucket`, `box`, `discord`, `facebook`, `gitea`, `gitee`, `github`, `gitlab`, `google`, `instagram2`, `kakao`, `lark`, `linear`, `livechat`, `mailcow`, `microsoft`, `monday`, `notion`, `oidc`, `oidc2`, `oidc3`, `patreon`, `planningcenter`, `spotify`, `strava`, `trakt`, `twitch`, `twitter`, `vk`, `wakatime`, `yandex`; `validation_missing_provider`), unique names (`validation_duplicated_provider`), valid `authURL`/`tokenURL`/`userInfoURL` (`validation_is_url`, "Must be a valid URL."); OTP duration 10–86400 and length >= 4 when enabled (plus required if 0); MFA duration 10–86400 when enabled, MFA requires at least two enabled auth methods (`validation_mfa_not_enough_auths`), MFA rule must parse and is not changeable on system collections; token secrets required length 30–255 and duration 10–94670856 for all five token configs; passwordAuth identity fields must exist (`validation_missing_field`) and have a single-column unique index (`validation_missing_unique_constraint`). Struct-level auth errors return early before these extra checks |

`deleteCollection(app, c)`:

- Raises `ValueError` (not `ValidationError`) when `c.system`
  (`"[name] system collections cannot be deleted"`), when the collection row does not
  exist (`"the model can be deleted only if it is existing and has a non-empty primary
  key"`), when relation fields in other collections reference it
  (`"[name] failed to delete due to existing relation references: a, b"`), or when a
  view query would break after removing it (`"[name] failed to delete due to existing
  view dependency: ..."`).
- Triggers `onCollectionDelete`; the final transaction drops the table/view, checks
  view dependencies, deletes the row and reloads collections. If the hook stopped the
  chain nothing is deleted. On success fires `onCollectionAfterDeleteSuccess`.

### Collection import

```nim
proc importCollections*(app: App, data: JsonNode, deleteMissing: bool)
```

`data` must be a JSON array of collection objects or an object containing a
`collections` array; empty input raises `ValueError("no collections to import")`,
other shapes `ValueError("invalid collections data")` / `"invalid collection import
item"`. Existing collections are matched by id, then case-insensitive name (cache or
DB). Each imported collection is built with `collectionFromJson(node, base = fresh)`
when it already exists, or `collectionFromJson(node)` when new. Existing system fields
are always retained; with `deleteMissing = true` non-system base fields and
non-system collections not present in the payload are deleted, and if the patch omits
`fields` the existing fields are cleared before merging.

Imported collections are stable-sorted (non-views before views, then `created`, then
`updated`). In one transaction: missing non-system collections are deleted with
reference checks disabled and delete hooks skipped; each imported collection is saved
with `validate = false` and dependent view resave disabled (create/update hooks still
run); then all imported collections are validated with `validateCollection` against
their previous versions. Validation failure raises a `ValidationError` whose `errors`
is `{"collections": {"code": "validation_collections_import_failure", "message":
"Data validations failed for collection \"<name>\" (<id>):\n<pretty sorted errors>"}}`;
save failures raise `ValueError("failed to save collection \"<name>\": <msg>")`.
Collections are reloaded from DB on any error.

## Table/view synchronization

`coronet/core/tablesync.nim` is not re-exported by `import coronet`; import
`coronet/core/tablesync` directly for:

```nim
proc createRecordTable*(app: App, c: Collection)
proc syncRecordTable*(app: App, newC, oldC: Collection)
proc dropRecordTable*(app: App, c: Collection)
proc inferViewFields*(app: App, viewQuery: string): seq[Field]
proc createViewFields*(app: App, selectQuery: string): seq[Field]
proc normalizeViewQueryId*(app: App, query: string): string
proc dryRunView*(app: App, selectQuery: string, sampleSize: int): seq[Field]
proc dryRunViewResult*(app: App, selectQuery: string, sampleSize: int): JsonNode
proc validateViewQuery*(app: App, query: string)
proc saveView*(app: App, viewName: string, selectQuery: string)
proc deleteView*(app: App, viewName: string)
proc tableInfo*(db: DbConn, tableName: string): seq[TableInfoRow]
proc tableIndexes*(db: DbConn, tableName: string): Table[string, string]
proc normalizeViewSelectQuery*(query: string): string
proc goSqliteError*(e: ref DbError): string
```

- Base/auth collections get a SQLite table with columns generated from
  `field.columnType` (see types/fields; e.g. text `TEXT DEFAULT '' NOT NULL`, PK
  `TEXT PRIMARY KEY DEFAULT ('r'||lower(hex(randomblob(7)))) NOT NULL`, numbers
  `NUMERIC DEFAULT 0 NOT NULL`, bool `BOOLEAN DEFAULT FALSE NOT NULL`, multi
  select/file/relation `JSON DEFAULT '[]' NOT NULL`, json `JSON DEFAULT NULL`,
  geoPoint `JSON DEFAULT '{"lon":0,"lat":0}' NOT NULL`), plus the collection's
  indexes. `createRecordTable` does nothing for view collections.
- `syncRecordTable` runs inside a transaction: creates the table if absent; otherwise
  renames the table if the name changed (case-insensitive), drops removed fields,
  adds/renames columns (using temporary names to avoid collisions), converts columns
  when `isMultiple` changes between single and multi (arrays ↔ last element/empty),
  and recreates indexes when table/fields/indexes changed. It raises `ValueError` with
  `"failed to add column ..."`, `"failed to drop column ..."`, `"failed to rename
  column ..."` on SQLite failures. `dropRecordTable` drops the view or table if it
  exists.
- View collections: `inferViewFields`/`createViewFields` run the view query, inspect
  result columns and infer field types/relations; a query must return an `id` column
  (raise `ValueError("missing required id column (you can use
  \`(ROW_NUMBER() OVER()) as id\` if you don't have one)")`). `normalizeViewQueryId`
  wraps the query in a subselect casting `id` to TEXT when it is not text.
  `dryRunViewResult` validates the query by creating a temporary view/field list,
  samples up to `sampleSize` rows, checks each sample has non-empty unique ids, and
  returns `{"fields": [...], "sample": [...]}`; `validateViewQuery` calls the dry run
  with sample size 10. `saveView`/`deleteView` create/drop the SQLite view.
  `saveCollection` uses these when saving view collections.

## System collections and bootstrap

Bootstrap creates the system tables `_collections`, `_params`, `_migrations` (data.db)
and `_logs`, `_migrations` (auxiliary.db) and saves the system collections `_mfas`,
`_otps`, `_authOrigins`, `_externalAuths`, `_superusers` and the default `users`
collection; see [App lifecycle](app-lifecycle.md) for exact fields/rules. System
collections reject rule/name/type/system changes and deletion (`ValueError`).

## Complete example

```nim
import std/[json, options, strutils]
import coronet

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-collections"))
app.bootstrap()

# Build a collection programmatically.
let c = newCollection(CollectionTypeBase, "articles")
c.addField(TextField(name: "title", required: true, max: 200))
c.addField(SelectField(name: "status", values: @["draft", "published"], maxSelect: 1))
c.addField(EmailField(name: "contact", onlyDomains: @["example.com"]))
c.addField(AutodateField(name: "created", onCreate: true))
c.addField(AutodateField(name: "updated", onCreate: true, onUpdate: true))
c.addIndex("idx_articles_title", unique = true, columnsExpr = "`title`")
c.listRule = some("status = 'published'")
c.viewRule = some("")
try:
  saveCollection(app, c)
except ValidationError as e:
  echo "invalid collection: ", e.errors
  quit(1)

echo "id=", c.id, " fields=", c.fields.len

# Copy and modify (copyCollection deep-copies fields).
var copy = copyCollection(c)
copy.name = "articles_copy"
# Field ids are reused; add a new field.
copy.addField(BoolField(name: "featured"))
copy.indexes = @[]
saveCollection(app, copy)

# Access helpers.
echo app.findCollection("articles").name
echo app.findCollection(c.id).name
echo app.allCollections().len

# JSON round-trip: PATCH-style with a base preserves unspecified field options.
let patch = %*{"name": "articles_renamed", "listRule": ""}
var updated = collectionFromJson(patch, base = app.findCollection("articles"))
saveCollection(app, updated)
echo updated.name, " ", updated.listRule.get()

# Remove the extra collection; deleteCollection refuses system collections and
# collections referenced by relation fields.
deleteCollection(app, app.findCollection("articles_copy"))
try:
  deleteCollection(app, app.findCollection("_superusers"))
except ValueError as e:
  echo "expected: ", e.msg

app.close()
```

## See also

- [Collections concept](../concepts/collections.md)
- [Fields (all 14 types)](../concepts/fields.md)
- [API rules](../concepts/api-rules.md)
- [Collections API](../api/collections.md)
- [Working with records](records.md)
- [Migrations](migrations.md)
- [Typed collections (DSL)](dsl.md)
- [Database layer (internals)](../internals/database.md)
