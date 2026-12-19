# Records API

Source: `src/coronet/apis/records_crud.nim`, `src/coronet/apis/helpers.nim`, `src/coronet/core/records.nim`, `src/coronet/core/fields.nim`, `src/coronet/core/expand.nim`, `src/coronet/core/resolver.nim`

Records live under `/api/collections/{collection}/records`. `{collection}` may be the collection name (case-insensitive) or its id. The endpoints implement PocketBase's record CRUD API, including API rules, field modifiers, hidden field rules, auth upsert validation and relation expansion. Shared error/pagination/fields/expand/rate-limit behaviour is described in [HTTP API overview](overview.md).

## Endpoints

| Method | Path | Success | Auth / rule | Rate-limit tag | Request hooks |
|---|---|---|---|---|---|
| `GET` | `/api/collections/{collection}/records` | `200` search result | `listRule` (nil → superuser only; `""` public) | `list` | `onRecordsListRequest` |
| `GET` | `/api/collections/{collection}/records/{id}` | `200` record | `viewRule` | `view` | `onRecordViewRequest` |
| `POST` | `/api/collections/{collection}/records` | `200` created record | `createRule` | `create` | `onRecordCreateRequest` |
| `PATCH` | `/api/collections/{collection}/records/{id}` | `200` updated record | `updateRule` | `update` | `onRecordUpdateRequest` |
| `DELETE` | `/api/collections/{collection}/records/{id}` | `204` empty | `deleteRule` | `delete` | `onRecordDeleteRequest` |

No `PUT` record route is registered on the REST API (batch calls record create/update internally). `POST` and `PATCH` also bind the dynamic collection body limit middleware, which replaces the inherited global `pbBodyLimit` middleware with the same id (see [overview](overview.md#body-limits)). The records group unbinds the global rate-limit middleware; each handler performs the collection rate-limit check inline.

Errors common to all record endpoints:

| Status | Message | Cause |
|---|---|---|
| `404` | `Missing collection context.` | Collection not found (`GET` list/view and `DELETE` handler lookups). |
| `404` | `Missing or invalid collection context.` | Collection not found in the `POST`/`PATCH` body-limit middleware (runs before the handler). |
| `400` | `Unsupported collection type.` | `POST`/`PATCH`/`DELETE` on a `view` collection. |
| `403` | `Only superusers can perform this action.` | The action rule is `null` and requester is not a superuser. |
| `403` | `Only superusers can filter by @collection.` / `Only superusers can filter by @request.` | Non-superuser `filter` or `sort` contains that literal substring. |
| `404` | `The requested resource wasn't found.` | Missing record, empty id, or record does not satisfy view/update/delete rule. |
| `413` | `Request entity too large.` | Body limit exceeded. |
| `429` | `Too Many Requests.` | Inline collection rate limit exceeded. |
| `401` | `Missing or invalid authentication.` | Invalid `Authorization` token (global middleware). |

## API rules and field visibility

Each collection has `listRule`, `viewRule`, `createRule`, `updateRule`, `deleteRule` (nullable strings; see [API rules](../concepts/api-rules.md)).

| Rule value | Non-superuser behaviour |
|---|---|
| `null` | The action returns `403 "Only superusers can perform this action."` |
| `""` | Public; no rule constraint. |
| non-empty expression | Evaluated with the record field resolver (hidden fields allowed inside stored rules). |

- Superusers bypass every rule, including `null` rules and hidden-field restrictions.
- `listRule`: combined with the query via `AND`; rows not matching are omitted. A rule build error returns `400` default message.
- `viewRule`: added to the record lookup; missing records or records failing the rule return `404` default.
- `updateRule`/`deleteRule`: record is fetched with the rule; no match returns `404` default.
- `createRule`: evaluated against a temporary CTE row built from the submitted data; failure/expression error returns `400 "Failed to create record."` with `data:{}`. Superusers skip this check.
- `manageRule` (auth collections only): when non-empty, is evaluated for the target record (or create-time dummy row). If it matches and the caller is authenticated, the request gets "manager access": it may change `email`/`verified` directly and change the password without `oldPassword` (see [Auth form validation](#auth-form-validation)).
- Hidden fields: non-superusers cannot set hidden fields (submitted hidden keys are removed before loading the record; on update the previous value is restored). Hidden fields are omitted from responses unless an enrich hook changes visibility or the caller is a superuser. For auth collections the `password` field is always accepted from non-superusers for password changes but never serialized.
- Email visibility (auth collections): `email` is omitted unless `emailVisibility` is true, or the requesting auth record is that record itself, or a `manageRule` matches, or the caller is a superuser. The `password` and `tokenKey` fields are always removed from record responses.

## List records

`GET /api/collections/{collection}/records`

Query parameters (all optional; see [overview](overview.md) for shared pagination/sort/filter/fields/expand details):

| Param | Type | Default | Description |
|---|---|---|---|
| `page` | int | `1` | Page number (`<= 0` → 1). |
| `perPage` | int | `30` | Items per page (`<= 0` → 30, `> 1000` → 1000). |
| `sort` | string | none | Comma-separated sort fields; max 8, field name max 255 chars; supports `@random`, `@rowid`. |
| `filter` | string | none | Filter expression combined with `listRule`; max 3500 bytes, max 200 expressions. |
| `skipTotal` | bool | `false` | Skips count; returns `totalItems:-1,totalPages:-1`. |
| `expand` | string | none | Relation paths to expand (max depth 6). |
| `fields` | string | none | Response field picker; applied to each item in `items`. |

Handler order and details:

1. Resolve collection (`404 "Missing collection context."` if missing), then check collection rate limit tag `list`.
2. Prepare request info (`BindBody` into the request-info map): a non-empty body with unsupported Content-Type returns `400 "Unsupported Content-Type."`; a non-empty XML body (or malformed JSON/form) returns `400` default because XML cannot bind into the map; other parse errors become `400` default. This means a body on `GET` is parsed and validated for Content-Type too.
3. If `listRule` is `null` and caller is not superuser → `403 "Only superusers can perform this action."`.
4. For non-superusers, reject `@collection.`/`@request.` in `filter`/`sort` with `403`.
5. Build base query `SELECT "<collection>".* FROM "<collection>"`; AND the non-empty `listRule` for non-superusers. Client filter/sort resolver disallows hidden fields unless superuser.
6. Parse/execute the search provider (`400` default on invalid params/filter/sort). Count column is `_rowid_` for non-view collections and `id` for view collections.
7. Build `Items`, `page`, `perPage`, `totalItems`, `totalPages`; trigger `onRecordsListRequest` with `{collection, records, result}`.
8. Default finalizer: enrich records (auto flags, expand default/specified expands, `onRecordEnrich` hooks; failure → `500 "Failed to enrich records."`), apply the list-timing throttle for non-empty filter/zero results/non-empty listRule, then write `200`. The list result is `e.json`-picked by `?fields=` (only inside `items`).

Response example (captured):

```json
{
  "items": [
    {
      "collectionId": "pbc_1125843985",
      "collectionName": "posts",
      "id": "a1zm2u658cb9ijt",
      "title": "Field test",
      "views": 2,
      "tags": ["a"],
      "body": "",
      "author": "f3uckdif87ngepi"
    }
  ],
  "page": 1,
  "perPage": 2,
  "totalItems": 1,
  "totalPages": 1
}
```

With `?fields=id,title`:

```json
{"items":[{"id":"a1zm2u658cb9ijt","title":"Field test"}],"page":1,"perPage":30,"totalItems":1,"totalPages":1}
```

Hooks fired: `onRecordsListRequest` (default finalizer), then `onRecordEnrich` for every returned record and for expanded related records. If a hook replaces `result`, it is used as-is (unless the same object was the default result, in which case `items` is rebuilt from `ev.records`). `?fields=` picking is applied once by `e.json()`; picker errors return `400` with the default message.

## View record

`GET /api/collections/{collection}/records/{id}`

- Path params: `collection` (name or id), `id` (record id).
- Query params: `expand`, `fields`.
- A missing/empty `id` or a record not found/failing `viewRule` returns `404` default message.
- Authorized superusers get hidden fields and email visibility.
- Hook `onRecordViewRequest` receives the collection and record; default finalizer runs `onRecordEnrich` then responds `200` with record JSON (`500 "Failed to enrich record."` on enrich failure).

Example response (captured):

```json
{
  "collectionId": "pbc_1125843985",
  "collectionName": "posts",
  "id": "a1zm2u658cb9ijt",
  "title": "Field test",
  "views": 2,
  "tags": ["a"],
  "body": "",
  "author": "f3uckdif87ngepi"
}
```

## Create record

`POST /api/collections/{collection}/records`

Request body: JSON object, multipart/form-data, or application/x-www-form-urlencoded. For `multipart/form-data` see [uploads and file modifiers](#multipart-uploads-and-file-modifiers).

Handler order:

1. Body-limit middleware (missing collection → `404 "Missing or invalid collection context."`; oversize → `413`).
2. Collection lookup (`404 "Missing collection context."`), view collection rejected (`400 "Unsupported collection type."`).
3. Inline rate limit tag `create`.
4. Prepare request info (body parsing/content type checks).
5. `createRule` null check for non-superusers (`403 "Only superusers can perform this action."`).
6. Create new record with field default values; resolve submitted data and modifiers (`recordDataFromRequest`); hidden fields stripped for non-superusers; files extracted for multipart. `400 "Failed to read the submitted data."` on read errors.
7. If request context is `oauth2` and no password submitted, a random 30-char password and matching `passwordConfirm` are injected and plain password validation disabled (used by OAuth2 sign-up).
8. Replace `requestInfo.body` with resolved data (rules see canonical values plus unknown keys).
9. Non-superuser `createRule` dummy-row check (`400 "Failed to create record."`) and optional `manageRule` grant.
10. Trigger `onRecordCreateRequest`; default finalizer:
    - load data into the record form; auth collections use auth form validation;
    - `saveRecord()` fires `onRecordCreate` → `onRecordValidate` → `onRecordCreateExecute` → DB save → (after commit) `onRecordAfterCreateSuccess`; on error `onRecordAfterCreateError`;
    - validation/save errors become `400 "Failed to create record."` with the validation error data (`ValidationError` data preserved; other errors `data:{}`);
    - enrich record (`onRecordEnrich`, expand); failure `500 "Failed to enrich record."`;
    - write `200` with record JSON.

Response example (base collection `posts`, captured):

```json
{
  "collectionId": "pbc_1125843985",
  "collectionName": "posts",
  "id": "ugu6nsq4e6v979c",
  "title": "Hello world",
  "views": 0,
  "tags": [],
  "body": ""
}
```

Auth collection create example (captured from `users`, guest request; note `email` is omitted because `emailVisibility` is false):

```json
{
  "collectionId": "_pb_users_auth_",
  "collectionName": "users",
  "id": "4yu173bl0x7aqiu",
  "emailVisibility": false,
  "verified": false,
  "name": "Carol",
  "avatar": "",
  "created": "2026-12-18 18:13:29.309Z",
  "updated": "2026-12-18 18:13:29.309Z"
}
```

Create-time error examples (captured):

```json
{"data":{"title":{"code":"validation_min_text_constraint","message":"Must be at least 2 character(s).","params":{"min":2}}},"message":"Failed to create record.","status":400}
```

```json
{"data":{"password":{"code":"validation_required","message":"Cannot be blank."},"passwordConfirm":{"code":"validation_required","message":"Cannot be blank."}},"message":"Failed to create record.","status":400}
```

Other create errors:

| Status | Message | Cause |
|---|---|---|
| `400` | `Something went wrong while processing your request.` | Malformed JSON / non-object JSON / unsupported query param / invalid filter etc. during request-info preparation (the specific body parse message is replaced by the default here). |
| `400` | `Failed to read the submitted data.` | `recordDataFromRequest` failure (e.g. file handling). |
| `400` | `Failed to create record.` | Create rule failure, auth form validation, field validation, unique constraint, save error. |
| `500` | `Failed to enrich record.` | `onRecordEnrich`/enrich failure. |

Superuser-specific create hooks/side effects:

- `_superusers` records are forced `verified: true` on create/update.
- Creating a new `_superusers` record (except `__pbinstaller@example.com`) deletes an existing installer superuser record if present.

## Update record

`PATCH /api/collections/{collection}/records/{id}`

- Path params: `collection`, `id`.
- Body: same request formats and modifiers as create; only submitted known fields change, unknown keys are ignored for storage. Omitting a field keeps its existing value.
- `400 "Failed to read the submitted data."` if data extraction fails.
- Handler order:
  1. Body-limit middleware, collection/view checks, inline rate limit tag `update`.
  2. Prepare request info.
  3. `updateRule` null check for non-superusers.
  4. Load existing record (`404` default if missing).
  5. Resolve submitted data/modifiers (hidden fields stripped for non-superusers; multipart uploads handled).
  6. For non-superuser with non-empty `updateRule`, re-fetch record with rule; no match → `404` default.
  7. Load form; if non-superuser and collection is auth and non-empty `manageRule` matches the record with request auth, grant manager access.
  8. Trigger `onRecordUpdateRequest`; default finalizer runs `saveRecord()` (`onRecordUpdate` → `onRecordValidate` → `onRecordUpdateExecute` → DB update → after commit `onRecordAfterUpdateSuccess`/`onRecordAfterUpdateError`), then enrich, then `200`.
  9. Auth form/validation/save failures → `400 "Failed to update record."` with `data` validation errors (or `{}` for non-validation errors).

Updated response example (captured after `PATCH` with `{"views+":5,"tags+":["a"],"+tags":["b"]}`):

```json
{
  "collectionId": "pbc_1125843985",
  "collectionName": "posts",
  "id": "r6lxcoimr0aqnn5",
  "title": "Expanded post",
  "views": 6,
  "tags": ["b", "a"],
  "body": "",
  "author": "f3uckdif87ngepi"
}
```

Captured update error examples:

```json
{"data":{"email":{"code":"validation_values_mismatch","message":"Values don't match."}},"message":"Failed to update record.","status":400}
```

```json
{"data":{"oldPassword":{"code":"validation_required","message":"Cannot be blank."}},"message":"Failed to update record.","status":400}
```

Update side effects in `saveRecord`/compat hooks:

- Changing an auth record's password or email refreshes its `tokenKey` (invalidating all its tokens). The compat hooks also delete all `_mfas` and `_authOrigins` records for the record when the password hash changes.
- When an existing auth record becomes verified (`verified` false → true), all linked `_externalAuths` records are deleted and `tokenKey` is refreshed.
- When an existing auth record's `tokenKey` changes, all `_otps` records for the record are deleted.
- `_superusers` are forced `verified: true`; the installer cleanup also runs on create (not update).
- Primary key change is rejected by validation (`validation_pk_change "The record primary key cannot be changed."`); `id` cannot be changed through update.

## Delete record

`DELETE /api/collections/{collection}/records/{id}`

- Path params: `collection`, `id`.
- View collection → `400 "Unsupported collection type."`.
- Missing collection → `404 "Missing collection context."`; missing record or failing delete rule → `404` default.
- Rate-limit tag `delete`.
- Hook `onRecordDeleteRequest`; default finalizer calls `deleteRecord()` which fires `onRecordDelete` → `onRecordDeleteExecute` → DB delete + cascade → (after commit) `onRecordAfterDeleteSuccess`/`onRecordAfterDeleteError`, removes stored files for the record, and responds `204` with an empty body.
- Relation cascade behaviour on delete: records referencing the deleted record through a relation field are updated to remove the ID; if the relation field has `cascadeDelete: true` and no remaining IDs, the referencing record is deleted; if the relation is `required` and has no remaining IDs, the deletion fails with `400 "Failed to delete record. Make sure that the record is not part of a required relation reference."`.
- Deleting the only existing `_superusers` record fails with `400 "You can't delete the only existing superuser."`.
- Deleting an auth record cascades deletion of its `_authOrigins`, `_mfas`, `_externalAuths` and `_otps` records.

## Auth form validation

For `auth` collections, create/update forms validate in this order before `saveRecord` field validation (a form validation failure stops before model validation hooks run):

- `password` and `passwordConfirm` are required on create. On update, changing `password` requires `passwordConfirm` to be non-empty and equal; `passwordConfirm` mismatch gives `validation_values_mismatch "Values don't match."`.
- `password` length is validated by the password field (default min `8`, max `71` runes) when a plain password is provided.
- On update by a non-manager (non-superuser and no `manageRule` match):
  - changing `email` gives `validation_values_mismatch` on `email` ("Values don't match.");
  - changing `verified` gives `validation_values_mismatch` on `verified` ("Values don't match."). On create, setting `verified: true` is also rejected for non-managers with the same error.
  - providing `password`/`passwordConfirm` requires `oldPassword` to match the stored password; missing/empty gives `validation_required "Cannot be blank."`, wrong password gives `validation_invalid_old_password "Missing or invalid old password."`.
- Superusers and manager-rule matches bypass the email/verified/oldPassword restrictions.
- OAuth2 create context with no submitted password disables the plain password validators and injects a random password.

Coronet-specific: superusers are still normal auth records for the form; creating a `_superusers` record through this endpoint still requires `password` and `passwordConfirm` on create.

## Submitted data, modifiers and hidden fields

Submitted keys are resolved against collection fields and modifiers, processing keys by ascending key length (shorter keys first; equal-length keys keep submission order from the parsed JSON object). Unknown keys are kept in the request-info body for `createRule`/`manageRule` evaluation but are not saved on the record.

| Field type | Accepted keys | Behaviour |
|---|---|---|
| Any field | `name` | Set/merge value (cast/prepared by field type). |
| Text | `name:autogenerate` | Converts value to string and appends a random string generated from the field's `autogeneratePattern` (if pattern set). |
| Number | `name+` / `name-` | Adds/subtracts the submitted number from the current value. |
| Select / Relation / File | `+name` | Prepends submitted unique values to existing unique values. |
| Select / Relation / File | `name+` | Appends submitted unique values to existing unique values. |
| Select / Relation / File | `name-` | Removes submitted values (for file fields, filenames) from existing values. |
| Password | `name` | Hashes the plain value and stores it; `passwordConfirm`/`oldPassword` are form-only and not stored. |

- Auth collections treat `passwordConfirm` and `oldPassword` specially; they are never stored as fields.
- Hidden fields submitted by non-superusers are removed from resolved data (except auth `password`), and an update cannot modify them. Superusers can submit/see hidden fields.
- `autodate` fields ignore setter writes (their timestamps are managed on save when `onCreate`/`onUpdate` applies), and `_superusers.verified` is forced true.
- Single-valued select/relation/file fields keep the last unique value if multiple values are submitted.

### Multipart uploads and file modifiers

For `multipart/form-data`, uploaded files are matched to file fields by keys `field`, `+field`, and `field+`:

- `field`: replace mode. If a text value for the same `field` key is also submitted, existing filename text is merged with the uploaded files (uploads are processed with replace mode, then combined with the submitted existing names). A single file field keeps the last name; multiple file fields keep the combined unique list.
- `+field`: prepend the uploads to the existing filenames.
- `field+`: append the uploads to the existing filenames.
- Removal is done with the text key `field-` containing the filename(s) to remove.
- Uploaded filenames are normalized to PocketBase style (`snake_case_base_<10 random chars><extension>`), extension derived from the original name or detected MIME type; original content is stored under the generated name.
- Files are written under the collection/record path and replaced/deleted files are removed after the outermost transaction commits (or rollback cleans up freshly uploaded files). File body limits and validation errors are described in [Fields](../concepts/fields.md) and [Files API](files.md).

## Record JSON shape

- `collectionId` and `collectionName` are included unless an enrich hook marks them invisible.
- One key per collection field, in collection field order. Hidden fields are omitted for non-superusers; system auth fields `password` and `tokenKey` are always removed.
- Auth `email` is removed unless visible (see rules above).
- `expand` is included as an object when expansion ran and the record's expand map exists (including `{}` for a valid expand path with no visible relations).
- `created`/`updated` appear only if the collection defines `autodate` fields (the built-in `users` collection defines them; a new `base` collection only has the `id` field unless you add fields).
- Custom visibility set by an `onRecordEnrich` hook (`record.customVisibility[name] = false`) hides fields; setting it true shows hidden fields.

## Field validation errors

Field validation runs after auth form validation (for auth collections) in `saveRecord` via `onRecordValidate`, collecting all failing field errors keyed by field name. Common validation codes/messages returned in `data.<field>`:

| Field / rule | Code | Message (params) |
|---|---|---|
| Required field empty/false/zero/null/zero geo point | `validation_required` | `Cannot be blank.` |
| Unsupported raw value type (programmatic/hook values) | `validation_unsupported_value_type` | `Invalid or unsupported value type.` |
| Text min length | `validation_min_text_constraint` | `Must be at least N character(s).` (`{min:N}`) |
| Text max length (default max 5000 when field max 0) | `validation_max_text_constraint` | `Must be no more than N character(s).` (`{max:N}`) |
| Text/password pattern mismatch | `validation_invalid_format` | `Invalid value format.` |
| Password min length | `validation_min_text_constraint` | `Must be at least N character(s).` |
| Password max length (default max 71) | `validation_max_text_constraint` | `Must be less than N character(s).` |
| Primary key change | `validation_pk_change` | `The record primary key cannot be changed.` |
| Primary key duplicate with custom pattern | `validation_pk_invalid` | `The record primary key is invalid or already exists.` |
| Forbidden PK character (custom pattern) | `validation_forbidden_pk_character` | `'<ch>' is not a valid primary key character.` (`{ch}`) |
| Reserved PK name (CON, PRN, AUX, NUL, COM1-9, LPT1-9) | `validation_reserved_pk` | `The primary key '<reserved>' is reserved and cannot be used.` (`{reserved}`) |
| Number NaN/Infinity | `validation_not_a_number` | `The submitted number is not properly formatted.` |
| Number `onlyInt` | `validation_only_int_constraint` | `Decimal numbers are not allowed.` |
| Number min / max | `validation_min_number_constraint` / `validation_max_number_constraint` | `Must be greater or equal than N.` / `Must be less or equal than N.` (`{min}`/`{max}`) |
| Email invalid | `validation_is_email` | `Must be a valid email address.` |
| Email domain restriction | `validation_email_domain_not_allowed` | `Email domain is not allowed.` |
| URL invalid | `validation_invalid_url` | `Must be a valid url.` |
| URL domain restriction | `validation_url_domain_not_allowed` | `Url domain is not allowed.` |
| Editor content too large | `validation_content_size_limit` | `The maximum allowed content size is N bytes.` (`{maxSize}`) |
| Date min/max | `validation_min_greater_equal_than_required` / `validation_max_less_equal_than_required` | `Must be no less than <date>.` / `Must be no greater than <date>.` (`{threshold}`) |
| Select/Relation max selections | `validation_too_many_values` | `Select no more than N.` (`{maxSelect}`) |
| Select invalid value | `validation_invalid_value` | `Invalid value <value>.` (`{value}`) |
| Relation min selections | `validation_not_enough_values` | `Select at least N.` (`{minSelect}`) |
| Relation collection missing | `validation_missing_rel_collection` | `Relation connection is missing or cannot be accessed.` |
| Relation IDs missing | `validation_missing_rel_records` | `Failed to find all relation records with the provided ids.` |
| JSON size limit (default 1 MiB) | `validation_json_size_limit` | `The maximum allowed JSON size is N bytes.` (`{maxSize}`) |
| JSON required empty (`null`, `""`, `[]`, `{}`) | `validation_required` | `Cannot be blank.` |
| File value not an existing saved/uploaded filename | `validation_invalid_file` | `Invalid new files: [<names>].` (`{invalidFiles:[...]}`) |
| File too many | `validation_too_many_files` | `The maximum allowed files is N.` (`{maxSelect}`) |
| Upload filename length 1..150 | `validation_length_out_of_range` | `The length must be between 1 and 150.` (`{min:1,max:150}`) |
| Upload filename invalid format | `validation_match_invalid` | `Must be in a valid format.` |
| Upload file too large (default 5 MiB) | `validation_file_size_limit` | `Failed to upload <file> - the maximum allowed file size is N bytes.` (`{file,maxSize}`) |
| Upload MIME not allowed | `validation_invalid_mime_type` | `"<name>" mime type must be one of: <types>.` or `Failed to upload "<name>" due to unsupported file type.` |
| GeoPoint latitude/longitude | `validation_invalid_latitude` / `validation_invalid_longitude` | `Latitude must be between -90 and 90 degrees.` / `Longitude must be between -180 and 180 degrees.` |
| Unique index violation (DB) | `validation_not_unique` | `Value must be unique.` (keyed by column/field) |
| Duplicate auth record id across auth collections | `validation_invalid_auth_id` | `Invalid or duplicated auth record id.` |
| Autodate field with neither onCreate nor onUpdate (collection validation) | `validation_required` | `Either onCreate or onUpdate must be enabled.` |
| Password setting errors (collection validation) | min/max constraints | Password field settings allow min/max 1..71 and cost 4..31; invalid regex → `validation_invalid_regex`. |

Record validation creates field errors in collection field order and stops before saving if any exist. Note Coronet returns `400 "Failed to create record."` / `"Failed to update record."` with these `data` field maps (not the generic validation message) because the record handlers catch `ValidationError` and wrap it.

## Hooks fired by record endpoints

| Event | When |
|---|---|
| `onRecordsListRequest` | List handler; hook may edit `result` or `records`. |
| `onRecordViewRequest` | View handler before enrich/response. |
| `onRecordCreateRequest` | Create handler before save. |
| `onRecordUpdateRequest` | Update handler before save. |
| `onRecordDeleteRequest` | Delete handler before delete. |
| `onRecordValidate` | During create/update validation (`saveRecord` with validate=true). |
| `onRecordCreate` → `onRecordCreateExecute` → `onRecordAfterCreateSuccess` / `onRecordAfterCreateError` | Record create chain. |
| `onRecordUpdate` → `onRecordUpdateExecute` → `onRecordAfterUpdateSuccess` / `onRecordAfterUpdateError` | Record update chain. |
| `onRecordDelete` → `onRecordDeleteExecute` → `onRecordAfterDeleteSuccess` / `onRecordAfterDeleteError` | Record delete chain. |
| `onRecordEnrich` | Every returned record and expanded related record; may alter `record.customVisibility`, `record.expand`, data. |

Record create/update/delete route hooks are tagged by collection id and collection name. After-success hooks and storage file deletion are deferred until the outermost transaction commits (including when called from the batch API); on rollback, the after-error hooks fire instead. Generic `onModel*` hooks wrap each record/collection phase and back both models and backups; see [Hooks reference](../library/hooks.md).

## Examples

### curl

```bash
BASE=http://127.0.0.1:8431

# public list
curl "$BASE/api/collections/posts/records?page=1&perPage=2&sort=-views"

# create (public createRule)
curl -X POST "$BASE/api/collections/posts/records" \
  -H 'Content-Type: application/json' \
  -d '{"title":"Hello world","views":3}'

# update with number modifier and token
curl -X PATCH "$BASE/api/collections/posts/records/<id>" \
  -H 'Authorization: Bearer <token>' \
  -H 'Content-Type: application/json' \
  -d '{"views+":5}'

# delete
curl -X DELETE "$BASE/api/collections/posts/records/<id>" \
  -H 'Authorization: Bearer <token>'
```

### JavaScript SDK (`pocketbase`)

```js
import PocketBase from 'pocketbase';

const pb = new PocketBase('http://127.0.0.1:8431');

// public list with filter/sort/expand/pagination
const result = await pb.collection('posts').getList(1, 20, {
  filter: "title ~ 'Hello'",
  sort: '-views',
  expand: 'author',
});

// view
const one = await pb.collection('posts').getOne('a1zm2u658cb9ijt');

// create/update/delete (uses createRule/updateRule/deleteRule)
const created = await pb.collection('posts').create({ title: 'New post', views: 1 });
const updated = await pb.collection('posts').update(created.id, { title: 'Renamed' });
await pb.collection('posts').delete(created.id);
```

## See also

- [HTTP API overview](overview.md)
- [Record auth API](auth.md)
- [Collections API](collections.md)
- [Records concept](../concepts/records.md)
- [Fields (all 14 types)](../concepts/fields.md)
- [API rules](../concepts/api-rules.md)
- [Filter syntax](../concepts/filter-syntax.md)
- [Files API](files.md)
- [Realtime API](realtime.md)
- [Hooks reference](../library/hooks.md)
