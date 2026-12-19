# Collections API

Source: `src/coronet/apis/collections.nim`, `src/coronet/core/collections.nim`, `src/coronet/core/collections_db.nim`, `src/coronet/core/fields.nim`, `src/coronet/core/tablesync.nim`, `src/coronet/tools/dbindex.nim`

The collections API creates, reads, updates, deletes, truncates, imports and dry-runs collection schemas (`base`, `auth`, `view`). It mirrors PocketBase's collection endpoints. All routes are superuser-only. Shared error formatting, pagination, sorting, filtering and `?fields=` picker behaviour are described in [HTTP API overview](overview.md).

## Endpoints

| Method | Path | Success | Notes |
|---|---|---|---|
| `GET` | `/api/collections` | `200` search result | List collections; query params `page`, `perPage`, `sort`, `filter`, `skipTotal`, `fields`. |
| `POST` | `/api/collections` | `200` collection JSON | Create a collection. |
| `GET` | `/api/collections/meta/scaffolds` | `200` `{base, auth, view}` | Default collection scaffolds. |
| `GET` | `/api/collections/meta/oauth2-providers` | `200` array | Built-in OAuth2 provider metadata (name, displayName, logo SVG). |
| `POST` | `/api/collections/meta/dry-run-view` | `200` `{fields, sample}` | Infer view fields and sample rows from a `SELECT` query. |
| `GET` | `/api/collections/{collection}` | `200` collection JSON | `{collection}` is collection id or case-insensitive name. |
| `PATCH` | `/api/collections/{collection}` | `200` collection JSON | Update/merge a collection. |
| `DELETE` | `/api/collections/{collection}` | `204` empty | Delete a collection (drops its table/view). |
| `DELETE` | `/api/collections/{collection}/truncate` | `204` empty | Delete all records in the collection. |
| `PUT` | `/api/collections/import` | `204` empty | Import/merge collections. |

All collection routes bind the group middleware `requireSuperuser`:

- No/invalid auth token → `401 {"data":{},"message":"The request requires valid record authorization token.","status":401}`.
- Authenticated non-superuser → `403 {"data":{},"message":"The authorized record is not allowed to perform this action.","status":403}`.

A collection JSON shape is shared by the collection endpoints (response `secrets` omitted):

```json
{
  "id": "pbc_1125843985",
  "listRule": "",
  "viewRule": "",
  "createRule": "",
  "updateRule": "",
  "deleteRule": "",
  "name": "posts",
  "type": "base",
  "fields": [
    {"hidden": false, "id": "text3208210256", "name": "id", "presentable": false, "system": true, "type": "text", "help": "", "autogeneratePattern": "[a-z0-9]{15}", "max": 15, "min": 15, "pattern": "^[a-z0-9]+$", "primaryKey": true, "required": true},
    {"hidden": false, "id": "text724990059", "name": "title", "presentable": false, "system": false, "type": "text", "help": "", "autogeneratePattern": "", "max": 0, "min": 2, "pattern": "", "primaryKey": false, "required": true}
  ],
  "indexes": [],
  "created": "2026-12-18 18:01:55.368Z",
  "updated": "2026-12-18 18:04:19.713Z",
  "system": false
}
```

Type-specific extra keys:

- `view`: `viewQuery` (string). Base fields + `viewQuery`; auth fields are absent.
- `auth`: `authRule`, `manageRule`, `authAlert`, `oauth2`, `passwordAuth`, `mfa`, `otp`, `authToken`, `passwordResetToken`, `emailChangeToken`, `verificationToken`, `fileToken`, `verificationTemplate`, `resetPasswordTemplate`, `confirmEmailChangeTemplate` (see [Auth collection options](#auth-collection-options)). Token `secret` fields and `oauth2.providers[].clientSecret` are **omitted** from API responses (redacted), while `duration`, provider `name`/`clientId`/URLs/`displayName`/`pkce`/`extra` are included. PATCH preserves omitted secrets and merges providers by name.
- `base`: only the base keys above.

## Collection model and defaults

| Key | Type | Default / rules |
|---|---|---|
| `id` | string | Optional on create. If absent/empty, generated as `pbc_` + decimal CRC32 of `type & name`; collision appends `2`, `3`, ... up to 999. Explicit id must match `^\w+$` (letters, digits, underscore), length 1..100, and be unique. Immutable on update (see errors below). |
| `name` | string | Required create/update; length 1..255; `^\w+$`; cannot contain `_via_` (case-insensitive); unique case-insensitively; must not equal an existing collection id; must not equal an existing internal SQLite table/view (`sqlite_schema`). For system collections the name cannot be changed. |
| `type` | string | `base`, `auth`, or `view`; omitted/empty → `base`. Cannot be changed on update. |
| `system` | bool | Default `false`; cannot be changed on update; system collections cannot be deleted or renamed; system rules cannot be changed. |
| `fields` | array | Field definitions (see below). Default fields per type are added on save. |
| `indexes` | string[] | Raw `CREATE [UNIQUE] INDEX ...` expressions; default `[]`; views cannot have indexes. |
| `listRule`, `viewRule`, `createRule`, `updateRule`, `deleteRule` | string or null | Default `null`. `null` vs `""` are semantically different for API rules. View collections must have `createRule`/`updateRule`/`deleteRule` = `null` (non-null → `validation_nil "Must be blank."`). Rules are compiled and fully resolved by `RecordFieldResolver` at save time (unknown fields, invalid `@request.*`/`@collection.*` paths/collections, bad modifiers and unknown functions/arity all fail with `validation_invalid_rule`; system rules cannot change). |
| `created`, `updated` | string | Server-generated timestamps `YYYY-MM-DD HH:MM:SS.mmmZ` (UTC). On create both set to now; update refreshes `updated`. Supplied values are parsed/normalized if valid. |
| `viewQuery` | string | Required for `view` collections; must be a valid SELECT with an `id` column; fields are inferred from the query. |

Default fields added on save (`normalizeCollection` / `initDefaultFields`):

- `base`: `id` TextField (prepended if missing; forced `system:true`, `primaryKey:true`, `required:true`, `hidden:false`, pattern `^[a-z0-9]+$` and autogenerate `[a-z0-9]{15}` if created as default).
- `auth`: `id`, `password` (PasswordField; forced system/hidden/required, default min 8), `tokenKey` (TextField forced system/hidden/required; default min 30/max 60/autogenerate `[a-zA-Z0-9]{50}`), `email` (EmailField forced system/required/not hidden), `emailVisibility` (BoolField forced system), `verified` (BoolField forced system). Missing unique indexes are auto-added:
  - ``CREATE UNIQUE INDEX `idx_tokenKey_<collectionId>` ON `<name>` (`tokenKey`)``
  - ``CREATE UNIQUE INDEX `idx_email_<collectionId>` ON `<name>` (`email`) WHERE `email` != ''``
- `view`: no default fields; fields are inferred from `viewQuery` during validation/save (the query must include an `id` column; use `(ROW_NUMBER() OVER()) as id` if not). Inferred fields selected from an existing collection are cloned fields whose ids are of the form `_clone_<4 random chars>` (regenerated when inference runs); other columns become default text/etc view fields. View fields get validated like normal field settings.

Field definitions:

- Common JSON keys: `id` (optional; auto-generated if empty), `name`, `type`, `system`, `hidden`, `presentable`, `help`, `required`. `autodate` omits `help` and `required` from output. Unknown field types fail parsing with `400 "Failed to load the submitted data due to invalid formatting."`.
- Auto field id: `<typeName><decimal CRC32(name)>`; collisions append `2`..`999`. A submitted field without an id replaces an existing field with the same name (keeping its existing id); with an id matching an existing field it replaces that field. On `PATCH`, a field object with an existing field's `id` and the same `type` (or with `type` omitted) is merged onto the existing field options (only submitted keys change); a different `type` replaces the field and then fails validation with `validation_field_type_change`; a new field without `type` fails parsing.

### Field type options and defaults

All fields have the common keys above. Type-specific options and their JSON defaults:

| Type | Options (default) |
|---|---|
| `text` | `min` (0), `max` (0 = runtime max 5000), `pattern` (""), `autogeneratePattern` (""), `primaryKey` (false), `required` (false) |
| `number` | `min` (null), `max` (null), `onlyInt` (false), `required` (false) |
| `bool` | `required` (false) |
| `email` | `exceptDomains` (`[]`), `onlyDomains` (`[]`), `required` (false) |
| `url` | `exceptDomains` (`[]`), `onlyDomains` (`[]`), `required` (false) |
| `editor` | `maxSize` (0 = runtime 5 MiB), `convertURLs` (false), `required` (false) |
| `date` | `min` (""), `max` (""), `required` (false) |
| `autodate` | `onCreate` (false), `onUpdate` (false); `help`/`required` are not serialized |
| `select` | `values` (`[]`, must be non-empty in settings validation), `maxSelect` (0; `> 1` means multiple; otherwise single), `required` (false) |
| `json` | `maxSize` (0 = runtime 1 MiB), `required` (false) |
| `file` | `maxSelect` (0; `> 1` means multiple; otherwise single), `maxSize` (0 = runtime 5 MiB), `mimeTypes` (`[]`), `thumbs` (`[]`), `protected` (false), `required` (false) |
| `relation` | `collectionId` (""), `cascadeDelete` (false), `minSelect` (0), `maxSelect` (0), `required` (false) |
| `password` | `min` (0; auth system password initialized to 8), `max` (0 = runtime 71), `cost` (0 = bcrypt cost 10), `pattern` (""), `required` (false) |
| `geoPoint` | `required` (false) |

Field option validation errors (settings validation on create/update; error objects are nested under `fields.<index>.<option>`):

| Scope | Rule / error code | Message / params |
|---|---|---|
| Common | `id` required / length 1..100 | `validation_required "Cannot be blank."` / `validation_length_out_of_range "The length must be between 1 and 100."` (`{min:1,max:100}`) |
| Common | `name` required / length 1..100 / `^\w+$` | `validation_required` / `validation_length_out_of_range "The length must be between 1 and 100."` / `validation_match_invalid "Must be in a valid format."` |
| Common | `name` reserved (`null`, `true`, `false`, `_rowid_`, `collectionId`, `collectionName`, `expand`) | `validation_not_in_invalid "Must not be in list."` |
| Common | `name` contains `_via_` (case-insensitive) | `validation_found_via "The value cannot contain \"_via_\"."` |
| Common | `help` length ≤ 300 | `validation_length_out_of_range "The length must be between 1 and 300."` (`{min:1,max:300}`) |
| text/password | invalid regex in `pattern` or `autogeneratePattern` | `validation_invalid_regex` + Go-style regex error |
| text | `primaryKey`: name must be `id`; only one PK; pattern required; hidden must be false; required must be true | `validation_in_invalid "The primary key must be named \"id\"."`; `validation_unsupported_composite_pk "Composite PKs are not supported and the collection must have only 1 PK."`; `validation_required "Cannot be blank."`; `validation_empty "Must be blank."`; `validation_required` |
| text | `min`/`max` range | `validation_min_greater_equal_than_required "Must be no less than 0."` / max safe JSON int `9007199254740991`; `max < min` → `validation_min_greater_equal_than_required "Must be no less than N."` |
| text | `autogeneratePattern` sample check | `validation_invalid_autogenerate_pattern` or `validation_invalid_autogenerate_pattern_value "The provided autogenerate pattern could produce invalid field values, ex.: \"<sample>\"."` |
| number | `min`/`max` fractional with `onlyInt`; `max < min` | `validation_only_int_constraint "Decimal numbers are not allowed."`; `validation_min_number_constraint "Must be greater or equal than N."` |
| email/url | both domain lists set | `validation_empty "Must be blank."` on `onlyDomains`/`exceptDomains` |
| email/url | invalid domain in list | `validation_is_domain "Must be a valid domain."` |
| editor | `maxSize` negative / > max safe int | `validation_min_greater_equal_than_required "Must be no less than 0."` / `validation_max_less_equal_than_required "Must be no greater than 9007199254740991."` |
| date | invalid `min`/`max` date | `validation_date_invalid "Must be a valid date."` |
| autodate | neither `onCreate` nor `onUpdate`; changing system field flags | `validation_required "Either onCreate or onUpdate must be enabled."`; `validation_values_mismatch "Values don't match."` |
| select | empty `values`; `maxSelect` out of range | `validation_required "Cannot be blank."`; `validation_min_greater_equal_than_required "Must be no less than 0."` / `validation_max_less_equal_than_required "Must be no greater than N."` |
| json | `maxSize` negative / > max safe int | same min/max messages as editor |
| file | negative/out-of-range `maxSelect`/`maxSize`; invalid thumb | `validation_min_greater_equal_than_required`, `validation_max_less_equal_than_required`; thumbs: `validation_not_in_invalid "Must not be in list."` for `0x0*`, `validation_match_invalid "Must be in a valid format."` |
| relation | missing/empty `collectionId`; changing relation collection; missing collection; base collection relates to view | `validation_required "Cannot be blank."`; `validation_field_relation_change "The relation collection cannot be changed."`; `validation_field_relation_missing_collection "The relation collection doesn't exist."`; `validation_relation_field_non_view_base_collection "Only view collections are allowed to have relations to other views."` |
| relation | `minSelect`/`maxSelect` constraints | `validation_min_greater_equal_than_required "Must be no less than 0."`; `minSelect > 0` with `maxSelect == 0` → `validation_required "Cannot be blank."`; `maxSelect < minSelect` → `validation_min_greater_equal_than_required "Must be no less than N."` |
| password | `min`/`max` must be within 1..71 when non-zero; `cost` 4..31 | `validation_min_greater_equal_than_required "Must be no less than 1."` / `validation_max_less_equal_than_required "Must be no greater than 71."`; cost `"Must be no less than 4."` / `"Must be no greater than 31."` |
| all | field type change on update | `validation_field_type_change "Field type cannot be changed."` |
| all | system field deleted/renamed on update | `validation_system_field_change "System fields cannot be deleted or renamed."` |
| all | duplicate field id/name | `validation_duplicated_field_id "Duplicated or invalid field id \"<id>\"."`; `validation_duplicated_field_name "Duplicated or invalid field name <name>."` with `{fieldName}` |

### Collection validation errors

Top-level validation errors (message `"Failed to create collection."` or `"Failed to update collection."`, `data` field-keyed):

| Field | Code | Message / params |
|---|---|---|
| `id` | `validation_required` | `Cannot be blank.` |
| `id` | `validation_length_out_of_range` | `The length must be between 1 and 100.` (`{min:1,max:100}`) |
| `id` | `validation_match_invalid` | `Must be in a valid format.` |
| `id` | `validation_invalid_or_existing_id` | `The model id is invalid or already exists.` |
| `id` (update) | `validation_values_mismatch` | `Values don't match.` (id differs from stored id) |
| `system` (update) | `validation_collection_system_flag_change` | `System collection state cannot be changed.` |
| `type` | `validation_required` / `validation_in_invalid` / `validation_collection_type_change` | `Cannot be blank.` / `Must be in list.` / `Collection type cannot be changed.` |
| `name` | `validation_required` | `Cannot be blank.` |
| `name` | `validation_length_out_of_range` | `The length must be between 1 and 255.` (`{min:1,max:255}`) |
| `name` | `validation_found_via` | `The value cannot contain "_via_".` |
| `name` | `validation_match_invalid` | `Must be in a valid format.` |
| `name` (system update) | `validation_collection_system_name_change` | `System collection name cannot be changed.` |
| `name` | `validation_collection_name_exists` | `Collection name must be unique (case insensitive).` |
| `name` | `validation_collection_name_id_duplicate` | `The name must not match an existing collection id.` |
| `name` | `validation_collection_name_invalid` | `The name shouldn't match with an existing internal table.` |
| `fields` | `validation_required` | `Cannot be blank.` (empty inferred view fields, etc.) |
| `fields` | `validation_missing_primary_key` | `Missing or invalid "id" PK field.` |
| `fields.<field>` | `validation_missing_password_field` / `validation_missing_tokenKey_field` / `validation_missing_email_field` / `validation_missing_emailVisibility_field` / `validation_missing_verified_field` | `System "<name>" field is required.` |
| `fields.<field>` | `validation_must_be_system_and_hidden` / `validation_must_be_system` | `The field must be marked as "System" and "Hidden".` / `The field must be marked as "System".` |
| `fields.<field>` | `validation_reserved_field_name` | `The field name is reserved and cannot be used.` (auth collections reject field names `passwordConfirm` and `oldPassword`) |
| `listRule`/`viewRule`/`createRule`/`updateRule`/`deleteRule` | `validation_invalid_rule` | `Invalid rule. Raw error: <error>` |
| any rule | `validation_collection_system_rule_change` | `System collection API rule cannot be changed.` |
| view `createRule`/`updateRule`/`deleteRule` | `validation_nil` | `Must be blank.` |
| `indexes` (view) | `validation_indexes_not_supported` | `View collections don't support indexes.` |
| `indexes.<i>` | `validation_invalid_index_expression` | `Invalid CREATE INDEX expression.` |
| `indexes.<i>` | `validation_duplicated_index_name` | `The index name already exists.` |
| `indexes.<i>` | `validation_existing_index_name` | `The index name is already used in <table> collection.` (`{usedTableName}`) |
| `indexes.<i>` | `validation_duplicated_index_definition` | `The index definition already exists.` |
| `indexes` | `validation_invalid_unique_system_field_index` | `Unique index definition on system fields (<field>) is invalid or missing.` (`{fieldName}`) |
| `indexes` | `validation_missing_required_unique_index` | `Missing required unique index for field "<field>".` (`{fieldName}`, auth requires unique indexes on `tokenKey` and `email`) |
| `viewQuery` | `validation_required` | `Cannot be blank.` |
| `viewQuery` | `validation_invalid_view_query` | `Invalid query - <raw error>` (sentenized with trailing period) |

View query validation also infers fields and validates their settings; failure leaves `fields` empty and produces `fields: {code:"validation_required",message:"Cannot be blank."}` alongside the `viewQuery` error. Captured example for `{"name":"bad_view","type":"view","viewQuery":"SELECT nope FROM posts"}`:

```json
{"data":{"fields":{"code":"validation_required","message":"Cannot be blank."},"viewQuery":{"code":"validation_invalid_view_query","message":"Invalid query - SQL logic error: no such column: nope (1)."}},"message":"Failed to create collection.","status":400}
```

### Auth collection options

Auth collections add these keys/defaults and validation:

| Key | Default | Validation / errors |
|---|---|---|
| `authRule` | `""` | Must parse with collection field resolver; system rule cannot change. `validation_invalid_rule`, `validation_collection_system_rule_change`. |
| `manageRule` | `null` | `null` allowed; empty string invalid (`validation_nil_or_not_empty_required "Cannot be blank."`); must parse; system rule immutable. |
| `authAlert` | `{"enabled":true,"emailTemplate":{"subject":"Login from a new location","body":"<default>"}}` | `emailTemplate.subject` and `.body` are always required (`validation_required "Cannot be blank."`), even when disabled. |
| `passwordAuth` | `{"enabled":true,"identityFields":["email"]}` | When enabled, `identityFields` must be non-empty (`validation_required`), each must name an existing field (`validation_missing_field "Invalid or missing field <name>."`, `{fieldName}`) with a single-column unique index (`validation_missing_unique_constraint "The field <name> doesn't have a UNIQUE constraint."`, `{fieldName}`). Duplicates are ignored during validation. |
| `oauth2` | `{"providers":[],"mappedFields":{"id":"","name":"","username":"","avatarURL":""},"enabled":false}` | Validated only when enabled. Per provider: `name` required and must be in PocketBase's 32-provider list (`apple`, `bitbucket`, `box`, `discord`, `facebook`, `gitea`, `gitee`, `github`, `gitlab`, `google`, `instagram2`, `kakao`, `lark`, `linear`, `livechat`, `mailcow`, `microsoft`, `monday`, `notion`, `oidc`, `oidc2`, `oidc3`, `patreon`, `planningcenter`, `spotify`, `strava`, `trakt`, `twitch`, `twitter`, `vk`, `wakatime`, `yandex`; `instagram` and `okta` are not accepted) (`validation_missing_provider "Invalid or missing provider with name <name>."`, `{name}`), duplicate names (`validation_duplicated_provider "The provider <name> is already registered."`, `{name}`), `clientId` required, `clientSecret` required, `authURL`/`tokenURL`/`userInfoURL` must be valid http(s) URLs when non-empty (`validation_is_url "Must be a valid URL."`). `pkce` nullable bool; `extra` object. |
| `mfa` | `{"enabled":false,"duration":600,"rule":""}` | When enabled: `duration` required, min 10, max 86400 (`validation_required`, `validation_min_greater_equal_than_required "Must be no less than 10."`, `validation_max_less_equal_than_required "Must be no greater than 86400."`); at least 2 of passwordAuth/oauth2/otp must be enabled (`validation_mfa_not_enough_auths "MFA requires at least 2 auth methods to be enabled."`); if `rule` non-empty must parse and system rule cannot change. |
| `otp` | `{"enabled":false,"duration":180,"length":8,"emailTemplate":{...}}` | When enabled: `duration` required 10..86400; `length` required, min 4 (no max rule in Coronet) with `validation_min_greater_equal_than_required "Must be no less than 4."`; `emailTemplate` subject/body always required. |
| `authToken`, `passwordResetToken`, `emailChangeToken`, `verificationToken`, `fileToken` | random 50-char secret; durations 432000, 1800, 1800, 86400, 180 | Always validated: `secret` required, length 30..255 (`validation_length_out_of_range "The length must be between 30 and 255."`, `{min:30,max:255}`); `duration` required, min 10, max 94670856 (`"Must be no less than 10."`, `"Must be no greater than 94670856."`). Secrets are omitted from API responses. Changing `authRule` on update rotates `authToken.secret`. |
| `verificationTemplate`, `resetPasswordTemplate`, `confirmEmailChangeTemplate` | built-in templates | `subject` and `body` always required (`validation_required "Cannot be blank."`). |

## List collections

`GET /api/collections`

Query parameters: `page`, `perPage`, `skipTotal`, `sort`, `filter` (search provider) and `fields`.

- Filter/sort resolver allows only these fields: `id`, `created`, `updated`, `name`, `system`, `type`. Other fields or invalid expressions return `400` with message `Something went wrong while processing your request.` (the collection list handler catches search errors and raises a default bad request).
- `page`/`perPage` normalization, `skipTotal` (`totalItems`/`totalPages = -1`), and `sort` limits follow the shared rules in [overview](overview.md).
- `fields` picks inside `items` only (paginated envelope). Invalid picker expressions are not caught by this handler and return `500` with the default message (unlike record endpoints, which catch and return `400`).
- Response items are `collectionToJson` (secrets omitted).
- Hook: `onCollectionsListRequest` with `{collections, result}`; default finalizer responds `200` with `ev.result`. Errors during query execution: `400 "Something went wrong while processing your request."`.

Captured response (`?filter=name='posts'&fields=id,name,type`):

```json
{"items":[{"id":"pbc_1125843985","name":"posts","type":"base"}],"page":1,"perPage":30,"totalItems":1,"totalPages":1}
```

## View collection

`GET /api/collections/{collection}`

- `{collection}` is looked up by exact id or case-insensitive name (cached collection map). Missing → `404 {"data":{},"message":"The requested resource wasn't found.","status":404}`.
- Returns `collectionToJson` (`200`).
- Hook: `onCollectionViewRequest` with `{collection}`; default finalizer responds `200`.

Captured response (`GET /api/collections/posts`):

```json
{
  "id": "pbc_1125843985",
  "listRule": "views > 0",
  "viewRule": "",
  "createRule": "",
  "updateRule": "",
  "deleteRule": "",
  "name": "posts",
  "type": "base",
  "fields": [
    {"hidden": false, "id": "text3208210256", "name": "id", "presentable": false, "system": true, "type": "text", "help": "", "autogeneratePattern": "[a-z0-9]{15}", "max": 15, "min": 15, "pattern": "^[a-z0-9]+$", "primaryKey": true, "required": true},
    {"hidden": false, "id": "text724990059", "name": "title", "presentable": false, "system": false, "type": "text", "help": "", "autogeneratePattern": "", "max": 0, "min": 2, "pattern": "", "primaryKey": false, "required": true},
    {"hidden": false, "id": "number300981383", "name": "views", "presentable": false, "system": false, "type": "number", "help": "", "min": null, "max": null, "onlyInt": false, "required": false},
    {"hidden": false, "id": "select1874629670", "name": "tags", "presentable": false, "system": false, "type": "select", "help": "", "values": ["a", "b"], "maxSelect": 2, "required": false},
    {"hidden": false, "id": "editor3685223346", "name": "body", "presentable": false, "system": false, "type": "editor", "help": "", "maxSize": 0, "convertURLs": false, "required": false},
    {"hidden": false, "id": "relation3182418120", "name": "author", "presentable": false, "system": false, "type": "relation", "help": "", "collectionId": "_pb_users_auth_", "cascadeDelete": false, "minSelect": 0, "maxSelect": 1, "required": false}
  ],
  "indexes": [],
  "created": "2026-12-18 18:01:55.368Z",
  "updated": "2026-12-18 18:04:19.713Z",
  "system": false
}
```

## Create collection

`POST /api/collections`

Body: collection JSON (same shape as above; `secrets` optional). Missing `type` defaults to `base`; explicit `id` optional.

Errors:

| Status | Message / data | Cause |
|---|---|---|
| `400` | `Failed to load the collection type data due to invalid formatting.` `data:{}` | Body parse error (malformed JSON/form or non-object payload). |
| `400` | `Failed to load the submitted data due to invalid formatting.` `data:{}` | `collectionFromJson` parse failure (unknown field type, invalid fields definition, etc.). |
| `400` | `Failed to create collection.` with validation errors | Collection validation failure (minimum field/system fields, duplicates, indexes, rules, auth options, etc.). |
| `400` | `Failed to create collection. Raw error: \n<raw error>.` `data:{}` | Other save/table-sync error (sentenized). |

Flow and side effects:

1. Parse body with minimal collection factory then `collectionFromJson` (fills defaults and normalizes fields/ids). On create, `newCollection` initializes type defaults and auth options.
2. Trigger `onCollectionCreateRequest` with `{collection}`; default finalizer calls `saveCollection(collection)`.
3. `saveCollection`:
   - If new, sets `created`/`updated` to now; recomputes autogenerated id if type/name changed and updates index names; inserts `_collections` row; for non-view collections syncs the SQLite record table (creates columns) and indexes; for view collections creates/replaces the SQLite view and infers fields.
   - Validation (`onCollectionValidate` then `validateCollection`); on failure wraps as `400 "Failed to create collection."`.
   - On update, if `authRule` string changed, regenerates `authToken.secret`.
   - Fires model hook chain: `onCollectionValidate` (when validating), `onCollectionCreate` (with execute finalizer performing save in a transaction), reloads collection cache, fires `onCollectionAfterCreateSuccess`. (There are no collection after-error hooks in Coronet.)
   - After create/update, resaves dependent view collections whose inferred fields changed (errors ignored).
4. Responds `200` with `collectionToJson` (secrets omitted).

Hooks: `onCollectionCreateRequest`, `onCollectionValidate`, `onCollectionCreate`, `onCollectionAfterCreateSuccess` (and dependent view resaves trigger collection update hooks).

Captured create response for `posts` (similar shape to GET view; includes generated id/fields/timestamps):

```json
{
  "id": "pbc_1125843985",
  "listRule": "",
  "viewRule": "",
  "createRule": "",
  "updateRule": "",
  "deleteRule": "",
  "name": "posts",
  "type": "base",
  "fields": [
    {"hidden": false, "id": "text3208210256", "name": "id", "presentable": false, "system": true, "type": "text", "help": "", "autogeneratePattern": "[a-z0-9]{15}", "max": 15, "min": 15, "pattern": "^[a-z0-9]+$", "primaryKey": true, "required": true},
    {"hidden": false, "id": "text724990059", "name": "title", "presentable": false, "system": false, "type": "text", "help": "", "autogeneratePattern": "", "max": 0, "min": 2, "pattern": "", "primaryKey": false, "required": true},
    {"hidden": false, "id": "number300981383", "name": "views", "presentable": false, "system": false, "type": "number", "help": "", "min": null, "max": null, "onlyInt": false, "required": false},
    {"hidden": false, "id": "select1874629670", "name": "tags", "presentable": false, "system": false, "type": "select", "help": "", "values": ["a", "b"], "maxSelect": 2, "required": false},
    {"hidden": false, "id": "editor3685223346", "name": "body", "presentable": false, "system": false, "type": "editor", "help": "", "maxSize": 0, "convertURLs": false, "required": false}
  ],
  "indexes": [],
  "created": "2026-12-18 18:01:55.368Z",
  "updated": "2026-12-18 18:01:55.368Z",
  "system": false
}
```

Captured validation error (duplicate name):

```json
{"data":{"name":{"code":"validation_collection_name_exists","message":"Collection name must be unique (case insensitive)."}},"message":"Failed to create collection.","status":400}
```

## Update collection

`PATCH /api/collections/{collection}`

- Lookup uses a fresh DB lookup: exact id first, then case-insensitive name. Missing → `404` default.
- Body is parsed onto a copy of the existing collection (`isPatch=true`):
  - Omitted keys keep existing values.
  - `fields` replaces the list using patch semantics: items with an existing field's `id` and same type are merged (preserving omitted options); items with an existing name and no id preserve that field's id; omitted fields are removed from the list, then required system default fields are re-added by normalization. Field type changes fail validation (`validation_field_type_change`), system field deletion/rename fails (`validation_system_field_change`).
  - `oauth2.providers`: if submitted as an array, each provider is matched by `name` against the existing providers and merged over the existing config (so omitted `clientSecret`/URLs are preserved); new names use submitted values; order follows the submitted array. `providers: []` clears the list; `providers: null` clears; a non-array value is ignored. If `providers` is omitted the existing list is kept.
  - `mappedFields` is merged key-by-key; other auth option objects (`authAlert`, `passwordAuth`, `mfa`, `otp`, templates, token configs) are merged recursively, so omitted keys like token `secret` are preserved. Secrets omitted from responses can be omitted in requests and remain unchanged.
- Validation errors → `400 "Failed to update collection."` with `data` field errors; other save errors → `400 "Failed to update collection. Raw error: \n<msg>."`; malformed body → `400 "Failed to load the submitted data due to invalid formatting."`.
- Changing `id` is not a supported operation: a new non-existent id fails the pre-save fresh lookup with `404` default; some existing-id cases can produce unrelated validation errors. System collections cannot change name/system/rules.
- On successful save, `updated` is refreshed, table/view/index sync runs, auth token secret rotates if `authRule` changed, and dependent views are resaved. Responds `200` with updated collection JSON.
- Hooks: `onCollectionUpdateRequest`, `onCollectionValidate`, `onCollectionUpdate`, `onCollectionAfterUpdateSuccess` (plus dependent view resaves).

Captured update response excerpt (`PATCH` with `{"listRule":"views > 0","viewRule":""}`; full response is the same Collection JSON shape):

```json
{"id":"pbc_1125843985","name":"posts","listRule":"views > 0","viewRule":"","createRule":"","updateRule":"","deleteRule":""}
```

Captured validation error (attempting to change a system rule):

```json
{"data":{"listRule":{"code":"validation_collection_system_rule_change","message":"System collection API rule cannot be changed."}},"message":"Failed to update collection.","status":400}
```

## Delete collection

`DELETE /api/collections/{collection}`

- Lookup by cached collection id/name; missing → `404` default.
- `deleteCollection` raises a plain `ValueError` (not `ValidationError`, matching PocketBase) for system collections, missing rows, relation references and view dependencies; the handler catches it and returns `400`.
- Candidate references are found by scanning other collections for relation fields pointing at this collection. The handler's error message is built as `"Failed to delete collection"` + (if relation references exist) `" probably due to existing reference in <comma-separated sorted collection names>"` + `"."`. System collections or save failures without relation references produce `"Failed to delete collection."`; a view-dependency failure also yields the same message (view dependency details are not surfaced).
- `deleteCollection` runs in a transaction: checks system flag, existence, relation references, and view dependencies; drops the SQLite record table/view; deletes the `_collections` row; reloads the collection cache. Fires `onCollectionDelete` (execute finalizer) and `onCollectionAfterDeleteSuccess`; no after-error hook.
- Hooks: `onCollectionDeleteRequest`, `onCollectionDelete`, `onCollectionAfterDeleteSuccess`.
- Success: `204` with empty body.

Captured errors:

```json
{"data":{},"message":"Failed to delete collection probably due to existing reference in posts.","status":400}
```

```json
{"data":{},"message":"Failed to delete collection.","status":400}
```

## Truncate collection

`DELETE /api/collections/{collection}/truncate`

- Lookup by id/name; missing → `404` default.
- View collection → `400 {"data":{},"message":"View collections cannot be truncated since they don't store their own records.","status":400}`.
- `truncateCollection` deletes every record by loading records in batches of 500 and calling `deleteRecord` inside a transaction, so relation cascades, file cleanup and record (including model) hooks run. No collection-level request hooks are fired, and no requestInfo is passed to record hooks.
- Failure (for example a required relation reference blocks deletion) → `400 "Failed to truncate collection (most likely due to required cascade delete record references)."`.
- Success: `204` empty.

## Import collections

`PUT /api/collections/import`

Body: `{"collections": [ <collection JSON>, ... ], "deleteMissing": false}` (`deleteMissing` optional bool, default false).

Errors:

| Status | Message / data | Cause |
|---|---|---|
| `400` | `An error occurred while loading the submitted data.` `data:{}` | Body parse error; `collections` present but not an array; array item not an object; `deleteMissing` present and neither bool nor null. |
| `400` | `An error occurred while validating the submitted data.` with `data.collections` required | `collections` key missing or empty array (`validation_required "Cannot be blank."`). |
| `400` | `Failed to import collections.` with `data.collections` `validation_collections_import_failure` | Validation failure after saving; message contains formatted per-collection validation details (e.g. `Data validations failed for collection "bad name" (pbc_3080758453):\n{\n  "name": "must be in a valid format"\n}.`). |
| `400` | `Failed to import collections.` with `data.collections` `{code:"validation_collections_import_failure", message:"Failed to import the collections configuration. Raw error:\n<error>"}` | Other import failure. |

Behaviour:

- Each item is parsed with `collectionFromJson`; existing collections are found by id or (case-insensitive) name; their existing state is used as the base and system fields are preserved. When `deleteMissing` is true and an existing item omits `fields`, its fields are reset to `[]` before base merge; system fields remain.
- Non-view collections are sorted before view collections, then by `created`, `updated` (stable insertion sort).
- The import runs inside one transaction: when `deleteMissing`, existing collections not in the import and not system are deleted without collection hooks (but their generic model delete hooks fire) and without reference checks; each imported collection is saved with `validate=false` (so `onCollectionValidate` is not fired, but collection create/update hooks and their generic model wrappers still fire); then every imported collection is validated against its original state. Any validation error rolls back the whole transaction and returns the `validation_collections_import_failure` error.
- After successful import the collection cache is reloaded; `204` empty.
- Hooks: no collection request hooks; `onCollectionCreate`/`onCollectionAfterCreateSuccess` or `onCollectionUpdate`/`onCollectionAfterUpdateSuccess` (wrapped by `onModel*` hooks) fire during save; `deleteMissing` deletions skip collection hooks but fire model delete hooks; no `onCollectionValidate` during save (validation is called explicitly after saves, which does not trigger the hook).

Captured validation error (importing a collection with an invalid name):

```json
{"data":{"collections":{"code":"validation_collections_import_failure","message":"Data validations failed for collection \"bad name\" (pbc_3080758453):\n{\n  \"name\": \"must be in a valid format\"\n}."}},"message":"Failed to import collections.","status":400}
```

Captured validation error for empty body `{}`:

```json
{"data":{"collections":{"code":"validation_required","message":"Cannot be blank."}},"message":"An error occurred while validating the submitted data.","status":400}
```

## Metadata endpoints

### `GET /api/collections/meta/scaffolds`

Superuser-only. Returns `{base, auth, view}` collection scaffolds with `id: ""`, `name: ""`, generated default fields, empty timestamps, and type defaults. `auth` includes the full default auth options (templates etc.); its generated index names use a random suffix because the name/id are blank.

Captured base scaffold:

```json
{"id":"","listRule":null,"viewRule":null,"createRule":null,"updateRule":null,"deleteRule":null,"name":"","type":"base","fields":[{"hidden":false,"id":"text3208210256","name":"id","presentable":false,"system":true,"type":"text","help":"","autogeneratePattern":"[a-z0-9]{15}","max":15,"min":15,"pattern":"^[a-z0-9]+$","primaryKey":true,"required":true}],"indexes":[],"created":"","updated":"","system":false}
```

Captured view scaffold:

```json
{"id":"","listRule":null,"viewRule":null,"createRule":null,"updateRule":null,"deleteRule":null,"name":"","type":"view","fields":[],"indexes":[],"created":"","updated":"","system":false,"viewQuery":""}
```

Auth scaffold (captured summary; fields and auth options are the standard defaults):

```json
{"id":"","name":"","type":"auth","system":false,"listRule":null,"viewRule":null,"createRule":null,"updateRule":null,"deleteRule":null,"indexes":["CREATE UNIQUE INDEX `idx_tokenKey_rbqkf3jevk` ON `` (`tokenKey`)","CREATE UNIQUE INDEX `idx_email_rbqkf3jevk` ON `` (`email`) WHERE `email` != ''"],"fields":["id","password","tokenKey","email","emailVisibility","verified"],"authRule":"","manageRule":null,"authAlert":true,"oauth2":{"providers":[],"mappedFields":{"id":"","name":"","username":"","avatarURL":""},"enabled":false},"passwordAuth":{"enabled":true,"identityFields":["email"]},"mfa":{"enabled":false,"duration":600,"rule":""},"otp":{"enabled":false,"duration":180,"length":8},"authToken":{"duration":432000},"passwordResetToken":{"duration":1800},"emailChangeToken":{"duration":1800},"verificationToken":{"duration":86400},"fileToken":{"duration":180},"created":"","updated":""}
```

No hooks fired; superuser group middleware applies.

### `GET /api/collections/meta/oauth2-providers`

Superuser-only. Returns a JSON array of 32 objects, each with `name`, `displayName`, and `logo` (full inline SVG string). Names (in response order):

```json
["apple","google","microsoft","yandex","facebook","instagram2","github","gitlab","bitbucket","gitee","gitea","discord","twitter","kakao","vk","linear","notion","monday","lark","box","spotify","trakt","twitch","patreon","strava","wakatime","livechat","mailcow","planningcenter","oidc","oidc2","oidc3"]
```

Captured first-item metadata (logo value is the full SVG string; prefix shown):

```json
{"name":"apple","displayName":"Apple","logo":"<svg xmlns=\"http://www.w3.org/...></svg>"}
```

No hooks fired; superuser group middleware applies.

### `POST /api/collections/meta/dry-run-view`

Superuser-only. Infers fields and samples rows for a view query without saving a collection.

Body:

| Field | Type | Required | Validation |
|---|---|---|---|
| `query` | string | yes | required (`validation_required "Cannot be blank."`); max length 5000 (`validation_length_too_long "The length must be no more than 5000."`, `{max:5000}`). Non-string non-null `query` → `400 "An error occurred while loading the submitted data."` `data:{}`. |

Errors:

- Invalid body syntax / non-string query → `400 "An error occurred while loading the submitted data."` with `data:{}`.
- Validation errors → `400 "An error occurred while validating the submitted data."` with `data.query`.
- Query/field inference failure → `400 "Invalid view query. Raw error: \n<raw error>."` (sentenized; captured: `Invalid view query. Raw error: \nSQL logic error: near "FROM": syntax error (1).`).

Success response: `{"fields": [...], "sample": [...]}`.

- `fields` are inferred field definitions validated as view field settings. Fields cloned from an existing collection column have generated ids like `_clone_<4 random chars>` (visible in the captured example).
- `sample` contains up to 10 records from the query; sample records are serialized with a temporary view collection name/id (`temp_view_<5 random chars>`, `pbc_<checksum>`), so their `collectionId`/`collectionName` refer to that temporary view, not a saved collection. Rows with empty or duplicate `id` values cause an error.

Captured response for `{"query":"SELECT id, title FROM posts"}`:

```json
{
  "fields": [
    {"hidden": false, "id": "text3208210256", "name": "id", "presentable": false, "system": true, "type": "text", "help": "", "autogeneratePattern": "", "max": 0, "min": 0, "pattern": "^[a-z0-9]+$", "primaryKey": true, "required": true},
    {"hidden": false, "id": "_clone_PY49", "name": "title", "presentable": false, "system": false, "type": "text", "help": "", "autogeneratePattern": "", "max": 0, "min": 2, "pattern": "", "primaryKey": false, "required": true}
  ],
  "sample": [
    {"collectionId": "pbc_466901086", "collectionName": "temp_view_VbyiY", "id": "9luvsycbly6r0m1", "title": "Hello world"},
    {"collectionId": "pbc_466901086", "collectionName": "temp_view_VbyiY", "id": "1kbudtncyxvbwos", "title": "Second post"},
    {"collectionId": "pbc_466901086", "collectionName": "temp_view_VbyiY", "id": "ugu6nsq4e6v979c", "title": "Hello world"}
  ]
}
```

No hooks fired; superuser group middleware applies.

## Examples

### curl

```bash
BASE=http://127.0.0.1:8431
SU="Authorization: Bearer <superuser-token>"

# list collections
curl "$BASE/api/collections?filter=name~'post'&sort=name" -H "$SU"

# create a base collection
curl -X POST "$BASE/api/collections" -H "$SU" -H 'Content-Type: application/json' -d '{
  "name": "notes",
  "type": "base",
  "listRule": "",
  "viewRule": "",
  "createRule": "",
  "updateRule": "",
  "deleteRule": "",
  "fields": [
    {"name": "title", "type": "text", "required": true},
    {"name": "body", "type": "editor"}
  ]
}'

# get by name
curl "$BASE/api/collections/notes" -H "$SU"

# update with patch fields (existing fields are matched by id or name)
curl -X PATCH "$BASE/api/collections/notes" -H "$SU" -H 'Content-Type: application/json' -d '{
  "listRule": "title != \"\"",
  "fields": [
    {"name": "title", "type": "text", "required": true, "max": 200},
    {"name": "body", "type": "editor"}
  ]
}'

# dry-run a view query
curl -X POST "$BASE/api/collections/meta/dry-run-view" -H "$SU" -H 'Content-Type: application/json' \
  -d '{"query":"SELECT id, title FROM notes"}'

# delete all records in a collection
curl -X DELETE "$BASE/api/collections/notes/truncate" -H "$SU"

# delete a collection
curl -X DELETE "$BASE/api/collections/notes" -H "$SU"
```

### JavaScript SDK (`pocketbase`)

```js
import PocketBase from 'pocketbase';

const pb = new PocketBase('http://127.0.0.1:8431');
await pb.collection('_superusers').authWithPassword('admin@example.com', '1234567890');

const list = await pb.collections.getFullList({ filter: "name ~ 'post'", sort: 'name' });
const posts = await pb.collections.getOne('posts');

const created = await pb.collections.create({
  name: 'notes',
  type: 'base',
  listRule: '',
  viewRule: '',
  createRule: '',
  updateRule: '',
  deleteRule: '',
  fields: [
    { name: 'title', type: 'text', required: true },
    { name: 'body', type: 'editor' },
  ],
});

await pb.collections.update(created.id, { listRule: 'title != ""' });
await pb.collections.delete(created.id);
```

## See also

- [HTTP API overview](overview.md)
- [Records API](records.md)
- [Record auth API](auth.md)
- [Collections concept](../concepts/collections.md)
- [Fields (all 14 types)](../concepts/fields.md)
- [API rules](../concepts/api-rules.md)
- [Filter syntax](../concepts/filter-syntax.md)
- [Migrations](../library/migrations.md)
- [Hooks reference](../library/hooks.md)
