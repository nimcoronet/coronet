# Record auth API

Source: `src/coronet/apis/records_auth.nim`, `src/coronet/apis/records_anonymous.nim`, `src/coronet/apis/helpers.nim`, `src/coronet/core/tokens.nim`, `src/coronet/core/mails.nim`, `src/coronet/core/records.nim`, `src/coronet/core/collections.nim`

Coronet implements PocketBase's record authentication endpoints for `auth`-type collections: password, OTP, OAuth2, MFA, refresh, impersonation, verification, password reset and email change. Shared error handling, request parsing, field picker, expand and rate-limit mechanics are described in [HTTP API overview](overview.md). Collection auth options are edited through the [Collections API](collections.md). Coronet additionally implements the anonymous sign-in/upgrade extension (last two rows of the route table), documented in [Anonymous auth](../concepts/anonymous-auth.md).

## Route table

All routes are under `/api`. `{collection}` is an auth collection name or id.

| Method | Path | Auth requirement | Collection rate-limit tags | Handler request hook(s) |
|---|---|---|---|---|
| `GET` | `/api/collections/{collection}/auth-methods` | none | `listAuthMethods` | none |
| `POST` | `/api/collections/{collection}/auth-refresh` | valid auth token from the same collection (`requireSameCollectionContextAuth`) | `authRefresh` | `onRecordAuthRefreshRequest` → `onRecordAuthRequest` |
| `POST` | `/api/collections/{collection}/auth-with-password` | none | `authWithPassword`, `auth` | `onRecordAuthWithPasswordRequest` → `onRecordAuthRequest` |
| `POST` | `/api/collections/{collection}/auth-with-oauth2` | none (optional auth token from same collection links the provider to that record) | `authWithOAuth2`, `auth` | `onRecordAuthWithOAuth2Request` → `onRecordAuthRequest` |
| `POST` | `/api/collections/{collection}/request-otp` | none | `requestOTP` | `onRecordRequestOTPRequest` |
| `POST` | `/api/collections/{collection}/auth-with-otp` | none | `authWithOTP`, `auth` | `onRecordAuthWithOTPRequest` → `onRecordAuthRequest` |
| `POST` | `/api/collections/{collection}/request-password-reset` | none | `requestPasswordReset` | `onRecordRequestPasswordResetRequest` |
| `POST` | `/api/collections/{collection}/confirm-password-reset` | none | `confirmPasswordReset` | `onRecordConfirmPasswordResetRequest` |
| `POST` | `/api/collections/{collection}/request-verification` | none | `requestVerification` | `onRecordRequestVerificationRequest` |
| `POST` | `/api/collections/{collection}/confirm-verification` | none | `confirmVerification` | `onRecordConfirmVerificationRequest` |
| `POST` | `/api/collections/{collection}/request-email-change` | valid auth token from the same collection | `requestEmailChange` | `onRecordRequestEmailChangeRequest` |
| `POST` | `/api/collections/{collection}/confirm-email-change` | none | `confirmEmailChange` | `onRecordConfirmEmailChangeRequest` |
| `POST` | `/api/collections/{collection}/impersonate/{id}` | superuser (`requireSuperuserAuth`) | none (global rate limit still applies) | `onRecordAuthRequest` |
| `GET` | `/api/oauth2-redirect` | none | none | none (realtime `@oauth2` client message) |
| `POST` | `/api/oauth2-redirect` | none | none | none (realtime `@oauth2` client message) |
| `POST` | `/api/oauth2-redirect/confirm` | none | none | none (realtime `@oauth2` client message) |
| `POST` | `/api/collections/{collection}/auth-anonymous` | none | `authAnonymous`, `auth` | `onRecordAuthRequest` (Coronet extension; [Anonymous auth](../concepts/anonymous-auth.md)) |
| `POST` | `/api/collections/{collection}/upgrade-anonymous` | valid auth token from the same collection (`requireSameCollectionContextAuth`) | `upgradeAnonymous` | `onRecordAuthRequest` (Coronet extension) |

`onRecordAuthRequest` and `onRecordEnrich` are triggered by the shared auth response pipeline used by auth-with-password, auth-with-oauth2, auth-with-otp, auth-refresh and impersonate. Auth endpoints also fire the record/mailer/model side-effect hooks described under [Auth response pipeline](#auth-response-pipeline).

Collection context errors:

- All `/collections/{collection}/...` auth routes except `impersonate` bind `collectionRateLimitMw`, which looks up the collection path first. Missing collection → `404 "Missing or invalid collection context."`.
- If the collection exists but is not `auth` type, the handler's `findAuthCollection` returns `404 "Missing or invalid auth collection context."` (for `auth-refresh`/`request-email-change`, the auth middleware can return `401`/`403` before the handler runs).
- `impersonate` has no collection rate-limit middleware: guests get `401` from `requireSuperuserAuth`, and a superuser requesting a missing/non-auth collection gets `404 "Missing or invalid auth collection context."`.
- `auth-refresh` and `request-email-change` bind `requireSameCollectionContextAuth` (priority 0, after the rate-limit middleware):
  - no/invalid auth token → `401 "The request requires valid record authorization token."`;
  - auth token from another collection (or non-auth path) → `403 "The request requires auth record from <authCollectionName> collection."`.

## Auth collection options

Relevant `auth` collection fields/options (see [Collections API](collections.md#auth-collection-options) for validation details and full JSON shape):

| Option | Type | Default | Effect on auth endpoints |
|---|---|---|---|
| `authRule` | string or null | `""` | `null` disallows authentication (auth response returns `403 "The request doesn't satisfy the collection requirements to authenticate."`); `""` allows any record; non-empty filter expression is evaluated against the record before a token/response is issued. |
| `manageRule` | string or null | `null` | Non-empty rule grants manager access on record create/update when it matches the request auth record (allows direct `email`/`verified`/password changes). Also lets a matching caller see `email` on returned auth records. |
| `authAlert.enabled` | bool | `true` | Enables new-location login alert tracking/mail. |
| `passwordAuth.enabled` | bool | `true` | Enables `auth-with-password` and `request-password-reset`. |
| `passwordAuth.identityFields` | string[] | `["email"]` | Fields accepted by password login; each must exist and have a single-column unique index. |
| `otp.enabled` | bool | `false` | Enables `request-otp` and `auth-with-otp`. |
| `otp.duration` | int seconds | `180` | OTP validity window (and expiry for cleanup). |
| `otp.length` | int | `8` | Generated OTP digit count (alphabet `1234567890`). |
| `mfa.enabled` | bool | `false` | Enables the two-step MFA challenge for password/OAuth2/OTP authentication. Requires at least 2 auth methods enabled. |
| `mfa.duration` | int seconds | `600` | MFA session validity window. |
| `mfa.rule` | string | `""` | Empty = MFA applies to everyone; non-empty filter rule selects records that require MFA. |
| `oauth2.enabled` | bool | `false` | Enables `auth-with-oauth2` and exposes configured providers in `auth-methods`. |
| `oauth2.providers` | array | `[]` | Provider configs `{name, clientId, clientSecret, authURL, tokenURL, userInfoURL, displayName, pkce, extra}`. `clientSecret` is redacted from collection API responses. |
| `oauth2.mappedFields` | object | `{"id":"","name":"","username":"","avatarURL":""}` | Collection field names to fill from the OAuth2 user on sign-up. Missing fields are cleared to `""` on collection save. |
| `authToken`, `passwordResetToken`, `emailChangeToken`, `verificationToken`, `fileToken` | `{secret,duration}` | secret random 50 chars; durations `432000`, `1800`, `1800`, `86400`, `180` | Token signing secret (never serialized) and lifetime in seconds. |
| `authAlert.emailTemplate`, `otp.emailTemplate`, `verificationTemplate`, `resetPasswordTemplate`, `confirmEmailChangeTemplate` | `{subject,body}` | built-in templates | Mail templates. Placeholders include `{APP_NAME}`, `{APP_URL}`, `{TOKEN}`, `{OTP}`, `{OTP_ID}`, `{ALERT_INFO}`, `{RECORD:*}`. |

Built-in system collection `_superusers`:

- Always system; fields forced system; `verified` forced `true` on every save.
- `authToken.duration` is **86400** seconds (1 day) instead of the normal 432000.
- Creating a real superuser (email other than `__pbinstaller@example.com`) deletes the installer superuser record if present.
- Deleting the only superuser record returns `400 "You can't delete the only existing superuser."`.
- `request-verification`/`confirm-verification` return `400 "All superusers are verified by default."`.
- `request-email-change`/`confirm-email-change` return `400 "All superusers can change their emails directly."`.
- OAuth2 sign-up for `_superusers` fails authentication (`400 "Failed to authenticate."` via the OAuth2 flow).
- Superusers still use normal auth endpoints to log in; superuser requests are subject to `settings.superuserIPs` whitelist and return `403 "You are not allowed to perform this request."` when outside it.

## Tokens and Authorization header

Coronet issues HS256 JWTs with claims `exp`, `type`, `id`, `collectionId`, plus type-specific claims. Signing key = `<record.tokenKey><collection token secret>`; token duration comes from the collection token config (unless a static token overrides duration). Token types:

| Type | Claims | Config duration default |
|---|---|---|
| `auth` | `type:"auth"`, `id`, `collectionId`, `refreshable` (`true` for login/refresh tokens, `false` for impersonate/static tokens) | `authToken.duration` (`432000`; `86400` on `_superusers`) |
| `verification` | `type:"verification"`, `id`, `collectionId`, `email` | `verificationToken.duration` (`86400`) |
| `passwordReset` | `type:"passwordReset"`, `id`, `collectionId`, `email` | `passwordResetToken.duration` (`1800`) |
| `emailChange` | `type:"emailChange"`, `id`, `collectionId`, `email`, `newEmail` | `emailChangeToken.duration` (`1800`) |
| `file` | `type:"file"`, `id`, `collectionId` | `fileToken.duration` (`180`) |

- `Authorization: Bearer <token>` is read by the global `loadAuthToken` middleware; the `Bearer ` prefix is optional/case-insensitive. Invalid, expired, wrong-type, wrong-secret or deleted-record tokens do not load; the global `rejectUnknownToken` middleware then returns `401 "Missing or invalid authentication."`.
- `newAuthToken` sets `refreshable: true`; `newStaticAuthToken(duration)` sets `refreshable: false` and duration `<= 0` falls back to the collection `authToken.duration`.
- Changing an auth record's `password`/`email` (or explicit tokenKey refresh) changes `tokenKey`, invalidating all tokens issued for that record. Password changes also delete MFA and auth-origin records; tokenKey changes delete OTP records; anonymous OTP auth / password reset may reset the password and refresh tokenKey.

## Auth response pipeline

Endpoints that authenticate a record (auth-with-password, auth-with-oauth2, auth-with-otp, auth-refresh, impersonate) call `recordAuthResponse`:

1. If the record is a superuser and `settings.superuserIPs` is non-empty and the request's real IP is not allowed → `403 "You are not allowed to perform this request."`.
2. Check the collection's `authRule` against the record with the request info; failure → `403 "The request doesn't satisfy the collection requirements to authenticate."`.
3. Trigger `onRecordAuthRequest` with `{collection, record, token, meta, authMethod}`; if the hook writes a response, the pipeline stops.
4. Default finalizer:
   - Run the MFA check (`mfaId` creation/validation); if an MFA session is still pending, respond **`401`** with `{"mfaId":"<id>"}` (this is not the standard error envelope).
   - Trigger `onRecordEnrich` for the auth record: superusers unhide all fields (password/tokenKey still removed on export), email visibility is forced visible, and `?expand=` paths from the query are expanded.
   - If `authMethod` is non-empty and `authAlert.enabled`, run auth-origin tracking/login alert (errors are logged, not returned).
   - Respond `200` with a JSON object having keys `record` (the exported auth record; visible collection fields, no `password`/`tokenKey`, `email` forced visible), `token` (the JWT), and, only for OAuth2 or when a hook sets it, `meta`. Auth-with-password/refresh/OTP/impersonate therefore return `{record, token}` (see the captured examples below).

Auth token creation failure returns `500 "Failed to create auth token."`.

### MFA flow

- Applies only when `collection.mfa.enabled` is true and the auth method is non-empty (password, oauth2, otp). Not applied to auth-refresh (`authMethod ""`) or impersonate (`authMethod ""`).
- `wantsMFA`: empty `mfa.rule` → always true; otherwise evaluates the rule against the record; rule parse/evaluation errors → `400 "Failed to authenticate."` with `data:{}`.
- `mfaId` is read from the first query parameter `?mfaId=`, else from the body field `mfaId` (body parse error → `400 "Failed to read MFA Id."`).
- If `mfaId` is empty: creates a `_mfas` record `{collectionRef, recordRef, method:<current auth method>}` (save error → `500 "Failed to create MFA record."`) and returns `401 {"mfaId":"<15-char id>"}`. No token, record, auth origin or alert is returned/sent yet.
- If `mfaId` is supplied:
  - Missing or expired (> `mfa.duration`) `_mfas` record → deletes it if found, then `400 "Invalid or expired MFA session."`.
  - `recordRef`/`collectionRef` mismatch → `400 "Invalid MFA session."`.
  - Same authentication method as the stored MFA `method` → `400 "A different authentication method is required."`.
  - Different method: deletes the `_mfas` record and completes auth normally.
- Captured MFA pending response:

```json
{"mfaId":"g3g1mdt0pe6cd54"}
```

with HTTP status `401`. Captured MFA errors: `{"data":{},"message":"A different authentication method is required.","status":400}`, `{"data":{},"message":"Invalid or expired MFA session.","status":400}`.

### Auth origins and login alert

- Runs on successful auth when `authMethod != ""` and `authAlert.enabled` is true (not on refresh/impersonate).
- Fingerprint = MD5 of `realIp + User-Agent` (the User-Agent is truncated to 200 bytes + `"..."` when longer).
- Loads `_authOrigins` for the record (newest first). If no origins exist it is the first login: the origin is saved but no alert email is sent.
- If the fingerprint is new and origins already exist and the record has an email, sends the auth alert email (`onMailerRecordAuthAlertSend`; `{ALERT_INFO}` = `<datetime> - <ip> <user-agent>`). Mailer errors are logged as warnings; no alert failure fails the login.
- New origins are pruned so at most 5 origins remain per record; existing matching origins are updated (saveRecord fires record hooks).
- Password changes delete all `_authOrigins` and `_mfas` for the record; deleting an auth record deletes `_authOrigins`, `_mfas`, `_externalAuths` and `_otps`.

## Endpoints

### `GET /api/collections/{collection}/auth-methods`

No auth required. Returns the enabled public auth methods for the collection. No request event hooks are fired (rate limit still applies).

Captured response (password enabled, OAuth2/OTP/MFA disabled):

```json
{
  "password": {"identityFields": ["email"], "enabled": true},
  "oauth2": {"providers": [], "enabled": false},
  "mfa": {"enabled": false, "duration": 0},
  "otp": {"enabled": false, "duration": 0},
  "authProviders": [],
  "usernamePassword": false,
  "emailPassword": true
}
```

Fields:

- `password.enabled`: `passwordAuth.enabled` (default true). `password.identityFields`: configured identity fields (empty array when password auth disabled); identity field list is copied verbatim when enabled.
- `usernamePassword` / `emailPassword`: `password.enabled && "username"/"email" in identityFields`.
- `mfa` / `otp`: always `enabled` + `duration` (`0` when disabled).
- `oauth2.enabled`: configured flag. `oauth2.providers` is always an array; for each configured provider that initializes successfully:
  - `name`, `displayName` (provider default or config value, fallback name), `logo` (built-in SVG string; `""` if unknown), `state` (random 30-char alphanumeric), `authURL` and its alias `authUrl`, `codeVerifier`, `codeChallenge`, `codeChallengeMethod`.
  - PKCE providers: `codeVerifier` is random 43-char alphanumeric, `codeChallenge` = base64url(SHA-256(verifier)) without padding, `codeChallengeMethod` `"S256"`; non-PKCE providers return empty strings for all three.
  - `authURL` query params are sorted and URL-encoded: `client_id`, `response_type=code`, optional `scope` (space-joined, `+`-encoded), `state`, optional `code_challenge`/`code_challenge_method`, optional `response_mode=form_post` for `apple`, and trailing `&redirect_uri=`.
- `authProviders`: legacy array cloned from providers with `logo: ""`; it is `[]` when OAuth2 is disabled (same as PocketBase). Like all successful JSON responses, `auth-methods` honors the generic `?fields=` picker; the JS SDK's `listAuthMethods()` sends `fields=mfa,otp,password,oauth2`, so legacy fields are omitted from its response.
- Every provider name accepted by collection validation has built-in defaults; the accepted list (`KnownOAuth2Providers`) is exactly PocketBase's 32 providers: `apple, bitbucket, box, discord, facebook, gitea, gitee, github, gitlab, google, instagram2, kakao, lark, linear, livechat, mailcow, microsoft, monday, notion, oidc, oidc2, oidc3, patreon, planningcenter, spotify, strava, trakt, twitch, twitter, vk, wakatime, yandex`. (`instagram` and `okta` are not accepted; `instagram2` is the Instagram provider.) A provider config that fails initialization (for example a non-object entry or a corrupted name) is silently skipped by the `try/except` in the loop.

`GET /api/collections/{collection}/auth-methods` errors: `404 "Missing or invalid collection context."` (rate-limit lookup when collection missing), `404 "Missing or invalid auth collection context."` (non-auth collection), `429` rate limit.

Captured example with GitHub OAuth2 configured (logo abbreviated in this documentation; the real response contains the full SVG):

```json
{
  "password": {"identityFields": ["email"], "enabled": true},
  "oauth2": {
    "providers": [
      {
        "name": "github",
        "displayName": "GitHub",
        "logo": "<svg ...></svg>",
        "state": "H4WxvMIgpCsg3DEOBm4XsEimjsCezr",
        "codeVerifier": "Fo0w1KwE12naRILECK9059C7hFuNcobWZDajaa8e8IX",
        "codeChallenge": "RURT_PkQO--06TDBuseli4ZW6WVn5W9_RVUgcVUuTqI",
        "codeChallengeMethod": "S256",
        "authURL": "https://github.com/login/oauth/authorize?client_id=cid&code_challenge=RURT_PkQO--06TDBuseli4ZW6WVn5W9_RVUgcVUuTqI&code_challenge_method=S256&response_type=code&scope=read%3Auser+user%3Aemail&state=H4WxvMIgpCsg3DEOBm4XsEimjsCezr&redirect_uri=",
        "authUrl": "https://github.com/login/oauth/authorize?client_id=cid&code_challenge=RURT_PkQO--06TDBuseli4ZW6WVn5W9_RVUgcVUuTqI&code_challenge_method=S256&response_type=code&scope=read%3Auser+user%3Aemail&state=H4WxvMIgpCsg3DEOBm4XsEimjsCezr&redirect_uri="
      }
    ],
    "enabled": true
  },
  "mfa": {"enabled": false, "duration": 0},
  "otp": {"enabled": true, "duration": 180},
  "authProviders": [
    {
      "name": "github",
      "displayName": "GitHub",
      "logo": "",
      "state": "H4WxvMIgpCsg3DEOBm4XsEimjsCezr",
      "codeVerifier": "Fo0w1KwE12naRILECK9059C7hFuNcobWZDajaa8e8IX",
      "codeChallenge": "RURT_PkQO--06TDBuseli4ZW6WVn5W9_RVUgcVUuTqI",
      "codeChallengeMethod": "S256",
      "authURL": "https://github.com/login/oauth/authorize?client_id=cid&code_challenge=RURT_PkQO--06TDBuseli4ZW6WVn5W9_RVUgcVUuTqI&code_challenge_method=S256&response_type=code&scope=read%3Auser+user%3Aemail&state=H4WxvMIgpCsg3DEOBm4XsEimjsCezr&redirect_uri=",
      "authUrl": "https://github.com/login/oauth/authorize?client_id=cid&code_challenge=RURT_PkQO--06TDBuseli4ZW6WVn5W9_RVUgcVUuTqI&code_challenge_method=S256&response_type=code&scope=read%3Auser+user%3Aemail&state=H4WxvMIgpCsg3DEOBm4XsEimjsCezr&redirect_uri="
    }
  ],
  "usernamePassword": false,
  "emailPassword": true
}
```

### `POST /api/collections/{collection}/auth-with-password`

Public (no auth required). Authenticates with an identity field and password.

Request body (`application/json`, form or multipart):

| Field | Type | Required | Validation | Description |
|---|---|---|---|---|
| `identity` | string | yes | required, length 1..255 | Email, username or other configured identity value. |
| `password` | string | yes | required, length 1..255 | Plain password. |
| `identityField` | string | no | if non-empty: length 1..255 and must be in `passwordAuth.identityFields` (`validation_in_invalid "Must be a valid value."`) | Explicit identity field. |

Errors:

| Status | Message / data | Cause |
|---|---|---|
| `400` | `An error occurred while loading the submitted data.` `data:{}` | Body parse error. |
| `400` | `An error occurred while validating the submitted data.` with field errors | Validation failure (e.g. `identity`/`password` required). |
| `403` | `The collection is not configured to allow password authentication.` | `passwordAuth.enabled` is false. |
| `400` | `Failed to authenticate.` `data:{}` | Unknown record, wrong password, or dummy-hash timing check. |
| `403` | `The request doesn't satisfy the collection requirements to authenticate.` | `authRule` rejects the record. |
| `500` | default internal error | Identity field lookup/index error. |
| `401` | `{"mfaId":"..."}` | MFA step pending. |

Flow:

1. Resolve auth collection; require `passwordAuth.enabled`.
2. Validate body; set request-info context `"password"`.
3. Lookup: if `identityField` given, look up that field (requires its single-column unique index; uses `COLLATE NOCASE` only when the index column has `nocase` collation). Otherwise iterate `passwordAuth.identityFields`, putting `email` first if there are multiple fields and the first is not `email`; skip `email` lookups when the identity is not a valid email format; stop at the first found record. SQL matching is case-sensitive unless the field's unique index collates `nocase`; the default Coronet `email` unique index has no `nocase` collation, so uppercase email identity fails login while email recovery endpoints use `COLLATE NOCASE`.
4. Determine MFA applicability via `mfa.rule`; update `_authOrigins` and send alert as described above.
5. Event `onRecordAuthWithPasswordRequest` is triggered with `data:{identity,password,identityField}` and `record` (may be `nil`). The default finalizer re-reads `password` from `ev.data`, validates the record password (for nil record it performs a dummy bcrypt verification using a random collection record to reduce timing leaks), and on failure raises `400 "Failed to authenticate."`; on success calls the auth response pipeline with `authMethod:"password"`, `meta:nil`.

Captured success response (`token` is the real JWT returned; it expires after the collection's `authToken.duration`):

```json
{
  "record": {
    "collectionId": "_pb_users_auth_",
    "collectionName": "users",
    "id": "f3uckdif87ngepi",
    "email": "alice@example.com",
    "emailVisibility": true,
    "verified": false,
    "name": "Alice",
    "avatar": "",
    "created": "2026-12-18 18:02:08.272Z",
    "updated": "2026-12-18 18:02:08.272Z"
  },
  "token": "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJleHAiOjE3OTgwNDkwMjAsInR5cGUiOiJhdXRoIiwiaWQiOiJmM3Vja2RpZjg3bmdlcGkiLCJjb2xsZWN0aW9uSWQiOiJfcGJfdXNlcnNfYXV0aF8iLCJyZWZyZXNoYWJsZSI6dHJ1ZX0.qP2qJCq_G04yiN9BaEIfEg90RC7Rv2zQROx09nL_CD8"
}
```

Captured validation errors:

```json
{"data":{"identity":{"code":"validation_required","message":"Cannot be blank."},"password":{"code":"validation_required","message":"Cannot be blank."}},"message":"An error occurred while validating the submitted data.","status":400}
```

```json
{"data":{"identityField":{"code":"validation_in_invalid","message":"Must be a valid value."}},"message":"An error occurred while validating the submitted data.","status":400}
```

Hooks fired: `onRecordAuthWithPasswordRequest`, `onRecordAuthRequest`, `onRecordEnrich` (and auth-origin record hooks / `onMailerRecordAuthAlertSend` when alert tracking applies). Rate-limit labels: `<name>:authWithPassword`, `<name>:auth`, `*:authWithPassword`, `*:auth`, `METHOD /path`, `/path`.

### `POST /api/collections/{collection}/auth-refresh`

Requires a valid auth token from the same collection (middleware errors above). Rate-limit tag `authRefresh`.

No body fields are used. Handler:

1. `e.auth` is the loaded auth record; if nil (normally unreachable through middleware) → `404 "Missing auth record context."`.
2. Trigger `onRecordAuthRefreshRequest` with `data:{}`.
3. Default finalizer reads the raw `Authorization` header token (strips `Bearer ` case-insensitively), parses it unverified, and if the JWT claim `refreshable` is truthy (`true`, `"true"`, `"1"`, non-zero int, etc. via `boolValue`), creates a new auth token (`newAuthToken`, refreshable true); token creation failure → `500 "Failed to refresh auth token."`. Non-refreshable tokens (impersonation/static) are returned unchanged.
4. Calls the auth response pipeline with `authMethod:""`, `meta:nil` (so no MFA check and no auth alert, but `authRule` check, `onRecordAuthRequest`, enrich and `?expand=` still apply).

Response is `200 {"token":"...","record":{...}}`. `?expand=` is supported. Hook errors/response: `onRecordAuthRefreshRequest` → `onRecordAuthRequest` → `onRecordEnrich`.

Captured open-guest/error responses:

```json
{"data":{},"message":"The request requires valid record authorization token.","status":401}
```

```json
{"data":{},"message":"The request requires auth record from users collection.","status":403}
```

```json
{"data":{},"message":"The request requires valid record authorization token.","status":401}
```

### `POST /api/collections/{collection}/request-otp`

Public. Requires `otp.enabled` (else `403 "The collection is not configured to allow OTP authentication."`). Rate-limit tag `requestOTP`.

Request body:

| Field | Type | Required | Validation | Description |
|---|---|---|---|---|
| `email` | string | yes | required, length 1..255, valid email (`validation_is_email`) | Account email to send the OTP to. |

Flow:

- Body parse failure → `400 "An error occurred while loading the submitted data."`; validation errors → `400 "An error occurred while validating the submitted data."` with field errors (e.g. `{"data":{"email":{"code":"validation_required","message":"Cannot be blank."}},...}`).
- Looks up the record by email using `COLLATE NOCASE` (internal `findRecordByEmailRaw`); does not error when missing.
- Generates a numeric OTP password of `otp.length` digits (default 8) from alphabet `1234567890` and triggers `onRecordRequestOTPRequest` with `data:{email,password}` and `record` (may be nil).
- Default finalizer:
  - If `record` is nil: responds `200 {"otpId":"<random 15-char lowercase alphanumeric>"}` without creating an `_otps` record or sending email (anti-enumeration).
  - If found: in non-dev mode, counts existing non-expired `_otps` records for the record; when more than 9 recent OTPs exist it reuses the newest existing OTP (`_otps` ordered by `created DESC`) and returns its id without sending a new email. Otherwise creates an `_otps` record `{collectionRef, recordRef, password:<bcrypt hash cost 8>}`, saves it, sends the OTP email with `{OTP_ID}`/`{OTP}` via `onMailerRecordOTPSend`, and after sending fills `sentTo` with the first recipient address (if empty) and saves the OTP record. Mail send failures are logged and delete the newly created OTP record (the response still returns its id).
  - Responds `200 {"otpId":"<id>"}`.

Captured response:

```json
{"otpId":"mkfo0vgjvf24swo"}
```

Response for unknown email (also captured): `{"otpId":"q8qyyljrj4bypg7"}` (15-char random id; no email sent). Hooks: `onRecordRequestOTPRequest`, plus `onMailerRecordOTPSend` when sending. Rate limit labels include `requestOTP` tag.

### `POST /api/collections/{collection}/auth-with-otp`

Public. Requires `otp.enabled` else `403 "The collection is not configured to allow OTP authentication."`. Rate-limit tags `authWithOTP`, `auth`.

Request body:

| Field | Type | Required | Validation | Description |
|---|---|---|---|---|
| `otpId` | string | yes | required, length 1..255 | OTP id returned by `request-otp` or the OTP email. |
| `password` | string | yes | required, length 1..71 | One-time password. |
| `mfaId` | string | no (query or body) | MFA session id handled by auth response pipeline | Used when MFA is enabled. |

Errors/flows:

- Body parse failure → `400 "An error occurred while loading the submitted data."`; validation errors → `400 "An error occurred while validating the submitted data."` with field errors (e.g. combined `otpId`/`password` required errors).
- Sets request-info context `"otp"`.
- Finds `_otps` by id; if missing, collection mismatch, expired (`age > otp.duration`), or the referenced auth record is missing → `400 "Invalid or expired OTP."` with `data:{}` (the period is added by `errorJson`'s `sentenize`).
- Consumes a hard-coded rate limit: 5 attempts per 180 seconds per `(record id, real IP)` key. Exceeding returns `429 {"data":{},"message":"Too many attempts, please try again later with a new OTP.","status":429}`. This limit applies regardless of `settings.rateLimits.enabled`/superuser status.
- Validates the bcrypt OTP password; mismatch → `400 "Invalid or expired OTP."`.
- Triggers `onRecordAuthWithOTPRequest` with `data:{otpId,password}` and `record`. Default finalizer:
  - Deletes the used `_otps` record (delete errors logged).
  - If the record is unverified and the OTP's `sentTo` is non-empty and equals the record's email: sets `verified = true`; if MFA is disabled, sets a random 30-char password and refreshes `tokenKey` (invalidating existing tokens); saves the record (save errors are logged and do not abort auth).
  - Calls the auth response pipeline with `authMethod:"otp"`, `meta:nil` (MFA check applies if enabled; auth origin/alert applies).

Success response uses the standard auth shape `{record, token}` (captured from an in-process Coronet request; token real):

```json
{
  "record": {
    "collectionId": "pbc_2535524349",
    "collectionName": "otpusers",
    "id": "giaapwpmydqwh1l",
    "email": "o@example.com",
    "emailVisibility": false,
    "verified": false
  },
  "token": "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJleHAiOjE3OTgwNTAwMDIsInR5cGUiOiJhdXRoIiwiaWQiOiJnaWFhcHdwbXlkcXdoMWwiLCJjb2xsZWN0aW9uSWQiOiJwYmNfMjUzNTUyNDM0OSIsInJlZnJlc2hhYmxlIjp0cnVlfQ.19pxQQ7eX--D8Ne0e7zxApp_eZA-nY4G4ucHri7Zrfk"
}
```

Captured error:

```json
{"data":{},"message":"Invalid or expired OTP.","status":400}
```

Hooks: `onRecordRequestOTPRequest`? no (that's request-otp); auth-with-otp fires `onRecordAuthWithOTPRequest`, `onRecordAuthRequest`, `onRecordEnrich`; deleting/re-saving OTP/record fires record hooks (`onRecordDelete*`, `onRecordUpdate*`).

### `POST /api/collections/{collection}/request-password-reset`

Public. Requires `passwordAuth.enabled`; if disabled returns **`400`** `"The collection is not configured to allow password authentication."` (note: `400`, not `403`). Rate-limit tag `requestPasswordReset`.

Request body:

| Field | Type | Required | Validation |
|---|---|---|---|
| `email` | string | yes | required, length 1..255, valid email (`validation_is_email`) |

Flow and response:

- Invalid body/format → `400 "An error occurred while loading the submitted data."`; validation error → `400 "An error occurred while validating the submitted data."` with `data.email`.
- Unknown email → `204` (no email).
- Uses an in-memory resend-suppression key `@limitPasswordResetEmail_<collectionId><recordId>` in `app.store`. While the key exists, repeat requests return `204` without sending another email. The key expires after 2 minutes (matching PocketBase's `time.AfterFunc(2*time.Minute, Remove)`; Coronet also checks the stored expiry lazily) and is removed immediately by a successful `confirm-password-reset`.
- Triggers `onRecordRequestPasswordResetRequest` with `data:{}` and `record`. Default finalizer calls `sendRecordPasswordReset` (creates a `passwordReset` token with `email` claim, renders `resetPasswordTemplate`, fires `onMailerRecordPasswordResetSend`; error for the installer superuser email is logged), stores the suppression key on success, and returns `204`.
- Superuser installer email (`__pbinstaller@example.com`): mailer build raises `cannot reset the password for the installer superuser`; the handler logs it, does not set the suppression key, and still returns `204`.

Hooks: `onRecordRequestPasswordResetRequest`, `onMailerRecordPasswordResetSend`.

### `POST /api/collections/{collection}/confirm-password-reset`

Public. Does not check `passwordAuth.enabled` (it only requires an auth collection). Rate-limit tag `confirmPasswordReset`.

Request body:

| Field | Type | Required | Validation |
|---|---|---|---|
| `token` | string | yes | required; verified as a `passwordReset` token for this collection (`validation_invalid_token "Invalid or expired token."` / `validation_token_collection_mismatch "The provided token is for different auth collection."`) |
| `password` | string | yes | required; length from collection password field `min` (default 8) to 255 (`validation_length_out_of_range "The length must be between N and 255."` with `params:{min,max}`) |
| `passwordConfirm` | string | yes | required; must equal `password` (`validation_values_mismatch "Values don't match."`) |

Flow:

- Parse/validation errors → `400 "An error occurred while validating the submitted data."` with field errors; bind errors → `400 "An error occurred while loading the submitted data."`.
- After validation if the token no longer resolves to a record → `400 "Invalid or expired password reset token."` with `data:{}`.
- Triggers `onRecordConfirmPasswordResetRequest` with `data:{token,password}` and the token's record. Default finalizer:
  - Sets the new password (`setPassword`).
  - If the record is unverified and the token's `email` claim equals the record's email, sets `verified = true`.
  - Saves the record; `ValidationError` is re-raised (field validation errors), API errors re-raised, other save failures become `400 "Failed to set new password."` with `data:{}`.
  - Removes the password-reset resend key if present; responds `204` (empty body).
- Because the password field validation still runs in `saveRecord`, a password longer than the password field `max` (default 71) fails field validation even though the form check allows 255.
- Password change side effects (refresh tokenKey, delete `_mfas`/`_authOrigins`, revoke tokens) apply on save.

Captured error:

```json
{"data":{"token":{"code":"validation_invalid_token","message":"Invalid or expired token."}},"message":"An error occurred while validating the submitted data.","status":400}
```

Hooks: `onRecordConfirmPasswordResetRequest`, record update hooks (`onRecordUpdate`, `onRecordValidate`, `onRecordUpdateExecute`, `onRecordAfterUpdateSuccess`/`Error`), `onMailerRecordAuthAlertSend` not fired here.

### `POST /api/collections/{collection}/request-verification`

Public. For `_superusers` returns `400 "All superusers are verified by default."` with `data:{}`. Rate-limit tag `requestVerification`.

Request body:

| Field | Type | Required | Validation |
|---|---|---|---|
| `email` | string | yes | required, length 1..255, valid email |

Flow:

- Validation/bind errors as above (`An error occurred while loading/validating the submitted data.`).
- Unknown email → `204` with no email.
- Record lookup uses `COLLATE NOCASE` email.
- In-memory resend key `@limitVerificationEmail_<collectionId><recordId>` in `app.store`, expiring after 2 minutes (matching PocketBase) and removed immediately by `confirm-verification`. If the record is unverified and the key is present → `204` without sending another email; for an already verified record the request also returns `204` without sending.
- Triggers `onRecordRequestVerificationRequest` with `data:{}`. Default finalizer: if record already verified → `204`; otherwise sends verification email (`sendRecordVerification` creates a `verification` token with `email` claim, renders `verificationTemplate`, fires `onMailerRecordVerificationSend`; failures logged), stores the resend key, responds `204`.

Hooks: `onRecordRequestVerificationRequest`, `onMailerRecordVerificationSend`.

### `POST /api/collections/{collection}/confirm-verification`

Public. For `_superusers` → `400 "All superusers are verified by default."`. Rate-limit tag `confirmVerification`.

Request body:

| Field | Type | Required | Validation |
|---|---|---|---|
| `token` | string | yes | required; must be a valid `verification` token for this collection and matching email claim |

Token validation errors (`data.token`):

| Code | Message | Condition |
|---|---|---|
| `validation_invalid_token_claims` | `Missing email token claim.` | JWT has no `email` claim. |
| `validation_invalid_token` | `Invalid or expired token.` | Token cannot be resolved for this collection/type. |
| `validation_token_collection_mismatch` | `The provided token is for different auth collection.` | Token belongs to another auth collection. |
| `validation_token_email_mismatch` | `The record email doesn't match with the requested token claims.` | Record email differs from `email` claim. |

Flow:

- Missing token / token validation failure → `400 "An error occurred while validating the submitted data."` with `data.token`.
- If the token resolves to no record after validation → `400 "Invalid or expired verification token."` with `data:{}`.
- Triggers `onRecordConfirmVerificationRequest` with `data:{}`. Default finalizer:
  - If not already verified: sets `verified = true`; if `passwordAuth.enabled` is false, sets a random password and refreshes `tokenKey`; saves (`ValidationError` re-raised, `ApiError` re-raised, other failures → `400 "An error occurred while saving the verified state."`).
  - Removes the verification resend key if present; responds `204`.
- Verified-upgrade side effects: existing `_externalAuths` for the record are deleted and `tokenKey` refreshed when a record transitions from unverified to verified.

Captured invalid-token error (`token:"abc"`):

```json
{"data":{"token":{"code":"validation_invalid_token_claims","message":"Missing email token claim."}},"message":"An error occurred while validating the submitted data.","status":400}
```

### `POST /api/collections/{collection}/request-email-change`

Requires a valid auth token from the same collection (see middleware errors above). For `_superusers` → `400 "All superusers can change their emails directly."`. Rate-limit tag `requestEmailChange`.

Request body:

| Field | Type | Required | Validation |
|---|---|---|---|
| `newEmail` | string | yes | required, length 1..255; valid email (`validation_is_email "Must be a valid email address."`); must differ from current email (`validation_not_in_invalid "Must not be in list."`); must not already belong to another record in the same collection (`validation_invalid_new_email "Invalid new email address."`) |

- The uniqueness check only looks inside the same collection (`findRecordByEmailRaw` on `collection`); another collection may have the same email.
- Body parse/validation errors use the standard `loading`/`validating` messages.
- Triggers `onRecordRequestEmailChangeRequest` with `data:{newEmail}` and the auth record. Default finalizer calls `sendRecordChangeEmail(record, newEmail)` which creates an `emailChange` token with `email`/`newEmail` claims, renders `confirmEmailChangeTemplate`, and fires `onMailerRecordEmailChangeSend` (to the new email address). Errors become `400 "Failed to request email change."` with `data:{}`; success returns `204`.

Captured errors/logged responses:

- Guest: `{"data":{},"message":"The request requires valid record authorization token.","status":401}`
- Same email: `{"data":{"newEmail":{"code":"validation_not_in_invalid","message":"Must not be in list."}},"message":"An error occurred while validating the submitted data.","status":400}`
- Valid new email: HTTP `204` empty body.
- Duplicate email in another collection (captured with `admin@example.com` in `users`): HTTP `204` empty body (no same-collection collision).

Hooks: `onRecordRequestEmailChangeRequest`, `onMailerRecordEmailChangeSend`.

### `POST /api/collections/{collection}/confirm-email-change`

Public. For `_superusers` → `400 "All superusers can change their emails directly."`. Rate-limit tag `confirmEmailChange`.

Request body:

| Field | Type | Required | Validation |
|---|---|---|---|
| `token` | string | yes | required; `emailChange` token for this collection with non-empty `newEmail` claim |
| `password` | string | yes | required; length 1..100; must match the record password (`validation_invalid_password "Missing or invalid auth record password."`) |

Token validation errors (`data.token`):

| Code | Message | Condition |
|---|---|---|
| `validation_invalid_token_payload` | `Invalid token payload - newEmail must be set.` | Claim `newEmail` missing/empty. |
| `validation_invalid_token` | `Invalid or expired token.` | Token doesn't resolve to a record. |
| `validation_token_collection_mismatch` | `The provided token is for different auth collection.` | Token from another collection. |
| `validation_invalid_token_email` | `The new email address is invalid.` | A record with `newEmail` already exists in the collection. |

Flow:

- Bind/validation failures → `400 "An error occurred while loading the submitted data."` / `"An error occurred while validating the submitted data."` with field errors (captured example: `{"data":{"token":{"code":"validation_invalid_token_payload","message":"Invalid token payload - newEmail must be set."},"password":{"code":"validation_invalid_password","message":"Missing or invalid auth record password."}},"message":"An error occurred while validating the submitted data.","status":400}`).
- After validation, if token parsing still fails or record missing → `400 "Invalid or expired token."` with `data:{}`.
- Triggers `onRecordConfirmEmailChangeRequest` with `data:{newEmail}`. Default finalizer sets `email = newEmail` and `verified = true`, saves the record (`ValidationError` re-raised, `ApiError` re-raised, other failures → `400 "Failed to confirm email change."`), and responds `204`.
- Changing the email refreshes `tokenKey` on save, invalidating previous tokens.

Hooks: `onRecordConfirmEmailChangeRequest`, record update hooks, email-change tokens/mailer hooks as above.

### `POST /api/collections/{collection}/impersonate/{id}`

Requires superuser auth via `requireSuperuserAuth`: missing/invalid token → `401 "The request requires valid record authorization token."`; non-superuser record → `403 "The authorized record is not allowed to perform this action."`. The handler also checks superuser again (default `403`). No collection-specific rate-limit middleware/tag (global rate-limit middleware applies).

Path parameter: `id` — auth record id in `{collection}`. `{collection}` must be an `auth` collection (`404 "Missing or invalid auth collection context."` for missing/non-auth).

Request body:

| Field | Type | Required | Validation |
|---|---|---|---|
| `duration` | int (number or numeric string) | no | optional; non-numeric/invalid type → `400 "An error occurred while loading the submitted data."` with `data:{}`; negative → `400 "An error occurred while validating the submitted data."` with `data.duration` error `code:"validation_min_greater_equal_than_required"`, `message:"Must be no less than 0."`, `params:{threshold:0}` |

Flow:

- Record lookup by id; missing → `404 "The requested resource wasn't found."` (standard default not-found message).
- Generates a **static** auth token (`refreshable:false`) with the requested duration; duration `0` uses the collection's `authToken.duration`.
- Calls the auth response pipeline with `authMethod:""`, `meta:nil` — so `authRule` is still checked, `onRecordAuthRequest` and `onRecordEnrich` run, `?expand=` works, and MFA/login-alert tracking are skipped.
- Token generation failure → `500 "Failed to generate static auth token."` (the period is added by `sentenize`).

Captured success response:

```json
{
  "record": {
    "collectionId": "_pb_users_auth_",
    "collectionName": "users",
    "id": "f3uckdif87ngepi",
    "email": "alice@example.com",
    "emailVisibility": true,
    "verified": false,
    "name": "Alice",
    "avatar": "",
    "created": "2026-12-18 18:02:08.272Z",
    "updated": "2026-12-18 18:02:08.272Z"
  },
  "token": "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJleHAiOjE3OTc2MjA3MjYsInR5cGUiOiJhdXRoIiwiaWQiOiJmM3Vja2RpZjg3bmdlcGkiLCJjb2xsZWN0aW9uSWQiOiJfcGJfdXNlcnNfYXV0aF8iLCJyZWZyZXNoYWJsZSI6ZmFsc2V9.CFKXEWYgVbCFjvgRijKVvZR5neYi5hgXcXQDHDLOJQo"
}
```

Captured errors: guest `401`; regular user `403 "The authorized record is not allowed to perform this action."`; missing record `404 "The requested resource wasn't found."`; negative duration validation error as above.

### `POST /api/collections/{collection}/auth-with-oauth2`

Public. Requires `oauth2.enabled` else `403 "The collection is not configured to allow OAuth2 authentication."`. Rate-limit tags `authWithOAuth2`, `auth`.

If the request already has a valid auth record from the same collection, it is used as the fallback record to link the external provider to; otherwise records are matched by existing `_externalAuths` `(provider, providerId)`, then by email (case-insensitive raw lookup).

Request body:

| Field | Type | Required | Validation / default |
|---|---|---|---|
| `provider` | string | yes | required; length 0..100 (`validation_length_out_of_range "The length must be between 0 and 100."`, `params:{min:0,max:100}` when > 100 runes); must be configured on the collection (`validation_invalid_provider "Provider with name <name> is missing or is not enabled."` with `params:{name}`) |
| `code` | string | yes | required |
| `codeVerifier` | string | no | PKCE verifier passed to the token endpoint when the provider uses PKCE |
| `redirectURL` | string | no | Redirect URI sent to the token endpoint; alias `redirectUrl` accepted when `redirectURL` is empty |
| `createData` | object | no | Extra fields for a newly created auth record; `null` treated as `{}`; other non-object types → `400 "An error occurred while loading the submitted data."` with `data:{}` |

- Validation failures and bad `createData` use message `An error occurred while loading the submitted data.` (not the usual "validating" message). Captured:

```json
{"data":{"provider":{"code":"validation_required","message":"Cannot be blank."},"code":{"code":"validation_required","message":"Cannot be blank."}},"message":"An error occurred while loading the submitted data.","status":400}
```

```json
{"data":{"provider":{"code":"validation_invalid_provider","message":"Provider with name nope is missing or is not enabled.","params":{"name":"nope"}}},"message":"An error occurred while loading the submitted data.","status":400}
```

Flow:

1. Resolve auth collection; require OAuth2 enabled; if current auth record is from the same collection save it as fallback; set request-info context `"oauth2"`.
2. Initialize provider config (defaults by provider name plus configured overrides). Initialization failure → `500 "Failed to init provider <name>."`.
3. Fetch token (`fetchOAuth2Token`) with `code`, `codeVerifier` (only when PKCE); failure → `400 "Failed to fetch OAuth2 token."` with `data:{}`. Then fetch user info (`fetchOAuth2User`); failure → `400 "Failed to fetch OAuth2 user."`. These two operations can be replaced in library/test code via exported `oauth2FetchToken` / `oauth2FetchUser` globals; by default they make HTTP requests (30 s timeout) to configured token/user-info URLs. Apple uses the ID token claims (unverified parse) for user info.
4. For Apple, if `user.name` is empty, a name stored by the redirect flow under `@redirect_name_<code>` is consumed and removed.
5. Record matching: existing `_externalAuths` row by `(collection.id, provider, providerId)` → its `recordRef` record (`404` if missing); else fallback auth record; else existing record by email (case-insensitive).
6. Trigger `onRecordAuthWithOAuth2Request` with event data:
   `{provider, providerName, code, codeVerifier, redirectURL, createData, oauth2User:{...}, isNewRecord:<bool>}` and `record` (nil for sign-up). Default finalizer:
   - **New record** (`ev.record == nil`): superusers are not allowed to sign up (raises; converted to `400 "Failed to authenticate."` with `data:{}`). Builds payload from `createData`, fills `email` from OAuth user if absent, and fills mapped fields if configured and not already present: `mappedFields.id`, `mappedFields.name`, `mappedFields.username` (only if available/unique-valid), `mappedFields.avatarURL` (skipped when the mapped field is a file field; Coronet does not download avatars). Sets random 30-char password if none provided; loads values into a new record and saves. If the created record's email equals the OAuth user's email and it is unverified, marks it `verified = true` and saves again.
   - **Existing record**: if the record is not the already-logged-in auth record and the record is unverified, sets a random password and refreshes `tokenKey`. If the record is unverified (regardless of logged-in state), deletes all existing `_externalAuths` for the record (the just-found external auth row is not reused). If record email is empty and user email is non-empty, sets email. If unverified and (email empty or email equals user email), sets `verified = true`. Saves if any change.
   - Saves/finds `_externalAuths` record `{collectionRef, recordRef, provider, providerId}` when no existing row was found. Save failures become `400 "Failed to authenticate."` with `data:{}` (validation errors are preserved).
   - Calls the auth response pipeline with `authMethod:"oauth2"` and meta object built from the OAuth user: keys `expiry`, `rawUser`, `id`, `name`, `username`, `avatarURL`, `accessToken`, `refreshToken`, `email`, `avatarUrl` (duplicate alias), plus `isNew` boolean. Because `authMethod` is non-empty, MFA and auth alert tracking apply.

Captured response with a mocked provider (real in-process Coronet dispatch):

```json
{
  "meta": {
    "expiry": "2027-01-01 00:00:00.000Z",
    "rawUser": {"id": 12345, "login": "octocat"},
    "id": "12345",
    "name": "Octo Cat",
    "username": "octocat",
    "avatarURL": "https://example.com/a.png",
    "accessToken": "at",
    "refreshToken": "rt",
    "email": "octo@example.com",
    "avatarUrl": "https://example.com/a.png",
    "isNew": true
  },
  "record": {
    "collectionId": "pbc_193752044",
    "collectionName": "oauthusers",
    "id": "s9h25vjucdommu9",
    "email": "octo@example.com",
    "emailVisibility": false,
    "verified": true
  },
  "token": "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJleHAiOjE3OTgwNTAwNjQsInR5cGUiOiJhdXRoIiwiaWQiOiJzOWgyNXZqdWNkb21tdTkiLCJjb2xsZWN0aW9uSWQiOiJwYmNfMTkzNzUyMDQ0IiwicmVmcmVzaGFibGUiOnRydWV9.Jn6ODIRYYM6Ar6hALhvXLx0_6us1alQSI2QtjXPqddQ"
}
```

A second login with the same provider returns the same record and `"isNew": false`.

Other errors: existing external-auth record points at a missing auth record → `404` default; invalid provider config at auth time → `500 "Missing or invalid provider config."` or `500 "Failed to init provider <name>."`; save/validation failure during record create/update is converted to `400 "Failed to authenticate."` (`ValidationError` preserved if thrown as such); `403` authRule failure.

Hooks: `onRecordAuthWithOAuth2Request`, `onRecordAuthRequest`, `onRecordEnrich`, record save hooks for created/updated auth record and `_externalAuths` record, record delete hooks for removed external auths, plus auth alert mailer hook.

### `GET /api/oauth2-redirect` and `POST /api/oauth2-redirect`

Public, HTML responses, bound with `skipSuccessActivityLog` (successful responses are not logged as success activity; errors still logged).

GET query params: `state`, `code`, `error`. POST body (`application/json`/form): `state`, `code`, `error`, and Apple `user` (JSON name payload). Body parse failure → failure page `400`.

Logic (shared by both methods):

1. If `state` is empty → HTML failure page with HTTP `400`.
2. Look up an open realtime client whose id equals `state` (`app.realtimeClients`), and verify the client is subscribed to the `@oauth2` topic. If no such client → HTML failure page `400`.
3. If `code` is non-empty and `error` is empty:
   - If POST `user` (Apple) is present, parse it as JSON `{name:{firstName,lastName}}`, build `firstName lastName` (truncated to 150 chars, trimmed), and store it in `app.store["@redirect_name_<code>"]`; invalid JSON is logged as a warning; key length > 1000 is ignored/logged.
   - Compare the redirect request's real IP with the client's recorded connection IP (`pbRealtimeClientIP`). If both exist and differ, generate a random 50-char confirmation key, store the redirect data in that realtime client's context under the key, and return HTML `200` confirmation page with a form posting `state` and a `key` button value to `/api/oauth2-redirect/confirm` (second submit button without `key` cancels).
4. Otherwise finalize: queue a realtime SSE event named `@oauth2` with data JSON `{state, code, error?}` to the client's pending frames through `queueRealtimeMessage` (so `onRealtimeMessageSend` fires), unsubscribe the client from `@oauth2`, and render:
   - success page `200` when `code` is non-empty and `error` is empty;
   - failure page `400` otherwise.

Failure page body (captured, HTTP `400`, `Content-Type: text/html; charset=utf-8`; the layout mirrors PocketBase `apis/internal/systemui/layout.html`, including the blank lines and the stylesheet link to the embedded admin UI CSS asset when the UI is built in):

```html
<!DOCTYPE html>
<html>
<head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Authentication failed</title>



    <link rel="stylesheet" type="text/css" href="/_/assets/index-<hash>.css">

</head>
<body>

<div class="wrapper p-base txt-center">
    <h3>Authentication failed</h3>
    <main class="m-t-base txt-lg">
        <p>You can close this window and go back to the app to try again.</p>
    </main>
    <script>window.close()</script>
</div>

</body>
</html>
```

Success/confirmation pages use the same shell with titles `Authentication completed` / `Confirm authentication`; the confirmation page includes:

```html
<form action="/api/oauth2-redirect/confirm" method="POST" ...>
  <input type="hidden" name="state" value="...">
  <div><button type="submit" name="key" value="...">Confirm authentication</button></div>
</form>
```

Live SDK flow: the JS SDK's all-in-one `authWithOAuth2()` opens a realtime connection, subscribes to `@oauth2`, and uses that realtime `clientId` (40 chars) as the OAuth2 `state` query parameter in the provider URL; after the provider redirects to `/api/oauth2-redirect?state=<clientId>&code=...`, this handler finds the client by that id and delivers the `@oauth2` event to its SSE stream. The random 30-char `state` returned by `auth-methods` is only used for manually constructed provider URLs.

### `POST /api/oauth2-redirect/confirm`

Public, HTML response. Body: `state`, `key`.

- Parse failure or unknown/closed client/unsubscribed client → failure page `400`.
- Hard rate limit: 3 attempts per 180 seconds per `(state, real IP)` key (independent of settings). Exceeded → sends realtime `@oauth2` event with `{state, error:"Too many attempts, please try again later."}`, unsubscribes client, returns failure page `400`.
- If `key` is empty → sends `{state, error:"Cancelled authentication."}`.
- If the key is not found in the realtime client's context → sends `{state, error:"Missing or invalid OAuth2 client data."}`.
- Otherwise retrieves the stored redirect data `{state, code, error?}` and finalizes like the redirect endpoint (unsubscribe, send `@oauth2` event, render success `200` if code present and no error, else failure `400`).

Captured result for invalid state (`state:"x"`): failure HTML page with HTTP `400`.

## Errors summary

Common auth error responses (all standard envelope unless noted):

| Status | Message | Where |
|---|---|---|
| `400` | `An error occurred while loading the submitted data.` | `bindBody` parse failures (all auth handlers), `auth-with-oauth2` validation/bad `createData`, `impersonate` bad duration type. |
| `400` | `An error occurred while validating the submitted data.` | Field validation in auth handlers (`data` contains field errors). |
| `400` | `Failed to authenticate.` | Wrong password / unknown identity / OAuth2 sign-up failure / MFA rule failure. |
| `400` | `Failed to read MFA Id.` | Body parse failure while reading MFA id from body. |
| `400` | `Invalid or expired MFA session.` / `Invalid MFA session.` / `A different authentication method is required.` | MFA checks. |
| `400` | `Invalid or expired OTP.` | `auth-with-otp` invalid/expired/wrong OTP. |
| `429` | `Too many attempts, please try again later with a new OTP.` | `auth-with-otp` hard limit. |
| `400` | `Invalid or expired OTP.`, `Invalid or expired token.`, `Invalid or expired password reset token.`, `Invalid or expired verification token.` | Confirm endpoints (some `data:{}`; validation-token errors appear in `data.token`). |
| `400` | `The collection is not configured to allow password authentication.` | `request-password-reset` (status `400`). |
| `403` | `The collection is not configured to allow password authentication.` | `auth-with-password`. |
| `403` | `The collection is not configured to allow OTP authentication.` | `request-otp` / `auth-with-otp`. |
| `403` | `The collection is not configured to allow OAuth2 authentication.` | `auth-with-oauth2`. |
| `403` | `The request doesn't satisfy the collection requirements to authenticate.` | `authRule` failure in auth response. |
| `403` | `The request requires auth record from <name> collection.` | `requireSameCollectionContextAuth`. |
| `404` | `Missing or invalid collection context.` / `Missing or invalid auth collection context.` | Collection lookup failures. |
| `404` | `Missing auth record context.` | `auth-refresh` without loaded record (defensive). |
| `404` | `The requested resource wasn't found.` | Impersonate missing record / OAuth2 external-auth dangling reference. |
| `401` | `{"mfaId":"..."}` | MFA pending (non-standard body). |
| `500` | `Failed to create auth token.` / `Failed to refresh auth token.` / `Failed to generate static auth token.` | Token generation errors. |
| `500` | `Failed to create MFA record.` | `_mfas` save failures / missing `_mfas` collection. |
| `500` | `Failed to init provider <name>.` / `Missing or invalid provider config.` | OAuth2 provider setup failure. |
| `400` | `Failed to fetch OAuth2 token.` / `Failed to fetch OAuth2 user.` | OAuth2 HTTP exchange failure. |
| `400` | `All superusers are verified by default.` / `All superusers can change their emails directly.` | Superuser restrictions. |
| `400` | `Failed to request email change.` / `Failed to confirm email change.` / `Failed to set new password.` / `An error occurred while saving the verified state.` | Save/side-effect failures in confirm/request handlers. |

## Examples

### curl

```bash
BASE=http://127.0.0.1:8431

# list auth methods
curl "$BASE/api/collections/users/auth-methods"

# login with password
curl -X POST "$BASE/api/collections/users/auth-with-password" \
  -H 'Content-Type: application/json' \
  -d '{"identity":"alice@example.com","password":"1234567890"}'

# refresh token
curl -X POST "$BASE/api/collections/users/auth-refresh" \
  -H 'Authorization: Bearer <auth-token>' -d ''

# request a password reset email
curl -X POST "$BASE/api/collections/users/request-password-reset" \
  -H 'Content-Type: application/json' \
  -d '{"email":"alice@example.com"}'

# superuser impersonation (duration seconds, 0 = collection default)
curl -X POST "$BASE/api/collections/users/impersonate/f3uckdif87ngepi" \
  -H 'Authorization: Bearer <superuser-token>' \
  -H 'Content-Type: application/json' \
  -d '{"duration":3600}'
```

### JavaScript SDK (`pocketbase`)

```js
import PocketBase from 'pocketbase';

const pb = new PocketBase('http://127.0.0.1:8431');

// password auth; authStore persists token and record
const auth = await pb.collection('users').authWithPassword('alice@example.com', '1234567890');
console.log(auth.token, auth.record);

// request OTP / auth with OTP (requires otp.enabled on the collection)
const { otpId } = await pb.collection('users').requestOTP('alice@example.com');
const otpAuth = await pb.collection('users').authWithOTP(otpId, '123456');

// refresh auth token (uses the Authorization header from authStore)
await pb.collection('users').authRefresh();

// password reset / verification / email change
await pb.collection('users').requestPasswordReset('alice@example.com');
await pb.collection('users').requestVerification('alice@example.com');
await pb.collection('users').requestEmailChange('new@example.com');
```

## See also

- [HTTP API overview](overview.md)
- [Records API](records.md)
- [Collections API](collections.md)
- [Authentication concept](../concepts/authentication.md)
- [Anonymous auth (Coronet extension)](../concepts/anonymous-auth.md)
- [API rules](../concepts/api-rules.md)
- [Email](../concepts/email.md)
- [Realtime API](realtime.md)
- [Files API](files.md)
- [Settings API](settings.md)
- [Hooks reference](../library/hooks.md)
