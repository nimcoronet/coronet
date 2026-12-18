# PocketBase Records CRUD REST API — Implementation Reference

Source snapshot: `tmp/pocketbase` at commit `2b49b9b` (PocketBase Go source; `Version` is untracked in this tree). All paths below are relative to the repository root unless prefixed.

Primary sources read:
- `tmp/pocketbase/apis/record_crud.go` (handlers)
- `tmp/pocketbase/apis/record_helpers.go` (enrich, expand fetch, errors, timing throttle)
- `tmp/pocketbase/apis/base.go` (router/middleware registration)
- `tmp/pocketbase/apis/middlewares.go`, `middlewares_body_limit.go`, `middlewares_rate_limit.go`
- `tmp/pocketbase/apis/api_error_aliases.go`, `tmp/pocketbase/tools/router/error.go`, `tools/router/event.go`, `tools/router/router.go`, `tools/router/unmarshal_request_data.go`
- `tmp/pocketbase/core/record_model.go`, `record_model_auth.go`, `record_model_superusers.go`, `record_query.go`, `record_query_expand.go`, `record_proxy.go`, `record_field_resolver.go`, `record_field_resolver_runner.go`, `event_request.go`, `events.go`, `base.go`, `collection_model.go`, `db.go`, `field_*.go`, `validators/*.go`, `auth_origin_model.go`, `mfa_model.go`, `external_auth_model.go`, `otp_model.go`
- `tmp/pocketbase/tools/search/provider.go`, `filter.go`, `sort.go`, `token_functions.go`, `identifier_macros.go`, `multi_match_subquery.go`
- `tmp/pocketbase/tools/picker/pick.go`, `excerpt_modifier.go`, `modifiers.go`
- `tmp/pocketbase/tools/dbutils/json.go`, `tools/types/datetime.go`, `tools/types/geo_point.go`, `tools/types/json_raw.go`
- `tmp/pocketbase/forms/record_upsert.go`
- Tests: `apis/record_crud_test.go`, `record_crud_superuser_test.go`, `record_crud_auth_origin_test.go`, `record_crud_external_auth_test.go`, `record_crud_mfa_test.go`, `record_crud_otp_test.go`, `record_helpers_test.go`, `core/record_model_test.go`, `core/record_query_test.go`, `core/record_query_expand_test.go`, `core/record_field_resolver_test.go`, `tools/search/provider_test.go`, `filter_test.go`, `sort_test.go`, `tools/picker/pick_test.go`, `excerpt_modifier_test.go`, `tools/router/error_test.go`, `unmarshal_request_data_test.go`
- `fexpr v0.7.0` grammar (dependency): `/home/naman/go/pkg/mod/ganigeorgiev.com/fexpr@v0.7.0/{scanner.go,parser.go,README.md}`

---

## 1. Routes and methods

`bindRecordCrudApi` registers a group prefixed `/collections/{collection}/records` under `/api`, and unbinds the global rate-limit middleware for these routes (the handlers call rate limiting inline). Reference: `tmp/pocketbase/apis/record_crud.go:27-34`, `tmp/pocketbase/apis/base.go:40-52`.

| Method | Path | Handler | Success status / body | Notes |
|---|---|---|---|---|
| `GET` | `/api/collections/{collection}/records` | `recordsList` | `200` search result JSON | `collection` = collection name or id |
| `GET` | `/api/collections/{collection}/records/{id}` | `recordView` | `200` record JSON | `id` = record id |
| `POST` | `/api/collections/{collection}/records` | `recordCreate(true, nil)` | `200` created record JSON | route middleware `dynamicCollectionBodyLimit("")` |
| `PATCH` | `/api/collections/{collection}/records/{id}` | `recordUpdate(true, nil)` | `200` updated record JSON | route middleware `dynamicCollectionBodyLimit("")` |
| `DELETE` | `/api/collections/{collection}/records/{id}` | `recordDelete(true, nil)` | `204` empty body | |

- No `PUT` route is registered for records; batch API internally maps `PUT /api/collections/{collection}/records` to upsert (create/update) via `recordCreate(false, ...)` / `recordUpdate(false, ...)` (`tmp/pocketbase/apis/batch.go:42-80`).
- Collection lookup is by name or id via cached collection lookup (`FindCachedCollectionByNameOrId`). Missing collection on GET/DELETE handlers: `404`, message `"Missing collection context."`, `data:{}`. On POST/PATCH, the route-level body-limit middleware looks up the collection first and returns `404`, message `"Missing or invalid collection context."`, `data:{}` (`tmp/pocketbase/apis/middlewares_body_limit.go:42-50`).
- Collection view (`type == "view"`) does not support create/update/delete: those return `400` with message `"Unsupported collection type."` (checked before rule checks) (`record_crud.go:216-218, 399-401, 538-540`).
- All successful JSON responses (status 200–299) go through `Event.JSON`, which applies the `fields` response picker if `?fields=` is present (`tools/router/event.go:191-217`). `204` uses `NoContent` and has no body.
- Global middlewares bound for all routes, in order: `activityLogger`, `panicRecover`, `rateLimit`, `loadAuthToken`, `rejectUnknownToken`, `superuserIPsWhitelist`, `securityHeaders`, `BodyLimit(DefaultMaxBodySize)` (`apis/base.go:29-38`).

### 1.1 Authentication header handling

- `Authorization` header token; leading `Bearer ` is stripped case-insensitively (`apis/middlewares.go:176-186`). No cookies/query token fallback in this path.
- Token is parsed with `FindAuthRecordByToken(token, "auth")`: requires JWT claims `id`, `collectionId`, `type`; record must exist and belong to an auth collection; signature secret = `record.TokenKey() + collection.AuthToken.Secret` (`core/record_query.go:477-540`).
- Invalid/expired/unknown token: `loadAuthToken` leaves `e.Auth == nil`; `rejectUnknownToken` then returns `401` with default message `"Missing or invalid authentication."`, `data:{}` whenever an `Authorization` header is present but no auth record loaded (`apis/middlewares.go:225-239`, `tools/router/error.go:93-100`).
- No token = guest (`e.Auth == nil`).
- Superuser = auth record whose collection name is `"_superusers"` (`core/record_model_superusers.go:118-120`). Superuser IP whitelist middleware returns `403` default message if configured and IP not allowed (`apis/middlewares.go:329-345`).

---

## 2. Common request/response pipeline details

### 2.1 Request body parsing (`BindBody`)

Reference: `tmp/pocketbase/tools/router/event.go:337-423`, `tmp/pocketbase/tools/router/unmarshal_request_data.go:18-342`.

- If `Request.ContentLength == 0`, `BindBody` returns nil; result is an empty map.
- Dispatch by `Content-Type` prefix (case-sensitive `strings.HasPrefix`):
  - `application/json`: JSON decoder into `map[string]any` (case-insensitive struct names; trailing non-whitespace may not be fully validated — decoder reads one value; malformed JSON returns error).
  - `multipart/form-data`: `ParseMultipartForm(16 MiB)` (`DefaultMaxMemory = 16<<20`), then `UnmarshalRequestData(e.Request.Form, dst, "", "")`.
  - `application/x-www-form-urlencoded`: `ParseForm()`, then `UnmarshalRequestData`.
  - `text/xml` or `application/xml`: XML decode.
  - Anything else: `400`, message `"Unsupported Content-Type."`, `data:{}` (`ErrUnsupportedContentType`).
- For maps in `UnmarshalRequestData`:
  - Every form key except `@jsonPayload`: one value → inferred value; multiple values → array of inferred values.
  - Inference (`inferValue`): `""` stays `""`; `"true"` → bool `true`; `"false"` → bool `false`; strings matching `^[\-\.\d]+$` are parsed as float64 only when `strconv.FormatFloat(v, 'f', -1, 64) == raw` (so `"123"` → `123`, `"-1.5"` → `-1.5`; `"0.0"`, `"0001"`, `"1e3"`, `"NaN"` stay strings); everything else stays string.
  - `@jsonPayload` (constant `JSONPayloadKey`): each value is `json.Unmarshal`-ed into the same destination map and overlaid on the normal fields. Values are not re-inferred; JSON types stay. Multiple `@jsonPayload` entries are applied in order. This is the only way in multipart/form data to send nested objects/arrays/typed values without lossy form normalization.
- `RequestInfo.Body` is the cached map produced by this parsing, except create/update replace it with resolved record data (see §6.2 / §7).

### 2.2 RequestInfo caching

Reference: `tmp/pocketbase/core/event_request.go:82-148`, `163-197`.

RequestInfo fields (JSON shape):
| Field | Type | Contents |
|---|---|---|
| `query` | map[string]string | first value of each query param only |
| `headers` | map[string]string | first value of each header; header names snake_cased/lowercased (e.g. `X-Token` -> `x_token`) |
| `body` | map[string]any | parsed body map; create/update handlers replace it with resolved record data |
| `auth` | record object or null | currently authenticated auth record |
| `method` | string | HTTP method as received |
| `context` | string | request context key (default `"default"`) |

- Initialized once per request. On subsequent calls, `Auth` and `Context` are refreshed from the event; `Body`, `Query`, `Headers`, `Method` are not re-parsed unless the handler explicitly overwrites `requestInfo.Body`.
- `Context` comes from event store key `infoContext`; default `"default"`. Constants: `default`, `expand`, `realtime`, `protectedFile`, `batch`, `oauth2`, `otp`, `password` (`event_request.go:152-161`).
- `HasSuperuserAuth()` = `Auth != nil && Auth.IsSuperuser()`.
- `Clone()` shallow-copies Query/Body/Headers and `Fresh()`-copies Auth.

### 2.3 Query parameter conventions

- `RequestInfo.Query` keeps only first value per key; empty string still counts as key present for `:isset`.
- List endpoint passes `e.Request.URL.Query().Encode()` to the search provider; provider `url.ParseQuery` + `params.Get(...)` also effectively uses the first value of `page`, `perPage`, `sort`, `filter`, `skipTotal`.
- Query values are URL-decoded by Go's standard query parser; `%40collection...` becomes `@collection...` before superuser-only check (`record_crud_test.go:69-75`).

### 2.4 Response bodies / `fields` picker

- `e.JSON(status, data)` if `fields` query param is non-empty and `200 <= status <= 299`: calls `picker.Pick(data, rawFields)`.
  - If `Pick` returns `ErrInvalidModifierData` (modifier application failure), the error is ignored and the **original unpicked** data is serialized.
  - Any other picker error (e.g. parse error, unknown modifier, invalid `:excerpt` args) is returned from `e.JSON`; router error handler turns it into `400` default error (`tools/router/event.go:191-217`, `tools/router/error.go:133-147`).
- Picker operates after `json.Marshal`/`Unmarshal`, so it works on the JSON representation of records/expanded records. For `search.Result`, only the `items` array is picked; `page/perPage/totalItems/totalPages` remain untouched (`tools/picker/pick.go:31-84`). See §10.
- `Event.JSON` sets `Content-Type: application/json` if not already set; invalid UTF-8 is allowed/mangled to replacement char; `Record.MarshalJSON` and picker use deterministic map key sorting (`tools/router/event.go:209-216`, `core/record_model.go:1319-1328`).

### 2.5 Error response format

Reference: `tmp/pocketbase/tools/router/error.go:35-147, 151-230`, `router.go:160-188`, `apis/record_helpers.go:550-572`.

All handler errors are normalized to JSON:

```json
{"data":{},"message":"Something went wrong while processing your request.","status":400}
```

- Object fields: `status` (int), `message` (string), `data` (object; always `{}` at minimum, never null).
- `message` is passed through `inflector.Sentenize`: trim space, uppercase first rune, append `.` if last char not `.`, `?`, `!` (`tools/inflector/inflector.go:29-43`).
- Defaults when message is empty:
  - 400 → `"Something went wrong while processing your request."`
  - 401 → `"Missing or invalid authentication."`
  - 403 → `"You are not allowed to perform this request."`
  - 404 → `"The requested resource wasn't found."`
  - 413 → `"Request entity too large."` (created with message `"Request entity too large"`)
  - 429 → `"Too Many Requests."`
  - 500 → `"Something went wrong while processing your request."`
- `ToApiError(err)` wraps non-ApiError: `sql.ErrNoRows`/`fs.ErrNotExist` → 404 default; any other error → 400 default. `firstApiError(errs...)` returns the first error assignable to `*router.ApiError`, otherwise a 500 internal error. This is why handler-generated 400/404/500 messages win over underlying raw errors, and raw `data` stays `{}` unless it is a validation/safe error map.
- Handler constructors `apis.NewBadRequestError`/`NewNotFoundError`/`NewForbiddenError`/`NewUnauthorizedError`/`NewTooManyRequestsError`/`NewInternalServerError`/`NewApiError`/`ToApiError` are simple aliases of the `tools/router` functions (`tmp/pocketbase/apis/api_error_aliases.go:9-47`).

Handler-specific errors (messages are post-Sentenize; `data` is `{}` unless validation errors are listed in §2.8):

| Status | Message | Where / condition | Source |
|---|---|---|---|
| 404 | `Missing collection context.` | `{collection}` id/name not found in GET/DELETE handlers | `record_crud.go:37-40,145-148,533-536` |
| 404 | `Missing or invalid collection context.` | `{collection}` not found in POST/PATCH route middleware `dynamicCollectionBodyLimit` | `middlewares_body_limit.go:46-50` |
| 400 | `Unsupported collection type.` | POST/PATCH/DELETE on collection with `type == "view"` | `record_crud.go:216-218,399-401,538-540` |
| 403 | `Only superusers can perform this action.` | Action rule is `nil` and requester is not superuser (`listRule`/`viewRule`/`createRule`/`updateRule`/`deleteRule`) | `record_crud.go:52-54,165-167,231-233,420-422,557-559` |
| 403 | `Only superusers can filter by @collection.` / `Only superusers can filter by @request.` | Non-superuser `filter` or `sort` contains that literal substring | `record_helpers.go:520-544` |
| 400 | `Failed to read the submitted data.` | `recordDataFromRequest` error (e.g. multipart file extraction error after body parsing succeeded) | `record_crud.go:237-240,430-433` |
| 400 | `Failed to create record.` | Create rule failure, auth form validation failure, or `app.Save(record)` failure (`firstApiError(err, BadRequestError("Failed to create record", err))`) | `record_crud.go:319-328,350-353` |
| 400 | `Failed to update record.` | Update auth form validation or `app.Save(record)` failure | `record_crud.go:489-492` |
| 400 | `Failed to delete record. Make sure that the record is not part of a required relation reference.` | `app.Delete(record)` returned an error without a nested ApiError (required relation, DB error) | `record_crud.go:593-595` |
| 500 | `Failed to enrich record.` / `Failed to enrich records.` | `EnrichRecord`/`EnrichRecords` returned error | `record_crud.go:100-102,199-201,355-358,494-497` |
| 404 | `The requested resource wasn't found.` | Missing record, empty path id, or view/update/delete rule mismatch/include rule error | `record_crud.go:155-158,188-191,408-411,425-428,459-462,547-550,580-583` |
| 401 | `Missing or invalid authentication.` | Invalid/expired/unknown Authorization token | `middlewares.go:225-236` |
| 413 | `Request entity too large.` | Request body exceeds global/dynamic body limit | `middlewares_body_limit.go:14,86-106` |
| 429 | `Too Many Requests.` | Rate limit exceeded for collection/global rule | `middlewares_rate_limit.go:148-186` |
| 400 | `Unsupported Content-Type.` | Body Content-Type not json/multipart/form/urlencoded/xml | `tools/router/event.go:22,366-423` |
| 400 | `You can't delete the only existing superuser.` | Delete last `_superusers` record (inner ApiError from hook) | `core/record_model_superusers.go:18-35` |
- Error body serialization order is deterministic (sorted keys: `data`, `message`, `status`), `jsontext.AllowInvalidUTF8(false)` for errors, and `HEAD` responses omit body (`tools/router/router.go:161-190`).

Record-API-specific error messages (all `data:{}` unless validation errors are listed under `data`):

| Status | Message | Case / source |
|---|---|---|
| `400` | `Something went wrong while processing your request.` | malformed JSON/form body in initial `RequestInfo()`, invalid filter/sort/page/perPage/skipTotal, unknown filter/sort field, invalid field picker expression, invalid stored list rule (`record_crud.go:47-50,64-71,88-91,225-228,413-416`; `record_helpers.go:550-572`) |
| `400` | `Failed to read the submitted data.` | `recordDataFromRequest` error (e.g. multipart uploaded file construction/read error) (`record_crud.go:237-240,430-433`) |
| `400` | `Failed to create record.` | non-superuser create rule failure/expression error, auth form validation, record field validation, DB save/unique error (`record_crud.go:285-329,347-353`) |
| `400` | `Failed to update record.` | auth form validation or record validation/save error (`record_crud.go:486-492`) |
| `400` | `Failed to delete record. Make sure that the record is not part of a required relation reference.` | any `App.Delete` error without a more specific ApiError (e.g. required relation ref) (`record_crud.go:592-595`) |
| `400` | `Unsupported collection type.` | `POST`/`PATCH`/`DELETE` on view collection (`record_crud.go:216-218,399-401,538-540`) |
| `400` | `Unsupported Content-Type.` | request body content type not json/multipart/form/xml (`tools/router/event.go:22,422`) |
| `400` | `You can't delete the only existing superuser.` | superuser hook inner ApiError on delete (`core/record_model_superusers.go:18-45`) |
| `401` | `Missing or invalid authentication.` | invalid/expired/unknown Authorization token (`apis/middlewares.go:225-239`) |
| `403` | `Only superusers can perform this action.` | non-superuser on collection with `null` CRUD rule (`record_crud.go:52-54,165-167,230-233,420-422,557-559`) |
| `403` | `Only superusers can filter by @request.` / `Only superusers can filter by @collection.` | non-superuser filter/sort containing those substrings (`record_helpers.go:520-544`) |
| `403` | `You are not allowed to perform this request.` | default forbidden message (superuser IP whitelist middleware etc.) (`tools/router/error.go:84-91`; `apis/middlewares.go:329-345`) |
| `404` | `Missing collection context.` | GET/DELETE collection not found (`record_crud.go:37-40,145-148,533-536`) |
| `404` | `Missing or invalid collection context.` | POST/PATCH collection not found in `dynamicCollectionBodyLimit` (`apis/middlewares_body_limit.go:42-50`) |
| `404` | `The requested resource wasn't found.` | record missing or fails view/update/delete rule, empty path id (`record_crud.go:155-191,408-428,459-462,547-550,580-583`) |
| `413` | `Request entity too large.` | body exceeds global/dynamic limit (`apis/middlewares_body_limit.go:14,86-106`) |
| `429` | `Too Many Requests.` | rate limit exceeded (`apis/middlewares_rate_limit.go:184-186`) |
| `500` | `Failed to enrich record.` / `Failed to enrich records.` | enrich hook error (`record_crud.go:100-102,199-201,355-358,494-497`) |
| `500` | `Something went wrong while processing your request.` | generic internal error / unhandled panic (`record_helpers.go:550-572`; `apis/middlewares.go:271-301`) |
- `data` normalization:
  - `validation.Errors` / maps of errors/strings/any are recursively resolved.
  - Each leaf that implements `SafeErrorItem` (`Code()`, `Error()`) becomes `{"code": code, "message": Sentenize(Error())}`; if it also implements `SafeErrorParamsResolver`, `{"params": map}` is added when non-empty; `SafeErrorResolver` can replace the leaf map.
  - Non-safe leaves become `{"code":"validation_invalid_value","message":"Invalid value."}`.
  - Other raw data (strings, generic `error`, arbitrary values) becomes `{}`.

Example validation error:
```json
{
  "data": {
    "title": {
      "code": "validation_min_text_constraint",
      "message": "Must be at least 2 character(s).",
      "params": {"min": 2}
    },
    "passwordConfirm": {
      "code": "validation_values_mismatch",
      "message": "Values don't match."
    }
  },
  "message": "Failed to create record.",
  "status": 400
}
```

- Error handler writes `Content-Type: application/json` if unset; JSON body omitted for `HEAD`. If response already written (`Written()`), error rendering is skipped.

### 2.6 Body limits

Reference: `apis/middlewares_body_limit.go:14-152`, `apis/base.go:37`, `apis/record_crud.go:31-32`, `middlewares_body_limit_test.go`.

- Global `BodyLimit(DefaultMaxBodySize)` with `DefaultMaxBodySize = 32 << 20` = 33,554,432 bytes applies to all routes.
- `POST` and `PATCH` record routes bind `dynamicCollectionBodyLimit("")` with the same middleware id `pbBodyLimit`, replacing the global middleware for those routes. Its limit:
  - `32 MiB` base
  - plus, for non-view collections only, `CalculateMaxBodySize()` of every field implementing `MaxBodySizeCalculator`:
    - `FileField`: `effectiveMaxSize * effectiveMaxSelect` (default max size 5 MiB, max select default 1)
    - `JSONField`: `MaxSize` or default 1 MiB
    - `EditorField`: `MaxSize` or default 5 MiB
  - View collections use the 32 MiB base only.
- Exceeding content length or streaming read returns `413` (`ErrRequestEntityTooLarge`), `data:{}`.
- `multipart/form-data` parsing additionally uses Go `ParseMultipartForm(16 MiB)` in-memory threshold; larger parts spill to temp files, subject to the route body limit.

### 2.7 Rate limits

- The records group unbinds global `rateLimit` middleware; each handler calls `checkCollectionRateLimit(e, collection, action)` where action is `"list"`, `"view"`, `"create"`, `"update"`, or `"delete"` (`record_crud.go:28,42,150,220,403,542`; `middlewares_rate_limit.go:81-108`).
- Rate limiting is skipped when settings rate limits disabled, when request has superuser auth, or client IP is in excluded IPs (`middlewares_rate_limit.go:191-195`).
- Lookup labels: `collection.Name+":"+action`, `"*:"+action`, then default route-based labels; audience all/guest/auth with guest if no auth, auth if any auth. If rule matched and exceeded → `429`, default message `"Too Many Requests."`, `data:{}`.
- Timing throttle on list: non-superuser, non-empty ListRule, non-empty `?filter=`, zero results, and rate check key `"@pb_list_timing_check_"+collection.Id` with rule `{MaxRequests: 3, Duration: 3}` fails → sleep random milliseconds in `[0,500)` (fallback 500 ms if crypto rand fails) before responding (`record_crud.go:104-142`, `record_crud_test.go` not asserting timing).

### 2.8 Validation rules and error codes

Validation runs in two layers:

1. **Auth form validation** (`forms/record_upsert.go:120-188`, auth collections only): validates `email`, `verified`, `password`, `passwordConfirm`, `oldPassword` **before** saving. If it fails, record field validation does not run and no model/record validate hooks fire.
2. **Record field validation** (`core/record_model.go:1412-1426`): runs on `OnRecordValidate` for every collection field in order, collecting all field errors into `validation.Errors` keyed by field name (`errs[f.GetName()] = err`); if any error exists it returns before `e.Next()`. Save-time errors (unique constraints, auth ID cross-check) are normalized to validation errors (`core/record_model.go:1428-1473`, `core/validators/db.go:48-80`).

All leaf error objects become `{code, message, params?}` in `data.<fieldName>` (or nested map for sub-errors). Message strings are Sentenize'd; params are the error template params that were resolved into the message.

| Field / rule | Code | Message template (after params + Sentenize) / params | Source |
|---|---|---|---|
| Generic `validation.Required` (text/email/url/editor/select/relation/file/date/geo/number zero/bool false/password hash) | `validation_required` | `Cannot be blank.` | ozzo `required.go`; tests `record_crud_test.go:1586-1612` |
| Text/password min length | `validation_min_text_constraint` | `Must be at least {{.min}} character(s).`, `params:{"min": n}` | `core/field_text.go:236-241`, `core/field_password.go:189-192` |
| Text max length | `validation_max_text_constraint` | `Must be no more than {{.max}} character(s).`, `params:{"max": n}`; text field default max `5000` when `Max == 0` | `core/field_text.go:243-249` |
| Password max length | `validation_max_text_constraint` | `Must be less than {{.max}} character(s)` (max default 71 if <=0; message wording differs from text) | `core/field_password.go:195-199` |
| Text/password pattern mismatch | `validation_invalid_format` | `Invalid value format.` (password: `Invalid value format`) | `core/field_text.go:251-256`, `core/field_password.go:201-206` |
| Text field/value type invalid | `validation_unsupported_value_type` | `Invalid or unsupported value type.` | `core/validators/validators.go:11` |
| Primary key change on update | `validation_pk_change` | `The record primary key cannot be changed.` | `core/field_text.go:183-188`; test `record_crud_test.go:2922-2947` |
| PK duplicate (custom non-default pattern case-insensitive check) | `validation_pk_invalid` | `The record primary key is invalid or already exists.` | `core/field_text.go:202-214` |
| PK forbidden character (custom non-default PK pattern) | `validation_forbidden_pk_character` | `'{{.ch}}' is not a valid primary key character.`, `params:{"ch": ch}` | `core/field_text.go:258-267` |
| PK reserved name | `validation_reserved_pk` | `The primary key '{{.reserved}}' is reserved and cannot be used.`, `params:{"reserved": name}` | `core/field_text.go:269-274` |
| Number not finite/parsing | `validation_not_a_number` | `The submitted number is not properly formatted.` | `core/field_number.go:143-146` |
| Number `OnlyInt` violation | `validation_only_int_constraint` | `Decimal numbers are not allowed.` | `core/field_number.go:25,152-154` |
| Number min | `validation_min_number_constraint` | `Must be greater or equal than {{.min}}`, `params:{"min": min}` | `core/field_number.go:26,157-159` |
| Number max | `validation_max_number_constraint` | `Must be less or equal than {{.max}}`, `params:{"max": max}` | `core/field_number.go:27,161-163` |
| Select/Relation max selections | `validation_too_many_values` | `Select no more than {{.maxSelect}}`, `params:{"maxSelect": maxSelect}` (maxSelect = max(field max,1)) | `core/field_select.go:195-199`, `core/field_relation.go:211-215` |
| Select invalid option | `validation_invalid_value` | `Invalid value {{.value}}`, `params:{"value": val}` | `core/field_select.go:201-206` |
| Relation min selections | `validation_not_enough_values` | `Select at least {{.minSelect}}`, `params:{"minSelect": minSelect}` | `core/field_relation.go:205-210` |
| Relation collection missing/inaccessible | `validation_missing_rel_collection` | `Relation connection is missing or cannot be accessed.` | `core/field_relation.go:218-223` |
| Relation IDs not all found | `validation_missing_rel_records` | `Failed to find all relation records with the provided ids.` | `core/field_relation.go:225-233` |
| File new plain-string filename (not already saved) | `validation_invalid_file` | `Invalid new files: {{.invalidFiles}}.`, `params:{"invalidFiles": [...]}` (names truncated to 250 chars) | `core/field_file.go:259-270` |
| File too many | `validation_too_many_files` | `The maximum allowed files is {{.maxSelect}}`, `params:{"maxSelect": n}` | `core/field_file.go:272-275` |
| Uploaded filename length 1..150 | `validation_length_out_of_range` | ozzo `validation.Length(1,150)` error, `params:{"min":1,"max":150}` | `core/field_file.go:282-286`; ozzo `length.go` |
| Uploaded filename regex `^[^\./\\][^/\\]+$` | `validation_match_invalid` | `Must be in a valid format.` (ozzo Match) | `core/field_file.go:30,287-291` |
| Uploaded file size > max | `validation_file_size_limit` | `Failed to upload {{.file}} - the maximum allowed file size is {{.maxSize}} bytes.`, `params:{"file":..., "maxSize":...}` | `core/validators/file.go:24-42` |
| Uploaded file MIME not allowed | `validation_invalid_mime_type` | `Failed to upload "<originalName>" due to unsupported file type.` when no allowed types set; otherwise `"<uploadedName>" mime type must be one of: <types>.` | `core/validators/file.go:44-97` |
| Email format | `validation_is_email` | `Must be a valid email address.` | `core/field_email.go:136-138`; ozzo `is/rules.go` |
| Email domain not allowed (`OnlyDomains`/`ExceptDomains`) | `validation_email_domain_not_allowed` | `Email domain is not allowed.` | `core/field_email.go:143-151` |
| URL invalid | `validation_invalid_url` | `Must be a valid url.` | `core/field_url.go:137-139` |
| URL domain not allowed | `validation_url_domain_not_allowed` | `Url domain is not allowed.` | `core/field_url.go:144-151` |
| Date min/max (`validation.Min/Max`) | `validation_min_greater_equal_than_required` / `validation_max_less_equal_than_required` | `Must be no less than {{.threshold}}` / `Must be no greater than {{.threshold}}`, `params:{"threshold": ...}` | `core/field_date.go:133-143`; ozzo `minmax.go` |
| JSON size > MaxSize (default 1 MiB) | `validation_json_size_limit` | `The maximum allowed JSON size is {{.maxSize}} bytes`, `params:{"maxSize": n}` | `core/field_json.go:24,163-170` |
| JSON invalid | `validation_invalid_json` | `Must be a valid JSON value.` | `core/field_json.go:172-186` |
| Editor size > MaxSize (default 5 MiB) | `validation_content_size_limit` | `The maximum allowed content size is {{.maxSize}} bytes`, `params:{"maxSize": n}` | `core/field_editor.go:17,138-143` |
| GeoPoint latitude out of range | `validation_invalid_latitude` | `Latitude must be between -90 and 90 degrees.` | `core/field_geo_point.go:133-135` |
| GeoPoint longitude out of range | `validation_invalid_longitude` | `Longitude must be between -180 and 180 degrees.` | `core/field_geo_point.go:137-139` |
| GeoPoint required zero lat/lon | `validation_required` | `Cannot be blank.` | `core/field_geo_point.go:125-130` |
| JSON required empty value (`null`, `""`, `[]`, `{}`, `""` whitespace) | `validation_required` | `Cannot be blank.` | `core/field_json.go:188-195` |
| Bool required false | `validation_required` | `Cannot be blank.` (`validation.Required.Validate(false)` fails) | `core/field_bool.go:107-118` |
| Number required zero | `validation_required` | `Cannot be blank.` (`Required.Validate(0)` fails) | `core/field_number.go:148-154` |
| Date required zero time | `validation_required` | `Cannot be blank.` | `core/field_date.go:126-131` |
| Auth form `passwordConfirm != password`, `email`/`verified` unchanged checks, oldPassword verify | `validation_values_mismatch` | `Values don't match.` | `core/validators/equal.go:21-30`; `forms/record_upsert.go:146-186` |
| Auth form oldPassword invalid | `validation_invalid_old_password` | `Missing or invalid old password.` | `forms/record_upsert.go:190-201` |
| Unique index violation (DB) | `validation_not_unique` | `Value must be unique.`; error key = column/field name parsed from SQLite error | `core/validators/db.go:48-80`; tests `record_crud_test.go:1852-1876,2948-2973` |
| Auth record ID duplicated in another auth collection | `validation_invalid_auth_id` | `Invalid or duplicated auth record id.` | `core/record_model.go:1444-1460` |
| Composite PK check (collection settings) | `validation_unsupported_composite_pk` | `Composite PKs are not supported and the collection must have only 1 PK.` | `core/field_text.go:307-317` |

Notes:
- Form-level validation errors on auth collections are per key (e.g. `{"password":{"code":"validation_required","message":"Cannot be blank."},"passwordConfirm":{"code":"validation_required","message":"Cannot be blank."}}` for `{}` create; tests `record_crud_test.go:1603-1617`).
- If `validateFormFields` fails, PocketBase returns before `app.Save`, so non-auth field validation/unique checks are not reported in the same response (test `record_crud_test.go:2097-2124` expected no record fields).
- Field validation iterates all collection fields and collects all failures; error object keys are field names (`record_model.go:1412-1426`). Multiple errors are returned together.
- `params` is included only when the SafeError has non-empty params (`tools/router/error.go:219-224`). Error `message` already has params substituted by `validation.ErrorObject.Error()` before Sentenize (`ozzo-validation error.go:107-117`).

---

## 3. API rules (`listRule`, `viewRule`, `createRule`, `updateRule`, `deleteRule`)

Reference: `core/collection_model.go:351-364`, `record_crud.go`, `core/record_query.go:581-639`, `core/record_field_resolver.go`.

Rule fields are nullable strings (`*string`) stored on the collection; they are filter expressions parsed with the search `FilterData` grammar (§12) and resolved with `RecordFieldResolver`.

| Rule | `nil` | `""` (empty string) | non-empty expression |
|---|---|---|---|
| `listRule` | Non-superuser: `403` `"Only superusers can perform this action."` (`record_crud.go:52-54`). Superuser bypasses. | Public: no rule constraint. | Non-superuser: expression ANDed into list query; rows not matching are simply omitted. Superuser skips rule entirely. Rule build errors → `400` default (raw error returned). |
| `viewRule` | Non-superuser: `403` `"Only superusers can perform this action."` (`record_crud.go:165-167`). | Public. | Record fetch query adds rule expression; if no row matches (or record missing) → `404` default, `data:{}`. Rule build error also surfaces as 404 via `firstApiError(nil, NotFoundError)` (`record_crud.go:169-191`). |
| `createRule` | Non-superuser: `403` `"Only superusers can perform this action."` (`record_crud.go:230-233`). | Public. | Proposed dummy record checked against rule **before** `OnRecordCreateRequest`; failure or expression error → `400` `"Failed to create record."`, `data:{}` (`record_crud.go:270-330`). |
| `updateRule` | Non-superuser: `403` `"Only superusers can perform this action."` (`record_crud.go:420-422`). | Public. | Existing record is refetched with rule expression; no match/missing → `404` default. Rule evaluated before upsert form/hook (`record_crud.go:439-462`). |
| `deleteRule` | Non-superuser: `403` `"Only superusers can perform this action."` (`record_crud.go:557-559`). | Public. | Record fetched with rule expression; no match/missing → `404` default (`record_crud.go:561-583`). |

### 3.1 Superuser bypass and hidden fields

- Superuser (`requestInfo.HasSuperuserAuth()`) bypasses every CRUD rule including `nil` rules and skips rule SQL expressions/filters.
- Superuser also bypasses hidden field restrictions:
  - In `recordDataFromRequest`, hidden fields are stripped from submitted data only for non-superusers, except auth collection `password` (allowed for password changes) (`record_crud.go:671-685`).
  - In `EnrichRecords` → `autoResolveRecordsFlags`, superuser auth calls `record.Unhide(allCollectionFieldNames...)` and `record.IgnoreEmailVisibility(true)` for every returned record (and expanded records) (`record_helpers.go:447-458`). Hidden fields are therefore present in superuser responses. Non-superusers keep hidden fields omitted and cannot set them (upsert `Load` also restores old hidden field value as an extra guard, except auth password) (`forms/record_upsert.go:101-117`).
  - Hidden collection fields are usable inside stored API rules: rule resolvers are constructed with `allowHiddenFields=true` (`record_crud.go:64,171,311,441,563`). Client `filter`/`sort` on hidden fields is rejected unless superuser (see §12.3).
- `manageRule` (auth collections only) is separate: `hasAuthManageAccess` returns false unless collection is auth, `manageRule != nil && *manageRule != ""`, and `requestInfo.Auth != nil`. The rule query is evaluated against the record (or create-time CTE dummy row); if matched, `form.GrantManagerAccess()` is called (`record_crud.go:331-336, 470-476, 729-766`). Manager/superuser access allows directly changing `email`, `verified`, and changing password without `oldPassword` (`forms/record_upsert.go:142-185`).

### 3.2 Create-time rule evaluation details

Reference: `record_crud.go:270-337`.

For non-superuser with non-nil `createRule`:
1. Clone the loaded record into `dummyRecord`; if `Id == ""` set `Id = "__temp_id__" + "__pb_create__" + PseudorandomString(6)`; force `SetVerified(false)`.
2. Export dummy record via `DBExport(app)`; build params `__pb_create__<columnifiedField>` and SQL select list `{:param} AS [[column]]`.
3. Build shallow clone of collection with `Id += dummyRandomPart` and `Name += Columnify(dummyRandomPart)`; prepend:
   ```sql
   WITH {{<dummyCollectionName>}} as (SELECT {:__pb_create__col1} AS [[col1]], ...)
   ```
4. If `*createRule != ""`: build `SELECT (1) ... FROM <dummyCollectionName>` with `AndBind(dummyParams)`, add rule filter expression via `FilterData(*createRule).BuildExpr(resolver)` where resolver base collection is the dummy collection and requestInfo is the request's RequestInfo (with `Body` already set to the resolved submitted data map). Call `resolver.UpdateQuery(ruleQuery)`. Execute `LIMIT 1`; error or no row → `400` `"Failed to create record."`.
   - For `createRule == ""` (public) this query is skipped.
5. Then manage rule check runs a similar `SELECT (1)` CTE query over the dummy row; if matched and form does not already have manager/superuser access, grant manager access.

Notes:
- The rule sees resolved submitted values (modifier-resolved canonical fields, unknown fields kept in request body) but not yet field defaults generated by validation interceptors such as autogenerated `id`/`tokenKey` or autodate timestamps.
- Hidden fields submitted by non-superuser were already removed from `data` before this check.
- For OAuth2 context (`requestInfo.Context == "oauth2"`), if body lacks `password`, handler injects random 30-char `password` and `passwordConfirm` before this point and later suppresses plain password validators (`record_crud.go:242-267`).

---

## 4. List / search endpoint

Reference: `apis/record_crud.go:36-128`, `tools/search/provider.go`, tests `apis/record_crud_test.go:21-767`, `tools/search/provider_test.go`.

### 4.1 Request

```
GET /api/collections/{collection}/records
```

Query params (all optional):

| Param | Type | Default | Normalization / limits | Behavior |
|---|---|---|---|---|
| `page` | int | `1` | `<= 0` → `1`; invalid int → `400` | Page number; `offset = perPage * (page - 1)` |
| `perPage` | int | `30` | `<= 0` → `30`; `> 1000` → `1000`; invalid int → `400` | Max `MaxPerPage = 1000` |
| `sort` | CSV string | none | each item trimmed; `-field` DESC, `+field`/`field` ASC; max `8` expressions; each name max `255` chars; invalid/unknown field or more than limits → `400` | `@random` → `RANDOM()` (direction ignored); `@rowid` → `[[firstFrom._rowid_]] <dir>`; others resolved fields; SQL `ORDER BY ...` |
| `filter` | string | none | max length `3500` bytes per filter; max `200` filter expressions (`DefaultFilterExprLimit`); syntax/field errors → `400` | Combined with collection `listRule` via AND; see §12 |
| `skipTotal` | bool | `false` | parsed by `strconv.ParseBool` (`1/t/T/TRUE/true/True/0/f/F/FALSE/false/False`); invalid → `400` | When true skips count query; result `totalItems = -1`, `totalPages = -1` |
| `expand` | CSV string | none | normalized (strip spaces, trim dots, dedupe, merge nested paths); max depth 6 | See §11 |
| `fields` | string | none | applied by response layer after query | See §10 |

Constants: `DefaultPerPage=30`, `DefaultFilterExprLimit=200`, `DefaultSortExprLimit=8`, `MaxPerPage=1000`, `MaxFilterLength=3500`, `MaxSortFieldLength=255` (`tools/search/provider.go:17-35`).

### 4.2 Handler order and behavior

1. Lookup collection by name/id; missing → `404` `"Missing collection context."`.
2. `checkCollectionRateLimit(collection, "list")` → possible `429`.
3. Parse `RequestInfo`; body parse error → `400` default.
4. `collection.ListRule == nil && !superuser` → `403` `"Only superusers can perform this action."`.
5. Non-superuser only: `checkForSuperuserOnlyRuleFields(requestInfo)`:
   - iterates `filter`, then `sort` values in `requestInfo.Query`;
   - if value non-empty and contains substring `"@collection."` → `403` `"Only superusers can filter by @collection."`; if contains `"@request."` → `403` `"Only superusers can filter by @request."` (`record_helpers.go:520-544`).
   - This is a literal substring check on the decoded first query value; URL-encoded values are caught.
6. Base query: `SELECT [[collection.*]] FROM collection` (`core/record_query.go:26-48`).
7. Construct `RecordFieldResolver(app, collection, requestInfo, allowHiddenFields=true)`. If non-super and non-empty `ListRule`, build filter expression from `ListRule` with this resolver and `query.AndWhere(expr)`. `resolver.UpdateQuery` is **not** called here; provider calls it once after combining rule + client filter/sort.
8. `fieldsResolver.SetAllowHiddenFields(superuser)`: client `filter`/`sort` may use hidden fields only for superusers (non-super gets `400` `"non-filterable field ..."` from resolver). Stored list rule included hidden fields because it was built while allowHiddenFields was true.
9. Provider configuration: `CountCol("_rowid_")` for non-view collections; view collections keep default count col `id` (`record_crud.go:82-85`).
10. `searchProvider.ParseAndExec(e.Request.URL.Query().Encode(), &records)`:
    - parse page/perPage/sort/filter/skipTotal; any error → `400` via `firstApiError(err, BadRequestError("", err))` (default message, `data:{}`).
    - build each filter (length/expr checks), sort (count/length/field checks), then `fieldResolver.UpdateQuery(&modelsQuery)` (adds LEFT JOINs, DISTINCT for joins, list-rule join constraints for referenced collections).
    - normalize page/perPage.
    - If `!skipTotal`, count query is shallow copy: `Distinct(false).Select("COUNT(DISTINCT [[firstFrom.countCol]])").GroupBy(/*reset*/).OrderBy(/*reset*/)`; models query `Limit(perPage).Offset(perPage*(page-1)).All`. Both queries run concurrently via errgroup. If `skipTotal`, only models query.
    - Result: `{Items, Page, PerPage, TotalItems, TotalPages}` where zero results → `totalItems:0, totalPages:0`; with `skipTotal` → both `-1`.
11. Trigger `OnRecordsListRequest` event (`event.Collection`, `event.Records`, `event.Result`). Default finalizer:
    - `EnrichRecords(requestEvent, records)` → flags + expansions + `OnRecordEnrich` hooks (if this fails → `500` `"Failed to enrich records."`).
    - timing throttle condition described in §2.7.
    - `execAfterSuccessTx(true, app, func() { e.JSON(200, e.Result) })` so if hook wrapped app in a transaction, 200 JSON is written only after commit; a hook error aborts it and error response is written instead (`record_crud_test.go:447-471`).

### 4.3 Response example

```json
{
  "items": [
    {
      "collectionId": "pbc_3142635823",
      "collectionName": "posts",
      "created": "2026-01-02 03:04:05.678Z",
      "id": "84nmscqy84lsi1t",
      "rel_one": "mk5fmymtx4wsprk",
      "rel_many": ["lcl9d87w22ml6jy", "7nwo8tuiatetxdm"],
      "title": "Hello",
      "updated": "2026-01-03 04:05:06.789Z"
    }
  ],
  "page": 1,
  "perPage": 30,
  "totalItems": 1,
  "totalPages": 1
}
```

- On `?expand=rel_one,rel_many.rel` each item gets `"expand": {"rel_one": {...}, "rel_many": [{"...": "...", "expand": {"rel": {...}}}]}`; an expand-carrying record with no resolvable relations still gets `"expand":{}` once the expansion path initialized the map (`record_query_expand.go:189-207`, tests `record_crud_test.go:1666-1700`).
- On `?fields=id,title` only requested keys are kept inside each item; pagination keys unchanged.
- `page > totalPages` returns `items:[]` but echoes requested normalized `page`; test `page=3&perPage=9999` → `page:3, perPage:1000, totalItems:2, totalPages:1` (`provider_test.go:669-674`).
- Defaults queries: tests assert missing collection → 404; guest nil list rule → 403; guest public → 200; superuser nil rule → 200; invalid filter → 400; view collection list uses same endpoint but `created`/`updated` absent if not in view schema (`record_crud_test.go:26-127, 164-174, 643-666`).

---

## 5. View endpoint

Reference: `apis/record_crud.go:144-207`, tests `record_crud_test.go:769-1166`.

```
GET /api/collections/{collection}/records/{id}
```

Supported query params: `expand` (and `fields` applied by response layer). `filter`, `sort`, `page`, `perPage` are ignored by this handler.

Order:
1. Collection lookup → missing `404` `"Missing collection context."`.
2. Rate limit action `"view"` → possible `429`.
3. Empty `{id}` path value → `404` default.
4. Parse `RequestInfo` → error `400` default.
5. `ViewRule == nil && !superuser` → `403` `"Only superusers can perform this action."`.
6. `FindRecordById(collection, id, ruleFunc)` where `ruleFunc`:
   - If non-super and `ViewRule != nil && *ViewRule != ""`: create resolver allowHidden=true, build rule expr, `q.AndWhere(expr)`, `resolver.UpdateQuery(q)`.
   - If `ViewRule == ""` public or superuser: no filter.
   - Error/no row (including rule build error) → `404` default, `data:{}`.
7. Trigger `OnRecordViewRequest`; default finalizer `EnrichRecord` (expand + flags + enrich hook); error → `500` `"Failed to enrich record."`; response `200` with record JSON (`execAfterSuccessTx` semantics same as list).

Response example:
```json
{
  "collectionId": "pbc_3142635823",
  "collectionName": "posts",
  "created": "2026-01-02 03:04:05.678Z",
  "id": "84nmscqy84lsi1t",
  "title": "Hello",
  "updated": "2026-01-03 04:05:06.789Z"
}
```

Email visibility tests (`record_crud_test.go:943-1060`): guest/other auth see `email` omitted when `emailVisibility:false`; owner self sees own email; manager (`manageRule` match) sees email; superuser sees email; password/tokenKey never present.

---

## 6. Create endpoint

Reference: `apis/record_crud.go:209-390,631-766`, `forms/record_upsert.go`, tests `record_crud_test.go:1510-2517`, `record_crud_superuser_test.go:194-336`.

```
POST /api/collections/{collection}/records
Content-Type: application/json | multipart/form-data | application/x-www-form-urlencoded | application/xml | text/xml
```

### 6.1 Handler order

1. Route middleware `dynamicCollectionBodyLimit`: lookup collection (missing → `404` `"Missing or invalid collection context."`), compute limit, enforce (413).
2. Handler lookup collection again → missing `404` `"Missing collection context."`.
3. `collection.IsView()` → `400` `"Unsupported collection type."` (before rule/body parsing).
4. Rate limit action `"create"` → `429`.
5. `RequestInfo` parse (`BindBody`) → error `400` default (`data:{}`; no record hooks fired).
6. `hasSuperuserAuth`; if `!superuser && collection.CreateRule == nil` → `403` `"Only superusers can perform this action."` (note: happens after RequestInfo parse).
7. `record := core.NewRecord(collection)` initializes default field values (`NewRecord` calls `PrepareValue(record,nil)` for all fields except `id`).
8. `recordDataFromRequest(e, record)` (§6.2):
   - resolves modifiers,
   - extracts uploaded files from multipart,
   - removes hidden fields for non-superusers (except auth `password`),
   - errors → `400` `"Failed to read the submitted data."`.
9. OAuth2 context password injection if `requestInfo.Context == "oauth2"` and no `password` in data → set random 30-char password/confirm, set `skipPlainPasswordRecordValidators = true` (`record_crud.go:242-250`).
10. **Replace `requestInfo.Body = data`** so rules see resolved canonical values (plus unknown submitted keys) (`record_crud.go:252-254`).
11. `form := forms.NewRecordUpsert(app, record)`; if superuser `GrantSuperuserAccess()`; `form.Load(data)`.
    - `Load` ignores `expand` key (not a schema field anyway), ignores schema mismatches; for auth collections captures `password`, `passwordConfirm`, `oldPassword` into form fields and excludes `passwordConfirm`/`oldPassword` from record loading; only known collection fields/modifiers are applied (`forms/record_upsert.go:81-118`).
    - for OAuth2 skip flag: `record.GetRaw("password").(*core.PasswordFieldValue).Plain = ""` to skip plain password validators (`record_crud.go:262-267`).
12. Non-superuser create rule + manage rule evaluation (§3.2). Rule failure → `400` `"Failed to create record."`, `data:{}`; no record hooks/events fired.
13. Trigger `OnRecordCreateRequest` event; default finalizer:
    - `form.SetApp(e.App); form.SetRecord(e.Record)` (hooks may replace app/record).
    - `form.Submit()`:
      - `validateFormFields()` only for auth collections; if validation error → `400` `"Failed to create record."` with field errors; no model/record validate hooks fired (tests `record_crud_test.go:1603-1617, 2095-2124`).
      - otherwise `app.Save(record)` → model/record create chain: `OnModelCreate` → `OnRecordCreate` → (if validation enabled) `OnModelValidate`/`OnRecordValidate` → `OnModelCreateExecute`/`OnRecordCreateExecute` → DB insert → `OnModelAfterCreateSuccess`/`OnRecordAfterCreateSuccess`; field interceptors run in validate/create/createExecute/afterCreate phases.
      - Any error → `firstApiError(err, BadRequestError("Failed to create record", err))` → `400` `"Failed to create record."` (or an inner ApiError if present); validation errors become `data` field map. Unique index errors normalized to `validation_not_unique` keyed by field (`core/record_model.go:1428-1473`, `validators/db.go:48-80`).
    - `EnrichRecord` (expand/default flags/OnRecordEnrich) → failure `500` `"Failed to enrich record."`.
    - `execAfterSuccessTx(true)` writes `200` with record JSON.
14. `optFinalizer` is nil for REST route (used by batch).

### 6.2 Reading submitted record data (`recordDataFromRequest`)

Reference: `apis/record_crud.go:631-727`, `core/record_model.go:1343-1390`, field `FindSetter` implementations.

1. `info := e.RequestInfo()` (cached body map).
2. `result := record.ReplaceModifiers(info.Body)`:
   - clones map; creates `recordCopy := record.Fresh()` (for create: blank defaults; for update: copies latest values of the existing DB record including id; excludes expand/unknown); applies submitted keys sorted by ascending key length (stable) so shorter base/modifier keys process first;
   - for each key, `recordCopy.SetIfFieldExists(k, v)` searches collection fields:
     - `SetterFinder.FindSetter(k)` (modifiers), else direct name match via `PrepareValue`;
     - if matched: deletes original submitted key from result and stores resolved value under canonical field name.
   - `ReplaceModifiers` sorts only by key **length**, not lexicographically. Keys of different lengths apply shorter first (so e.g. `total` len 5 before `total+` len 6). Keys of equal length (e.g. `total+` and `total-`, both len 6) come from Go map iteration and therefore have no guaranteed relative order; addition/subtraction commute for the tested `total+`/`total-` cases (`record_crud_test.go:2070-2079, 2995-3004`). Reference: `record_model.go:1360-1390`.
   - Unmatched keys (unknown/custom) remain in `result` unchanged.
3. Uploaded files (multipart/form-data only): `extractUploadedFiles(e, collection, "")` scans every collection field of type `file` and keys `base`, `+base`, `base+` via `e.FindUploadedFiles(k)`; missing file errors ignored (`http.ErrMissingFile`), other errors returned. For each found key:
   - If key is base (no leading `+`, no trailing `+` or `-`) and `info.Body[k] != nil`, merge existing `info.Body[k]` string values (dedup preserving order) before appended uploaded files; this preserves existing filenames when submitting text filename + new upload together (update test `record_crud_test.go:2536-2540, 2856-2893`).
   - `result[k] = uploaded []*filesystem.File` (or existing strings + files).
   - Call `record.ReplaceModifiers(result)` again against the original fresh record to apply `+field`/`field+`/`field-` semantics. Note: the second call starts from original record values, not from first result values, but canonical base keys from first result overwrite as usual; avoid combining base `field` with modifier key in same request unless intended.
4. Hidden field stripping for `!HasSuperuserAuth()`: delete every field with `GetHidden()` from `result`, except auth collection `password` (`record_crud.go:671-685`).
5. Return result map; includes unknown keys (used by `@request.body` in rules), but `RecordUpsert.Load` only applies known schema fields/modifiers so unknown keys are never persisted.

### 6.3 Field modifiers (setters)

Reference: `core/field_*.go` `FindSetter`; `core/record_model.go:1343-1390`; tests `field_*_test.go`, `record_model_test.go:1624-1670`.

| Field type | Accepted keys | Semantics |
|---|---|---|
| `number` | `name`, `name+`, `name-` | set = `cast.ToFloat64`; `name+` adds to existing raw number; `name-` subtracts |
| `select` | `name`, `+name`, `name+`, `name-` | normalizes to unique string slice; single-select stores last value (string); `+name` prepend, `name+` append, `name-` subtract (set difference) against existing |
| `relation` | `name`, `+name`, `name+`, `name-` | same as select; single-relation stores last id; multiple stores []string; validates record existence and min/max select |
| `file` | `name`, `+name`, `name+`, `name-` | same order semantics with file names / `*filesystem.File`; single-file stores last item string; multiple []string; `name-` excludes by filename |
| `text` | `name`, `name:autogenerate` | set = `cast.ToString`; `:autogenerate` concatenates `cast.ToString(raw)` + random string matching `AutogeneratePattern` (if configured) |
| `password` | `name` | sets `PasswordFieldValue{Plain}` and hashes immediately with bcrypt cost (default bcrypt cost if Cost<=0); validation runs on `Plain`; after successful create/update `Plain` is cleared |
| `autodate` | `name` only (noop) | direct submitted value is ignored; interceptor fills `onCreate`/`onUpdate` with current UTC datetime |
| `bool`/`email`/`url`/`date`/`editor`/`json`/`geoPoint` | `name` | direct `PrepareValue` normalization only |

File modifier upload keys accepted from multipart: `base`, `+base`, `base+` (not `base-` as file upload; `base-` deletion is a normal form field / `@jsonPayload` value). Uploaded file names are normalized on parse: snake_case base + `"_"` + 10 random lowercase alnum chars + cleaned extension (extension detected from content if missing/invalid; name truncated to 300 chars before, clean base max 100, extension max 20); empty file rejected (`tools/filesystem/file.go:64-89,195-236`). Uploaded file binaries are written under `pb_data/storage/<collectionId>/<recordId>/<normalizedFileName>` during create/update execute (`core/field_file.go:511-550`, `record_model.go:591-598`); old/removed files are deleted after success and file directories deleted asynchronously after record delete (`core/field_file.go:336-429`, `core/base.go:1447-1514`).

### 6.4 Auth collection create-specific behavior

Reference: `forms/record_upsert.go`, tests `record_crud_test.go:1603-1617, 2095-2290`, `record_crud_superuser_test.go`, `core/collection_model.go:941-1068`.

- Auth collections have system fields: `id` (text PK), `password` (hidden, required, min 8), `tokenKey` (hidden, required, autogenerate `[a-zA-Z0-9]{50}`, unique index), `email` (required, hidden false, unique partial index where email != ''), `emailVisibility` (bool), `verified` (bool); `created`/`updated` are only present if added as ordinary autodate fields in schema (PocketBase UI/migrations add them; `initDefaultFields` itself adds only the system fields above).
- Form validation (`validateFormFields`) validates keys `email`, `verified`, `password`, `passwordConfirm`, `oldPassword`:
  - `verified`: if `!HasManageAccess()` must equal original verified value (`validation_values_mismatch`); on create original is `false`, so non-manager cannot create with `verified:true`.
  - `email`: on update only (not new) and non-manager must equal original email (`validation_values_mismatch`).
  - `password`: required when validations enabled and (`isNew` or `passwordConfirm != ""` or `oldPassword != ""`).
  - `passwordConfirm`: required when validations enabled and (`isNew` or `password != ""` or `oldPassword != ""`); must equal `password` (`validation_values_mismatch`).
  - `oldPassword`: when validations enabled, `!isNew`, `!HasManageAccess()`, and (`password != ""` or `passwordConfirm != ""`): required (`validation_required`) and must validate against original password hash (`validation_invalid_old_password`, message `"Missing or invalid old password."`).
- `password`/`passwordConfirm`/`oldPassword` are not schema fields for auth form loading except `password` is the schema field; `passwordConfirm`/`oldPassword` are excluded from record loading (`forms/record_upsert.go:81-118`).
- Password field validation (after form passes): required if hash empty; `Min` default 8, `Max` default 71 (if <=0), pattern optional; codes `validation_required`, `validation_min_text_constraint`, `validation_max_text_constraint`, `validation_invalid_format` (`field_password.go:176-214`).
- `email` field validation: required (`validation_required`), email format (`validation_is_email`, message `"Must be a valid email address."`), optional only/except domain (`validation_email_domain_not_allowed`) (`field_email.go:120-152`).
- `verified` is a bool field; `emailVisibility` normal bool field.
- On successful auth save:
  - Password hash changed → delete all `_authOrigins` records for this auth record (hook on `OnRecordUpdate`, priority 99) and all `_mfas` (hook on `OnRecordUpdate`, priority 99); tests verify auth origins deleted and 3 extra delete events.
  - `verified` upgraded `false → true` on update → delete all `_externalAuths` for record in transaction and call `RefreshTokenKey()` (`external_auth_model.go:120-170`).
  - On update if tokenKey unchanged and password or email changed → `RefreshTokenKey()` (regenerate tokenKey) before DB write (`record_model.go:1436-1441`).
  - Cross-auth-collection id uniqueness check: creating/updating auth record scans all other auth collections for same id; duplicate → validation error `validation_invalid_auth_id` on `id`, message `"Invalid or duplicated auth record id."` (`record_model.go:1444-1461`).
- Superuser collection (`_superusers`) hooks:
  - create/update always sets `verified = true` (`record_model_superusers.go:50-82`);
  - deleting the last superuser returns `400` inner ApiError message `"You can't delete the only existing superuser."` (`record_model_superusers.go:18-45`).
- OAuth2 auto-created auth records (`context == "oauth2"`): random 30-char password injected if absent and plain-password validators skipped (`record_crud.go:242-267`).

---

## 7. Update endpoint

Reference: `apis/record_crud.go:392-529`, tests `record_crud_test.go:2519-3610`.

```
PATCH /api/collections/{collection}/records/{id}
Content-Type: same as create
```

Handler order:
1. Route middleware `dynamicCollectionBodyLimit` (missing collection message `"Missing or invalid collection context."`; possible 413).
2. Handler collection lookup → missing `404` `"Missing collection context."`.
3. `collection.IsView()` → `400` `"Unsupported collection type."`.
4. Rate limit action `"update"` → `429`.
5. Empty `id` path value → `404` default.
6. Parse `RequestInfo` (bind body) → error `400` default.
7. `hasSuperuserAuth`; if `!superuser && UpdateRule == nil` → `403` `"Only superusers can perform this action."`.
8. Eager `FindRecordById(collection, id)` **without rule** (so modifiers can resolve relative to existing record); missing/error → `404` default.
9. `recordDataFromRequest(e, record)` → errors `400` `"Failed to read the submitted data."`; resolves modifiers against existing DB values, merges uploaded files, strips hidden fields for non-superusers (except auth password).
10. Set `requestInfo.Body = data` (resolved data used by update rule / hooks).
11. Rule check: `FindRecordById(collection, id, ruleFunc)`:
    - if non-super and `UpdateRule != nil && *UpdateRule != ""`: resolver allowHidden=true, build expr, `q.AndWhere(expr)`, `resolver.UpdateQuery(q)`.
    - no row/rule error → `404` default.
12. `form := forms.NewRecordUpsert(app, record)`; superuser `GrantSuperuserAccess()`; `form.Load(data)`.
13. Manage rule query against actual collection row (`SELECT (1) FROM <collection> WHERE <collection>.id = record.Id`), evaluate manageRule if present; if matched and form lacks access → `GrantManagerAccess()` (`record_crud.go:470-476`).
14. Trigger `OnRecordUpdateRequest`; default finalizer:
    - `form.Submit()`; auth form validation errors or record validation/save errors → `firstApiError(err, BadRequestError("Failed to update record.", err))` → `400` message `"Failed to update record."` (if no inner ApiError). Test invalid auth form update errors only fire `OnRecordUpdateRequest`; record validation errors fire `OnModelValidate`/`OnModelAfterUpdateError`/`OnRecordValidate`/`OnRecordAfterUpdateError`.
    - `EnrichRecord` → `500` `"Failed to enrich record."` on error.
    - `execAfterSuccessTx(true)` → `200` updated record JSON.
15. Empty/nil body: `{}` or no body passes form load unchanged and still runs `app.Save(record)`; returns 200, emits full update/model/record hooks and updates `updated` autodate field if configured (`record_crud_test.go:2591-2637`).
16. Update cannot change primary key `id`: `validation_pk_change` message `"The record primary key cannot be changed."` from text field validation (`field_text.go:176-190`, test `record_crud_test.go:2923-2947`). DB update also rejects PK change guard (`core/db.go:348-351`).
17. Update hidden field submitted by non-superuser is ignored (old value preserved, field omitted in response); superuser can update and receives it (`record_crud_test.go:3388-3499`).

### Auth update form edge cases (tests)

- Guest/owner non-manager requesting password change without `oldPassword` gets errors `oldPassword` + `verified` if verified also changed; `emailVisibility` is allowed and not considered a managing field (`record_crud_test.go:3081-3131`).
- Owner trying to change `email` to `""` and `verified` `false` gets `email` and `verified` validation errors (`record_crud_test.go:3133-3154`).
- `manageRule`-matching auth user can change email/password/verified without `oldPassword`; response never includes tokenKey/password/passwordConfirm (`record_crud_test.go:3156-3202`).
- Superuser update can change email/verified/password; password verifies after save (`record_crud_test.go:3204-3250`).
- Guest update with empty update rule + `emailVisibility:true` succeeds; response includes `email` because record's `emailVisibility` is now true; auth origins are preserved if password unchanged (`record_crud_test.go:3252-3315`).
- Password change with valid `oldPassword` succeeds and deletes existing `_authOrigins` (3 delete events) (`record_crud_test.go:3317-3386`).

---

## 8. Delete endpoint and cascade behavior

Reference: `apis/record_crud.go:531-627`, `core/record_model.go:1475-1630`, `core/db.go:87-159`, tests `record_crud_test.go:1168-1508`, `record_model_test.go:2226-2470`.

```
DELETE /api/collections/{collection}/records/{id}
```

Handler order:
1. Collection lookup → missing `404` `"Missing collection context."`.
2. `collection.IsView()` → `400` `"Unsupported collection type."`.
3. Rate limit action `"delete"` → `429`.
4. Empty `id` path value → `404` default.
5. Parse `RequestInfo` → error `400` default.
6. `!superuser && DeleteRule == nil` → `403` `"Only superusers can perform this action."`.
7. Rule fetch (`DeleteRule` non-empty) → no match/missing → `404` default (rule build error also 404 via `firstApiError`).
8. Trigger `OnRecordDeleteRequest`; default finalizer:
   - `e.App.Delete(record)`:
     - error → `firstApiError(err, e.BadRequestError("Failed to delete record. Make sure that the record is not part of a required relation reference.", err))` → usually `400` with that message and `data:{}`; if inner error is ApiError (e.g. last superuser) that ApiError is returned instead.
     - `execAfterSuccessTx(true)` → `204 No Content` (empty body).
9. Test hook counts for successful delete: `OnRecordDeleteRequest:1`, `OnModelDelete:1`, `OnModelDeleteExecute:1`, `OnModelAfterDeleteSuccess:1`, `OnRecordDelete:1`, `OnRecordDeleteExecute:1`, `OnRecordAfterDeleteSuccess:1`; cascade children add respective counts (`record_crud_test.go:1238-1268, 1315-1355`).

### 8.1 Deletion algorithm / relations

Implementation in `core/record_model.go:1475-1630`:

- On `OnRecordDelete` (`InterceptorActionDelete`): view record guard returns error `"view records cannot be deleted"`.
- On `OnRecordDeleteExecute` → `onRecordDeleteExecute`:
  1. Fetch `FindCachedCollectionReferences(record.Collection())`: map of referencing collection → `[]Field` (only `RelationField` with `CollectionId == deleted collection id`), outside the transaction.
  2. Start transaction (`RunInTransaction`):
     - `e.Next()` (actually DELETE main row + field interceptors/other hooks) first, then cascade.
  3. `cascadeRecordDelete(txApp, mainRecord, refs)`:
     - Sort referencing collections by `Collection.Name` ascending for deterministic event order.
     - Skip view collections.
     - For each referencing `RelationField` `field`:
       - Query referencing table IDs:
         - Single relation: `WHERE [[refTable.fieldName]] = mainRecord.Id`
         - Multi relation: `WHERE EXISTS (SELECT 1 FROM <JSONEach(refTable.fieldName)> {{__je__}} WHERE [[__je__.value]] = {:jevalue})` with `jevalue = mainRecord.Id`; exact JSONEach SQL:
           ```sql
           json_each(CASE WHEN iif(json_valid([[col]]), json_type([[col]])='array', FALSE)
             THEN [[col]] ELSE json_array([[col]]) END)
           ```
         - Self-reference: add `refTable.id != mainRecord.Id`.
       - Batch size `8000`: query `SELECT refTable.id FROM refTable ... LIMIT 8000`; loop until fewer than 8000; `refIds` reset each batch.
       - For each refId: fetch `refRecord` by id (if `sql.ErrNoRows`, skip stale); remove `mainRecord.Id` from its `GetStringSlice(relField.Name)` (only first matching occurrence removed, loop from end); then:
         - If `relField.CascadeDelete && len(remainingIds)==0`: `app.Delete(refRecord)` recursively (hooks/events/cascade).
         - Else if `relField.Required && len(remainingIds)==0`: return error:
           `the record cannot be deleted because it is part of a required reference in record <refId> (<refCollectionName> collection)`
           (whole transaction rolls back; API returns 400 delete failed message).
         - Else: `refRecord.Set(relField.Name, remainingIds)` and `app.SaveNoValidate(refRecord)` (updates relation list; triggers model/record update hooks with `OnModelUpdate` etc, as tests expect).
       - View target? already skipped referencing view collections; error `"only RelationField is supported at the moment, got ..."` if field isn't relation (internal invariant).
- Files: after successful model delete, global `OnModelAfterDeleteSuccess` hook (id `__pbFilesManagerDelete__`) asynchronously deletes storage prefix `record.BaseFilesPath()+"/"` = `<collectionId>/<recordId>/` with worker semaphore (max workers env `PB_FILES_DELETE_MAX_WORKERS` or 2000); test helper checks directory empty (`core/base.go:1447-1514`, tests `record_crud_test.go:1171-1178, 1340-1342`).
- Linked polymorphic records: `_externalAuths`, `_mfas`, `_otps`, `_authOrigins` use `recordRefHooks` which on `OnRecordDeleteExecute` for auth collection targets starts a transaction (nested), deletes records in proxy collection where `collectionRef = deletedRecord.Collection().Id && recordRef = deletedRecord.Id`; test superuser delete also deletes 3 `_authOrigins` (expects 4 deletions total) (`core/auth_origin_model.go:145-232`, `mfa_model.go:121-125`, `external_auth_model.go:120-125`, `otp_model.go:119-124`, tests `record_crud_superuser_test.go:134-162`).
- Deleting a record with a non-cascade required reference returns 400 and leaves everything unchanged (test `record_crud_test.go:1383-1408`).
- Deleting with non-cascade references updates referencing records (removes id from relation lists) with update events (`record_crud_test.go:1409-1433`).
- Deleting with cascade references deletes referencing records recursively (`record_crud_test.go:1434-1468`).

---

## 9. Record JSON serialization

Reference: `core/record_model.go:1228-1328`, `apis/record_helpers.go:440-518`, tests `record_model_test.go:1408-1589`, `record_crud_test.go:473-605`.

A record is serialized through `Record.MarshalJSON()` = deterministic JSON of `PublicExport()`.

### 9.1 `PublicExport()` rules

1. For each collection schema field in declaration order:
   - visible unless field `Hidden == true`; per-record custom visibility overrides (`Hide(name)` sets false, `Unhide(name)` sets true) take precedence over field `Hidden`.
   - included value is `record.Get(fieldName)` (getter-normalized value).
2. If `WithCustomData(true)` was called (e.g. by `OnRecordEnrich` hook), include custom/unknown data keys except keys prefixed `@pbInternal`; visibility `Hide`/`Unhide` applies to custom keys too.
3. If collection is auth:
   - `password` and `tokenKey` are always deleted from export (even if unhidden/custom hook).
   - `email` is deleted unless `record.ignoreEmailVisibility == true` OR `record.GetBool("emailVisibility") == true`. `emailVisibility` field itself remains exported unless schema/custom visibility hides it.
4. Add helper keys:
   - `collectionId` = `record.Collection().Id` unless custom visibility says hidden; overrides any custom data with same key.
   - `collectionName` = `record.Collection().Name` unless custom visibility says hidden; overrides custom data.
   - `expand` = expand map (`map[string]any`) only if `record.expand != nil` and not custom-hidden. Even an empty initialized expand map serializes as `"expand":{}`; if expansion never initialized it, key absent.
5. JSON map keys are serialized deterministically (sorted names) with duplicate names allowed and invalid UTF-8 mangled to replacement character.

`PublicExport()` itself ignores `emailVisibility` field visibility for non-auth base collections; email check only applicable to auth collection (`record_model.go:1287-1295`).

### 9.2 Automatic email visibility resolution (`EnrichRecords`)

Before response each record gets flags resolved (`record_helpers.go:447-518`):
- If request auth is superuser: for all records of the batch, `Unhide(all schema field names...)` and `IgnoreEmailVisibility(true)`.
- If collection is not auth: stop.
- If request `Auth != nil` and a record in the batch has same `id` as `requestInfo.Auth.Id` → `IgnoreEmailVisibility(true)` (self/owner sees own email; ids assumed unique across auth collections).
- If auth collection has non-empty `ManageRule` and request has auth: query `record ids` of the batch where manage rule matches via resolver with requestInfo; all matched ids → `IgnoreEmailVisibility(true)`.
- Expanded relation records go through the same `expandFetch` → `OnRecordEnrich` → `autoResolveRecordsFlags` with cloned requestInfo (`Context="expand"`), so superuser/owner/manager rules apply to expanded records too (`record_helpers.go:377-438`).
- Tests: list guest sees only emailVisibility=true records with email; any auth non-manager same; manager sees all emails; superuser sees all; self sees own email; emailVisibility false record email omitted from view/list (`record_crud_test.go:473-639, 943-1060`).

### 9.3 Field value JSON shapes

| Field type | JSON value | Notes |
|---|---|---|
| `text`, `email`, `url`, `editor`, `date`, `autodate` | string | DateTime UTC layout `"2006-01-02 15:04:05.000Z"`; zero DateTime → `""` (`tools/types/datetime.go:10-26,109-111`) |
| `number` | number (float64) | 0 → `0`; decimals preserved as JSON numbers |
| `bool` | boolean | |
| `select` | string if single (`MaxSelect<=1`, last value or `""`); `string[]` if multiple | zero single `""`, zero multi `[]` |
| `relation` | string if single (last id or `""`); `string[]` if multiple | zero single `""`, zero multi `[]` |
| `file` | string if single (stored filename or `""`); `string[]` if multiple | stored names are normalized with random suffix, not original filename |
| `json` | raw JSON value | `types.JSONRaw` marshals raw bytes; empty raw → `null` (`tools/types/json_raw.go:29-36`) |
| `geoPoint` | `{"lon": number, "lat": number}` | zero `{lon:0,lat:0}` |
| `password` | (auth) never exported | getter returns plain value but deleted for auth; hidden field by default |
| `expand` | object mapping relation/back-relation key -> record object or array of record objects | omitted if no expansion initialized; `{}` possible |
| `collectionId`, `collectionName` | string | always added by exporter unless hidden via custom visibility |
| custom data | only when `WithCustomData(true)` | keys starting `@pbInternal` always skipped |

Example base record:
```json
{
  "collectionId": "pbc_3142635823",
  "collectionName": "posts",
  "created": "2026-01-02 03:04:05.678Z",
  "expand": {
    "author": {
      "collectionId": "_pb_users_auth_",
      "collectionName": "users",
      "email": "alice@example.com",
      "emailVisibility": true,
      "id": "4q1xlclmfloku33",
      "username": "alice",
      "verified": true
    }
  },
  "id": "84nmscqy84lsi1t",
  "title": "Hello",
  "tags": ["news", "go"],
  "views": 42,
  "updated": "2026-01-03 04:05:06.789Z"
}
```

Example auth record as guest when `emailVisibility:false` (email omitted):
```json
{
  "collectionId": "kpv709sk2lqbqk8",
  "collectionName": "users",
  "emailVisibility": false,
  "id": "dc49k6jgejn40h3",
  "username": "alice",
  "verified": true
}
```

### 9.4 `RecordProxy`

`RecordProxy` and `BaseRecordProxy` are typed-wrapper interfaces around `*Record` (`core/record_proxy.go:1-32`). `RecordQuery` scan hooks support:
- `*Record`: single scan into existing pointer record;
- `*[]*Record`, `*[]Record`: batch scan;
- arbitrary pointer to slice of custom structs implementing `RecordProxy`: each element constructed, `SetProxyRecord(record)` called, and appended (pointer or value element depending on slice element type);
- one hook for a `RecordProxy` destination sets its proxied record (`core/record_query.go:47-165`). REST handlers always use `*core.Record` directly. Find helpers (`FindRecordById`, `FindRecordsByIds`, `FindAllRecords`, `FindFirstRecordByData`, `FindRecordsByFilter`, `FindFirstRecordByFilter`, `CountRecords`) are in `core/record_query.go:210-475`.

---

## 10. `fields` response picker syntax

Reference: `tools/picker/pick.go`, `excerpt_modifier.go`, `modifiers.go`, tests `pick_test.go`, `excerpt_modifier_test.go`; invoked from `tools/router/event.go:181-217` on all 2xx JSON responses.

### 10.1 Syntax and semantics

- Query param value is a comma-separated token list:
  - field path with dot notation: `id,title,rel.id,rel.*`
  - optional modifier after first `:` in token: `field:modifier(arg1,arg2)`; tokenizer splits on `(`,`)`,`,`,` ` with parenthesis ignored (so args with spaces separated).
  - token whitespace trimmed per token; a token can have empty path? parse map key before colon; unknown modifier -> error.
  - known modifiers registry `picker.Modifiers`: built-in only `"excerpt"`; `broken` added by tests. Unknown modifier → error `missing or invalid modifier "..."` (parse error → 400 from `e.JSON`).
- Parsing produces `map[fieldPath]Modifier`; duplicate paths last wins.
- Wildcards:
  - `"*"` at a map level adds every key not already matched by a more specific path at that level; e.g. `*,rel.id` returns all root keys but inside `rel` only `id`.
  - nested `rel.*` applies to keys within `rel` similarly.
- Picking into JSON-decoded data:
  - Root data map: keys not matching any requested path deleted.
  - Nested path: only matching subkeys kept recursively.
  - Arrays of maps (`[]map[string]any` or `[]any` whose first element is a map): each map item picked; if `[]any` is empty or first item not a map, left unchanged; non-map values left unchanged; non-map root data returned unchanged.
  - Missing requested fields simply absent (empty object / omitted nested maps). Functions applied only when leaf path matches a map key.
  - Search result special case: `picker.Pick` detects `search.Result`/`*search.Result`, picks only `decoded["items"]`, leaves page/perPage/totalItems/totalPages intact (`pick.go:62-83`, `pick_test.go:144-190`).
- `excerpt` modifier:
  - syntax `:excerpt(max)` or `:excerpt(max, withEllipsis?)`; `max` required cast to int and must be `> 0`; more than 2 args error; missing arg error `"max argument is required - expected (max, withEllipsis?)"`; too many `"too many arguments - expected (max, withEllipsis?)"`; non-numeric/negative/zero max -> `"max argument must be > 0"`; second arg cast bool default false (non-bool strings cast false) (`excerpt_modifier.go:44-66`, `excerpt_modifier_test.go:10-94`).
  - non-string values returned unchanged (no error) so modifier can be applied to missing/expand fields; string value converted to plain-text excerpt:
    - parse HTML with `x/net/html`; skip excluded element subtrees: `head, style, script, iframe, embed, applet, object, svg, img, picture, dialog, template, button, form, textarea, input, select, option`;
    - block elements (element not in inline list) add spaces before/after; inline list: `a, abbr, acronym, b, bdo, big, br, button, cite, code, em, i, label, q, small, span, strong, strike, sub, sup, time`;
    - text nodes collapse whitespace runs to single space; leading spaces avoided if previous ended space; trim result;
    - if result byte length > max, truncate by runes to `max` runes and trim space; if `withEllipsis` append `"..."` only when original plain text rune length > max (`excerpt_modifier.go:72-149`; tests expected `plainText` from HTML fixture line 96-161).
- Modifier application errors (a modifier `Modify` returns error, e.g. `broken`) wrap `ErrInvalidModifierData`; `Event.JSON` ignores that specific error and returns original data unpicked (`tools/router/event.go:198-203`, `pick_test.go:242-247`). Parse/init errors are not wrapped → 400.

Examples:
- `?fields=id,title` on list: every item `{"id":"...","title":"..."}`; pagination keys unchanged.
- `?fields=*,rel.id`: all root record keys, `rel` reduced to `{"id":...}` (if `rel` is object or array of objects).
- `?fields=title:excerpt(20,true),rel.title:excerpt(3)`.
- `?fields=title:excerpt` (missing arg) → 400 default error.

---

## 11. `expand` relation expansion

Reference: `core/record_query_expand.go`, `apis/record_helpers.go:259-438`, `core/record_proxy.go`, tests `core/record_query_expand_test.go`, `apis/record_helpers_test.go`.

### 11.1 Syntax and normalization

- Query param `expand` comma-separated list of expand paths: `rel`, `rel.nested`, `other_rel1.other_rel2`, back relation `collection_via_field` (deprecated `collection(field)` still accepted with logged warning).
- `EnrichRecords` combines `defaultExpands` (CRUD passes none) with split query values; `normalizeExpands`:
  - removes all spaces anywhere (`strings.ReplaceAll(p, " ", "")`),
  - trims leading/trailing `.` characters,
  - drops empty strings,
  - removes a path if another path is a strict extension (`p2` starts with `p1 + "."`) so only deepest unique path is kept; deduplicates preserving order via `list.ToUniqueStringSlice`.
  - Example: `["a.b.c","a.b","   test  ","  ","test"]` → `["a.b.c","test"]`; `self_rel_many.` / `self_rel_many` normalize to same one.
- Max relation depth = `maxNestedRels = 6`. `expandRecords` starts recursionLevel=1; stops when recursionLevel > 6. A path with 12 hops yields 6 expanded levels, remaining impossible at level 7 (`record_query_expand.go:55-66,149`, `record_query_expand_test.go:157-166`).
- Expand failures (unknown field, non-relation field, missing back relation/field, fetch error/access denied) are collected in `failed` map and logged as warning by `defaultEnrichRecords`; **the request still returns 200** and failed expand path is absent/not expanded. `defaultEnrichRecords` returns error if any failed, `EnrichRecords` catches and logs `"failed to apply default enriching"` (`record_helpers.go:289-293,356-371`; `record_query_expand_test.go:67-98`).
- When expansion succeeds for a valid relation path on a record (even if no related records or no accessible records), `record.expand` is initialized to a map so response gets `"expand":{}`; `expand` key appears then (`record_query_expand.go:189-194`).

### 11.2 Direct relations

For each path segment `parts[0]` (split `N` on first `.`, max 2):
- `mainCollection := records[0].Collection()` (all records expected same collection).
- Direct lookup: `mainCollection.Fields.GetByName(parts[0]).(*RelationField)`; if nil/missing or not relation → error `couldn't find relation field "<field>" in collection "<name>"` (non-relation field e.g. `title` also fails).
- Extract unique related ids across all records via `record.GetStringSlice(relField.Name)`.
- Fetch via `fetchFunc(relField, ids)` (API fetch func below).
- Recursively expand `rels` with remaining `parts[1]` (recursionLevel+1) before indexing.
- Reindex fetched rels by id; for each record collect `validRels` in order of record's relation ids; if none, leave expand map as initialized (empty currently); otherwise set `expand[fieldName] = validRels[0]` if relation field single (`!IsMultiple()`, i.e. `MaxSelect <= 1`) else `validRels` slice (`[]*Record`). `MergeExpand` recursively merges already-present expanded records with same ids (sharing common expand paths) (`record_query_expand.go:183-242`).
- Expansion has no `rel.id` filter shortcut; it always fetches the related records via `fetchFunc` for every relation path.

### 11.3 Back-relations (`collection_via_field`)

Algorithm in `record_query_expand.go:72-150,85-143`:
- Regex `^(\w+)_via_(\w+)$` (old `^(\w+)\((\w+)\)$` also parsed; warning logged). `matches[1]` = back relation collection name or id (`loadCollection`); `matches[2]` = relation field name in that back collection.
- Validate back collection exists; back field exists and is `*RelationField` and its `CollectionId == mainCollection.Id`, otherwise error `couldn't find back-relation field ...` / `couldn't find back-related collection ...`.
- Pre-query back collection IDs for each main record:
  ```sql
  SELECT id FROM <backCollectionName>
  WHERE EXISTS (SELECT 1 FROM <JSONEach(backField)> je WHERE je.value = {:id})   -- if back field multiple
  -- else: WHERE [[backField]] = {:id}
  LIMIT 1000
  ```
  (`Limit(1000)` arbitrary fixed cap). If IDs found, temporarily `record.Set(parts[0], relIds)` (synthetic custom field keyed by full segment `collection_via_field`) so expansion can proceed uniformly.
- Synthetic `RelationField{Name: parts[0], MaxSelect: 2147483647, CollectionId: backCollection.Id, Hidden: indirectRelField.Hidden}`; if back collection has a single-column unique index on the back field, set `MaxSelect = 1` (so result is object instead of array) (`record_query_expand_test.go:436-485` documents single unique vs array).
- Then fetch/expand same as direct relation, using synthetic field's name as expand key. In response key remains the full `"collection_via_field"` string; synthetic temporary field value lives as custom data but is not exported unless `WithCustomData(true)` (and CRUD response doesn't enable custom data by default).
- Hidden margin: synthetic field `Hidden` copied from back field; API `expandFetch` rejects hidden relation fields for non-superusers (`record_helpers.go:394-396`); hidden relation expand test verifies regular user gets empty expand, superuser succeeds (`record_helpers_test.go:266-398`).

### 11.4 API `expandFetch` access checks

`expandFetch(app, originalRequestInfo)` clones RequestInfo, sets `Context = "expand"` (`record_helpers.go:377-438`):
- Resolve related collection by `relField.CollectionId` via cached collection lookup.
- For each batch of relIds: `FindRecordsByIds(relCollection, relIds, filterFunc)`:
  - If superuser auth: no filter (can expand anything including hidden fields/nil viewRule).
  - Else:
    - if `relField.Hidden` → error `only superusers can expand hidden field "<name>"`;
    - if `relCollection.ViewRule == nil` → error `only superusers can view collection "<name>" records`;
    - if `*relCollection.ViewRule != ""` → build rule expr with resolver using cloned requestInfo (`Context: "expand"`) and apply `UpdateQuery(q)` to join rule; no match = related records omitted.
    - if ViewRule empty `""` public: no filter.
- Then trigger `OnRecordEnrich` for fetched records (with cloned requestInfo Context expand); finalizer calls `autoResolveRecordsFlags` (hide/unhide/email visibility) and logs warning if fails; returns enriched records.
- Because `@request.context = 'expand'` is observable in target collection ViewRule, rules can allow/deny expansion differently from normal view (tests `record_helpers_test.go:65-73, 203-217`).
- `OnRecordEnrich` hooks are triggered for expanded records too (test expand list 3 base + 5 expanded = `OnRecordEnrich: 8`, `record_crud_test.go:175-213`).
- Relation fetching deduplicates ids across all records; test verifies one query with `WHERE users.id IN (...)` unique list (`record_query_expand_test.go:488-523`).

---

## 12. Filter, sort, and search query language

Reference: `tools/search/filter.go`, `sort.go`, `provider.go`, `identifier_macros.go`, `token_functions.go`, `core/record_field_resolver.go`, `core/record_field_resolver_runner.go`; fexpr v0.7.0 grammar docs/tests; tests `tools/search/filter_test.go`, `sort_test.go`, `core/record_field_resolver_test.go`.

### 12.1 Grammar (fexpr)

Reference: `fexpr@v0.7.0/README.md`, `scanner.go`, `parser.go`.

- Expression sequence: `operand operator operand`, joined by `&&` (AND) or `||` (OR), parentheses `(...)` for grouping; whitespace ignored; comments start `//` to end of line and ignored. Default join between groups is AND. The AST preserves explicit parenthesized groups; generated SQL joins flat groups with ` AND `/` OR ` inside a single wrapper and does not insert extra parentheses around mixed `&&`/`||` sequences, so SQLite operator precedence applies to unparenthesized mixes — clients should always parenthesize mixed joins. `fexpr.Parse` returns error on empty filter (whitespace/comments only) and incomplete expressions.
- Operands: identifier, quoted text, number, or function token.
  - Identifiers start with letter, `_`, `@`, or `#`; subsequent chars letters/digits/`_`/`.`/`:` (must not end with `.` or `:` etc; scanner errors invalid identifier). Examples: `id`, `a.b.c`, `@request.context`, `author.name:length`, `field:length`.
  - Quoted text wrapped in `'` or `"`; inside quotes `\n`, `\t`, `\r`, `\\`, `\'`, `\"` unescaped; unknown escape keeps backslash + char; matching quote ends.
  - Numbers: integer/decimal with optional leading `-`; exactly one optional decimal dot; complex numbers/scientific notation unsupported; invalid forms (`.` alone, `-` alone, trailing dot) error.
  - Functions: identifier + `(` args `)`; args identifiers/text/numbers/nested functions, comma-separated, single trailing comma allowed; nesting depth max 3 (`maxFuncDepth=3`); function names must be valid identifiers.
- Operators (all tokens):
  - equality/inequality: `=`, `!=`
  - comparison: `<`, `<=`, `>`, `>=`
  - like/contains: `~` (LIKE), `!~` (NOT LIKE)
  - any-variant: `?=`, `?!=`, `?<`, `?<=`, `?>`, `?>=`, `?~`, `?!~`
  - joins: `&&`, `||`
- Function tokens resolved by `search.TokenFunctions` map:
  - `geoDistance(lonA, latA, lonB, latB)` — exactly 4 args each identifier or number; generates SQL:
    ```sql
    (6371 * acos(min(1, max(-1, cos(radians(latA)) * cos(radians(latB)) * cos(radians(lonB) - radians(lonA)) + sin(radians(latA)) * sin(radians(latB))))))
    ```
    Sets `NullFallbackDisabled`; does not add multi-match "all" constraint (`token_functions.go:28-62`, tests `token_functions_test.go`).
  - `strftime(format, [timeValue, modifier1, modifier2, ...])` — 1..10 args; arg0 must be text; arg1 optional text/identifier/number; remaining must be text; generates `strftime(<args>)`; `NullFallbackEnforced` (so NULL result compares as empty string); if timeValue carried a `MultiMatchSubQuery`, rewrites it with strftime wrapper and params; errors for unknown functions/arg counts/types (`token_functions.go:64-185`).
  - Unknown function → error `unknown function "<name>"`.
- Macros (`identifierMacros`, `identifier_macros.go:15-135`): identifiers resolved as literal parameter values when no collection field resolver matches (actually checked before resolver in `resolveToken` line 278-290! Macro lookup occurs before field resolver):
  - `@now`, `@yesterday`, `@tomorrow`: UTC date string `types.DateTime` format (now / -1 day / +1 day)
  - `@second`, `@minute`, `@hour`, `@day`, `@month` (1–12 int), `@weekday` (0–6 int), `@year` (int)
  - `@todayStart` (UTC 00:00:00.000), `@todayEnd` (23:59:59.999999999), `@monthStart`, `@monthEnd`, `@yearStart`, `@yearEnd` (same DateTime string format)

### 12.2 SQL generation semantics

Reference: `tools/search/filter.go:167-262, 340-568`, tests `filter_test.go`.

- Every quoted text becomes placeholder `{:t<random>}` with Go string; every number becomes placeholder with float64 (`cast.ToFloat64`). Identifiers resolved by resolver to SQL identifier or placeholder; missing identifiers named `null`/`true`/`false` (case-insensitive fallback) become SQL `NULL` / `1` / `0` (fallback applies only when resolver error/empty).
- Binary comparisons:
  - `=`/`!=` use `resolveEqualExpr(equal=true/false)` to normalize NULL vs empty strings:
    - if either operand has `NullFallbackDisabled` (JSON fields/paths, `geoDistance`, etc.) → SQL `left IS right` for `=`, `left IS NOT right` for `!=` (SQLite `IS`/`IS NOT` semantics).
    - else determine `isLeftEmpty`/`isRightEmpty`: operand identifier is empty (`""`, `null`, `''`, `""`, ` `` `), or `NullFallbackAuto` with one param that is nil or `""`.
    - both empty → `'' = ''` / `'' IS NOT ''`.
    - known non-empty operand (null fallback not Enforced; identifier `1/0/false/true` (case-insensitive); or has params and none empty and identifier not empty) → direct `left = right` / `left IS NOT right`, replacing empty side with `''`.
    - left empty → `('' = right OR right IS NULL)` / `('' IS NOT right AND right IS NOT NULL)`.
    - right empty → `(left = '' OR left IS NULL)` / `(left IS NOT '' AND left IS NOT NULL)`.
    - else → `COALESCE(left, '') = COALESCE(right, '')` / `... IS NOT ...`.
  - `<`, `<=`, `>`, `>=`: direct SQL operator between operands (`left < right`, etc.) with merged params; no null/empty normalization.
  - `~`/`!~`:
    - If right operand has params (literal/static/body value): `left LIKE right ESCAPE '\'` (or `NOT LIKE`), and each right param value is transformed by `wrapLikeParams`: if string does NOT contain an unescaped `%`, escape unescaped `\`, `%`, `_` and wrap `%` + value + `%`; if it contains unescaped `%`, leave the value as-is (preserving explicit wildcard/escaping behavior); see test table `filter_test.go:314-380`.
    - If right operand has no params (column identifier): `left LIKE ('%' || right || '%') ESCAPE '\'` (or NOT LIKE).
  - Any operators (`?` prefixed) use same SQL operator semantics (`?=`→`=`, `?!=`→`!=`, `?~`→`LIKE`, `?!~`→`NOT LIKE`, `?<`→`<`, etc.) but skip the multi-match "all" subquery wrapper (`isAnyMatchOp`).
- Multi-match semantics (standard non-`?` operators):
  - Resolver marks `MultiMatchSubQuery` and `withMultiMatch=true` when traversing a multi-valued relation field (`MaxSelect > 1`), `:each` on a multiple `MultiValuer`, back-relation where relation field multiple or non-unique, or `:length`/JSON? withMultiMatch propagated. When expression operand has `MultiMatchSubQuery`, `buildResolversExpr` wraps expression with:
    - one side multi-match: `(expr) AND NOT EXISTS (SELECT 1 FROM (<subquery>) sm WHERE NOT (sm.multiMatchValue op other))`
    - both sides multi-match: `(expr) AND NOT EXISTS (SELECT 1 FROM (<leftSub>) ml LEFT JOIN (<rightSub>) mr WHERE NOT (ml.multiMatchValue op mr.multiMatchValue))`
  - Effect: standard operators on multi-valued paths require **all** joined/multi values to satisfy condition; `?` operators only require **at least one** matching row/value and rely on `DISTINCT` deduplication. Test examples: `rel_many_no_cascade_required.files:length ?= 2` (any) vs `= 2` (all) in `record_crud_test.go:385-445`; filter resolver SQL snapshots show exact generated SQL (`record_field_resolver_test.go:247-300, 549-580`).
  - `MultiMatchSubquery.Build` generates:
    ```sql
    SELECT <ValueIdentifier> as [[multiMatchValue]]
    FROM <FromTableName> <FromTableAlias> <joins>
    WHERE <FromTableAlias.id> = <TargetTableAlias.id>
    ```
    (`tools/search/multi_match_subquery.go:22-68`).
- `left.AfterBuild`/`right.AfterBuild` wrap final expression (used for auth emailVisibility extra condition and `:changed` replacement).
- Filter caching: parsed AST cached by raw string + maxExpressions up to 500 entries; no semantic effect.

### 12.3 `RecordFieldResolver` field paths

Reference: `core/record_field_resolver.go`, `core/record_field_resolver_runner.go:43-860`, tests `record_field_resolver_test.go`.

Allowed field patterns (`NewRecordFieldResolver`):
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
(`record_field_resolver.go:84-107`). If `allowedFields` non-empty and field doesn't match regex → error `failed to resolve field "<field>"`. `SetAllowedFields` clones.

Resolution behavior:
1. **`@collection.<collectionNameOrId>[:alias].<field path...>`**:
   - Requires at least collection + field (`len>=3`); collection loaded by name/id; invalid → error.
   - Table alias:
     - no alias: `__collection-<collectionName>` (columnified) + `joinAliasSuffix`
     - alias: `__collection_alias-<alias>` + suffix
   - Registers (left) join to collection table (`On` nil = cross join) at top query; also joins in multi-match subquery with alias `__mm-<alias>`; `withMultiMatch=true`.
   - Remaining fields resolved in that collection with alias; can traverse relations/json/back relations recursively.
   - Hidden/access: if `allowHiddenFields=false`, `registerJoin` for collection with `ListRule == nil` errors (`"<coll>" fields can be accessed only when allowHiddenFields is enabled or by superusers`); for non-empty ListRule, registers a rule join that adds the target collection's list rule constraint into the main query; see `updateQueryWithCollectionListRule` SQL: builds `id='' || (<listRule>)` with cloned resolver (`allowHiddenFields=true`, suffix random), ANDs expression at top level, adds joins, dedup. If ListRule `""` public no rule join. Tests `record_field_resolver_test.go:366-378, 436-448, 338-363`.
2. **`@request.*`**:
   - If `requestInfo == nil` → `NULL`.
   - `@request.auth.<...>`:
     - If no auth or auth collection nil → `NULL`.
     - Plain static fields (no join, resolved from cloned exported auth record): `@request.auth.id`, `.collectionId`, `.collectionName`, `.email`, `.emailVisibility`, `.verified`. Static clone is `authRecord.Clone().Unhide(all field names...).IgnoreEmailVisibility(true).PublicExport()`; therefore email always visible and hidden fields available in rules; password/tokenKey still deleted by PublicExport.
     - Any other `@request.auth.*` (e.g. `.username`, `.rel.title`, `.demo1_via_rel_many.id`): joins auth record's collection table with alias `__auth-<collectionName>` (plus suffix) `ON id = authRecord.Id`, multi-match join alias `__mm-__auth-...`; missing fields/relations yield `NULL` (because nullifyMissingField true for @request.*; tests line 791-799); hidden relation tracking and emailVisibility special condition apply as normal field resolution.
   - `@request.body.<...>`:
     - If path has body field + extra path segments (`totalProps > 2`):
       - resolve last modifier via `splitModifier`; lookup first body field name in baseCollection fields.
       - If field not in collection (unknown key): fall back to static extraction `resolveStaticRequestField` (raw requestInfo.Body value).
       - If field is relation and path deeper than field itself (`totalProps > 3`): `processRequestBodyRelationField` joins related collection rows for body relation ids:
         - gets `list.ToUniqueStringSlice(requestInfo.Body[relField.Name])`; empty → `NULL`.
         - alias `__data-<relatedCollectionName>-<relFieldName>` + suffix; join on `related.id IN (:p0,:p1,...)`; adds join to multi-match subquery `__mm-__data-...`; if relation multiple sets `withMultiMatch=true`; remaining nested fields processed in related collection.
       - If exactly body field (`totalProps == 3`): supports modifiers:
         - `:each`: field must implement `MultiValuer` else error `field "<name>" doesn't support multivalue operations`; `bodyItems := toSlice(body[value])` (nil→empty slice, scalar→1-item, slice/array→items); JSON deterministic marshals items into param `dataEach...`; registers join `json_each(:dataEach...)` alias `__dataEach_je-<column>`; result `[[alias.value]]`; if multi sets `withMultiMatch`, adds second `json_each` join to multi-match subquery; if body value is `*filesystem.File`, JSON fields name/originalName/size exposed in each item. (`runner.go:329-370`; tests line 513-529)
         - `:length`: multivalue only; returns string literal `strconv.Itoa(len(toSlice(bodyValue)))` as identifier (no placeholder params); tests line 582-599.
         - `:lower`: `LOWER({:infoLower<field><random>})` with raw value `cast.ToString(requestInfo.Body[field.Name])`; tests line 474-486.
         - `:changed`: builds alias expression `@request.body.<name>:isset = true && @request.body.<name> != <name>` (where `<name>` resolves DB column), uses placeholder and `replaceWithExpression` to substitute at build time; `NullFallbackDisabled`; collection field must exist else error (tests line 616-630).
         - `:isset` on body field falls to static? Actually static extraction handles `@request.body.x:isset` when totalProps? For `@request.body.x:isset` totalProps=3; runner splits modifier and since bodyField exists, switch has no `isset` case → falls through to `resolveStaticRequestField` (with path `["body","x:isset"]`); `resolveStaticRequestField` handles `:isset` on static map key: key exists (even nil/empty) → identifier `TRUE`, missing → `FALSE`; if field exists in body map and nil still TRUE because extraction succeeds (tests `record_field_resolver_test.go:488-500`).
       - If body field is not relation and path has further dots: static extraction fallback (e.g `@request.body.c.sub`).
     - Otherwise general `@request.*` static fields: resolved from staticRequestInfo map:
       - `@request.context`, `@request.method`, `@request.query.<key[.nested]>`, `@request.headers.<snake_key[.nested]>`, `@request.body.<key[.nested]>`.
       - Nested extraction supports maps of map/string/bool/number types, `mapExtractor` (`AsMap`), `types.JSONRaw` (unmarshal then nested), slices/arrays with non-negative integer index keys; missing/wrong path returns error logged debug and treated as `NULL` (`{"Identifier":"NULL"}`); `@request.body.<numberField>` if collection has a number field of that name and value is numeric string parses to float64; other non-plain values cast to string else JSON deterministic; unsupported modifiers error `invalid modifier sequence <prop>:<mod>` except `:lower` and `:isset`:
         - `:isset` → `TRUE` if extraction succeeded (key exists, value may be nil/empty), else `FALSE`.
         - `:lower` → `LOWER({:placeholder})` with value param; else `{:placeholder}` with value param; if nil → identifier `NULL` directly (no param).
       - Tests `record_field_resolver_test.go:843-976` list exact placeholders/values: `@request.context` -> `"ctx"`, `@request.method` -> `"get"`, query/headers first values, body map values, JSONRaw nested, missing → `NULL`; `@request.body.number` numeric string -> float64 when base collection has number field named `number`, unknown string stays string; `@request.auth` plain values.
3. **Regular fields** (and paths after relation join):
   - Set `nullifyMissingField = strings.HasPrefix(fieldName, "@request")`; otherwise missing fields/relations/back relations errors.
   - Dots split into path segments. For every non-last segment:
     - load current collection (base or joined); unknown field:
       - if matches back-relation regex `^(\w+)_via_(\w+)$`: load back collection; find relation field named second part; must be relation field and `CollectionId == currentCollection.Id`; check hidden if !allowHiddenFields (error `"non-filterable back relation field"`); join:
         - single back field: `LEFT JOIN <backCollection> <newAlias> ON [[<newAlias>.<backField>]] = [[<currentAlias>.id]]`
         - multiple back field: `LEFT JOIN <backCollection> <newAlias> ON [[currentAlias.id]] IN (SELECT [[<jeAlias>.value]] FROM <JSONEach(newAlias.backField)> {{<jeAlias>}})`
         - new alias = `currentAlias + "-" + columnify(prop) + suffix`; updates active collection/alias;
         - multi-match: for multiple back field `withMultiMatch=true`; for single back field if no single-column unique index on back field → `withMultiMatch=true` (else stays false); appends corresponding join to multi-match subquery.
       - else if `nullifyMissingField` return `NULL`; else error `failed to resolve field "<prop>"`.
     - Field exists and is hidden and !allowHiddenFields → error `non-filterable field "<prop>"`.
     - If field type `json` or `geoPoint`, entire remaining path is treated as a JSON path: builds JSON path with numeric segments as `[n]`, other segments dot-separated, identifier `dbutils.JSONExtract(alias.column, path)`; returns immediately (ignores max nested relation limit for JSON path; test `json_object.a.b.c.e...` allowed). `NullFallbackDisabled`. If `withMultiMatch`, sets multi-match value identifier to JSONExtract on multi alias and attaches subquery. (GeoPoint exposes `.lat`, `.lon`, arbitrary props via JSON path; test line 653-658.)
     - If i >= maxNestedRels (6) → error `max nested relations reached for field "<prop>"` (limit checked after json shortcut; counts relation hops where i is index of non-last segment; test 6 hops allowed, 7th fails).
     - Field must be `RelationField`; otherwise error `field "<prop>" is not a valid relation`.
     - Relation join:
       - single relation: `LEFT JOIN <relCollection> <newAlias> ON [[<newAlias>.id]] = [[<currentAlias>.<relField>]]`
       - multiple relation: `LEFT JOIN <JSONEach(currentAlias.relField)> <jeAlias>` then `LEFT JOIN <relCollection> <newAlias> ON [[<newAlias>.id]] = [[<jeAlias>.value]]`
       - alias = `currentAlias + "-" + columnify(relField) + suffix`; for multiple sets `withMultiMatch=true`; corresponding joins added to multi-match subquery (`__mm` prefix chain).
     - Optimization: single relation + next segment `id` (penultimate? condition `i == totalProps-2 && activeProps[i+1]=="id"`) returns finalize on relation field itself without join (so `user.id` and `user` same column identifier, test lines 162-168).
   - Last segment: split `name:modifier` using `splitModifier` (allowed modifiers `isset`, `each`, `length`, `lower`, `changed`; unknown → error `unknown modifier in "<combined>"`):
     - field lookup in current collection; missing:
       - if `nullifyMissingField` return `NULL`; else error `unknown field "<name>"`.
     - hidden field & !allowHiddenFields → error `non-filterable field "<name>"`.
     - MultiValuer (select/relation/file fields; `IsMultiple()` based MaxSelect>1):
       - `:length` → `dbutils.JSONArrayLength(alias.column)`; exact SQL:
         ```sql
         json_array_length(CASE WHEN iif(json_valid([[col]]), json_type([[col]])='array', FALSE)
           THEN [[col]]
           ELSE (CASE WHEN [[col]] = '' OR [[col]] IS NULL THEN json_array() ELSE json_array([[col]]) END)
         END)
         ```
         if withMultiMatch set multi value to JSONArrayLength on multi alias + attach subquery; result NullFallback auto. Works for single-valued too (returns 1 for nonempty string, 0 for empty/null; test line 583-599).
       - `:each` → registers join `dbutils.JSONEach(alias.column)` (exact SQL:
         ```sql
         json_each(CASE WHEN iif(json_valid([[col]]), json_type([[col]])='array', FALSE)
           THEN [[col]] ELSE json_array([[col]]) END)
         ```
         ) alias `__je-<activeAlias>-<column>[-suffix]`; result `[[alias.value]]`; if field IsMultiple sets withMultiMatch=true; if withMultiMatch adds corresponding json_each join to multi-match subquery and attaches subquery (tests line 530-547).
     - default:
       - identifier `[[alias.column]]`; if withMultiMatch sets multi value identifier `[[multiAlias.column]]` + attaches subquery.
       - Auth email special: if field is `email`, collection IsAuth, and !allowHiddenFields: `AfterBuild` wraps expression `(expr AND [[alias.emailVisibility]] = TRUE)` so non-superuser filters on auth email only match records whose emailVisibility is TRUE (tests lines 394-434). If allowHiddenFields (rules/superuser) no extra condition.
       - JSON field special: type `json` sets `NullFallbackDisabled` and identifier `dbutils.JSONExtract(alias.column, "")` (and multi value identifier JSONExtract on multi alias); ensures top-level JSON primitive comparisons work.
       - `:lower` modifier wraps identifier in `LOWER(...)` (and multi value identifier too); works on any field type incl JSON/geo (test line 450-472).
       - Note: `:changed` on regular collection field? Split allows, but finalize default does not special-case `changed`; only `@request.body.<field>:changed` handled in runner's body branch (`runner.go:71-101, 787-860`). Treat regular `field:changed` behavior as UNVERIFIED/likely ignored modifier (allowed by split but no transformation).
- Join registration & list-rule injection:
  - `registerJoin(tableName, alias, on)`: if `!allowHiddenFields`, look up collection by `tableName` (via `loadCollection`; non-collection table expressions like `json_each(...)` return nil/error ignored) — if collection has `ListRule == nil` error `"<name>" fields can be accessed only when allowHiddenFields is enabled or by superusers`; else register `ruleJoin{collection, alias}`; replaces existing join with same alias or appends.
  - `UpdateQuery`:
    - if any joins: `Distinct(true)` (deduplicate rows after relation joins) then `LeftJoin(tableName alias, On)` for each join in registration order. Note `Distinct` also impacts count query? Provider count resets `Distinct(false)` before COUNT, so count uses `COUNT(DISTINCT [[table.countCol]])`.
    - for each list-rule join: if `allowHiddenFields || nil/empty ListRule` skip; else build `"id='' || (\n"+*ListRule+"\n)"` filter with cloned resolver, `query.AndWhere(expr)`; add its joins after dedup.
  - Join alias delimiter is `-` (invalid identifier char), suffix used for flattening list rule joins and default suffix empty (`runner.go:22-25`, tests SQL snapshots).
- `@request` / `@collection` superuser-only client query restriction is separate in list handler (`checkForSuperuserOnlyRuleFields`), not in resolver.
- Filter resolver client nonexistent/unknown field in list → 400 default; invalid JSON path segments? JSON paths accept arbitrary property names/indices and return SQL JSON_EXTRACT; `json_object.a.b.c` tested; `json_array.0` uses `$[0]`; unknown fields inside relation error.

### 12.4 Sort expression details

`ParseSortFromString` splits on `,`, trims each, `-` prefix → DESC (strips one `-`), else ASC (strips one leading `+`) (`sort.go:47-67`). Empty segments yield empty name → resolver error `invalid sort field ""` → 400. Special keys:
- `@random`: SQL `RANDOM()`, direction ignored; `@random` may be prefixed `-@random`/`+@random`.
- `@rowid`: SQL `[[_rowid_]] <dir>`, provider prepends `<firstFromAlias>.` when expression has no `.` (`sort.go:26-45`, `provider.go:252-275`; tests `sort_test.go`).
Normal field: `fieldResolver.Resolve(name)`; invalid if error, `len(result.Params)>0`, identifier empty, or identifier case-insensitive `null` → error `invalid sort field "<name>"`. `resolver.UpdateQuery(query)` may add joins/DISTINCT before query execution. Max 8 sort expressions (across defaults + param); each field name length max 255 bytes; limit errors return 400 default.

---

## 13. `@request` context and rule/requestInfo fields

Reference: `core/event_request.go`, `core/record_field_resolver.go`, `core/record_field_resolver_runner.go`; tests `record_field_resolver_test.go:380-500, 843-976`.

| Expression path | Value source | Missing handling | Modifiers |
|---|---|---|---|
| `@request.context` | `requestInfo.Context` (`"default"`, `"expand"`, `"batch"`, `"oauth2"`, `"otp"`, `"password"`, `"realtime"`, `"protectedFile"`) | — | `:isset` always TRUE; `:lower` works |
| `@request.method` | HTTP method string (`GET`, `POST`, ...) | — | `:isset`, `:lower` |
| `@request.query.<key>[.<nested>.<idx>]` | `requestInfo.Query` first value per key (string) | extraction failure → `NULL` for value, FALSE for `:isset` | `:isset`, `:lower` |
| `@request.headers.<snake_key>[.<nested>]` | `requestInfo.Headers` first value per key, names `inflector.Snakecase(header)` lowercased (e.g. `X-Token` → `x_token`) | same | `:isset`, `:lower` |
| `@request.body.<key>` | `requestInfo.Body[key]` (for create/update resolved data map including modifier-resolved fields and unknown submitted keys; for other endpoints parsed body map; OAuth2 injected password included) | same; if base collection has number field named `<key>` and value numeric string → float | `:lower`, `:isset`; special field-specific `:each`, `:length`, `:changed` as §12.3 |
| `@request.body.<relationField>.<field...>` | joins related collection rows for ids in body relation value | empty body ids → `NULL`; missing nested field → `NULL` | relation traversal, `:each`/`:length` etc on final |
| `@request.auth.<plain>` | static clone of auth record: `id`, `collectionId`, `collectionName`, `email`, `emailVisibility`, `verified`; clone has all hidden unhidden and `IgnoreEmailVisibility(true)` | if `requestInfo == nil`, `Auth == nil`, or auth collection nil → `NULL`; `@request.auth.missing` → `NULL`; bare `@request.auth` is rejected by allowed-fields regex | `:isset`, `:lower` handled by static resolver (`@request.auth.email` always returns stored email regardless of emailVisibility) |
| `@request.auth.<otherField/relation>` | JOIN `<authCollection>` alias `__auth-<collection>` ON id = auth.id; further relation/json/back-relation paths as normal | missing nested field/relation → `NULL` | normal field modifiers `:lower`/`:length`/`:each` etc; hidden checks apply unless allowHiddenFields |
| `@collection.<coll[:alias]>.<field...>` | cross-join collection table alias `__collection-<name>` or `__collection_alias-<alias>` | missing collection/field error (rules resolvers allow hidden); under non-super `checkForSuperuserOnlyRuleFields` rejects in client filter/sort | normal field/relation/json/back-relation |

Key semantics:
- `@request` contexts are available in stored API rules (list/view/create/update/delete/manage rules) and request hooks via `RequestInfo`. All rule resolvers use the request's `RequestInfo`; `requestInfo.Body` for create/update is the resolved data map. `@request.body` rules are tested for multipart `@jsonPayload` and modifier resolution (`record_crud_test.go:1793-1851, 2052-2093, 2834-2893, 2975-3018`).
- `@request.body.testPayload` etc only sees submitted map; unknown keys retained in resolved data; hidden fields removed for non-superuser before rule check.
- `@request.context = 'expand'` inside a related collection's `ViewRule` distinguishes expansion fetch (`record_helpers.go:377-382`, test `record_helpers_test.go:65-73`).
- Static `@request.*` value extraction:
  - supports nested maps and arrays (numeric index segments; out-of-range/invalid index => missing),
  - `types.JSONRaw` unmarshaled then traversed,
  - other map types with `AsMap()` (e.g. `filesystem.File`, GeoPoint) traversed,
  - extraction failure is not returned as error (debug logged) and resolves value to `NULL`; `:isset` checks extraction success (exists even nil),
  - non-plain values (e.g. map/slice) cast to string via `cast.ToStringE` else deterministic JSON string; placeholder parameter is that value (`runner.go:306-391`, tests `record_field_resolver_test.go:843-976`).
- Rule field names are limited by resolver's allowedFields regex; invalid path syntax → filter build error (list: 400; create: 400 `"Failed to create record."`; view/update/delete: 404 due handler mapping).
- `@request.auth` object in `RequestInfo` itself is a `*Record`; `@request.auth` is not a valid standalone filter identifier (only fields below).

---

## 14. Hooks / events fired

Reference: `core/events.go:508-536`, `core/base.go:1025-1074, 1273-1291`, `core/record_model.go:56-461`, `core/db.go:87-396`, `apis/record_crud.go`, tests `ExpectedEvents` throughout `record_crud_test.go`.

| Request | Request hook (event type) | Internal model/record chain | Enrich hook |
|---|---|---|---|
| List | `OnRecordsListRequest` (`RecordsListRequestEvent{RequestEvent, Collection, Records, Result}`) 1× | query only; no model hooks | `OnRecordEnrich` once per returned record + once per expanded record |
| View | `OnRecordViewRequest` (`RecordRequestEvent{RequestEvent, Collection, Record}`) 1× | read only | `OnRecordEnrich` 1 + expanded |
| Create | `OnRecordCreateRequest` 1× | on success: `OnModelCreate` → `OnRecordCreate` → `OnModelValidate` → `OnRecordValidate` → `OnModelCreateExecute` → `OnRecordCreateExecute` → `OnModelAfterCreateSuccess` → `OnRecordAfterCreateSuccess`; errors trigger `OnModelAfterCreateError`/`OnRecordAfterCreateError` (after the stage reached) | `OnRecordEnrich` 1 + expanded |
| Update | `OnRecordUpdateRequest` 1× | on success: `OnModelUpdate` → `OnRecordUpdate` → `OnModelValidate` → `OnRecordValidate` → `OnModelUpdateExecute` → `OnRecordUpdateExecute` → `OnModelAfterUpdateSuccess` → `OnRecordAfterUpdateSuccess`; errors trigger `OnModelAfterUpdateError`/`OnRecordAfterUpdateError` | `OnRecordEnrich` 1 + expanded |
| Delete | `OnRecordDeleteRequest` 1× | on success: `OnModelDelete` → `OnRecordDelete` → `OnModelDeleteExecute` → `OnRecordDeleteExecute` → `OnModelAfterDeleteSuccess` → `OnRecordAfterDeleteSuccess`; errors trigger corresponding AfterDeleteError hooks | none |

Details:
- Hooks (getter functions) are tagged by collection name and id via `Record.HookTags()` (`record_model.go:586-588`); e.g. `app.OnRecordCreateRequest("posts")`.
- Ordering: `OnModel*` hooks run around `OnRecord*` proxies; system hook `registerRecordHooks` priority -99/99 ensures field interceptors run at specific phases (`record_model.go:56-461`). Field interceptor actions: `validate`, `create`, `createExecute`, `afterCreate`, `afterCreateFailure`, `update`, `updateExecute`, `afterUpdate`, `afterUpdateError`, `delete`, `deleteExecute`, `afterDelete`, `afterDeleteError`.
- Request hook default finalizer for list/view/create/update uses `execAfterSuccessTx(true, app, fn)`: if `e.App` is inside a transaction (`app.TxInfo() != nil`), response writer callback is deferred to `txInfo.OnComplete` and only executed when tx succeeds; if hook returns error after `e.Next()`, transaction rolls back and error response is sent (tests `TX_ERROR` `record_crud_test.go:447-471, 917-941, 1879-1904, 2896-2921, 1289-1313`). If hook doesn't call `e.Next()`, response may be custom/none and finalizer may be invoked after hook chain by fallback `optFinalizer` only for batch (`record_crud.go:381-386` etc).
- `OnRecordEnrich` receives `RecordEnrichEvent{App, Record, RequestInfo}`; hooks can mutate record and enable custom data (`WithCustomData(true)`/`Set`); tests `record_helpers_test.go:19-264` show hook adding custom field and recursion behavior.
- `OnRecordEnrich` ordering in batch enriches: `triggerRecordEnrichHooks` iterates records sequentially via event with nested trigger semantics; each record's hook chain can call `e.Next()` to proceed.
- Request hook sees `record` loaded (view/update/delete/create) and can replace `e.Record`/`e.App` before `form.SetRecord(e.Record)`; for create/update `requestInfo.Body` already resolved; for list `e.Result` can be modified/response custom.
- Model/record create/update event types from `ModelEventTypeCreate/Update/Validate/Delete`; `OnModelAfterCreateSuccess` etc fire after transaction completion if app is transactional.
- Activity logging and response write behavior: `execAfterSuccessTx` returns nil after registering callback if tx, so handler returns nil and mux doesn't call ErrorHandler; callbacks later write 200/204; if tx rolls back callback not called.

---

## 15. Edge cases and exact test expectations checklist

Reference: `apis/record_crud_test.go`, `record_helpers_test.go`, `record_crud_*_test.go`.

| Case | Status | Message/data | Notes |
|---|---|---|---|
| Missing collection GET list/view/delete | 404 | `"Missing collection context."`, data `{}` | `record_crud.go:37-40,145-148,533-536` |
| Missing collection POST/PATCH | 404 | `"Missing or invalid collection context."`, data `{}` | body-limit middleware runs first |
| Missing record view/update/delete | 404 | default `"The requested resource wasn't found."`, data `{}` | update/delete with nil rule & non-super returns 403 before lookup |
| View collection create/update/delete | 400 | `"Unsupported collection type."`, data `{}` | before rate/rule/body checks |
| Non-super accessing `nil` rule (any CRUD) | 403 | `"Only superusers can perform this action."` | list/view/create/update/delete; superuser bypass |
| Non-super rule mismatch | 404 for view/update/delete; 200 empty for list; 400 `"Failed to create record."` for create | data `{}` | create mismatch 400; update rule fail 404; delete rule fail 404 |
| Guest list with `@collection.` or `@request.` filter/sort | 403 | `"Only superusers can filter by @collection."` / `@request.` | substring check on decoded first filter/sort value; also encoded `%40` caught |
| Guest filter hidden field | 400 | default, data `{}` | superuser allowed |
| Invalid filter syntax/unknown field/sort field | 400 | default, data `{}` | provider errors wrapped by firstApiError default |
| Invalid JSON body create/update | 400 | default `"Something went wrong while processing your request."` data `{}` | RequestInfo parse before rule lookup/hook events; no events |
| Empty/nil body create non-auth with required title | 400 | `data.title.code=validation_required` message `"Cannot be blank."`; message `"Failed to create record."` | events create/model/validate/after error |
| Empty JSON `{}` create auth | 400 | data.password & passwordConfirm `validation_required`; message `"Failed to create record."`; only `OnRecordCreateRequest` event | auth form validation first |
| Validation error create/update | 400 | `data` field map codes; message `"Failed to create record."` / `"Failed to update record."` | unique index errors normalized `validation_not_unique` on matching field; events include Execute + AfterError |
| Create/update view collection hidden field by non-super | 200; field ignored/omitted; original retained on update | superuser can set and response includes hidden field | `record_crud_test.go:2294-2406, 3388-3499` |
| Create with invalid custom ID <15 or >15 chars | 400 | `id` code `validation_min_text_constraint` / `validation_max_text_constraint` | default id field min/max 15 |
| Create with 15-char custom ID | 200 | id echoed | allowed; duplicate only in same table; auth collections cross-check duplicate auth id → `validation_invalid_auth_id` |
| Update ID change | 400 | `id` code `validation_pk_change` | before DB update |
| `@jsonPayload` multipart + `@request.body.testPayload` rule | 400 if rule false (create rule mismatch 400, update rule mismatch 404); 200 if satisfied | unknown payload keys available to `@request.body` | file upload + JSON payload together supported |
| Multipart normal file + `@jsonPayload` existing filename update | 200 | response files includes existing name + newly uploaded normalized tmpfile name | file merge semantics |
| `@request.body.total+` / `total-` modifiers in create/update rule | 200 if resolved value satisfies; create failure 400, update failure 404 | body holds resolved canonical total | test demo5 |
| Auth create with `password != passwordConfirm` or invalid email | 400 | form error `passwordConfirm` `validation_values_mismatch`; record field errors suppressed because form validation runs first; only request hook event | `record_crud_test.go:2097-2153` |
| Auth create guest `verified:true` | 400 | form error on `verified` (`validation_values_mismatch`); no validation hooks | superuser/manage access allowed |
| Auth update guest password change without oldPassword | 400 | errors `verified` if changed + `oldPassword` `validation_required`; `emailVisibility` allowed; only request hook event | owner same |
| Auth update password change with oldPassword | 200 | deletes `_authOrigins` + `_mfas`, refreshes tokenKey if changed; response omits password/tokenKey/passwordConfirm | test expects 3 delete events for origins |
| Superuser delete record linked to auth origins/external auths | 204 | deletes linked auth collections records (`recordRefHooks`), files dir cleared | test superuser delete 4 deletions (record + 3 authOrigins) |
| Delete record referenced by required non-cascade relation | 400 | `"Failed to delete record. Make sure that the record is not part of a required relation reference."` data `{}` | transaction rollback; events include child error/update events from attempted cascade |
| Delete record with non-cascade or cascade relations | 204 | references updated/recursively deleted; files dir cleared | relation fields saved without validation (`SaveNoValidate`) |
| Delete last superuser | 400 | message `"You can't delete the only existing superuser."` | inner ApiError from hook; only request/delete hooks before error, no Execute |
| Request hook wraps tx then returns error after `e.Next()` | 400 | custom hook error (`TX_ERROR`); 200/204 body not written | `execAfterSuccessTx` behavior |
| Body exceeds dynamic limit | 413 | `"Request entity too large."` data `{}` | POST/PATCH limit = 32 MiB + field max sizes; tests demo1 limit +27 bytes |
| Body <= dynamic limit but invalid data | 400 | default/validation error | e.g. random bytes invalid JSON |
| Rate limit exceeded | 429 | `"Too Many Requests."` data `{}` | labels `collectionName:action`, `*:action`; superuser excluded |
| `skipTotal=true` | 200 | `totalItems:-1,totalPages:-1` | no COUNT query executed |
| `perPage=9999` | 200 | clamped `perPage:1000` | `page` unchanged |
| List view collection | 200 | records from view query; fields only view schema (no created/updated unless selected) | list rule applied like base |
| Expand unknown/missing field | 200 | path ignored, failures logged warning; response may have `expand:{}` if another valid field initialized map | never 400 |
| Expand hidden relation field by non-super | 200 | not expanded (empty); superuser expands | `expandFetch` returns error for hidden relation |
| Expand related collection with nil ViewRule by non-super | 200 | omitted | error `only superusers can view collection ... records` logged |
| View/expand `@request.context` | `"default"` / `"expand"` | rules can branch on it | requestInfo clone context for expand |
| Auth record serialization | email omitted unless `emailVisibility:true` or superuser/owner/manager `IgnoreEmailVisibility(true)` | password/tokenKey always omitted | emailVisibility field itself always exported unless hidden |
| Hidden schema field | omitted for regular; included for superuser (auto Unhide all schema fields) | `Hide/Unhide` custom flags override schema Hidden | `OnRecordEnrich` hook can call `WithCustomData(true)` to export custom fields |
| `fields` param invalid modifier / excerpt args | 400 | default error | picker parse error; modifier application error (broken) ignored returning full unpicked data |
| List rule timing throttle | 200 delayed | random 0–499 ms | after 3rd failed empty search within 3s for non-super non-empty listRule + filter with zero results |

### 15.1 Built-in system collection specifics observed in tests

- `_superusers`: list/view/delete/create all have `listRule/viewRule/deleteRule/createRule` nil in fixtures → only superuser auth allowed (guest/non-super 403); superuser can list/view/create/delete (`record_crud_superuser_test.go`). Create/update forces `verified:true`; deleting sole superuser returns 400 as above.
- `_externalAuths`, `_authOrigins`, `_mfas`, `_otps`: linked to auth records through `collectionRef`/`recordRef`; deletion of auth record or collection recursively deletes these proxy records in transaction (`recordRefHooks`). Their own record CRUD endpoints obey their collection rules; tests show guest list public 200, owner access rules etc. (see `record_crud_*_test.go`).
- File storage cleanup: deleting record triggers async deletion of `<data>/storage/<collectionId>/<recordId>/` prefix; tests wait 100 ms and assert directory empty; update replacing/removing files deletes old files after success and removes associated thumbs (`field_file.go:475-620`, `base.go:1447-1514`).

---

## 16. Source citation index (quick lookup)

| Topic | Source (path:lines) |
|---|---|
| Route registration | `tmp/pocketbase/apis/record_crud.go:27-34`, `apis/base.go:18-57` |
| List handler | `apis/record_crud.go:36-128` |
| View handler | `apis/record_crud.go:144-207` |
| Create handler / rules / OAuth2 | `apis/record_crud.go:209-390` |
| Update handler | `apis/record_crud.go:392-529` |
| Delete handler | `apis/record_crud.go:531-627` |
| `recordDataFromRequest`, uploads, manage access | `apis/record_crud.go:631-766` |
| Enrich / expandFetch / email visibility | `apis/record_helpers.go:259-518` |
| Superuser-only filter fields | `apis/record_helpers.go:520-544` |
| Error helpers / firstApiError / tx response | `apis/record_helpers.go:546-593` |
| Error structs / safe data | `tools/router/error.go:35-230`, `tools/router/error_test.go` |
| Event router / BindBody / JSON fields picker | `tools/router/event.go:100-423`, `tools/router/router.go:130-188` |
| Multipart/form inference & @jsonPayload | `tools/router/unmarshal_request_data.go:18-342` |
| Body limits | `apis/middlewares_body_limit.go:14-152`, `apis/middlewares.go` |
| Rate limits | `apis/middlewares_rate_limit.go:77-108,148-195` |
| Auth token middleware | `apis/middlewares.go:176-239,329-345` |
| API rules / canAccess | `core/record_query.go:581-639`, `core/collection_model.go:351-364` |
| `RequestInfo` & contexts | `core/event_request.go:19-197` |
| Record model hooks / field interceptors | `core/record_model.go:40-461,1394-1410` |
| Record save / auth hooks | `core/record_model.go:1428-1473`, `core/record_model_auth.go` |
| Delete cascade & relation refs | `core/record_model.go:1475-1630`, `core/collection_query.go:165-188` |
| Record serialization / PublicExport / modifiers | `core/record_model.go:1228-1390,891-933` |
| RecordQuery / Find helpers / proxies | `core/record_query.go:26-540,581-639` |
| Expand implementation | `core/record_query_expand.go:14-280` |
| Field resolver allowed fields / static @request | `core/record_field_resolver.go:50-127,302-437` |
| Field resolver runner / modifiers / joins | `core/record_field_resolver_runner.go:43-860` |
| Field types validation/setters | `core/field_*.go` (text `60-430`, number `20-250`, select `53-280`, relation `53-360`, file `60-830`, email `26-170`, url `25-175`, date `22-165`, json `34-200`, geo `32-150`, bool, editor, password `160-315`, autodate `32-200`) |
| Field validators / unique errors | `core/validators/{db,equal,file,string,validators}.go` |
| Form RecordUpsert | `forms/record_upsert.go:22-308` |
| Field JSON parser / DB helpers | `tools/search/{filter,sort,provider,token_functions,identifier_macros,multi_match_subquery}.go` |
| Filter grammar | `/home/naman/go/pkg/mod/ganigeorgiev.com/fexpr@v0.7.0/{scanner.go,parser.go,README.md}` |
| Picker / excerpt | `tools/picker/{pick,excerpt_modifier,modifiers}.go` |
| SQL JSON helpers | `tools/dbutils/json.go:10-51` |
| Types JSON/date/geo | `tools/types/{json_raw,datetime,geo_point}.go` |
| Auth side effects (origins/MFA/external auth/OTP) | `core/{auth_origin,mfa,external_auth,otp}_model.go`, `core/record_model_superusers.go` |
| Tests list/view/delete/create/update | `apis/record_crud_test.go:21-3610` |
| Tests superuser/system collections | `apis/record_crud_{superuser,auth_origin,external_auth,mfa,otp}_test.go` |
| Tests helpers / expand | `apis/record_helpers_test.go`, `core/record_query_expand_test.go`, `core/record_field_resolver_test.go` |
| Tests search / picker / router errors | `tools/search/*_test.go`, `tools/picker/*_test.go`, `tools/router/{error,event,unmarshal_request_data}_test.go` |
