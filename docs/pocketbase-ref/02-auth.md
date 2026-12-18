# PocketBase Record Authentication Reference (Nim re-implementation)

Research snapshot: `tmp/pocketbase` at git `2b49b9b` (Go module `ganigeorgiev.com/pocketbase/pocketbase`).
Scope: all record auth REST endpoints, token/JWT handling, collection auth options, MFA/OTP/AuthOrigin/ExternalAuth system models, OAuth2 providers and redirect flow, email templates, rate limits, and `_superusers` specifics.

All paths below are relative to `tmp/pocketbase/` unless noted. Line citations use `path:line`.

---

## 1. HTTP conventions, errors, and route registration

### 1.1 Base path and route table

All routes are under `/api` (`apis/base.go:43`, `apis/record_auth.go:10-70`).

| Method | Path | Handler | Middleware before handler | Rate-limit base tags |
|---|---|---|---|---|
| GET | `/api/oauth2-redirect` | `oauth2RedirectHandler` | `SkipSuccessActivityLog` | none |
| POST | `/api/oauth2-redirect` | `oauth2RedirectHandler` | `SkipSuccessActivityLog` | none |
| POST | `/api/oauth2-redirect/confirm` | `oauth2RedirectConfirmHandler` | none | none |
| GET | `/api/collections/{collection}/auth-methods` | `recordAuthMethods` | `collectionPathRateLimit("", "listAuthMethods")` | `listAuthMethods` |
| POST | `/api/collections/{collection}/auth-refresh` | `recordAuthRefresh` | `collectionPathRateLimit("", "authRefresh")`, `RequireSameCollectionContextAuth("")` | `authRefresh` |
| POST | `/api/collections/{collection}/auth-with-password` | `recordAuthWithPassword` | `collectionPathRateLimit("", "authWithPassword", "auth")` | `authWithPassword`, `auth` |
| POST | `/api/collections/{collection}/auth-with-oauth2` | `recordAuthWithOAuth2` | `collectionPathRateLimit("", "authWithOAuth2", "auth")` | `authWithOAuth2`, `auth` |
| POST | `/api/collections/{collection}/request-otp` | `recordRequestOTP` | `collectionPathRateLimit("", "requestOTP")` | `requestOTP` |
| POST | `/api/collections/{collection}/auth-with-otp` | `recordAuthWithOTP` | `collectionPathRateLimit("", "authWithOTP", "auth")` | `authWithOTP`, `auth` |
| POST | `/api/collections/{collection}/request-password-reset` | `recordRequestPasswordReset` | `collectionPathRateLimit("", "requestPasswordReset")` | `requestPasswordReset` |
| POST | `/api/collections/{collection}/confirm-password-reset` | `recordConfirmPasswordReset` | `collectionPathRateLimit("", "confirmPasswordReset")` | `confirmPasswordReset` |
| POST | `/api/collections/{collection}/request-verification` | `recordRequestVerification` | `collectionPathRateLimit("", "requestVerification")` | `requestVerification` |
| POST | `/api/collections/{collection}/confirm-verification` | `recordConfirmVerification` | `collectionPathRateLimit("", "confirmVerification")` | `confirmVerification` |
| POST | `/api/collections/{collection}/request-email-change` | `recordRequestEmailChange` | `collectionPathRateLimit("", "requestEmailChange")`, `RequireSameCollectionContextAuth("")` | `requestEmailChange` |
| POST | `/api/collections/{collection}/confirm-email-change` | `recordConfirmEmailChange` | `collectionPathRateLimit("", "confirmEmailChange")` | `confirmEmailChange` |
| POST | `/api/collections/{collection}/impersonate/{id}` | `recordAuthImpersonate` | `RequireSuperuserAuth` | none |

Source: `apis/record_auth.go:10-70`.

### 1.2 Collection context resolution

- Most routes first run `collectionPathRateLimit` which does `FindCachedCollectionByNameOrId(path{collection})`. If missing it returns **404** with default message `"Missing or invalid collection context."` (`apis/middlewares_rate_limit.go:54-71`).
- Handler `findAuthCollection` resolves the same path value; if missing **or not an auth collection** (`!collection.IsAuth()`) returns **404** message `"Missing or invalid auth collection context."` (`apis/record_auth.go:72-80`).
- `auth-refresh`, `request-email-change`: `RequireSameCollectionContextAuth` runs before the handler. If `e.Auth == nil`: 401 `"The request requires valid record authorization token."`; if path collection missing/non-matching collection id: 403 `"The request requires auth record from <authRecord.Collection().Name> collection."` (`apis/middlewares.go:151-174`).
- `impersonate`: `RequireSuperuserAuth` = `RequireAuth("_superusers")`: `e.Auth == nil` → 401 `"The request requires valid record authorization token."`; non-superuser record → 403 `"The authorized record is not allowed to perform this action."` (`apis/middlewares.go:86-115`). Handler also rechecks `!e.HasSuperuserAuth()` → 403 default (`apis/record_auth_impersonate.go:13-15`).

### 1.3 Error response shape

All `router.ApiError` JSON responses have shape (`tools/router/error.go:35-42,119-131`):

```json
{
  "status": 400,
  "message": "An error occurred while validating the submitted data.",
  "data": {
    "identity": {
      "code": "validation_required",
      "message": "Cannot be blank."
    }
  }
}
```

- `message` is passed through `inflector.Sentenize` and trimmed; default messages when a handler passes `""` (`tools/router/error.go:66-131`):
  - 400: `"Something went wrong while processing your request."`
  - 401: `"Missing or invalid authentication."`
  - 403: `"You are not allowed to perform this request."`
  - 404: `"The requested resource wasn't found."`
  - 429: `"Too Many Requests."`
  - 500: `"Something went wrong while processing your request."`
- `data` is always a JSON object (normalized to `{}` if no safe validation data) (`tools/router/error.go:151-174`).
- Validation errors are serialized as nested objects of `{code, message}` plus optional `params` map (`tools/router/error.go:176-230`). `message` is sentenized (e.g. `ErrRequired` code `validation_required`, raw message `"cannot be blank"` → output `"Cannot be blank."`; env file `required.go:9`).
- Non-`ApiError` errors returned by SQL `sql.ErrNoRows`/`fs.ErrNotExist` become 404; other non-ApiErrors become 400 when converted with `ToApiError` (`tools/router/error.go:133-147`). Many auth handlers explicitly wrap.

Common validation codes/messages used by auth:

| Code | Message (after Sentenize) | Source |
|---|---|---|
| `validation_required` | `Cannot be blank.` | ozzo `required.go:9` |
| `validation_length_out_of_range` | `The length must be between {{.min}} and {{.max}}.` | ozzo `length.go:19` |
| `validation_is_email` | `Must be a valid email address.` | ozzo `is/rules.go:18` |
| `validation_in_invalid` | `Must be a valid value.` | ozzo `in.go:12` |
| `validation_values_mismatch` | `Values don't match.` | `core/validators/equal.go:28` |
| `validation_not_in_invalid` | `Must not be in list.` | ozzo `not_in.go:8` |
| `validation_is_url` | `Must be a valid URL.` | ozzo `is/rules.go:20` |
| `validation_min_text_constraint` | `Must be at least N character(s)` | `core/field_password.go:190-192` |
| `validation_max_text_constraint` | `Must be less than N character(s)` | `core/field_password.go:198-200` |
| `validation_invalid_format` | `Invalid value format` (password pattern) | `core/field_password.go:206` |
| `validation_invalid_new_email` | `Invalid new email address.` | `apis/record_auth_email_change_request.go:88` |
| `validation_invalid_token` | `Invalid or expired token.` | multiple confirm handlers |
| `validation_invalid_token_claims` | `Missing email token claim.` | `apis/record_auth_verification_confirm.go:92` |
| `validation_token_collection_mismatch` | `The provided token is for different auth collection.` | `apis/record_auth_verification_confirm.go:101`, `record_auth_password_reset_confirm.go:100`, `record_auth_email_change_confirm.go:112` |
| `validation_token_email_mismatch` | `The record email doesn't match with the requested token claims.` | `apis/record_auth_verification_confirm.go:105` |
| `validation_invalid_password` | `Missing or invalid auth record password.` | `apis/record_auth_email_change_confirm.go:91` |
| `validation_invalid_token_payload` | `Invalid token payload - newEmail must be set.` | `apis/record_auth_email_change_confirm.go:102` |
| `validation_invalid_token_email` | `The new email address is invalid.` | `apis/record_auth_email_change_confirm.go:118` |
| `validation_invalid_provider` | `Provider with name {{.name}} is missing or is not enabled.` | `apis/record_auth_with_oauth2.go:214-215` |
| `validation_missing_provider` | `Invalid or missing provider with name {{.name}}.` | `core/collection_model_auth_options.go:564-565` |
| `validation_duplicated_provider` | `The provider {{.name}} is already registered.` | `core/collection_model_auth_options.go:516-517` |
| `validation_mfa_not_enough_auths` | `MFA requires at least 2 auth methods to be enabled.` | `core/collection_model_auth_options.go:201` |
| `validation_invalid_auth_id` | `Invalid or duplicated auth record id.` | `core/record_model.go:1456-1458` |
| `validation_missing_field` | `Invalid or missing field {{.fieldName}}` | `core/collection_validate.go:455-456` |
| `validation_missing_unique_constraint` | `The field {{.fieldName}} doesn't have a UNIQUE constraint.` | `core/collection_validate.go:460-461` |
| `validation_invalid_rule` | `Invalid rule. Raw error: ...` | `core/collection_validate.go:491` |

### 1.4 Request body binding/validation pattern

- Endpoints use `e.BindBody(form)` (supports JSON and form field tags). On bind error they generally return 400 message `"An error occurred while loading the submitted data."` with `data: {}` (`firstApiError(err, e.BadRequestError(...))`).
- On struct validation error they return 400 message `"An error occurred while validating the submitted data."` with field-keyed `data` (`apis/record_auth_with_password.go:28-33`, `apis/record_auth_otp_request.go:28-33`, etc.).
- Exceptions noted per endpoint below (e.g. `confirm-password-reset` bind error uses same load message but not `firstApiError`; `auth-with-oauth2` bind and validate both use the load message per source `apis/record_auth_with_oauth2.go:49-60`).

### 1.5 Request info context values

Handlers set `RequestEventKeyInfoContext` before evaluating hooks/rules/events:
- password auth: `core.RequestInfoContextPasswordAuth = "password"` (`apis/record_auth_with_password.go:35`, constants `core/event_request.go:153-160`)
- OAuth2 auth: `"oauth2"` (`apis/record_auth_with_oauth2.go:45`)
- OTP auth: `"otp"` (`apis/record_auth_with_otp.go:29`)
- default: `"default"`; also `"expand"`, `"realtime"`, `"protectedFile"`, `"batch"`.

---

## 2. Auth collections: schema, options, defaults, validation

### 2.1 Auth collection system fields and indexes

`NewAuthCollection` initializes: id, password, tokenKey, email, emailVisibility, verified (`core/collection_model.go:941-956`; field initializers `957-1094`).

| Field | Type/constraints | Default / notes |
|---|---|---|
| `id` | TextField, system, PK, required, min 15, max 15, pattern `^[a-z0-9_]+$` style default lowercase record id pattern; autogenerate `[a-z0-9]{15}` | ID alphabet `abcdefghijklmnopqrstuvwxyz0123456789`, default length 15 (`core/db.go:24-56`) |
| `password` | PasswordField, system, hidden, required, Min `8`, Max `0`→71 runes, Cost `0`→bcrypt.DefaultCost(10), Pattern optional | Column `TEXT DEFAULT '' NOT NULL` (`core/field_password.go:144-147`); created if missing (`core/collection_model.go:986-1003`) |
| `tokenKey` | TextField, system, hidden, required, min 30, max 60, autogenerate `[a-zA-Z0-9]{50}` | unique index auto-added if missing: ``CREATE UNIQUE INDEX `idx_tokenKey_<collectionId>` ON `<collectionName>` (`tokenKey`)`` (`core/collection_model.go:1005-1034`, index name helper `1096-1110`) |
| `email` | EmailField, system, required, hidden false | partial unique index if missing: ``CREATE UNIQUE INDEX `idx_email_<collectionId>` ON `<collectionName>` (`email`) WHERE `email` != ''`` (`core/collection_model.go:1036-1061`) |
| `emailVisibility` | BoolField, system | (`core/collection_model.go:1063-1075`) |
| `verified` | BoolField, system | (`core/collection_model.go:1077-1091`) |

Collection validation requires all these auth system fields to exist and have system/hidden flags as specified (`core/collection_validate.go:370-417`); `tokenKey` and `email` single-column unique indexes are required (`core/collection_validate.go:666-679`). Reserved field names in auth collections: `passwordConfirm`, `oldPassword` (`core/collection_validate.go:323-348`). Cross-auth-collection record ID uniqueness is checked on save; duplicate → `validation_invalid_auth_id` (`core/record_model.go:1432-1462`).

Serialization of auth collection JSON redacts secrets: `authToken.secret`, `fileToken.secret`, `passwordResetToken.secret`, `emailChangeToken.secret`, `verificationToken.secret`, and every `oauth2.providers[i].clientSecret` are emptied/omitted; `oauth2.providers` is always an array (`core/collection_model.go:567-603`).

### 2.2 Auth options and defaults

Struct `collectionAuthOptions` (`core/collection_model_auth_options.go:100-150`) and defaults set by `setDefaultAuthOptions` (`:50-95`):

| JSON field | Type | Default | Validation / notes |
|---|---|---|---|
| `authRule` | `*string` | pointer to `""` | Rule must parse (`validation_invalid_rule`). `nil` disallows authentication altogether; `""` allows any; non-empty applied via `CanAccessRecord` before issuing auth response. (`:101-112,152-158`) |
| `manageRule` | `*string` | `nil` | `NilOrNotEmpty` (nil allowed; empty string invalid), must parse rule; grants admin-like record management/email visibility. (`:114-119,159-164`) |
| `authAlert.enabled` | bool | `true` | New-location login alert (`:56-59`) |
| `authAlert.emailTemplate` | `{subject,body}` | default alert template | Subject and Body both Required always (even disabled) (`:276-288`) |
| `oauth2.enabled` | bool | `false` | If false no provider validation (`:407-413,493-502`) |
| `oauth2.providers` | `[]OAuth2ProviderConfig` | `[]`/nil | Duplicate names → `validation_duplicated_provider`; providers not required even if enabled (`:498-501,504-525`) |
| `oauth2.mappedFields` | `{id,name,username,avatarURL}` | all `""` | Missing mapped collection fields reset to `""` at save (`:20-48`, called from `core/collection_model.go:820`) |
| `passwordAuth.enabled` | bool | `true` | (`:60-63`) |
| `passwordAuth.identityFields` | `[]string` | `["email"]` | If enabled: Required; deduplicated? `Validate()` creates local unique slice but field validation `checkFieldsForUniqueIndex` on configured slice; each field must exist and have a single-column UNIQUE index (`:374-396`, `core/collection_model_auth_options.go:225-235`, `core/collection_validate.go:442-466`) |
| `mfa.enabled` | bool | `false` | If enabled: duration required 10..86400, at least 2 of passwordAuth/oauth2/otp enabled (`:183-223,348-365`) |
| `mfa.duration` | int64 seconds | `600` (10 min) | (`:64-67`) |
| `mfa.rule` | string | `""` | If MFA enabled and non-empty, must parse rule; empty = applies to everyone (`:206-222`) |
| `otp.enabled` | bool | `false` | (`:68-73`) |
| `otp.duration` | int64 seconds | `180` (3 min) | If enabled: Required 10..86400; DurationTime = seconds (`:330-344`) |
| `otp.length` | int | `8` | If enabled: Required Min 4 (no max in validator) (`:333-334`) |
| `otp.emailTemplate` | `{subject,body}` | default OTP template | Subject/Body Required always (`:323-338`) |
| `otp` placeholders | — | — | `{OTP_ID}`, `{OTP}` + system/record placeholders (`:323-328`) |
| `authToken.secret` | string | random 50 alnum | Required, length 30..255; hidden from JSON (`:74-77,292-305`) |
| `authToken.duration` | int64 seconds | `432000` (5 days) | Required min 10 max 94670856 (~3y) (`:74-77,303`) |
| `passwordResetToken.secret` | string | random 50 | length 30..255 |
| `passwordResetToken.duration` | int64 s | `1800` (30 min) | (`:78-81`) |
| `emailChangeToken.secret` | string | random 50 | (`:82-85`) |
| `emailChangeToken.duration` | int64 s | `1800` (30 min) | |
| `verificationToken.secret` | string | random 50 | (`:86-89`) |
| `verificationToken.duration` | int64 s | `86400` (1 day) | |
| `fileToken.secret` | string | random 50 | (`:90-93`) |
| `fileToken.duration` | int64 s | `180` (3 min) | |
| `verificationTemplate` | `{subject,body}` | default | Required; EmailTemplate requires both subject/body non-empty (`:147-149,175,242-253`) |
| `resetPasswordTemplate` | `{subject,body}` | default | Required (`:148-149,176`) |
| `confirmEmailChangeTemplate` | `{subject,body}` | default | Required (`:149-150,177`) |

All `TokenConfig` secrets must be 30..255 chars; all durations 10..94670856 seconds (`core/collection_model_auth_options.go:292-305`). `DurationTime()` = `time.Duration(Duration)*time.Second` (`:307-310`, `341-344`, `367-370`).

Collection-level auth-option validation also enforces:
- `AuthRule`/`ManageRule` rules must parse with collection field resolver and system-collection rules cannot change (`core/collection_model_auth_options.go:152-178`, `core/collection_validate.go:469-515`).
- OTP/MFA enabled require duration/length constraints above.
- OAuth2 enabled only validates duplicate provider names; individual provider configs are validated through `OAuth2Config.Validate` field traversal when marshaled? `OAuth2ProviderConfig.Validate` is invoked for each provider item (`:546-555`; tests `core/collection_model_auth_options_test.go:839-934`).
- Password auth identity fields must each be a collection field with a single-column unique index (`:225-235`).

### 2.3 OAuth2 provider config model

`OAuth2ProviderConfig` (`core/collection_model_auth_options.go:527-543`):

| Field | JSON | Type | Default | Validation / behavior |
|---|---|---|---|---|
| `pkce` | `pkce` | `*bool` | `nil` (provider default) | Overrides provider PKCE flag (`:602-604`) |
| `name` | `name` | string | — | Required; must exist in `auth.Providers` else `validation_missing_provider` (`:547-548,557-569`) |
| `clientId` | `clientId` | string | — | Required (`:549`) |
| `clientSecret` | `clientSecret` (omitempty) | string | — | Required; redacted from collection JSON and merged on partial update (`:550`, `core/collection_model.go:590-598`) |
| `authURL` | `authURL` | string | provider default | `is.URL`; empty allowed for validation (`:551`) |
| `tokenURL` | `tokenURL` | string | provider default | `is.URL` (`:552`) |
| `userInfoURL` | `userInfoURL` | string | provider default | `is.URL` (`:553`) |
| `displayName` | `displayName` | string | provider default | Optional; if empty, auth-methods falls back to `config.Name` (`:541`, `apis/record_auth_methods.go:143-145`) |
| `extra` | `extra` | map[string]any | nil | Passed to provider `SetExtra` (`:542,606-608`) |

`OAuth2Config.UnmarshalJSON` merges partially submitted providers by matching `name` against the pre-existing providers (`core/collection_model_auth_options.go:415-478`): if `providers` omitted or empty no merge; a submitted provider with matching original name is unmarshaled on top of the original struct (preserving omitted fields like `clientSecret`); new names use submitted data; output order follows submitted list; if plain vs config slice lengths differ returns error. `InitProvider` creates provider by name then applies only non-empty config values and `PKCE` when non-nil (`:572-611`).

`OAuth2Config.GetProviderConfig(name)` returns first matching provider (`:480-490`).

### 2.4 `_superusers` collection specifics

Source: `core/record_model_superusers.go:12-118`, migration `migrations/1640988000_init.go:298-320`.

- Collection name constant `_superusers`; default installer email `__pbinstaller@example.com`.
- Seed collection: `NewAuthCollection("_superusers")`, `System=true`, adds created/updated autodate fields; `AuthToken.Duration = 86400` (1 day) instead of default 5 days (`migrations/1640988000_init.go:299-319`). New auth collection defaults otherwise apply (PasswordAuth enabled with identityFields `["email"]`, AuthAlert enabled, OTP/MFA disabled, AuthRule `""`).
- Collection create/update execute hook (priority 99) always forces (`core/record_model_superusers.go:87-111`):
  - `Name = "_superusers"` (even SaveNoValidate),
  - `OAuth2.Enabled = false`, `OAuth2.Providers = nil`,
  - `PasswordAuth.Enabled = true`,
  - if `OTP.Enabled` then `MFA.Enabled = true`.
- Record create/update execute hook (priority -99) always sets `Verified(true)` before save; after a create with email ≠ installer email, finds and deletes the installer superuser if present (logs warning on error) (`:44-73`).
- Delete hook (priority -99) runs in transaction: if total superusers == 1 returns 400 `"You can't delete the only existing superuser"`; otherwise proceeds (`:19-42`; test `apis/record_crud_superuser_test.go:160-190`).
- Password reset mailer hook for `_superusers`: if record email == installer email, returns error `"cannot reset the password for the installer superuser"` (`:76-85`).
- `IsSuperuser()` = collection name equals `_superusers` (`:114-118`).
- `request-verification` / `confirm-verification`: 400 `"All superusers are verified by default."` (`apis/record_auth_verification_request.go:22-24`, `apis/record_auth_verification_confirm.go:18-20`).
- `request-email-change` / `confirm-email-change`: 400 `"All superusers can change their emails directly."` (`apis/record_auth_email_change_request.go:18-20`, `apis/record_auth_email_change_confirm.go:17-19`).
- OAuth2 sign-up explicitly rejected in `oauth2Submit`: `"superusers are not allowed to sign-up with OAuth2"` (`apis/record_auth_with_oauth2.go:261-265`).
- Superuser IP whitelist setting `superuserIPs` (list of IP/CIDR): checked in global middleware for any request with superuser auth (`apis/middlewares.go:329-345`) and again in auth response if the authenticating record is superuser (`apis/record_helpers.go:46-51`); mismatch → 403 default message with raw error `"superuser IP is not whitelisted"`.
- Superuser auth response: unhides all record fields and ignores emailVisibility (`apis/record_helpers.go:98-105`), but `password` and `tokenKey` are still always removed from `PublicExport` (`core/record_model.go:1286-1291`).
- Installer bootstrap: if no non-installer superuser exists, create/lookup installer record with random password; installer UI URL uses `NewStaticAuthToken(30*time.Minute)` (`apis/installer.go:15-99`).

---

## 3. Tokens, signing, authorization header, password hashing

### 3.1 JWT generation and exact claims

`security.NewJWT` creates HS256 JWT with claims `"exp"` = `time.Now().Add(duration).Unix()` plus supplied payload; no `iat`/`nbf`/`sub` are added (`tools/security/jwt.go:45-58`). Signing uses HS256 with raw key bytes (`:28-42`). `ParseJWT` only accepts HS256 (`:29`). `ParseUnverifiedJWT` parses claims without signature verification and validates `exp`/`iat`/`nbf` via `jwt.NewValidator(jwt.WithIssuedAt())` (`:14-25`).

Token types and claims (`core/record_tokens.go:12-28,51-165`):

| Token type | Constant | Claims (besides `exp`) | Signing key | Duration source | Creator |
|---|---|---|---|---|---|
| `auth` | `TokenTypeAuth` | `type:"auth"`, `id`, `collectionId`, `refreshable` bool | `record.tokenKey + collection.authToken.secret` | `authToken.duration`, or explicit for static | `NewAuthToken()` (`refreshable:true`), `NewStaticAuthToken(d)` (`refreshable:false`) |
| `file` | `TokenTypeFile` | `type:"file"`, `id`, `collectionId` | `tokenKey + collection.fileToken.secret` | `fileToken.duration` | `NewFileToken()` |
| `verification` | `TokenTypeVerification` | `type:"verification"`, `id`, `collectionId`, `email` | `tokenKey + collection.verificationToken.secret` | `verificationToken.duration` | `NewVerificationToken()` |
| `passwordReset` | `TokenTypePasswordReset` | `type:"passwordReset"`, `id`, `collectionId`, `email` | `tokenKey + collection.passwordResetToken.secret` | `passwordResetToken.duration` | `NewPasswordResetToken()` |
| `emailChange` | `TokenTypeEmailChange` | `type:"emailChange"`, `id`, `collectionId`, `email`, `newEmail` | `tokenKey + collection.emailChangeToken.secret` | `emailChangeToken.duration` | `NewEmailChangeToken(newEmail)` |

- Each creator first requires `record.Collection().IsAuth()` else error `"not an auth collection record"`; then `key := record.TokenKey() + collection.<tokenConfig>.Secret`; if `key == ""` returns `"missing or invalid signing key"` (`core/record_tokens.go:30-34,51-165`).
- Static auth token duration: if `duration <= 0` falls back to `collection.AuthToken.DurationTime()` (`core/record_tokens.go:36-44,68-70`; tests `core/record_tokens_test.go:16-70`).

Example decoded auth JWT claims (HS256 header `{"alg":"HS256","typ":"JWT"}`):

```json
{
  "type": "auth",
  "id": "4q1xlclmfloku33",
  "collectionId": "_pb_users_auth_",
  "refreshable": true,
  "exp": 2524604461
}
```

### 3.2 Token lookup/verification (`FindAuthRecordByToken`)

Source `core/record_query.go:477-555`:

1. Empty token → error `"missing token"`.
2. `security.ParseUnverifiedJWT(token)` (validates exp/iat/nbf; invalid → error).
3. Require string claims `id`, `collectionId`, `type`; missing/empty → `"missing or invalid token claims"`.
4. If `validTypes` passed and type not in list → `invalid token type %q, expects %q` (comma-joined expected).
5. Load record by `collectionId` and `id`; any error returned.
6. Record collection must be auth else `"the token is not associated to an auth collection record"`.
7. Choose collection secret by token type; unknown type → `"unknown token type "+type`.
8. Verify `security.ParseJWT(token, record.TokenKey()+baseSecret)`; error returned; return record.

`FindAuthRecordByEmail(collection, email)` (`core/record_query.go:557-601`): requires auth collection, query limit 1; if single-column unique index on `email` has `COLLATE nocase` uses SQL `[[email]] = {:email} COLLATE NOCASE`, otherwise hash equality (`email = {:email}`); case-insensitive behavior depends on index collation. Used by request OTP/verification/reset/email-change/oauth2 linking.

### 3.3 Authorization header and auth middleware

`getAuthTokenFromRequest` (`apis/middlewares.go:176-186`):
- Reads `Authorization` header.
- If `len(token) > 7 && strings.EqualFold(token[:7], "Bearer ")` returns substring after first 7 chars.
- Otherwise returns header value verbatim (Bearer prefix optional; no whitespace trimming; `Bearer` case-insensitive).

Default middleware chain priorities (`apis/middlewares.go:30-57`, bound `apis/base.go:29-37`):
- activityLogger priority `-1040`
- panicRecover `-1030`
- loadAuthToken `-1020` (`DefaultLoadAuthTokenMiddlewareId = "pbLoadAuthToken"`)
- rateLimit `-1000`
- superuserIPsWhitelist `-1015` (note constant priority = loadAuthToken+5 = -1015; binding order doesn't override priority)
- securityHeaders `-1010`
- rejectUnknownToken priority `9999`
- CORS / body limit (`DefaultMaxBodySize`) also bound on router/serve (`apis/base.go:29-37`, `apis/serve.go:77-81`).

`loadAuthToken` (`apis/middlewares.go:198-223`):
- If `e.Auth != nil` already, skip.
- If token empty, skip.
- `FindAuthRecordByToken(token, "auth")`; error is logged at debug and ignored; success sets `e.Auth = record`.

`rejectUnknownToken` (`apis/middlewares.go:225-240`): at priority 9999, if `e.Auth == nil && getAuthTokenFromRequest(e) != ""` returns 401 default message `"Missing or invalid authentication."` wrapping `"unknown authorization token"`. Therefore any invalid/expired/wrong-type token in `Authorization` causes 401 on routes unless a handler/middleware wrote a response earlier or auth middleware is absent? (Default router has it globally.)

`RequireGuestOnly` returns 400 `"The request can be accessed only by guests."` if `e.Auth != nil` (`apis/middlewares.go:64-75`).

### 3.4 `tokenKey` lifecycle and invalidation

- Default auth field `tokenKey`: 50-char alphanumeric (`[a-zA-Z0-9]{50}`), min 30 max 60, hidden/system/required, unique (`core/collection_model.go:1005-1034`).
- `RefreshTokenKey()` sets value via autogenerate setter (`tokenKey:autogenerate`), which computes new regex-random string and stores it immediately (`core/record_model_auth.go:45-48`, `core/field_text.go:381-390`). Test expects length 50 (`core/record_model_auth_test.go:58-85`).
- On auth record save/update execute (`core/record_model.go:1424-1446`): if existing record and `lastSavedRecord.TokenKey() == e.Record.TokenKey()` and either password value or email changed, calls `RefreshTokenKey()`.
- Password change also detected by hash change in hooks:
  - all MFAs for record deleted (`core/mfa_model.go:131-156`),
  - all AuthOrigins for record deleted (`core/auth_origin_model.go:113-139`).
- Any tokenKey change on an existing auth record deletes all OTPs for record (`core/otp_model.go:129-152`). Because every JWT signing key includes `tokenKey`, changing tokenKey invalidates all auth/file/verification/passwordReset/emailChange tokens for that record.
- `SetRandomPassword()` generates 30-char random alnum password, sets it, immediately calls `RefreshTokenKey()`, and clears the plain value so password field validators are skipped (`core/record_model_auth.go:56-73`; test `core/record_model_auth_test.go:120-151`).
- Unverified → verified upgrade hook (`core/external_auth_model.go:140-176`): if record had any ExternalAuth rows, deletes all ExternalAuths and refreshes tokenKey.
- Realtime connections' stored auth state is cleared if tokenKey differs after record update (`apis/realtime.go:237-267`).

### 3.5 Password hashing and validation

Source `core/field_password.go`:
- `PasswordField` config: `Min`, `Max` (if <=0 fallback **71 runes**), `Cost` (if <=0 fallback `bcrypt.DefaultCost` = **10**; explicitly set validated between `bcrypt.MinCost`=4 and `bcrypt.MaxCost`=31), `Pattern`, `Required` (`:48-97,212-223,284-305`).
- Setting a plain password hashes immediately with `bcrypt.GenerateFromPassword([]byte(plain), cost)` and stores hash in raw `PasswordFieldValue.Hash`; errors stored in `LastError` (`:284-305`).
- `ValidatePassword(plain)` uses `bcrypt.CompareHashAndPassword`; false if no hash or stored error (`:315-323`). Compare is constant-time in bcrypt.
- Plain value validators ignored when `Plain == ""` (e.g. `SetRaw` hash, or after clear) (`:169-181`). Length uses `len([]rune(plain))`; errors `validation_min_text_constraint` / `validation_max_text_constraint` / `validation_invalid_format` (`:183-207`). Plain is cleared after successful create/update via field interceptor (`:241-256`).
- `Get("password")` returns plain value until persisted, otherwise empty; `Get("password:hash")` returns bcrypt hash (`:258-272`; comments `:31-47`).
- OTP system collection password field uses `PasswordField{Cost: 8}` (`migrations/1640988000_init.go:177-183`).

---

## 4. Shared auth response pipeline (`RecordAuthResponse` / `recordAuthResponse`)

Source `apis/record_helpers.go:36-145`. Used by auth-with-password, auth-with-oauth2, auth-with-otp, auth-refresh, impersonate; not used by confirm endpoints (they return 204).

### 4.1 Token creation and response shape

`RecordAuthResponse(e, authRecord, authMethod, meta)`:
1. `token, err := authRecord.NewAuthToken()`; error → 500 `"Failed to create auth token."` (`:36-43`).
2. calls `recordAuthResponse(e, authRecord, token, authMethod, meta)`.

Response body struct (`apis/record_helpers.go:128-143`):
```json
{
  "token": "<jwt>",
  "record": {
    "id": "4q1xlclmfloku33",
    "collectionId": "_pb_users_auth_",
    "collectionName": "users",
    "created": "2024-01-01 00:00:00.000Z",
    "updated": "2024-01-01 00:00:00.000Z",
    "verified": true,
    "emailVisibility": false,
    "email": "test@example.com",
    "name": "Test",
    "username": "test"
  },
  "meta": { "...": "only present when meta != nil (OAuth2)" }
}
```
- `meta` has `json:"meta,omitempty"`, absent for non-OAuth2; `record` and `token` always present (order in struct is `meta`, `record`, `token` but field order is not semantically relevant).
- Status **200**. Written after successful transaction via `execAfterSuccessTx(true, ...)` (`:141-143`).

### 4.2 Order of operations in `recordAuthResponse`

1. **Superuser IP whitelist**: if `authRecord.IsSuperuser()` and `settings.SuperuserIPs` non-empty and `isIPInList(...)` false → 403 default message wrapping `"superuser IP is not whitelisted"` (`:46-51`; `apis/middlewares_rate_limit.go:88-110`).
2. Read `originalRequestInfo := e.RequestInfo()` (`:53-56`).
3. **AuthRule check**: `CanAccessRecord(authRecord, originalRequestInfo, collection.AuthRule)`. If false → 403 `"The request doesn't satisfy the collection requirements to authenticate."` wrapping err (`:58-61`). Superuser request auth bypasses rule (`core/record_query.go:614-618`); nil AuthRule denies; empty string allows; non-empty evaluated as filter with record query `id = record.Id AND (<rule>)` (`core/record_query.go:609-690`; tests `apis/record_helpers_test.go:400-472`).
4. Build `RecordAuthRequestEvent` `{Collection, Record, Token, Meta, AuthMethod}` and trigger `OnRecordAuthRequest` (`:63-71`).
5. Inside default handler:
   - If hook already wrote response (`e.Written()`), return nil (`:72-74`).
   - **MFA check** (`checkMFA(e.RequestEvent, e.Record, e.AuthMethod)`) (`:76-92`; details section 5).
   - If MFA required: write JSON **401** `{"mfaId":"<15-char id>"}` and return sentinel error `apis.ErrMFA = errors.New("mfa required")`; no record/token/meta (`:84-90`, `:26`).
6. Copy original request info and set `requestInfo.Auth = e.Record`; run nested `OnRecordEnrich` hooks for auth record (`:94-120`, `triggerRecordEnrichHooks` `:315-354`):
   - if record is superuser: `Unhide(all field names)`.
   - always `IgnoreEmailVisibility(true)` so authenticated record's own email is always returned.
   - parse query `?expand=` split by comma; call `ExpandRecord`; failed expands logged warning, response still succeeds (`:107-114`).
7. **Auth alert** (new-origin login alert): if `AuthMethod != ""` and `collection.AuthAlert.Enabled`, run `authAlert`; any error logged warning, does not fail response (`:122-126`; details section 6).
8. Write 200 JSON `{token, record, meta?}` after success transaction (`:128-143`).

Record export rules (`core/record_model.go:1260-1315`): non-hidden collection schema fields; auth records always delete `password` and `tokenKey`; `email` deleted unless `IgnoreEmailVisibility(true)` or `emailVisibility == true`; helper fields `collectionId` and `collectionName` added; `expand` added if non-nil. For auth response own email always forced visible. Hidden fields of target non-superuser remain hidden.

---

## 5. MFA flow

Source `apis/record_helpers.go:147-257`, `core/mfa_model.go`, `core/mfa_query.go`; tests `apis/record_helpers_test.go:601-895`, `apis/record_auth_with_password_test.go:391-556`.

### 5.1 Endpoint interaction

- MFA applies only when `collection.MFA.Enabled == true` and `authMethod != ""` (`:190-193`). `auth-methods` exposes `mfa.enabled` and `mfa.duration` (only duration if enabled else 0) (`apis/record_auth_methods.go:96-114`).
- `checkMFA` first evaluates `wantsMFA(e, record)`:
  - `MFA.Rule == ""` → true.
  - else build field resolver query on collection with `collectionName.id = record.Id`, apply filter rule, `SELECT (1) ... LIMIT 1`; any parse/query error returns `(true, err)`; `checkMFA` turns error into 400 `"Failed to authenticate."` wrapping `"MFA rule failure: ..."`.
  - if row exists → true else false (skip MFA) (`:149-201`; tests `with_password` `:494-556`).
- Read `mfaId`:
  - first query param `?mfaId=`;
  - if empty, bind body field `mfaId` (`form:"mfaId" json:"mfaId" xml:"mfaId"`); bind error → 400 `"Failed to read MFA Id"` via `firstApiError` (`:203-214`).
- **First-time auth** (`mfaId == ""`): create `_mfas` record with `collectionRef`, `recordRef`, `method=authMethod`; save; error → 500 `"Failed to create MFA record"` via firstApiError (`:216-228`). Return its id → 401 `{"mfaId":"<id>"}`. Token generated earlier is discarded; no auth alert/origin/enrich response is sent on this step. Test expects only MFA creation event, no AuthOrigin (`apis/record_auth_with_password_test.go:391-432`).
- **Second-time auth** (`mfaId != ""`):
  - `FindMFAById(mfaId)`; if err OR `mfa.HasExpired(collection.MFA.DurationTime())` (expiry = `time.Since(mfa.Created().Time()) > duration`): delete mfa if found (log warn on delete failure), return 400 `"Invalid or expired MFA session."` wrapping err (`:230-244`, `core/mfa_model.go:115-119`).
  - if `mfa.RecordRef() != authRecord.Id || mfa.CollectionRef() != authRecord.Collection().Id`: return 400 `"Invalid MFA session."` (does not delete) (`:246-248`).
  - if `mfa.Method() == currentAuthMethod`: return 400 `"A different authentication method is required."` (does not delete) (`:250-252`).
  - else delete mfa (log warn on failure), return no mfaId; continue to enrich/auth alert and 200 response with token/record (`:254-256`). Any different method is acceptable; no pairing requirement (`:189`).
- If second auth passes, the new auth request's `AuthMethod` still triggers login alert and origin tracking normally.

### 5.2 Storage/cleanup

- System collection `_mfas` (`migrations/1640988000_init.go:120-157`):
  - `collectionRef` text required system; `recordRef` text required system; `method` text required system; `created`/`updated` autodate.
  - non-unique index `idx_mfas_collectionRef_recordRef` on `collectionRef,recordRef`.
  - list/view rules: `@request.auth.id != '' && recordRef = @request.auth.id && collectionRef = @request.auth.collectionId`; delete rule nil.
- Queries (`core/mfa_query.go:11-117`): `FindAllMFAsByRecord` `WHERE collectionRef=? AND recordRef=? ORDER BY created DESC`; `FindAllMFAsByCollection` `WHERE collectionRef=? ORDER BY created DESC`; `FindMFAById` `WHERE id=? LIMIT 1`; `DeleteAllMFAsByRecord` deletes each via app.Delete joining errors; `DeleteExpiredMFAs` loops all auth collections, computes `minValidDate = now - collection.MFA.DurationTime()`, selects `_mfas WHERE collectionRef=? AND created < {:date}` and deletes each.
- Cron `__pbMFACleanup__` schedule `0 * * * *` (hourly) (`core/mfa_model.go:124-129`).
- Password hash change deletes all MFAs for record (`core/mfa_model.go:131-156`); recordRefHooks cascade delete on auth record/collection deletion (`core/auth_origin_model.go:145-238`).

---

## 6. AuthOrigins and new-login alert (transiently in `apis/record_helpers.go`)

Source `apis/record_helpers.go:595-674`, `core/auth_origin_model.go`, `core/auth_origin_query.go`; tests `apis/record_helpers_test.go:474-599`.

- Constants: max origins per record `maxAuthOrigins = 5` (`apis/record_helpers.go:597`).
- Runs only when auth response `AuthMethod != ""` and collection `AuthAlert.Enabled == true` (`apis/record_helpers.go:122`). Not run for refresh/impersonate/confirm endpoints (authMethod empty).
- Fingerprint:
  - `ip := e.RealIP()` (`core/event_request.go:40-75`; trusted proxy headers first parseable IP, else remote IP).
  - `userAgent := e.Request.UserAgent()`; if `len > 200` truncated to first 200 bytes + `"..."` (`apis/record_helpers.go:604-607`).
  - `fingerprint := security.MD5(ip + userAgent)` = lowercase hex MD5 (`tools/security/crypto.go:24-29`).
  - `alertInfo := fmt.Sprintf("%s - %s %s", types.NowDateTime().String(), ip, userAgent)` where DateTime string layout is `"2006-01-02 15:04:05.000Z"` UTC (`tools/types/datetime.go:11-12,100-106`).
- Load `FindAllAuthOriginsByRecord(record)` ordered `created DESC` (`core/auth_origin_query.go:9-26`).
- `isFirstLogin := len(origins) == 0`.
- Find existing origin with matching fingerprint; else instantiate `NewAuthOrigin` set collectionRef, recordRef, fingerprint.
- If `!isFirstLogin && currentOrigin.IsNew() && record.Email() != ""`, send alert mail:
  - `mailSent` buffered chan; timer 15s → error `"auth alert mail send wait timeout reached"`.
  - fire-and-forget `mails.SendRecordAuthAlert(app, record, alertInfo)`; wait up to 15s; error returned (so `recordAuthResponse` logs warning; origin is NOT saved if mail send fails because function returns early at `:656-658`).
- Prune: if `currentOrigin.IsNew() && len(origins) >= 5`, delete indices `len(origins)-1` down to `maxAuthOrigins-1` (4) inclusive (oldest entries; keeps newest 4 existing + new = 5) (`:661-670`; test 5 existing → after login old `"1"` removed, expected `["2","3","4","5",new]` `apis/record_helpers_test.go:489-499`).
- Save currentOrigin (create or update; triggers `OnRecordCreate/Update` events) (`:673`).
- First login records origin but sends no email; existing device updates existing origin and sends no email; new device (not first) sends once (`tests ...:474-599`).
- Storage `_authOrigins` (`migrations/1640988000_init.go:209-244`): fields `collectionRef`, `recordRef`, `fingerprint` (all text required system), created/updated; unique index `idx_authOrigins_unique_pairs` on `(collectionRef, recordRef, fingerprint)`; list/view/delete owner rule same pattern; created/updated. Validation via recordRefHooks: `collectionRef` required and must be auth collection; `recordRef` required and must exist in that collection (`core/auth_origin_model.go:145-163`; tests `core/auth_origin_model_test.go:213-275`).
- Password change deletes all auth origins for record (`core/auth_origin_model.go:113-139`; test `core/auth_origin_model_test.go:277-332`).
- Queries `core/auth_origin_query.go`: `FindAllAuthOriginsByRecord` DESC, `FindAllAuthOriginsByCollection` DESC, `FindAuthOriginById` limit 1, `FindAuthOriginByRecordAndFingerprint` hash exp `(collectionRef,recordRef,fingerprint)` limit 1, `DeleteAllAuthOriginsByRecord`.

---

## 7. Endpoint reference

All endpoints below return standard ApiError JSON on errors unless noted (section 1.3). Route ordering/middleware listed in section 1.1.

### 7.1 `GET /api/collections/{collection}/auth-methods`

Source `apis/record_auth_methods.go`; tests `apis/record_auth_methods_test.go`.

- No body, no auth required, no events fired (ExpectedEvents all 0).
- 404 for missing/non-auth collection.
- Response 200 shape (`apis/record_auth_methods.go:14-81,83-179`):

```json
{
  "password": {"identityFields": ["email", "username"], "enabled": true},
  "oauth2": {
    "providers": [
      {
        "name": "google",
        "displayName": "Google",
        "logo": "<svg ...>",
        "state": "30CharRandomAlnumString",
        "authURL": "https://accounts.google.com/o/oauth2/v2/auth?client_id=...&response_type=code&scope=...&state=...&code_challenge=...&code_challenge_method=S256&redirect_uri=",
        "authUrl": "<same as authURL (deprecated alias)>",
        "codeVerifier": "43CharRandomAlnumString",
        "codeChallenge": "base64url(sha256(codeVerifier)) without padding",
        "codeChallengeMethod": "S256"
      }
    ],
    "enabled": true
  },
  "mfa": {"enabled": true, "duration": 1800},
  "otp": {"enabled": true, "duration": 300},
  "authProviders": [
    {"name": "google", "displayName": "Google", "logo": "", "state": "...", "authURL": "...", "authUrl": "...", "codeVerifier": "...", "codeChallenge": "...", "codeChallengeMethod": "S256"}
  ],
  "usernamePassword": false,
  "emailPassword": true
}
```

Exact fields/behavior:
- `password.identityFields` initialized as empty non-nil slice `[]`; if `PasswordAuth.Enabled` then `enabled=true` and copy identityFields; if disabled leaves `[]` and `enabled=false` (`:89-107`). Legacy `emailPassword = Password.Enabled && contains(identityFields,"email")`, `usernamePassword = Password.Enabled && contains(identityFields,"username")` (`:66-69`).
- `otp`/`mfa`: always include `enabled` and `duration`; duration is 0 when disabled else configured seconds (`:96-115`).
- `oauth2.enabled` = collection.OAuth2.Enabled; `oauth2.providers` initialized empty non-nil slice (`:93-95,117-124`).
- For each provider config in stored order (`:125-174`):
  - `config.InitProvider()`; failure logs debug `"Failed to setup OAuth2 provider"` and skips provider (not error).
  - `name=config.Name`, `displayName=provider.DisplayName()` (fallback config.Name if empty), `logo=provider.Logo()` (SVG string), `state=security.RandomString(30)` (alnum A-Za-z0-9) (`tools/security/random.go:9-35`).
  - If provider name `"apple"`: add auth URL param `response_mode=form_post` (`apis/record_auth_methods.go:149-154`).
  - If `provider.PKCE()` true: `codeVerifier=RandomString(43)`; `codeChallenge=S256Challenge(verifier)` = URL-safe base64 SHA-256 with `=` trimmed (`tools/security/crypto.go:14-22`); method `"S256"`; add params `code_challenge`, `code_challenge_method` (`:156-164`). If false all three are empty strings (still present in JSON).
  - `authURL = provider.BuildAuthURL(state, urlOpts...) + "&redirect_uri="`. `BuildAuthURL` is `oauth2.Config.AuthCodeURL` using provider authURL, clientId, scopes, empty redirectURL, state; resulting query includes client_id, response_type=code, scope (space-joined when non-empty), state, optional PKCE params, optional response_mode, and empty `redirect_uri=` last (`:166-171`; base_provider test `tools/auth/base_provider_test.go:241-254`). `authUrl` set equal to `authURL` (deprecated compatibility field).
- Legacy `authProviders`: only populated if `OAuth2.Enabled`; cloned from `OAuth2.Providers` with `logo=""`; if oauth2 disabled `authProviders` remains JSON `null` (`:66-81,117-121`).

Rate-limit labels: `{collection.Name}:listAuthMethods`, `*:listAuthMethods`, default path labels (`apis/middlewares_rate_limit.go:73-110`; test `apis/record_auth_methods_test.go:70-102`).

### 7.2 `POST /api/collections/{collection}/auth-with-password`

Source `apis/record_auth_with_password.go`; tests `apis/record_auth_with_password_test.go`.

- Checks collection auth (404). If `!collection.PasswordAuth.Enabled` → 403 `"The collection is not configured to allow password authentication."` (`:23-25`).
- Request body fields:
  - `identity` string required, length 1..255.
  - `password` string required, length 1..255.
  - `identityField` string optional (empty passes length rule), length 1..255, must be in `collection.PasswordAuth.IdentityFields` else `validation_in_invalid` on `identityField` (`:102-121`).
- Bind error → 400 `"An error occurred while loading the submitted data."`; validate error → 400 `"An error occurred while validating the submitted data."` (`:28-33`).
- Sets request info context `password` (`:35`).
- Record lookup:
  - If explicit `identityField != ""`: `findRecordByIdentityField` requires field in identityFields and a single-column unique index for field (error → 500); searches `RecordQuery(collection).AndWhere(expr).Limit(1).One`; SQL:
    - if index column `Collate` equal-fold `"nocase"`: `[[<field>]] = {:identity} COLLATE NOCASE`
    - else `dbx.HashExp{field: value}` (`<field> = {:identity}`) (`:138-164`).
  - Else auto-detect over `collection.PasswordAuth.IdentityFields`: if >1 and first != `"email"`, stable-sort a clone to put `"email"` first; iterate in order; if name == `"email"` and `is.EmailFormat.Validate(identity) != nil`, skip DB lookup; else lookup; stop on first success (`:40-71`). This means a non-email identity field whose value looks like an email is tried only after email fails; email match can win first (`tests :216-265,655-691`).
  - `sql.ErrNoRows` ignored (record nil); other lookup errors → 500 default (`:73-76`).
  - Case sensitivity: controlled by unique index collation; tests explicit `username` case-sensitive fails 400, case-insensitive `nocase` succeeds; auto without explicit field same (`tests :558-653`).
- Fire `OnRecordAuthWithPasswordRequest` event `{Collection, Record, Identity, Password, IdentityField}` (`:78-86`, event struct `core/events.go:567-...`).
  - Default handler: if `Record == nil || !Record.ValidatePassword(Password)`: if nil, perform `dummyPasswordCheck`: finds any random existing record in collection limit 1 and calls `ValidatePassword("")` ignoring result (constant-time mitigation) (`:87-94,123-136`); returns **400** `"Failed to authenticate."` with raw error `"invalid login credentials"` and `data: {}` (`:93`; test `:111-126`).
  - Success: `RecordAuthResponse(e, Record, core.MFAMethodPassword = "password", nil)` (`:96`; method constant `core/mfa_model.go:13`). Runs auth response pipeline (AuthRule, MFA, enrich, alert).
- Status 200 success body `{token, record}`; 401 `{mfaId}` if MFA pending; 403 for AuthRule failure / disabled password auth; tests cover disabled, non-auth, invalid body/data, wrong password, valid identity fields, explicit field, case, MFA, rate limits.
- Rate labels: `{collection.Name}:authWithPassword`, `{collection.Name}:auth`, `*:authWithPassword`, `*:auth`, paths; tests `apis/record_auth_with_password_test.go:693-758`.

### 7.3 `POST /api/collections/{collection}/auth-refresh`

Source `apis/record_auth_refresh.go`; tests `apis/record_auth_refresh_test.go`.

- Middleware `RequireSameCollectionContextAuth("")`: requires valid auth token; path collection must match auth record collection id.
- Handler:
  - `record := e.Auth`; if nil (unreachable through middleware) → 404 `"Missing auth record context."` (`:10-13`).
  - event `RecordAuthRefreshRequestEvent{Collection, Record}`; trigger `OnRecordAuthRefreshRequest`.
  - Default handler (`:20-33`):
    1. `token := getAuthTokenFromRequest(e.RequestEvent)` (raw Authorization header parsed as section 3.3).
    2. `claims, _ := security.ParseUnverifiedJWT(token)`.
    3. If claim `refreshable` exists and `cast.ToBool(v)` true: `token, err = e.Record.NewAuthToken()`; error → 500 `"Failed to refresh auth token."`.
    4. Else keep original token (static/impersonate token `refreshable:false` returns same token).
    5. `recordAuthResponse(e.RequestEvent, e.Record, token, "", nil)` — empty authMethod means skips MFA and auth alert, but still triggers `OnRecordAuthRequest`, AuthRule check, enrich; meta nil.
- Status 200 `{token, record}`; supports `?expand=...` (unknown expand ignored/logged); tests `:57-85`; static token returns identical token `:86-108`; auth rule failure unverified onlyVerified → 403 after refresh request event `:109-123`; tx write check `:145-170`.
- Rate labels: `{collection.Name}:authRefresh`, `*:authRefresh`, paths (`tests :172-210`).

### 7.4 `POST /api/collections/{collection}/request-otp`

Source `apis/record_auth_otp_request.go`; tests `apis/record_auth_otp_request_test.go`.

- Collection auth else 404. If `!collection.OTP.Enabled` → 403 `"The collection is not configured to allow OTP authentication."` (`:17-25`).
- Body `email` required, length 1..255, valid email format (`:119-127`). Bind/validate errors standard 400 load/validate messages.
- Look up `FindAuthRecordByEmail(collection, email)`; ignore `sql.ErrNoRows`, other errors 500 (`:35-40`).
- Build event `RecordCreateOTPRequestEvent{Collection, Record (may nil), Password}` where `Password = security.RandomStringWithAlphabet(collection.OTP.Length, "1234567890")` (digits 0-9) (`:42-46`; alphabet `"1234567890"`).
- Trigger `OnRecordRequestOTPRequest`:
  - Default handler if `event.Record == nil`: writes **200** `{"otpId":"<GenerateDefaultRandomId()>"}` (15-char lowercase alnum random id) and returns an error `"missing or invalid <collection.Name> OTP auth record with email <email>"`; because JSON already written response remains 200, no OTP/mail created (`:51-58`; test `:79-98`, expects event fired, 0 email).
  - If record nonnil and **not dev mode** (`!e.App.IsDev()`): load `FindAllOTPsByRecord(record)` DESC; count non-expired according to `created > now - collection.OTP.DurationTime()`; when count exceeds 9 (10th non-expired encountered) set `otp = otps[0]` (most recently created) and log warning `"Too many OTP requests - reusing the last issued"`, break. Reuse means no new OTP saved and no email sent (`:60-86`; test 10 existing returns otps_9 latest created? `tests :212-249`; test 8 nonexpired+2 expired creates new `:99-166`).
  - If no reused OTP: create `core.NewOTP`, set `collectionRef = record.Collection().Id`, `recordRef = record.Id`, `password = event.Password` (bcrypt cost 8), `Save` (errors returned as-is); then fire-and-forget `mails.SendRecordOTP(originalApp, record, otp.Id, password)`; on send error logs and deletes the OTP (`:88-109`).
  - Return **200** `{"otpId":"<otp.Id>"}` after success transaction (`execAfterSuccessTx`) (`:111-113`). `otpId` default record id is 15 lowercase alnum chars.
- Rate label `requestOTP` (`tests :276-310`).
- Validation tests: empty body → 400 `data.email.code=validation_required` message `"Cannot be blank."`; invalid email → `validation_is_email`; malformed JSON → data `{}` (`tests :50-78`).

### 7.5 `POST /api/collections/{collection}/auth-with-otp`

Source `apis/record_auth_with_otp.go`; tests `apis/record_auth_with_otp_test.go`.

- Collection auth else 404; if `!collection.OTP.Enabled` → 403 `"The collection is not configured to allow OTP authentication."` (`:11-19`).
- Body: `otpId` required length 1..255; `password` required length 1..71 (`:106-115`). Tests: empty body both required; 256-char otpId and 72-char password both `validation_length_out_of_range` (`tests :56-84`).
- Sets RequestInfo context `otp` (`:29`).
- Pre-event validation block (all return **400** `"Invalid or expired OTP"` with `data: {}` and raw reason; deliberate generic error):
  1. `FindOTPById(form.OTPId)` error → missing.
  2. `event.OTP.CollectionRef() != collection.Id` → different collection.
  3. `event.OTP.HasExpired(collection.OTP.DurationTime())` (expiry uses `created` timestamp) → expired.
  4. `FindRecordById(event.OTP.CollectionRef(), event.OTP.RecordRef())` error → missing auth record.
  (`:35-54`; `core/otp_model.go:113-117`; tests `:86-191`).
- Manual rate limit **always enforced regardless of `settings.rateLimits.enabled`**: `checkRateLimit(e, "@pb_otp_"+record.Id, core.RateLimitRule{MaxRequests:5, Duration:180})`; client key is `e.RealIP()`; exceeded → **429** `"Too many attempts, please try again later with a new OTP."` with `data {}`. Checked before password validation; test shows 6th request for same record returns 429 even with correct password, across different OTP ids (`:56-64`; test `tests :579-644`).
- Verify OTP password with `event.OTP.ValidatePassword(form.Password)` (bcrypt cost 8); incorrect → 400 `"Invalid or expired OTP"` `data {}` (`:62-64`).
- Trigger `OnRecordAuthWithOTPRequest` with event `{Collection, Record, OTP}` (`:67`, event struct `core/events.go:544-554`).
  - Default handler first captures `otpId`, `otpSentTo := e.OTP.SentTo()`; deletes OTP via `App.Delete` (logs error but continues) to avoid double-delete hook on password change (`:68-76`).
  - If record is unverified AND `otpSentTo != ""` AND `record.Email() == otpSentTo`: set `Verified(true)`; if `!collection.MFA.Enabled` also `SetRandomPassword()` (30-char random, tokenKey refresh); save record and log error on failure. This happens before MFA outcome and even if auth will stop at MFA (`:78-98`; tests `:239-457`). If `sentTo` empty or differs, stays unverified.
  - Returns `RecordAuthResponse(e, record, core.MFAMethodOTP = "otp", nil)`; method `"otp"` (`:100`; constant `core/mfa_model.go:15`). Response 200 `{token, record}` no meta; if MFA required 401 `{mfaId}` (OTP deleted and verified update still persisted; tests `:193-237`).
- Rate labels: `authWithOTP`, `auth` (`tests :506-571`).

### 7.6 `POST /api/collections/{collection}/request-verification`

Source `apis/record_auth_verification_request.go`; tests `apis/record_auth_verification_request_test.go`.

- Collection auth else 404. If collection name `_superusers` → 400 `"All superusers are verified by default."` (`:16-24`).
- Body `email` required length 1..255 valid email (`:79-87`).
- Lookup `FindAuthRecordByEmail`; any error (including not found) → writes **204** no content and returns error; no event/mail; anti-enumeration (`:34-39`; test `:44-57` expects event 0).
- Resend key `"@limitVerificationEmail_" + record.Collection().Id + record.Id` (`:89-91`). If `!record.Verified() && app.Store().Has(resendKey)` → **204** and return error, no event/mail (`:41-46`; test `:94-120`).
- Trigger `OnRecordRequestVerificationRequest` `{Collection, Record}`:
  - If `record.Verified()` → 204 no email (`:54-56`; test `:58-74`).
  - Else fire-and-forget `mails.SendRecordVerification(app, record)` (creates verification token and sends template email); logs error if send fails; regardless of send result sets resend key in app.Store and schedules `time.AfterFunc(2*time.Minute, remove key)` (`:58-69`). Note store key set only inside goroutine after send attempt.
  - Returns **204** after success transaction (`:71-73`).
- No auth required. Rate labels `requestVerification` (`tests :146-180`).
- Default verification email link `.../_/#/auth/confirm-verification/{TOKEN}` (`core/collection_model_auth_templates.go:13-26`; test checks HTML contains `/auth/confirm-verification` `:88-92`).

### 7.7 `POST /api/collections/{collection}/confirm-verification`

Source `apis/record_auth_verification_confirm.go`; tests `apis/record_auth_verification_confirm_test.go`.

- Collection auth else 404. `_superusers` → 400 `"All superusers are verified by default."` (`:12-20`).
- Body `token` required + token checks during validation (`:69-109`):
  - `checkToken`: parse unverified JWT; claim `email` string nonempty else `validation_invalid_token_claims` (`"Missing email token claim."`); `FindAuthRecordByToken(v, TokenTypeVerification)` error or nil record → `validation_invalid_token` (`"Invalid or expired token."`); record collection id != path collection id → `validation_token_collection_mismatch`; `record.Email() != claimed email` → `validation_token_email_mismatch` (`:77-109`).
  - Bind/validate errors standard 400 load/validate messages.
- After validation, loads record again via `FindAuthRecordByToken(form.Token, TokenTypeVerification)`; error → 400 `"Invalid or expired verification token."` (`:32-35`).
- `wasVerified := record.Verified()`; trigger `OnRecordConfirmVerificationRequest` `{Collection, Record}`:
  - Default if `!wasVerified`: `SetVerified(true)`; if `!collection.PasswordAuth.Enabled` call `SetRandomPassword()` (resets password and tokenKey; test verifies old password no longer valid `:156-233`); `Save`; save error → 400 `"An error occurred while saving the verified state."` via firstApiError (`:45-58`). Unverified→verified upgrade triggers deletion of all ExternalAuths and tokenKey refresh only if external auths existed (`core/external_auth_model.go:140-176`; tests verify 2 external auths deleted `:102-154`).
  - Always removes verification resend key (`e.App.Store().Remove(getVerificationResendKey(e.Record))`) (`:60`).
  - Returns **204** after success tx (`:62-64`).
- Valid token for already verified record → 204, event fires, no update (`:235-246`). Token from collection without password auth login (`nologin` collection) works; password auth disabled triggers random password reset (`:156-233`, `:247-268`).
- Token is a JWT signed with record tokenKey + collection verificationToken.secret; after successful verification if tokenKey refreshed (random password or external auth cleanup) the verification token becomes invalid; otherwise a verification token may remain valid until expiry (no explicit one-time consumption tracked).
- Rate labels `confirmVerification` (`tests :296-335`).

### 7.8 `POST /api/collections/{collection}/request-password-reset`

Source `apis/record_auth_password_reset_request.go`; tests `apis/record_auth_password_reset_request_test.go`.

- Collection auth else 404. If `!collection.PasswordAuth.Enabled` → **400** `"The collection is not configured to allow password authentication."` (note 400, unlike OTP/password auth endpoints' 403) (`:22-24`; test `nologin` `:44-52`).
- Body `email` required length 1..255 valid email (`:76-84`).
- Lookup `FindAuthRecordByEmail`; any error → writes **204** and returns error, no event/mail (`:34-39`; test missing record 204 and 0 emails `:53-66`).
- Resend key `"@limitPasswordResetEmail_" + collectionId + recordId` (`:86-88`). If `Store().Has(resendKey)` → **204** and return error, no event/mail; no verified exemption (`:41-46`; test `:86-103`).
- Trigger `OnRecordRequestPasswordResetRequest` `{Collection, Record}`:
  - fire-and-forget `mails.SendRecordPasswordReset(app, record)`; if send error logs and **returns without setting resend key**; if success sets resend key and removes after 2 minutes (`:56-66`).
  - Returns **204** after success tx (`:68-70`).
- Default reset email link `.../_/#/auth/confirm-password-reset/{TOKEN}` (`core/collection_model_auth_templates.go:28-40`; test checks `/auth/confirm-password-reset` `:80-84`).
- Rate labels `requestPasswordReset` (`tests :130-163`).

### 7.9 `POST /api/collections/{collection}/confirm-password-reset`

Source `apis/record_auth_password_reset_confirm.go`; tests `apis/record_auth_password_reset_confirm_test.go`.

- Collection auth else 404.
- Body fields:
  - `token` string required + `checkToken` validation: `FindAuthRecordByToken(v, TokenTypePasswordReset)` error/nil → `validation_invalid_token` `"Invalid or expired token."`; record collection id mismatch → `validation_token_collection_mismatch` `"The provided token is for different auth collection."` (`:88-104`).
  - `password` required, length `min..255` where `min = collection password field Min if >0 else 1` (default field Min 8) (`:74-85`). Further collection password field validators (max 71 runes default, pattern, min actual) run on `Save` and can return `validation_min_text_constraint`/`validation_max_text_constraint`/`validation_invalid_format`.
  - `passwordConfirm` required, `validators.Equal(form.Password)` → `validation_values_mismatch` `"Values don't match."` (`:84`).
  - Bind error → 400 `"An error occurred while loading the submitted data."`; validate error → 400 `"An error occurred while validating the submitted data."` with all field errors (`:22-27`; tests empty data expects token/password/passwordConfirm required; expired token and bad password expects token invalid, password length out of range, passwordConfirm values mismatch `:40-55`).
- After validation loads record via `FindAuthRecordByToken(form.Token, TokenTypePasswordReset)`; error → `firstApiError(err, e.BadRequestError("Invalid or expired password reset token.", err))` (`:29-32`).
- Trigger `OnRecordConfirmPasswordResetRequest` `{Collection, Record}`:
  - `authRecord.SetPassword(form.Password)`.
  - If `!authRecord.Verified()`: parse unverified token; if parse ok AND `authRecord.Email() == tokenClaims["email"]`, `SetVerified(true)` (if email changed since token issuance, remains unverified) (`:40-48`; tests `:172-250`).
  - `Save`; error → `firstApiError(err, e.BadRequestError("Failed to set new password.", err))` (raw validation errors preserved in data for ApiError-wrapped reason? `firstApiError` returns first ApiError argument; `e.BadRequestError(..., err)` has `data` from validation error) (`:50-53`).
  - Remove resend key `"@limitPasswordResetEmail_"+collectionId+recordId` (`:55`).
  - Return **204** after success tx (`:57-59`).
- Password change invalidates all existing tokens via tokenKey refresh (tests verify old reset token rejected, old password invalid, new valid, external auths cleared when verified upgrade `:140-170`; verified user stays verified `:252-316`).
- Rate labels `confirmPasswordReset` (`tests :346-388`).

### 7.10 `POST /api/collections/{collection}/request-email-change`

Source `apis/record_auth_email_change_request.go`; tests `apis/record_auth_email_change_request_test.go`.

- Middleware `RequireSameCollectionContextAuth` runs before handler (401 missing token; 403 wrong collection/superuser/non-auth path; tests `:16-57`). Non-auth collection with no token returns 401 before 404.
- Handler checks collection auth (404) and `_superusers` → 400 `"All superusers can change their emails directly."` (`:12-20`).
- `record := e.Auth`; if nil → 401 `"The request requires valid auth record."` (`:22-25`).
- Body `newEmail` required, length 1..255, valid email, `NotIn(record.Email())` (`validation_not_in_invalid` `"Must not be in list."`), and `checkUniqueEmail`: `FindAuthRecordByEmail(collection, v)` returns record with different ID → `validation_invalid_new_email` `"Invalid new email address."` (`:61-91`). Note: if `FindAuthRecordByEmail` returns same record ID (case-insensitive match?) error not returned here.
- Trigger `OnRecordRequestEmailChangeRequest` `{Collection, Record, NewEmail}`:
  - `mails.SendRecordChangeEmail(e.App, e.Record, e.NewEmail)` synchronously (creates emailChange token with newEmail and sends to newEmail); error → `firstApiError(err, e.BadRequestError("Failed to request email change.", err))` (`:41-44`).
  - Return **204** after success tx (`:46-48`).
- Email template link `.../_/#/auth/confirm-email-change/{TOKEN}` (`core/collection_model_auth_templates.go:42-54`); mail To is the new email address, event Meta `{token, newEmail}` (`mails/record.go:219-237`).
- Rate labels `requestEmailChange` (`tests :149-189`).

### 7.11 `POST /api/collections/{collection}/confirm-email-change`

Source `apis/record_auth_email_change_confirm.go`; tests `apis/record_auth_email_change_confirm_test.go`.

- Collection auth else 404; `_superusers` → 400 `"All superusers can change their emails directly."` (`:11-19`).
- Body fields:
  - `token` required + `checkToken` (calls `parseToken`).
  - `password` required length 1..100 + `checkPassword` (`:71-95`).
- `parseToken` (`:97-122`):
  1. `ParseUnverifiedJWT(token)`; claim `newEmail` string must be non-empty else `validation_invalid_token_payload` `"Invalid token payload - newEmail must be set."`.
  2. `FindAuthRecordByToken(token, TokenTypeEmailChange)` error → `validation_invalid_token` `"Invalid or expired token."`.
  3. record collection id != path collection id → `validation_token_collection_mismatch` `"The provided token is for different auth collection."`.
  4. `FindAuthRecordByEmail(collection, newEmail)`; if no error (any record exists with new email, including maybe same record) → `validation_invalid_token_email` `"The new email address is invalid."`.
  5. Returns record, newEmail.
- `checkPassword`: calls `parseToken`; if record nil or `!record.ValidatePassword(v)` → `validation_invalid_password` `"Missing or invalid auth record password."` (`:83-95`; test wrong password `:79-93`).
- Bind/validate errors standard 400 load/validate; tests empty data token/password required; expired token `validation_invalid_token`; non-emailChange token `validation_invalid_token_payload` (`:25-76`).
- After validation calls `parseToken` again; error → 400 `"Invalid or expired token."` (`:29-32`).
- Trigger `OnRecordConfirmEmailChangeRequest` `{Collection, Record, NewEmail}`:
  - `SetEmail(NewEmail)`, `SetVerified(true)`, `Save`; error → `firstApiError(err, e.BadRequestError("Failed to confirm email change.", err))`; **204** after success tx (`:40-50`).
  - Email change triggers tokenKey refresh; verified upgrade triggers externalAuth cleanup if applicable (tests verify old external auths cleared `:114-158`; test token in different collection `validation_token_collection_mismatch` `:162-175`).
- Rate labels `confirmEmailChange` (`tests :204-244`).

### 7.12 `POST /api/collections/{collection}/impersonate/{id}`

Source `apis/record_auth_impersonate.go`; tests `apis/record_auth_impersonate_test.go`.

- Middleware `RequireSuperuserAuth` (`apis/record_auth.go:69`): 401 no token; 403 valid non-superuser token (`tests :16-44` expects 401 unauthorized, 403 user token even same ID and superuser collection? Test "different user" and "same user" both 403 because token from users collection not `_superusers`).
- Handler rechecks `e.HasSuperuserAuth()` → 403 default (`:13-15`).
- Collection path must be auth collection else 404 (`:17-20`).
- Find target record by `id` path param in target collection; not found → 404 default `"The requested resource wasn't found."` (`:22-25`).
- Body optional:
  - `duration` int64 seconds; validation `Min(0)` only (negative → validation error on `duration`; test `:70-83`). Empty body treated as duration 0 (0 falls back to collection authToken duration).
  - Bind error → 400 `"An error occurred while loading the submitted data."`; validate error → 400 `"An error occurred while validating the submitted data."` (`:27-33`).
- Generate static auth token: `record.NewStaticAuthToken(time.Duration(duration)*time.Second)`; error → 500 `"Failed to generate static auth token"` (`:35-38`). Static token has `type:"auth"`, target record `id` and `collectionId`, `refreshable:false`, exp = now + duration or collection authToken duration if duration <=0 (section 3.1).
- Call `recordAuthResponse(e, record, token, "", nil)` (`:40`): authMethod empty → no MFA check and no login alert/auth origin; AuthRule check, superuser IP whitelist (target may not superuser), enrich, `OnRecordAuthRequest`, `OnRecordEnrich`; 200 `{token, record}` no meta. Hidden fields remain hidden for non-superuser target; `password`/`tokenKey` always removed (`tests :52-68`).
- Impersonation token cannot be refreshed: `auth-refresh` sees `refreshable:false` and returns same token (`apis/record_auth_refresh.go:23-31`).
- No rate-limit wrapper on route (`apis/record_auth.go:69`).
- Tests: superuser can impersonate, valid custom duration 100 succeeds (`:85-103`).

---

## 8. OAuth2 authentication details

Source `apis/record_auth_with_oauth2.go`, `apis/record_auth_with_oauth2_redirect.go`, `tools/auth/*`; tests `apis/record_auth_with_oauth2_test.go`, `apis/record_auth_with_oauth2_redirect_test.go`.

### 8.1 `POST /api/collections/{collection}/auth-with-oauth2`

- Collection auth else 404. If `!collection.OAuth2.Enabled` → 403 `"The collection is not configured to allow OAuth2 authentication."` (`:30-38`).
- If request has existing `e.Auth` from same collection, remember `fallbackAuthRecord` (`:40-43`).
- Sets request info context `oauth2` before binding (`:45`).
- Request body fields (`:177-200`):
  - `createData`: object map[string]any optional (used only when creating new auth record).
  - `provider`: string required, `validation.Length(0,100)` (max 100), custom check must exist in `collection.OAuth2.GetProviderConfig(provider)` else `validation_invalid_provider` (`:202-219`).
  - `code`: string required (no length max).
  - `codeVerifier`: string optional (PKCE verification).
  - `redirectURL`: string optional; deprecated `redirectUrl` accepted as fallback if `redirectURL==""` with warning log `"redirectUrl body param is deprecated..."` (`:53-56,193-199`).
- Bind error → 400 `"An error occurred while loading the submitted data."`; validation error → 400 same message with field data (`:49-60`). Tests missing/disabled provider expect provider/code errors, not codeVerifier/redirectURL (`tests :82-120`).
- Provider config missing (should not occur after validation) → 500 `"Missing or invalid provider config."`; `InitProvider` error → `firstApiError(err, e.InternalServerError("Failed to init provider "+provider, err))` (`:65-74`).
- Context: `context.WithTimeout(request context, 30*time.Second)` (`:76-80`); `provider.SetContext(ctx)`, `provider.SetRedirectURL(form.RedirectURL)`.
- PKCE: if `provider.PKCE()` true, append token-exchange option `code_verifier = form.CodeVerifier` (even empty) (`:82-87`). Auth-methods generated verifier/challenge when provider PKCE true.
- `provider.FetchToken(form.Code, opts...)`; error → 400 `"Failed to fetch OAuth2 token."` via firstApiError (`:88-92`).
- `provider.FetchAuthUser(token)`; error → 400 `"Failed to fetch OAuth2 user."` (`:94-98`).
- Apple name workaround: if `form.Provider == "apple"` and `authUser.Name == ""`: look up `app.Store().Get("@redirect_name_"+form.Code)`; if string, remove key and assign `authUser.Name = name`; else debug log `"Missing or already removed Apple user's name"`. For non-Apple key untouched (`:100-111`; tests `:1962-2054`).
- ExternalAuth lookup `FindFirstExternalAuthByExpr(dbx.HashExp{"collectionRef": collection.Id, "provider": form.Provider, "providerId": authUser.Id})` (query excludes empty providerId, order `created DESC`, limit 1) (`:115-123`; `core/external_auth_query.go:46-63`):
  - if found: load auth record by `externalAuthRel.RecordRef()` in collection; if missing error returned directly (likely 404? error from FindRecordById not wrapped; returned as-is → ApiError? In handler return err; router ToApiError maps NoRows to 404).
  - else if `fallbackAuthRecord != nil` same collection: use it.
  - else if `authUser.Email != ""`: `FindAuthRecordByEmail(collection.Id, authUser.Email)`; ignore sql.ErrNoRows leaving nil; other error 500 `"Failed OAuth2 auth record check."`.
  - else authRecord nil (will create new).
- Trigger `OnRecordAuthWithOAuth2Request` event fields: `ProviderName`, `ProviderClient` (auth.Provider), `OAuth2User` (*auth.AuthUser), `CreateData`, `Record` (may nil), `IsNewRecord = authRecord == nil` (`:144-152`, event struct `core/events.go:575-...`).
- Default handler:
  1. `oauth2Submit(e, externalAuthRel)`; errors wrapped `firstApiError(err, e.BadRequestError("Failed to authenticate.", err))` (`:154-157`).
  2. Build `meta`: marshal `e.OAuth2User` to JSON and unmarshal into `map[string]any`; set `meta["isNew"] = e.IsNewRecord` (`:159-169`). `AuthUser.MarshalJSON` sets legacy `avatarUrl = avatarURL` (`tools/auth/auth.go:141-176`). Thus meta fields: `expiry`, `rawUser`, `id`, `name`, `username`, `avatarURL`, `avatarUrl`, `accessToken`, `refreshToken`, `email`, plus `isNew`.
  3. `RecordAuthResponse(e, e.Record, core.MFAMethodOAuth2 = "oauth2", meta)` (`:171`; method constant `core/mfa_model.go:14`). Response 200 `{token, record, meta}`; MFA pending → 401 `{mfaId}` (meta/token absent).
- `oauth2Submit` transaction (`:258-401`):
  - If `e.Record == nil` (create new):
    - superuser collection → error `"superusers are not allowed to sign-up with OAuth2"`.
    - `payload = maps.Clone(e.CreateData)` or `{}`.
    - If payload `email` is absent/non-string/empty string (`v,_ := payload["email"].(string); v == ""`, note only checks string): set `payload["email"] = e.OAuth2User.Email` (even empty/possibly invalid; record validator will decide).
    - Mapped fields only when key is NOT already present in payload AND mapping non-empty:
      - Id → `OAuth2User.Id`
      - Name → `OAuth2User.Name`
      - Username → `OAuth2User.Username` **only if** `oldCanAssignUsername` returns true: mapped field exists; if text field, `ValidatePlainValue(username)` must pass its field pattern/min/max; if a single-column unique index exists on field, check uniqueness case-insensitively if collate nocase else exact; any collision → false skip assign (`:222-256,279-291`).
      - AvatarURL → only if `OAuth2User.AvatarURL != ""`: if mapped field exists and type `file`: download via `safeFileFromURL` (10s timeout, `safeHTTPClient` rejects loopback/unspecified/private/link-local/multicast IPs and DNS rebinding via dial control; client timeout 180s; read limit `DefaultMaxBodySize`; status 2xx/3xx; filename `path.Base(url)`), on download error logs warning and does not assign; otherwise assign URL string to payload (`:292-317`; tests `:1377-1638` incl. local URL download rejected).
    - `sendOAuth2RecordCreateRequest`: builds internal request `POST /api/collections/<collection.Name>/records` with payload, processed via `processInternalRequest` with `RequestInfoContextOAuth2`; expects resulting status 200 and non-nil created record else error `"failed to create OAuth2 auth record"`. This runs normal record create API rules/validation/hooks (`OnRecordCreateRequest`, etc.) (`:403-425`; tests validation errors propagate: form auth field validator failure `verified` mismatch stops before record validation `:1078-1133`; record field validator errors email/rel/file `:1135-1193`).
    - Set `e.Record = createdRecord`; if `record.Email() == OAuth2User.Email && !record.Verified()` → `SetVerified(true)` and `Save` (marks verified even when both emails are empty; test creating user with no email expects verified true `:1003-1077`). Note `SetVerified` update triggers external auth cleanup only if old record was unverified and external auths exist (none for new).
  - Else existing record:
    - `isLoggedAuthRecord := e.Auth != nil && e.Auth.Id == e.Record.Id && e.Auth.Collection().Id == e.Record.Collection().Id`.
    - If `!isLoggedAuthRecord && !e.Record.Verified()`: `SetRandomPassword()` (new random password + tokenKey refresh; pre-hijacking protection); mark needUpdate (`:340-346`).
    - If `!e.Record.Verified()`: delete all ExternalAuths by record (`DeleteAllExternalAuthsByRecord`); set `optExternalAuth = nil` so relation recreated below; protects pre-hijacking with other OAuth links (`:348-362`).
    - If `record.Email() == "" && OAuth2User.Email != ""`: set email; needUpdate.
    - If `!record.Verified() && (record.Email() == "" || record.Email() == OAuth2User.Email)`: set verified true; needUpdate.
    - If needUpdate: `Save` (email change/password change triggers tokenKey refresh; verified upgrade triggers externalAuth cleanup hook) (`:364-384`).
    - Tests: existing unverified linked user with no authUser email → verified stays false (`:122-294` test expectation `"verified":false`); existing unverified record matched by email authUser.Email → becomes verified and old password reset (`:397-534`); verified existing remains verified/password unchanged (`:295-396`); fallback logged user cases (`:656-1002`); pre-created unverified user with different OAuth user email stays unverified (`:656-761`); fallback without email gets OAuth email and verified (`:762-889`).
  - Relation creation: if `optExternalAuth == nil`, create `core.NewExternalAuth`, set collectionRef/recordRef/provider/providerId, save; error wrapped `"failed to save linked rel: %w"` (`:386-397`).
- Rate labels `authWithOAuth2`, `auth` (`tests :2059-2124`).

### 8.2 OAuth2 redirect flow

Sources `apis/record_auth_with_oauth2_redirect.go`; tests `apis/record_auth_with_oauth2_redirect_test.go`.

- Routes: `GET /api/oauth2-redirect`, `POST /api/oauth2-redirect`, `POST /api/oauth2-redirect/confirm` (`apis/record_auth.go:12-19`). GET/POST redirect have `SkipSuccessActivityLog` because URL contains sensitive code.
- `OAuth2RedirectData` fields: `state` form/json, `code` form/json, `error` form/json `omitempty`, `user` form only for Apple serialized name (`json:"-"`) (`:22-29`).
- GET handler reads query params `state`, `code`, `error` only; POST uses `BindBody(&data)` (handles `application/x-www-form-urlencoded` form_post from Apple and JSON); bind failure logs warning and returns failure redirect (`:31-44`).
- `state == ""` → failure redirect (**400** HTML `"Authentication failed"`) (`:46-49`).
- Client lookup: `app.SubscriptionsBroker().ClientById(data.State)`. If error, `client.IsDiscarded()`, or `!client.HasSubscription("@oauth2")` → failure redirect (`:51-55`). **The `state` must be the realtime client id of a live connection subscribed to topic `@oauth2`**; server does not maintain a separate nonce store; `auth-methods` generated state is a random 30-char alphanumeric value meant to be used as state/client id (UNVERIFIED exactly how official JS SDK maps it, but server requirement is client id + `@oauth2` subscription).
- If `code != "" && error == ""`:
  - Apple user name: if `data.AppleUser != ""`, call `parseAndStoreAppleRedirectName(app, "@redirect_name_"+data.Code, AppleUser)`. Function checks key length >1000 → error `"nameKey is too large"` (test 986-char code rejected, 985 accepted); parses JSON `{"name":{"firstName":...,"lastName":...}}`; full name = first + " " + last; truncates to 150 chars; `TrimSpace`; if nonempty stores in app.Store for 1 minute via `time.AfterFunc`. Errors logged warning only (`:57-70,202-242`; tests `:286-356`).
  - XSRF confirmation check: `connectionIP, _ := client.Get(RealtimeClientIPKey)`; if nonempty and `e.RealIP() != connectionIP`: generate random 50-char key (alnum), `client.Set(key, data)`, return confirmation HTML **200** with title `"Confirm authentication"` / form `action="/api/oauth2-redirect/confirm" method="POST"` hidden `state`, hidden key value button `"Confirm authentication"` and `"Cancel authentication"` button (no window.close) (`:72-81,176-189`; test `:357-424`). Custom registered clients without `RealtimeClientIPKey` skip check (backward compat).
  - If same IP or skipped check → `endOAuth2RedirectClient(e, client, data)` (`:84`).
- `endOAuth2RedirectClient` (`:130-152`):
  - `defer client.Unsubscribe("@oauth2")`.
  - JSON marshal data (AppleUser omitted) and send `subscriptions.Message{Name:"@oauth2", Data: JSON}` to client channel.
  - Always unsubscribe @oauth2 and send message even error/no-code.
  - If `data.Error != "" || data.Code == ""`: log warning and return **400** HTML `"Authentication failed"` (`oauth2FailureRedirect` `:154-163`).
  - Else return **200** HTML `"Authentication completed"` (`oauth2SuccessRedirect` `:165-174`).
  - Both success/failure HTML include `<script>window.close()</script>`; page titles from `systemui` templates (no-UI build omits stylesheet link; tests `:133-250`).
- `POST /api/oauth2-redirect/confirm` (`:87-128`):
  - Body `{state, key}` via BindBody; bind error → failure redirect 400.
  - Client lookup `ClientById(state)`; invalid/discarded/no `@oauth2` subscription → failure redirect 400.
  - Manual rate limit `checkRateLimit(e, "@pb_oauth2_confirm_"+state, {MaxRequests:3, Duration:180})` (always active regardless global rate limits); if exceeded sets `clientData.Error = "Too many attempts, please try again later."` and ends client (sends message, unsubscribes, failure HTML 400); logs warn.
  - If `key == ""` (cancel): `clientData.Error = "Cancelled authentication."`.
  - Else look up `client.Get(key).(OAuth2RedirectData)`; if type assertion fails: `clientData.Error = "Missing or invalid OAuth2 client data."`; else use stored data.
  - `clientData.State` always set to requested state.
  - `endOAuth2RedirectClient` sends message and returns success/failure HTML.
  - Tests confirm, cancel, invalid key, missing client, discarded client, rate limit; all expect 200/400 HTML and @oauth2 unsubscribed (`tests :427-538`).
- Default email link routes in templates use frontend `/_/#/auth/confirm-.../{token}`; UI confirm pages call API endpoints using token payload's `collectionId` (`ui/src/auth/pageConfirmVerification.js:1-70`, etc.).

### 8.3 OAuth2 provider interface and defaults

`auth.Provider` interface methods: Logo, Order, Context/SetContext, PKCE/SetPKCE, DisplayName/SetDisplayName, Scopes/SetScopes, ClientId/SetClientId, ClientSecret/SetClientSecret, RedirectURL/SetRedirectURL, AuthURL/SetAuthURL, TokenURL/SetTokenURL, UserInfoURL/SetUserInfoURL, Extra/SetExtra (returns shallow clone in BaseProvider), Client(token), BuildAuthURL, FetchToken, FetchRawUserInfo, FetchAuthUser (`tools/auth/auth.go:34-131`; `tools/auth/base_provider.go:140-163`).

- `BaseProvider.BuildAuthURL(state, opts...)` = `oauth2Config().AuthCodeURL(state, opts...)` (`base_provider.go:150-153`).
- `FetchToken` = `oauth2Config().Exchange(ctx, code, opts...)` (`:155-158`).
- `FetchRawUserInfo` GETs `userInfoURL` with OAuth2-authenticated client; response status >=400 returns error `"failed to fetch OAuth2 user profile via <url> (<status>):\n<body>"` (`:165-201`).
- `oauth2Config` uses RedirectURL, ClientID, ClientSecret, Scopes, Endpoint{AuthURL,TokenURL} (`:203-215`).
- AuthUser JSON shape (`tools/auth/auth.go:141-164`):

```json
{
  "expiry": "2026-01-01 00:00:00.000Z",
  "rawUser": {},
  "id": "provider-user-id",
  "name": "John Doe",
  "username": "john",
  "avatarURL": "https://example.com/avatar.png",
  "accessToken": "...",
  "refreshToken": "...",
  "email": "user@example.com",
  "avatarUrl": "https://example.com/avatar.png"
}
```

- Providers registered in `auth.Providers` map by name; `NewProviderByName(name)` error `"missing provider <name>"` (`tools/auth/auth.go:19-29`). Test asserts total registered keys = **32** (`tools/auth/auth_test.go:10-16`).

### 8.4 Built-in OAuth2 providers table

All rows from each provider's `New*Provider()` defaults (`tools/auth/<file>.go`); `order` is provider `Order()`, used by admin UI collection provider list (`apis/collection.go:232`), not sorted by auth-methods response. Scope empty means no default `scope` param. Logo is embedded SVG string; not reproduced.

| # | Name (key) | DisplayName | PKCE default | Default scopes | Auth URL | Token URL | UserInfo URL | Source |
|---|---|---|---|---|---|---|---|---|
| 1 | `apple` | Apple | true | `name`, `email` | `https://appleid.apple.com/auth/authorize` | `https://appleid.apple.com/auth/token` | none (id_token verified via JWKS `https://appleid.apple.com/auth/keys`; requires exp, iat, iss `https://appleid.apple.com`, aud clientId; email if `email_verified` truthy) | `tools/auth/apple.go:33-70,72-149` |
| 2 | `google` | Google | true | `https://www.googleapis.com/auth/userinfo.profile`, `https://www.googleapis.com/auth/userinfo.email` | `https://accounts.google.com/o/oauth2/v2/auth` | `https://oauth2.googleapis.com/token` | `https://www.googleapis.com/oauth2/v3/userinfo` | `tools/auth/google.go:26-41` |
| 3 | `microsoft` | Microsoft | true | `User.Read` (+ `openid` appended if Extra `idTokenEmailClaim` nonempty) | `https://login.microsoftonline.com/common/oauth2/v2.0/authorize` | `https://login.microsoftonline.com/common/oauth2/v2.0/token` | `https://graph.microsoft.com/v1.0/me` | `tools/auth/microsoft.go:32-58,60-102` |
| 4 | `yandex` | Yandex | true | `login:email`, `login:avatar`, `login:info` | `https://oauth.yandex.com/authorize` | `https://oauth.yandex.com/token` | `https://login.yandex.ru/info` | `tools/auth/yandex.go:29-41` |
| 5 | `facebook` | Facebook | true | `email` | `https://www.facebook.com/v3.2/dialog/oauth` | `https://graph.facebook.com/v3.2/oauth/access_token` | `https://graph.facebook.com/me?fields=name,email,picture.type(large)` | `tools/auth/facebook.go:27-39` |
| 6 | `instagram2` | Instagram | true | `instagram_business_basic` | `https://www.instagram.com/oauth/authorize` | `https://api.instagram.com/oauth/access_token` | `https://graph.instagram.com/me?fields=id,username,account_type,user_id,name,profile_picture_url,followers_count,follows_count,media_count` | `tools/auth/instagram.go:26-38` |
| 7 | `github` | GitHub | true | `read:user`, `user:email` | `https://github.com/login/oauth/authorize` | `https://github.com/login/oauth/access_token` | `https://api.github.com/user` | `tools/auth/github.go:29-40` |
| 8 | `gitlab` | GitLab | true | `read_user` | `https://gitlab.com/oauth/authorize` | `https://gitlab.com/oauth/token` | `https://gitlab.com/api/v4/user` | `tools/auth/gitlab.go:28-39` |
| 9 | `bitbucket` | Bitbucket | false | `account` | `https://bitbucket.org/site/oauth2/authorize` | `https://bitbucket.org/site/oauth2/access_token` | `https://api.bitbucket.org/2.0/user` | `tools/auth/bitbucket.go:28-39` |
| 10 | `gitee` | Gitee | true | `user_info`, `emails` | `https://gitee.com/oauth/authorize` | `https://gitee.com/oauth/token` | `https://gitee.com/api/v5/user` | `tools/auth/gitee.go:29-40` |
| 11 | `gitea` | Gitea/Forgejo | true | `read:user`, `user:email` | `https://gitea.com/login/oauth/authorize` | `https://gitea.com/login/oauth/access_token` | `https://gitea.com/api/v1/user` | `tools/auth/gitea.go:30-41` |
| 12 | `discord` | Discord | true | `identify`, `email` | `https://discord.com/api/oauth2/authorize` | `https://discord.com/api/oauth2/token` | `https://discord.com/api/users/@me` | `tools/auth/discord.go:29-40` |
| 13 | `twitter` | X/Twitter | true | `users.read`, `users.email`, `tweet.read` | `https://x.com/i/oauth2/authorize` | `https://api.x.com/2/oauth2/token` | `https://api.x.com/2/users/me?user.fields=id,name,username,profile_image_url,confirmed_email` | `tools/auth/twitter.go:26-43` |
| 14 | `kakao` | Kakao | true | `account_email`, `profile_nickname`, `profile_image` | `https://kauth.kakao.com/oauth/authorize` | `https://kauth.kakao.com/oauth/token` | `https://kapi.kakao.com/v2/user/me` | `tools/auth/kakao.go:28-39` |
| 15 | `vk` | ВКонтакте | false | `email` | `https://oauth.vk.com/authorize` | `https://oauth.vk.com/access_token` | `https://api.vk.com/method/users.get?fields=photo_max,screen_name&v=5.131` | `tools/auth/vk.go:35-46` |
| 16 | `linear` | Linear | false | `read` | `https://linear.app/oauth/authorize` | `https://api.linear.app/oauth/token` | `https://api.linear.app/graphql` (POST GraphQL) | `tools/auth/linear.go:31-42,95-110` |
| 17 | `notion` | Notion | true | none | `https://api.notion.com/v1/oauth/authorize` | `https://api.notion.com/v1/oauth/token` | `https://api.notion.com/v1/users/me` (header `Notion-Version: 2022-06-28`) | `tools/auth/notion.go:27-37,90-101` |
| 18 | `monday` | monday.com | true | `me:read` | `https://auth.monday.com/oauth2/authorize` | `https://auth.monday.com/oauth2/token` | `https://api.monday.com/v2` (POST GraphQL) | `tools/auth/monday.go:29-40,94-109` |
| 19 | `lark` | Lark | true | none | `https://accounts.feishu.cn/open-apis/authen/v1/authorize` | `https://open.feishu.cn/open-apis/authen/v2/oauth/token` | `https://open.feishu.cn/open-apis/authen/v1/user_info` | `tools/auth/lark.go:26-42` |
| 20 | `box` | Box | true | `root_readonly` | `https://account.box.com/api/oauth2/authorize` | `https://api.box.com/oauth2/token` | `https://api.box.com/2.0/users/me` | `tools/auth/box.go:27-38` |
| 21 | `spotify` | Spotify | true | `user-read-private` | `https://accounts.spotify.com/authorize` | `https://accounts.spotify.com/api/token` | `https://api.spotify.com/v1/me` | `tools/auth/spotify.go:27-43` |
| 22 | `trakt` | Trakt | true | none | `https://trakt.tv/oauth/authorize` | `https://api.trakt.tv/oauth/token` | `https://api.trakt.tv/users/settings` | `tools/auth/trakt.go:27-38` |
| 23 | `twitch` | Twitch | true | `user:read:email` | `https://id.twitch.tv/oauth2/authorize` | `https://id.twitch.tv/oauth2/token` | `https://api.twitch.tv/helix/users` | `tools/auth/twitch.go:29-40` |
| 24 | `patreon` | Patreon | true | `identity`, `identity[email]` | `https://www.patreon.com/oauth2/authorize` | `https://www.patreon.com/api/oauth2/token` | `https://www.patreon.com/api/oauth2/v2/identity?fields%5Buser%5D=full_name,email,vanity,image_url,is_email_verified` | `tools/auth/patreon.go:27-39` |
| 25 | `strava` | Strava | true | `profile:read_all` | `https://www.strava.com/oauth/authorize` | `https://www.strava.com/api/v3/oauth/token` | `https://www.strava.com/api/v3/athlete` | `tools/auth/strava.go:27-40` |
| 26 | `wakatime` | WakaTime | true | `email` | `https://wakatime.com/oauth/authorize` | `https://wakatime.com/oauth/token` | `https://wakatime.com/api/v1/users/current` | `tools/auth/wakatime.go:26-37` |
| 27 | `livechat` | LiveChat | true | none | `https://accounts.livechat.com/` | `https://accounts.livechat.com/token` | `https://accounts.livechat.com/v2/accounts/me` | `tools/auth/livechat.go:26-37` |
| 28 | `mailcow` | mailcow | true | `profile` | **empty default** (must configure) | **empty default** (must configure) | **empty default** (must configure) | `tools/auth/mailcow.go:28-38` |
| 29 | `planningcenter` | Planning Center | true | `people` | `https://api.planningcenteronline.com/oauth/authorize` | `https://api.planningcenteronline.com/oauth/token` | `https://api.planningcenteronline.com/people/v2/me` | `tools/auth/planningcenter.go:27-38` |
| 99 | `oidc`, `oidc2`, `oidc3` (3 keys, same factory) | OIDC | true | `openid`, `email`, `profile` | **empty default** (configure `authURL`) | **empty default** (configure `tokenURL`) | **empty default** (optional; if empty read id_token claims) | `tools/auth/oidc.go:27-70` |

Provider-specific notes:
- Facebook `github` constants come from `golang.org/x/oauth2/facebook` (`v3.2`) and `github` (`endpoints.GitHub`); provider files import those packages (`facebook.go:9`, `github.go:11`). Other endpoint constants match `golang.org/x/oauth2/endpoints`/packages (`kakao`, `microsoft`, `patreon`, `spotify`, `twitch`, `vk`, `yandex`).
- OIDC Extra options: `jwksURL` (optional signature verification of id_token via JWKS), `issuers` (optional string slice allowlist for `iss`); id_token validation uses `jwt.WithIssuedAt()`, leeway `PB_ID_TOKEN_LEEWAY` env seconds default 5 minutes, `jwt.WithAudience(provider.clientId)`; requires nonempty id_token if no userInfoURL; fields `sub`→id, `name`, `preferred_username`→username, `picture`→avatarURL, email only if `email_verified` casts true (`tools/auth/oidc.go:20-37,120-188`).
- Apple id_token validation requires expiration (`jwt.WithExpirationRequired`), issuer exact `https://appleid.apple.com`, audience clientId, signature checked against Apple JWKS; email only if `email_verified` truthy; name normally absent, filled by redirect Apple `user` workaround (`tools/auth/apple.go:72-149`).
- Microsoft Extra `idTokenEmailClaim` values: `"any_verified"` (verified_primary_email fallback verified xms_edov email), `"verified_primary_email"`, `"email_and_xms_edov"`, `"email"`, default uses Graph `mail` field (`tools/auth/microsoft.go:53-143`).
- Providers with custom API calls: Linear GraphQL POST, Monday GraphQL POST, Notion version header (`tools/auth/linear.go:95-110`, `monday.go:94-109`, `notion.go:90-101`). Other providers implement `FetchAuthUser` mapping raw fields into `AuthUser`; `email` is only populated when provider verifies/has verified it (comments in per-provider files; e.g. Google, GitHub).

---

## 9. System collections for auth state

All system collections are `System=true`; seeded in `migrations/1640988000_init.go`; hooks registered in `registerBaseHooks` (`core/base.go:1547-1551`).

### 9.1 `_otps`

Source `migrations/1640988000_init.go:159-207`, `core/otp_model.go`, `core/otp_query.go`.

| Field | Type | Constraints |
|---|---|---|
| `collectionRef` | Text | system, required |
| `recordRef` | Text | system, required |
| `password` | PasswordField | system, hidden, required, Cost 8 |
| `sentTo` | Text | system, hidden (empty allowed) |
| `created` | Autodate | system, OnCreate |
| `updated` | Autodate | system, OnCreate+OnUpdate |

- Index: non-unique `idx_otps_collectionRef_recordRef` on `collectionRef, recordRef`.
- Rules: List/View `@request.auth.id != '' && recordRef = @request.auth.id && collectionRef = @request.auth.collectionId`; delete nil.
- Proxy accessors: `CollectionRef`, `RecordRef`, `SentTo`, `Created`, `Updated`; `HasExpired(maxElapsed) = time.Since(Created().Time()) > maxElapsed` (`core/otp_model.go:69-117`).
- `PreValidate` requires proxy record collection name `_otps` (`:49-57`). Validation hook `recordRefHooks[*OTP](app, "_otps", CollectionTypeAuth)` adds required `collectionRef` (must be auth collection) and required `recordRef` (must exist in collection) (`core/auth_origin_model.go:145-163`; tests `core/otp_model_test.go:300-363`).
- Queries: `FindAllOTPsByRecord`/`ByCollection` `ORDER BY created DESC`; `FindOTPById` limit1; `DeleteAllOTPsByRecord` loops delete; `DeleteExpiredOTPs` loops auth collections, deletes `created < now - collection.OTP.DurationTime()` even if OTP disabled (`core/otp_query.go:11-117`).
- Cron `__pbOTPCleanup__` hourly `0 * * * *` (`core/otp_model.go:122-127`).
- On tokenKey change (existing auth record), delete all OTPs for record (`core/otp_model.go:129-152`; test `core/otp_model_test.go:340-390`).
- `recordRefHooks` cascade: deleting an auth collection deletes `_otps` rows with matching `collectionRef`; deleting an auth record deletes rows matching `(collectionRef, recordRef)` (`core/auth_origin_model.go:165-237`).

### 9.2 `_mfas`

See section 5.2; `migrations/1640988000_init.go:120-157`, `core/mfa_model.go`, `core/mfa_query.go`.

### 9.3 `_authOrigins`

See section 6; `migrations/1640988000_init.go:209-244`, `core/auth_origin_model.go`, `core/auth_origin_query.go`.

### 9.4 `_externalAuths`

Source `migrations/1640988000_init.go:246-290`, `core/external_auth_model.go`, `core/external_auth_query.go`; tests `core/external_auth_model_test.go`, `core/external_auth_query_test.go`.

| Field | Type | Constraints |
|---|---|---|
| `collectionRef` | Text | system required |
| `recordRef` | Text | system required |
| `provider` | Text | system required; validation In(registered auth.Providers names) (`core/external_auth_model.go:123-137`) |
| `providerId` | Text | system required |
| `created`, `updated` | Autodate | onCreate / onCreate+update |

- Unique indexes: `idx_externalAuths_record_provider` on `(collectionRef, recordRef, provider)`; `idx_externalAuths_collection_provider` on `(collectionRef, provider, providerId)` (`migrations/1640988000_init.go:285-286`).
- Rules: List/View/Delete owner rule `@request.auth.id != '' && recordRef = @request.auth.id && collectionRef = @request.auth.collectionId`; create/update nil.
- Proxy accessors: `CollectionRef`, `RecordRef`, `Provider`, `ProviderId`, `Created`, `Updated` (`core/external_auth_model.go:69-118`). `PreValidate` requires proxy collection `_externalAuths` (`:50-58`).
- Validation hooks: required `collectionRef` (must be auth collection), required `recordRef` (must exist in collection) via recordRefHooks; required provider must be in `auth.Providers` (`:120-138`; tests `core/external_auth_model_test.go:226-410`).
- Queries (`core/external_auth_query.go`): `FindAllExternalAuthsByRecord` `WHERE collectionRef=? AND recordRef=? ORDER BY created DESC`; `ByCollection` `WHERE collectionRef=? ORDER BY created DESC`; `FindFirstExternalAuthByExpr` `WHERE providerId != '' AND expr ORDER BY created DESC LIMIT 1`; `DeleteAllExternalAuthsByRecord` loops delete joined errors.
- Verified-upgrade hook (`core/external_auth_model.go:140-176`): on record update execute, if `!Original.IsNew() && !Original.Verified() && Record.Verified()`, transaction finds external auths; if any exist deletes all and calls `Record.RefreshTokenKey()`, then `e.Next()`. (This is why verification/password-reset/email-change/OTP verifying a pre-created record clears OAuth links and invalidates tokens.)
- recordRefHooks cascades on collection/record delete.

---

## 10. Email templates, placeholders, mail hooks

### 10.1 Default templates

Source `core/collection_model_auth_templates.go:3-78`. Template `Resolve(placeholders)` does plain `strings.ReplaceAll` on Subject and Body for each placeholder (`core/collection_model_auth_options.go:255-272`). No escaping at resolve time except record field values are HTML-escaped before adding unless field type is `autodate`, `date`, `bool`, `number` (`mails/record.go:244-287`). Body is inserted into shared HTML layout via `template.HTML` (`mails/record.go:289-302`, `mails/templates/layout.go`, `mails/base.go`).

Placeholders:
- System placeholders always added if not overridden: `{APP_NAME}` = `settings.Meta.AppName`, `{APP_URL}` = `settings.Meta.AppURL` (`core/collection_model_auth_templates.go:5-11`, `mails/record.go:261-267`).
- Record placeholders: `{RECORD:<fieldName>}` for every non-hidden schema field, value `authRecord.GetString(field)`; escaped unless nonescape type above (`mails/record.go:269-287`). Hidden fields (including password/tokenKey) skipped.
- Template-specific: `{TOKEN}` for verification/reset/email-change; `{OTP_ID}` and `{OTP}` for OTP; `{ALERT_INFO}` for auth alert (`core/collection_model_auth_templates.go:4-11`; `mails/record.go:20-22,57-60,136-138,174-176,212-214`).

Default templates (exact subjects and body markup):

| Template | Default subject | Default body |
|---|---|---|
| `verificationTemplate` | `Verify your {APP_NAME} email` | `<p>Hello,</p>\n<p>Thank you for joining us at {APP_NAME}.</p>\n<p>Click on the button below to verify your email address.</p>\n<p>\n  <a class="btn" href="{APP_URL}/_/#/auth/confirm-verification/{TOKEN}" target="_blank" rel="noopener">Verify</a>\n</p>\n<p><i>If you didn't recently register, please ignore this email.</i></p>\n<p>\n  Thanks,<br/>\n  {APP_NAME} team\n</p>` |
| `resetPasswordTemplate` | `Reset your {APP_NAME} password` | `<p>Hello,</p>\n<p>Click on the button below to reset your password.</p>\n<p>\n  <a class="btn" href="{APP_URL}/_/#/auth/confirm-password-reset/{TOKEN}" target="_blank" rel="noopener">Reset password</a>\n</p>\n<p><i>If you didn't ask to reset your password, please ignore this email.</i></p>\n<p>\n  Thanks,<br/>\n  {APP_NAME} team\n</p>` |
| `confirmEmailChangeTemplate` | `Confirm your {APP_NAME} new email address` | `<p>Hello,</p>\n<p>Click on the button below to confirm your new email address.</p>\n<p>\n  <a class="btn" href="{APP_URL}/_/#/auth/confirm-email-change/{TOKEN}" target="_blank" rel="noopener">Confirm new email</a>\n</p>\n<p><i>If you didn't ask to change your email address, please ignore this email.</i></p>\n<p>\n  Thanks,<br/>\n  {APP_NAME} team\n</p>` |
| `otp.emailTemplate` | `OTP for {APP_NAME}` | `<p>Hello,</p>\n<p>Your one-time password is: <strong>{OTP}</strong></p>\n<p><i>If you didn't ask for the one-time password, you can ignore this email.</i></p>\n<p>\n  Thanks,<br/>\n  {APP_NAME} team\n</p>` |
| `authAlert.emailTemplate` | `Login from a new location` | `<p>Hello,</p>\n<p>We noticed a login to your {APP_NAME} account from a new location:</p>\n<p><em>{ALERT_INFO}</em></p>\n<p><strong>If this wasn't you, you should immediately change your {APP_NAME} account password to revoke access from all other locations.</strong></p>\n<p>If this was you, you may disregard this email.</p>\n<p>\n  Thanks,<br/>\n  {APP_NAME} team\n</p>` |

(Default auth alert template was updated by migration `migrations/1763020353_update_default_auth_alert_templates.go` for existing auth collections matching the old template.)

### 10.2 Mailer functions and hooks

| Mail type | Function | To | Subject/body template | Placeholders | Mailer hook | Meta |
|---|---|---|---|---|---|---|
| Verification | `SendRecordVerification` | record.Email() | `collection.VerificationTemplate` | `{TOKEN}` = `NewVerificationToken()` | `OnMailerRecordVerificationSend` | `{"token": token}` |
| Password reset | `SendRecordPasswordReset` | record.Email() | `collection.ResetPasswordTemplate` | `{TOKEN}` = `NewPasswordResetToken()` | `OnMailerRecordPasswordResetSend` | `{"token": token}` |
| Email change | `SendRecordChangeEmail` | **newEmail** | `collection.ConfirmEmailChangeTemplate` | `{TOKEN}` = `NewEmailChangeToken(newEmail)` | `OnMailerRecordEmailChangeSend` | `{"token": token, "newEmail": newEmail}` |
| OTP | `SendRecordOTP` | record.Email() | `collection.OTP.EmailTemplate` | `{OTP_ID}`, `{OTP}` (plaintext) | `OnMailerRecordOTPSend` | `{"otpId": otpId, "password": pass}` |
| Auth alert | `SendRecordAuthAlert` | record.Email() | `collection.AuthAlert.EmailTemplate` | `{ALERT_INFO}` (passed through `html.EscapeString` first) | `OnMailerRecordAuthAlertSend` | `{"info": info}` |

- All use From `{Name: settings.Meta.SenderName, Address: settings.Meta.SenderAddress}` via `app.NewMailClient()` (`mails/record.go:15-242`). Hook `MailerRecordEvent` has fields App, Mailer, Message, Record, Meta (structs in `core/events.go`; hook getters `core/base.go:1137-1158`). Default handler sends via `e.Mailer.Send(e.Message)`.
- `SendRecordOTP` after successful send updates OTP `sentTo` to first `To[0].Address` if nonempty and `otp.SentTo()` still empty; errors finding/saving logged not returned (`mails/record.go:85-124`). If mail hook intercepts and does not send (returns nil without calling mailer), default handler still continues and sets sentTo? In test intercepted email expected 0 sent and no sentTo because hook replaced default and didn't call send? Source: hook handler wraps entire default; test binds hook returning nil without e.Next, so no sentTo update (`apis/record_auth_otp_request_test.go:169-210`).

---

## 11. Rate limits

Source `apis/middlewares_rate_limit.go`, `core/settings_model.go:145-190,560-740`; tests embedded in each auth endpoint test file.

### 11.1 Settings model

`settings.rateLimits` JSON:
```json
{
  "enabled": false,
  "rules": [
    {"label": "*:auth", "audience": "", "maxRequests": 2, "duration": 3},
    {"label": "*:create", "audience": "", "maxRequests": 20, "duration": 5},
    {"label": "/api/batch", "audience": "", "maxRequests": 3, "duration": 1},
    {"label": "/api/", "audience": "", "maxRequests": 300, "duration": 10}
  ],
  "excludedIPs": []
}
```
Defaults: `Enabled=false`, default rules above (`core/settings_model.go:178-186`). `excludedIPs` each must be valid IP or CIDR (`validators.IPOrSubnet`, error code `validation_invlaid_ip_or_subnet` [sic]); rules when enabled Required (can be empty? `When(Enabled, Required)` requires non-empty slice? `Required` on slice; duplicate/conflicting labels check unique `label+"@@"+audience` with prefix conflict detection → `validation_conflicting_rate_limit_rule` `"Rate limit rule configuration with label {{.label}} already exists or conflicts with another rule."`). Rule fields: `label` required matches regex `^(\w+\ \/[\w\/-]*|\/[\w\/-]*|^\w+\:\w+|\*\:\w+|\w+)$`, `audience` one of `""`/`@guest`/`@auth`, `maxRequests` required min1, `duration` required min1 seconds (`core/settings_model.go:638-737`).

### 11.2 Matching and enforcement

- Global `rateLimit()` middleware priority -1000 on all routes. Skips if disabled, `e.HasSuperuserAuth()`, or `isIPInList(excludedIPs, RealIP())` (`apis/middlewares_rate_limit.go:26-50,165-172`).
- Global labels `[METHOD + " " + URL.Path, URL.Path]`; audience default list: if `e.Auth != nil` accepts `["", "@auth"]`, else `["", "@guest"]`; `FindRateLimitRule` checks direct label matches in order, then if first search label encountered prefix rules (labels ending `/`) checks `strings.HasPrefix(label+"/", rule.Label)` (`core/settings_model.go:596-627`, `apis/middlewares_rate_limit.go:197-203`). First matching rule wins.
- Collection route middleware `collectionPathRateLimit` runs before handler: resolves collection path or 404 `"Missing or invalid collection context."`; skips same conditions; builds labels:
  1. for each `baseTag` in route order: `collection.Name + ":" + baseTag`
  2. for each `baseTag`: `*:<baseTag>`
  3. default method/path labels
  Audience filter same as global.
- Store key rtId = `collection.Id + request.Pattern + joined baseTags + rule.Audience` (per rule label suffix). Rate limiter store persists in app.Store under `__pbRateLimiters__`; initialized lazily; reset on `OnSettingsReload`; cleanup cron `2 * * * *` name `__pbRateLimitersCleanup__` removes clients idle >1800s; fixed-window counter per IP (`e.RealIP()`) (`apis/middlewares_rate_limit.go:113-163,225-340`).
- Exceeded → **429** default message `"Too Many Requests."`, `data: {}` (`TooManyRequestsError("", errors.New("triggered rate limit rule: "+rule.String()))`).
- Special hard-coded limits always enforced regardless `enabled`/skip:
  - OTP auth: `"@pb_otp_"+record.Id`, `{MaxRequests:5, Duration:180}` per IP → 429 `"Too many attempts, please try again later with a new OTP."` (`apis/record_auth_with_otp.go:56-60`).
  - OAuth2 redirect confirm: `"@pb_oauth2_confirm_"+state`, `{MaxRequests:3, Duration:180}` per IP → sends error message `"Too many attempts, please try again later."` and failure HTML 400 (`apis/record_auth_with_oauth2_redirect.go:107-112`).
  - (Related CRUD endpoint list timing check exists but out of scope: `apis/record_crud.go:119`.)
- Tests verify precedence and labels: e.g. `users:authWithPassword` > `users:auth` > `*:authWithPassword` > `*:auth` (`apis/record_auth_with_password_test.go:693-758`); analogous tests for all auth endpoints in their `_test.go` files.

---

## 12. Events / hooks fired by auth flows

Hook getters and docs: `core/app.go:1340-1476`, `core/base.go:1221-1266`; event struct fields: `core/events.go:538-...`; mailer hooks `core/base.go:1137-1158`. Tagged hooks match collection ID or name tags; handlers can call `e.Next()`, modify fields, write response, return error.

| Hook | Event struct / key fields | When |
|---|---|---|
| `OnRecordAuthWithPasswordRequest` | `RecordAuthWithPasswordRequestEvent{Collection, Record (may nil), Identity, Password, IdentityField}` | after identity lookup, before password check/auth response; default verifies password and calls `RecordAuthResponse` (`apis/record_auth_with_password.go:78-97`) |
| `OnRecordAuthWithOAuth2Request` | `RecordAuthWithOAuth2RequestEvent{Collection, ProviderName, ProviderClient, Record (may nil), OAuth2User, CreateData, IsNewRecord}` | after token exchange/user fetch and existing-record lookup, before `oauth2Submit` linking/creation and auth response (`apis/record_auth_with_oauth2.go:144-172`) |
| `OnRecordAuthWithOTPRequest` | `RecordAuthWithOTPRequestEvent{Collection, Record, OTP}` | after OTP lookup/expiry/rate-limit/password checks, before OTP deletion/verified update/`RecordAuthResponse` (`apis/record_auth_with_otp.go:31-101`) |
| `OnRecordAuthRefreshRequest` | `RecordAuthRefreshRequestEvent{Collection, Record}` | after auth middleware, before token renewal/`recordAuthResponse` (`apis/record_auth_refresh.go:15-34`) |
| `OnRecordAuthRequest` | `RecordAuthRequestEvent{Collection, Record, Token, Meta, AuthMethod}` | inside `recordAuthResponse` after AuthRule check and before MFA/enrich/auth alert/200 write; hooks can write response and skip default (`apis/record_helpers.go:63-144`) |
| `OnRecordEnrich` | `RecordEnrichEvent{App, RequestInfo, baseRecordEventData(Record)}` | during auth response finalizer and nested enrich for expanded records / CRUD (`apis/record_helpers.go:315-354,98-117`) |
| `OnRecordRequestOTPRequest` | `RecordCreateOTPRequestEvent{Collection, Record (may nil), Password}` | after email lookup, before nil-record dummy response or OTP creation/email (`apis/record_auth_otp_request.go:42-114`) |
| `OnRecordRequestPasswordResetRequest` | `RecordRequestPasswordResetRequestEvent{Collection, Record}` | after record lookup/resend guard, before background mail/204 (`apis/record_auth_password_reset_request.go:48-71`) |
| `OnRecordConfirmPasswordResetRequest` | `RecordConfirmPasswordResetRequestEvent{Collection, Record}` | after token/form validation, before setting password/verified/save/204 (`apis/record_auth_password_reset_confirm.go:34-60`) |
| `OnRecordRequestVerificationRequest` | `RecordRequestVerificationRequestEvent{Collection, Record}` | after lookup/resend guard, before background verification mail/204 (`apis/record_auth_verification_request.go:48-74`) |
| `OnRecordConfirmVerificationRequest` | `RecordConfirmVerificationRequestEvent{Collection, Record}` | after token validation, before verified update/save/204 (`apis/record_auth_verification_confirm.go:39-65`) |
| `OnRecordRequestEmailChangeRequest` | `RecordRequestEmailChangeRequestEvent{Collection, Record, NewEmail}` | after form validation, before `SendRecordChangeEmail`/204 (`apis/record_auth_email_change_request.go:35-49`) |
| `OnRecordConfirmEmailChangeRequest` | `RecordConfirmEmailChangeRequestEvent{Collection, Record, NewEmail}` | after token/password validation, before email/verified update/save/204 (`apis/record_auth_email_change_confirm.go:34-51`) |
| `OnMailerRecordVerificationSend` | `MailerRecordEvent{App, Mailer, Message, Record, Meta}` | inside `SendRecordVerification` (`mails/record.go:191-201`) |
| `OnMailerRecordPasswordResetSend` | same | inside `SendRecordPasswordReset` (`:153-163`; superuser installer guard `core/record_model_superusers.go:76-85`) |
| `OnMailerRecordEmailChangeSend` | same | inside `SendRecordChangeEmail` (`:229-242`) |
| `OnMailerRecordOTPSend` | same | inside `SendRecordOTP` (`:75-125`) |
| `OnMailerRecordAuthAlertSend` | same | inside `SendRecordAuthAlert` (`:37-49`) |
| CRUD/model hooks | `OnRecordValidate`, `OnRecordCreate/Update/Delete[Execute/After*]`, `OnModel*` | Triggered by saving/deleting auth records, OTP/MFA/AuthOrigin/ExternalAuth proxy rows, internal OAuth2 record creation; tests assert exact counts (e.g. `apis/record_auth_with_password_test.go:160-176`, `record_auth_otp_request_test.go:135-155`, `record_auth_with_oauth2_test.go:1037-1071`). |

Transaction write behavior: auth request hooks run within handler context; tests verify hooks wrapping `e.App.RunInTransaction` and writing `BadRequestError("TX_ERROR")` after `e.Next()` cause 400 response in transaction tests (e.g. `apis/record_auth_with_password_test.go:84-109`, refresh `:146-170`, OTP request `:250-274`, OTP auth `:458-504`, verification request `:121-144`, confirm verification `:269-294`, password reset request `:105-127`, confirm reset `:317-344`, email change request `:121-147`, confirm email change `:176-202`, OAuth2 `:1896-1960`). This is because JSON writes in auth responses are deferred via `execAfterSuccessTx(true, e.App, ...)` (`apis/record_helpers.go:574-593`) and transaction rollback suppresses pending writes.

---

## 13. Exact SQL / queries summary

Every token/auth lookup uses parameters to dbx expressions; table/column names quoted by dbx as needed.

| Operation | SQL / query | Source |
|---|---|---|
| Auth record by token | Parse claims; `FindRecordById(collectionId, id)` use `SELECT ... FROM <collection> WHERE id = {:id} LIMIT 1`; verify HS256 signature with `tokenKey + collection secret` | `core/record_query.go:477-555` |
| Auth record by email | `SELECT ... FROM <collection> WHERE [[email]] = {:email} COLLATE NOCASE LIMIT 1` if email unique index column collate nocase else `WHERE email = {:email} LIMIT 1` | `core/record_query.go:557-601` |
| Password identity explicit/auto | `RecordQuery(collection).AndWhere(expr).Limit(1).One`; expr `[[field]] = {:identity} COLLATE NOCASE` (if index collate nocase) else `field = {:identity}` | `apis/record_auth_with_password.go:138-163` |
| CanAccessRecord | `SELECT (1) FROM <collection> WHERE <collection>.id = {:id} AND (<rule>) LIMIT 1` with resolver joins/params; superuser bypass; nil rule false; empty rule true | `core/record_query.go:609-690` |
| OTP lookup/expiry queries | `FindOTPById`: `SELECT ... FROM _otps WHERE id = {:id} LIMIT 1`; FindAllOTPsByRecord: `WHERE collectionRef = {:collectionRef} AND recordRef = {:recordRef} ORDER BY created DESC`; DeleteExpiredOTPs: `WHERE collectionRef = {:collectionRef} AND [[created]] < {:date}` | `core/otp_query.go:11-117` |
| MFA queries | analogous `_mfas` with `collectionRef`,`recordRef`,`method`, `ORDER BY created DESC`, delete `created < date` | `core/mfa_query.go:11-117` |
| AuthOrigin queries | `_authOrigins WHERE collectionRef=? AND recordRef=? ORDER BY created DESC`; by fingerprint adds `fingerprint=? LIMIT 1`; delete expired none | `core/auth_origin_query.go:9-101` |
| ExternalAuth queries | `_externalAuths WHERE collectionRef=? AND recordRef=? ORDER BY created DESC`; first by expr `WHERE providerId != '' AND expr ORDER BY created DESC LIMIT 1` | `core/external_auth_query.go:9-63` |
| Collection path rate limiter | store key `collection.Id + request.Pattern + baseTags + rule.Audience`; client key `e.RealIP()` fixed window `maxRequests`/`duration` sec | `apis/middlewares_rate_limit.go:73-180,300-345` |
| Manual OTP limiter | store key `"@pb_otp_"+record.Id`; rule max 5 / 180s; client key IP | `apis/record_auth_with_otp.go:56-60` |
| Manual OAuth confirm limiter | store key `"@pb_oauth2_confirm_"+state`; rule max 3 / 180s; client key IP | `apis/record_auth_with_oauth2_redirect.go:107-112` |

---

## 14. Edge cases, ordering, and implementation gotchas

1. **Response-writing order in auth-with-password**: lookup happens before `OnRecordAuthWithPasswordRequest`; a nil record still fires the hook. If hook changes `e.Record` to a valid record with matching password, auth can succeed (`apis/record_auth_with_password.go:78-97`; docs comment in `core/app.go:1357-1366`).
2. **Identity auto-detection ordering**: email is prioritized by stable sort unless already first; non-email fields are tried in configured order; email format check skips DB query when value isn't valid email; if value looks like email but no email record exists, subsequent username fields are tried (`apis/record_auth_with_password.go:43-70`).
3. **Dummy password check** on unknown identity uses any random record in collection's configured password cost, ignore result; if collection empty it returns without check (`apis/record_auth_with_password.go:123-136`).
4. **No account enumeration on request endpoints**: request-otp returns 200 with random-looking `otpId` on missing email; request-verification and request-password-reset return 204 and suppress response data; resend guards also return 204; errors returned after writing response still cause activity log error but HTTP status/body unchanged (`apis/record_auth_otp_request.go:51-58`, `verification_request.go:34-46`, `password_reset_request.go:34-46`).
5. **Resend throttles**: verification only throttles if record is unverified; password reset throttles regardless of verification; keys stored in app.Store and removed after 2 minutes only after successful background send for password reset / after attempt for verification (verification sets key even if mail send failed; password reset does not set key if send failed) (`apis/record_auth_verification_request.go:41-69`, `password_reset_request.go:41-66`).
6. **OTP request reuse**: non-dev only; 10 or more non-expired OTPs for record → reuse `otps[0]` newest (no new record/mail); expired OTPs count not counted; dev mode never reuses (`apis/record_auth_otp_request.go:62-86`).
7. **OTP sentTo verification**: only updates verified (+random password if MFA disabled) when OTP `sentTo` nonempty and equals current record email; happens before auth response, so persists even if MFA required or later auth fails; when MFA enabled, random password reset is skipped (`apis/record_auth_with_otp.go:78-98`; test `:342-457`).
8. **OTP one-time deletion**: OTP deleted before `RecordAuthResponse`; if `App.Delete` fails it logs and continues; manual rate limit checks happen before password validation and before deleting OTP, so repeated attempts with same/other OTPs for same record share 5/180s IP limit (`apis/record_auth_with_otp.go:56-76`).
9. **MFA first/second step**: first step returns 401 `{mfaId}`; no token/record/meta and no auth alert/AuthOrigin saved; MFA row stores original method; second step must use different method and a valid record/collection match; expired/missing MFA deleted if found; same method leaves row; MFA check happens before enrich/auth alert (`apis/record_helpers.go:190-257`).
10. **AuthRule**: nil disallows all auth methods that call `recordAuthResponse` (password/oauth2/otp/refresh/impersonate); empty allows; non-empty filter evaluated against `requestInfo` with context `password`/`oauth2`/`otp` and auth from request (guest has nil auth during auth request); superuser request auth bypasses. Confirm/request endpoints do not apply AuthRule (only auth response does) (`apis/record_helpers.go:53-61`; tests `:400-472`).
11. **`_superusers` with auth rule**: default `AuthRule=""`; collection hook prevents changing system rules? System collections `ensureNoSystemRuleChange` rejects changing rules of existing system collection (`core/collection_validate.go:497-515`), and collection save hook forces name/password etc.
12. **OAuth2 lookup precedence**: existing ExternalAuth relation wins over fallback logged auth record and email match; fallback logged record wins over email match; then email match; then create. `FindFirstExternalAuthByExpr` excludes empty providerId; unique indexes ensure one link per record/provider and per collection/provider/providerId (`apis/record_auth_with_oauth2.go:115-140`; `core/external_auth_query.go:48-56`).
13. **OAuth2 unverified existing record**: pre-hijacking protections reset random password (if not logged in as same record), delete all existing external auths, update empty email from provider, mark verified only if record email empty or equals provider email; external auth link recreated; tests cover combinations (`apis/record_auth_with_oauth2.go:333-397`; tests lines quoted).
14. **OAuth2 createData precedence**: explicit createData values always win over mapped OAuth2 fields because mapped values applied only if key absent (`_, ok := payload[field]; !ok`); email only filled from provider if payload email string absent or empty (non-string values? type assertion yields empty string → overwritten; note record validator may reject). Username mapping additionally requires field validation/unique check success via `oldCanAssignUsername` (`:258-317`).
15. **OAuth2 avatar file download**: only when mapped field exists and is `file`; uses safe HTTP client blocking loopback/private/etc; warning only on failure; payload value is filesystem.File (record create request handles upload) (`:292-317,429-510`).
16. **OAuth2 meta `isNew`**: set from `event.IsNewRecord` initialized as `authRecord == nil` before hook; if hook assigns a record or alters `IsNewRecord`, meta reflects event's `IsNewRecord` after hook (default handler reads `e.IsNewRecord`); tests creating user expect `isNew:true`, existing linked/email/fallback expect false (`apis/record_auth_with_oauth2.go:152,169`).
17. **OAuth2 Apple name**: redirect stores name from POST form field `user` only for Apple; key includes code and expires 1 minute; only consumed when provider name is `"apple"` and `AuthUser.Name` empty; non-Apple provider leaves store key (`apis/record_auth_with_oauth2_redirect.go:57-70,202-242`; `apis/record_auth_with_oauth2.go:100-111`; tests `:1962-2054`).
18. **OAuth2 redirect XSRF confirmation**: only when realtime client has stored `RealtimeClientIPKey` (default realtime clients do) and redirect request RealIP differs from connection IP; creates random 50 char key stored in client context with data; confirm POST requires key; empty key cancels; wrong key error; rate limit 3/180 per state per IP; always ends client message/unsubscribe and HTML failure/success; custom clients without IP key skip confirmation (`apis/record_auth_with_oauth2_redirect.go:72-128`; tests `:357-538`).
19. **Static auth tokens**: created with `refreshable:false`; `auth-refresh` returns same token; impersonation duration <=0 uses collection authToken duration; `recordAuthResponse` with empty authMethod skips MFA and auth alert but still enforces AuthRule and superuser IP whitelist; hidden fields remain hidden for non-superuser target (`apis/record_auth_refresh.go:20-34`, `apis/record_auth_impersonate.go:35-40`, `apis/record_helpers.go:45-145`).
20. **TokenKey invalidation cascade**: any auth record save where password or email changes and tokenKey unchanged triggers new random 50-char tokenKey; this invalidates all JWTs; OTP rows deleted; password-hash change also deletes MFAs and AuthOrigins; unverified→verified with external auths deletes external auths and refreshes tokenKey (`core/record_model.go:1424-1446`, `core/otp_model.go:129-152`, `core/mfa_model.go:131-156`, `core/auth_origin_model.go:113-139`, `core/external_auth_model.go:140-176`).
21. **Password reset marking verified**: only marks verified if token's `email` claim equals current record email at time of confirmation; if record email changed since token issued, password changes but record remains unverified (`apis/record_auth_password_reset_confirm.go:42-48`; test `:172-250`).
22. **Verification confirm** with already verified record: no update, still removes resend key and returns 204 (`apis/record_auth_verification_confirm.go:45-60`; test `:235-246`). Token collection mismatch code occurs during validation; token wrong type maps to `validation_invalid_token` (checkToken calls FindAuthRecordByToken with verification type) (`tests :52-64`).
23. **Email change confirm** password check happens during validation and calls parseToken; resulting validation error keyed `password` (`validation_invalid_password`); token errors keyed `token` (`validation_invalid_token_payload` / `validation_invalid_token` / `validation_token_collection_mismatch` / `validation_invalid_token_email`) (`apis/record_auth_email_change_confirm.go:71-122`; tests `:47-93,162-175`).
24. **Passwords**: bcrypt cost defaults 10 (4..31 allowed if explicitly configured); max plain length default 71 runes; OTP password cost 8; password stored as bcrypt hash text column; plain value cleared after save; password field hidden and never serialized (`core/field_password.go`, `core/record_model.go:1286-1291`).
25. **Auth response `record`**: `password`/`tokenKey` always stripped; own email always returned via `IgnoreEmailVisibility(true)`; expanded related auth records' emails only visible for superuser/auth owner/manage-rule access (`apis/record_helpers.go:263-297,356-518`; `autoResolveRecordsFlags`).
26. **Superuser IP whitelist**: checked globally on authenticated requests and inside `recordAuthResponse` for superuser target; `superuserIPs` supports CIDR prefixes and individual IPs; empty list disables (`apis/middlewares_rate_limit.go:88-110`, `apis/middlewares.go:329-345`, `apis/record_helpers.go:46-51`).
27. **OAuth2 redirect requires state = realtime client id subscribed to `@oauth2`**; auth-methods returns fresh random 30-char `state` per provider per request; no server-side nonce storage in redirect handler (`apis/record_auth_methods.go:136-141`, `apis/record_auth_with_oauth2_redirect.go:46-55`). Exact official JS SDK mechanism for binding its client id to state is outside this Go source (`UNVERIFIED` here; must inspect JS SDK).
28. **Collection JSON secret redaction** means clients updating collection auth options do not see secrets; partial provider objects merge by name preserving original `clientSecret` (`core/collection_model.go:567-603`, `core/collection_model_auth_options.go:415-478`).
29. **OAuth2 provider config URL validation** allows empty URLs (provider defaults or empty for mailcow/OIDC); non-empty must pass URL validation; `clientId`, `clientSecret`, `name` required; unknown provider name fails collection validation even if OAuth2 disabled? `OAuth2Config.Validate` returns nil immediately when `!Enabled` so provider configs not validated when OAuth2 disabled (`core/collection_model_auth_options.go:493-501`, `546-555`; tests `:839-934`).
30. **`auth-with-oauth2` disabled provider**: validation `checkProviderName` uses collection provider list regardless of enabled flag? Handler already 403 if collection.OAuth2.Enabled false; if enabled but named provider absent → `validation_invalid_provider` (`apis/record_auth_with_oauth2.go:209-219`; tests `:102-120`).
31. **Empty JSON/body**: `e.BindBody` on empty body yields zero struct (no bind error) for endpoints; validation then returns `validation_required` field errors (tests otp/verification/password reset confirm/email change confirm). Malformed JSON returns load error with `data:{}` (e.g. `apis/record_auth_with_password_test.go:61-69`).
32. **Status code quirks**: OTP request/auth/oauth2 disabled → 403; request-password-reset with PasswordAuth disabled → 400 (not 403); confirm-verification/confirm-email-change on `_superusers` → 400; request-email-change without auth → 401/403 per middleware; `impersonate` non-superuser token → 403, no token → 401; `auth-methods` missing/non-auth → 404; `auth-refresh` token for other collection → 403; `request-verification`/`request-password-reset` missing record → 204; `request-otp` missing record → 200 with fake `otpId`; `confirm-password-reset`/`confirm-verification`/`confirm-email-change` success → 204.
33. **Activity logging**: auth redirect GET/POST skip success activity log (`apis/record_auth.go:12-19`); other auth endpoints log normally with auth context collection/id if configured (`apis/middlewares.go:385-493`). Not required for REST compatibility but affects logs.

---

## 15. Source/test index for follow-up

- API handlers: `apis/record_auth.go`, `record_auth_methods.go`, `record_auth_with_password.go`, `record_auth_refresh.go`, `record_auth_with_otp.go`, `record_auth_otp_request.go`, `record_auth_verification_request.go`, `record_auth_verification_confirm.go`, `record_auth_password_reset_request.go`, `record_auth_password_reset_confirm.go`, `record_auth_email_change_request.go`, `record_auth_email_change_confirm.go`, `record_auth_impersonate.go`, `record_auth_with_oauth2.go`, `record_auth_with_oauth2_redirect.go`, `record_helpers.go`, `middlewares.go`, `middlewares_rate_limit.go`.
- API tests: matching `*_test.go` for every file above; especially `apis/record_auth_with_password_test.go`, `record_auth_methods_test.go`, `record_auth_refresh_test.go`, `record_auth_otp_request_test.go`, `record_auth_with_otp_test.go`, `record_auth_verification_*_test.go`, `record_auth_password_reset_*_test.go`, `record_auth_email_change_*_test.go`, `record_auth_impersonate_test.go`, `record_auth_with_oauth2_test.go`, `record_auth_with_oauth2_redirect_test.go`, `record_helpers_test.go`.
- Core: `core/record_tokens.go`, `record_model_auth.go`, `record_model_superusers.go`, `collection_model_auth_options.go`, `collection_model_auth_templates.go`, `collection_model.go`, `collection_validate.go`, `field_password.go`, `field_text.go`, `record_model.go`, `record_query.go`, `otp_model.go`, `otp_query.go`, `mfa_model.go`, `mfa_query.go`, `auth_origin_model.go`, `auth_origin_query.go`, `external_auth_model.go`, `external_auth_query.go`, `events.go`, `app.go`, `base.go`, `event_request.go`, `settings_model.go`.
- Security/tools: `tools/security/jwt.go`, `crypto.go`, `encrypt.go`, `random.go`, `random_by_regex.go`; `tools/auth/auth.go`, `base_provider.go`, all provider files, `oidc.go`, `apple.go`, `microsoft.go`; `tools/router/error.go`; `mails/record.go`, `mails/templates/layout.go`; migrations `migrations/1640988000_init.go`, `migrations/1763020353_update_default_auth_alert_templates.go`.
- UI response examples (useful for SDK field names but some error messages are stale vs Go source; trust source/tests): `ui/src/apiPreview/docsAuth*.js`, `docsPasswordReset.js`, `docsVerification.js`, `docsEmailChange.js`; confirm pages `ui/src/auth/pageConfirm*.js`.

---

## 16. UNVERIFIED points

- Exact mechanism by which the official PocketBase JS SDK ties its realtime client id to the OAuth2 `state` returned by `auth-methods`/expected by `/api/oauth2-redirect` (server source only checks `state == broker.ClientById(state).Id` with `@oauth2` subscription; no server-side state store in this snapshot).
- Behavior of `impersonate` with an empty body or very large positive `duration` beyond `Min(0)` validation (source has no upper bound; empty body bind behavior depends on router `BindBody` but form fields zero value 0 falls back to collection duration).
- Exact text of system UI HTML templates beyond status/title/form markers checked by tests (`apis/internal/systemui`, `ui`), e.g. exact markup and styling of `Authentication failed`/`Completed`/`Confirm authentication` pages.
- Full provider-specific raw user field extraction for all 30 providers beyond the defaults/URLs/scopes listed (each `FetchAuthUser` maps provider fields to `AuthUser`; implement per provider file if matching non-standard raw user payloads is needed).

---

3-line summary:
- Read all scoped PocketBase Go auth handlers, core models, security/auth tools, migrations, and tests; documented exact routes, request/response shapes, errors, JWT claims/keys, hashing, MFA/OTP/OAuth2 flows, system collections, templates, and rate limits with file:line citations.
- Covered every auth endpoint including OAuth2 redirect/PKCE/state, Apple name workaround, new-login alerts, `_superusers` rules, and the complete 32-key OAuth2 provider URL/scope table.
- Wrote the implementation-ready reference to `docs/pocketbase-ref/02-auth.md`; no other files were modified.
