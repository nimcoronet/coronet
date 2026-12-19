# Authentication

Source: `src/coronet/apis/records_auth.nim`, `src/coronet/core/tokens.nim`, `src/coronet/core/collections.nim`, `src/coronet/core/records.nim`, `src/coronet/core/fields.nim`, `src/coronet/core/migrations.nim`, `src/coronet/core/mails.nim`, `src/coronet/tools/security.nim`, `src/coronet/tools/bcrypt.nim`, `src/coronet/apis/records_crud.nim`, `src/coronet/apis/records_anonymous.nim`, `src/coronet/apis/files.nim`, `src/coronet/apis/backups.nim`, `src/coronet/apis/base.nim`, `src/coronet/cli.nim`

Coronet implements PocketBase-style record authentication for `auth` collections: password, one-time password (OTP), multi-factor authentication (MFA), OAuth2, JWT auth tokens, verification/password-reset/email-change flows, impersonation, superusers and login alert emails. This page documents only what the current Coronet code implements.

## Auth collections

An auth collection has `type: "auth"` (`CollectionTypeAuth`) and is created with these system fields automatically:

| Field | Type | Defaults / constraints |
|---|---|---|
| `id` | `text` | System, required, primary key; min 15, max 15, pattern `^[a-z0-9]+$`, autogenerate `[a-z0-9]{15}` |
| `password` | `password` | System, hidden, required; min 8, max 0 (effective max 71); bcrypt cost 0 (default cost 10) |
| `tokenKey` | `text` | System, hidden, required; min 30, max 60, autogenerate `[a-zA-Z0-9]{50}`; unique index |
| `email` | `email` | System, required; unique partial index on non-empty email |
| `emailVisibility` | `bool` | System, default `false` |
| `verified` | `bool` | System, default `false` |

Auth collection rules:

- `authRule` defaults to `""` (anyone satisfies the rule; an empty auth response is allowed only when the authenticated record matches this rule).
- `manageRule` defaults to `null` (no non-superuser management access). When a record matches `manageRule`, it gets manager access (direct email/verified updates and full email visibility).
- The built-in system auth collection `_superusers` exists on every bootstrapped app; its `authToken.duration` is `86400` seconds (1 day) and OAuth2 is disabled. The default `users` collection is also an auth collection with id `_pb_users_auth_`, owner-only CRUD rules (`id = @request.auth.id`), open signup (`createRule: ""`), and an extra `name` text field plus `avatar` single file field.
- `saveCollection` rotates the `authToken.secret` (new 50-char random secret) whenever an existing auth collection's `authRule` changes. That invalidates all existing auth tokens for that collection (other token types keep their secrets).

### `authOptions` defaults

Every normalized auth collection has these keys and defaults:

| Key | Default |
|---|---|
| `authAlert.enabled` | `true` |
| `authAlert.emailTemplate` | `{"subject": "Login from a new location", "body": ...}` (default template below) |
| `oauth2.enabled` | `false` |
| `oauth2.providers` | `[]` |
| `oauth2.mappedFields` | `{"id": "", "name": "", "username": "", "avatarURL": ""}` |
| `passwordAuth.enabled` | `true` |
| `passwordAuth.identityFields` | `["email"]` |
| `mfa.enabled` | `false` |
| `mfa.duration` | `600` (seconds) |
| `mfa.rule` | `""` (all records require MFA when enabled) |
| `otp.enabled` | `false` |
| `otp.duration` | `180` (seconds) |
| `otp.length` | `8` (digits) |
| `otp.emailTemplate` | `{"subject": "OTP for {APP_NAME}", "body": ...}` |
| `authToken` | `{"secret": <random 50 chars>, "duration": 432000}` |
| `passwordResetToken` | `{"secret": <random 50 chars>, "duration": 1800}` |
| `emailChangeToken` | `{"secret": <random 50 chars>, "duration": 1800}` |
| `verificationToken` | `{"secret": <random 50 chars>, "duration": 86400}` |
| `fileToken` | `{"secret": <random 50 chars>, "duration": 180}` |
| `verificationTemplate` | `{"subject": "Verify your {APP_NAME} email", "body": ...}` |
| `resetPasswordTemplate` | `{"subject": "Reset your {APP_NAME} password", "body": ...}` |
| `confirmEmailChangeTemplate` | `{"subject": "Confirm your {APP_NAME} new email address", "body": ...}` |

### Auth option validation

Collection validation (`validateAuthOptions`) checks:

| Option | Rule / error |
|---|---|
| `authRule`, `manageRule` | Valid API rule expressions. `manageRule` cannot be the empty string when set (`validation_nil_or_not_empty_required`). System collection MFA rule cannot be changed. |
| `authAlert.emailTemplate`, `otp.emailTemplate`, the three top-level templates | Template object with non-empty `subject`/`body` validation (`validateEmailTemplate`). |
| `passwordAuth.identityFields` | When `passwordAuth.enabled` is true, after removing blanks/duplicates the list must not be empty (`validation_required`); every named field must exist (`validation_missing_field`) and have a single-column unique index (`validation_missing_unique_constraint`). |
| `oauth2.providers` | When `oauth2.enabled` is true: no duplicate provider names (`validation_duplicated_provider`), name required (`validation_required`) and must be in the known provider list (`validation_missing_provider`), `clientId` and `clientSecret` required, non-empty `authURL`/`tokenURL`/`userInfoURL` must be valid URLs (`validation_is_url`). |
| `otp.duration` | When OTP enabled: required, min 10, max 86400. |
| `otp.length` | When OTP enabled: required, min 4 (no maximum is enforced). |
| `mfa.duration` | When MFA enabled: required, min 10, max 86400. |
| `mfa.enabled` | Requires at least 2 of `passwordAuth`, `oauth2`, `otp` enabled (`validation_mfa_not_enough_auths`). |
| `mfa.rule` | If non-empty, must be a valid rule expression. |
| Token configs (`authToken`, `passwordResetToken`, `emailChangeToken`, `verificationToken`, `fileToken`) | `secret` required, length 30..255 (`validation_length_out_of_range`); `duration` required, min 10, max 94670856 (`validation_min_greater_equal_than_required` / `validation_max_less_equal_than_required`). |
| `oauth2.mappedFields` | Mapped field names that no longer exist are silently cleared on collection normalization. |

Identity fields must be unique-indexed because password login looks them up directly. Email lookup uses `COLLATE NOCASE` when the index column has a `nocase` collation; otherwise the comparison follows the field's unique index collation (case-sensitive by default for text fields).

### Password field rules

`PasswordField` (default auth `password` field):

- Hashing uses bcrypt in `tools/bcrypt.nim` (`$2a$`/`$2b$`/`$2y$` compatible, 16-byte salt, 72-byte password truncation). Default cost is 10; `cost` must be 0 (default) or 4..31; `min`/`max` must be 1..71 when set; `pattern` is a regex checked against the plain password.
- Default auth `password` field: `min: 8`, `max: 0` (effective max 71), `required: true`, `hidden: true`.
- Validation applies only when the password changed. Errors: `validation_min_text_constraint` ("Must be at least N character(s)."), `validation_max_text_constraint` ("Must be less than N character(s)."), `validation_invalid_format` ("Invalid value format."), and `validation_required` ("Cannot be blank.") when required and empty.
- Password values are never serialized in record JSON.

### Creating and updating auth records through the Records API

Signup and profile updates use the normal records endpoints (`POST /api/collections/{collection}/records` and `PATCH .../records/{id}`) with auth-specific validation:

- On create, `password` and `passwordConfirm` are both required; on update, if `password`/`passwordConfirm` is provided, `passwordConfirm` must match. `oldPassword` is required when a non-manager updates the password and must verify against the stored hash (`validation_invalid_old_password`, "Missing or invalid old password.").
- Non-managers cannot directly change `email` or `verified` (`validation_values_mismatch`, "Values don't match.").
- Hidden fields are stripped for non-superusers (except `password`, which is handled specially).
- `emailVisibility` defaults to `false`; record serialization omits `email` unless the viewer is a superuser, the record matches `manageRule`, or it is the authenticated record's own record (auth responses always set `ignoreEmailVisibility = true`).
- `password` and `tokenKey` are always removed from serialized auth records.

## HTTP endpoints

All routes below are under `/api/collections/{collection}`. Every handler resolves `{collection}` by id or name and requires an auth collection. On routes with the collection rate-limit middleware, a missing collection answers `404 "Missing or invalid collection context."`; the handler itself answers `404 "Missing or invalid auth collection context."` for a missing or non-auth collection (impersonation has no rate-limit middleware and uses the auth-specific message).

> Coronet adds two auth endpoints that PocketBase does not have — anonymous sign-in and
> its upgrade flow. They are documented in
> [Anonymous auth](anonymous-auth.md#endpoints).

| Method | Path | Extra middleware / auth |
|---|---|---|
| GET | `/api/collections/{collection}/auth-methods` | Rate-limit tag `listAuthMethods` |
| POST | `/api/collections/{collection}/auth-refresh` | Rate-limit tag `authRefresh`; `requireSameCollectionContextAuth` |
| POST | `/api/collections/{collection}/auth-with-password` | Rate-limit tags `authWithPassword`, `auth` |
| POST | `/api/collections/{collection}/auth-with-oauth2` | Rate-limit tags `authWithOAuth2`, `auth` |
| POST | `/api/collections/{collection}/request-otp` | Rate-limit tag `requestOTP` |
| POST | `/api/collections/{collection}/auth-with-otp` | Rate-limit tags `authWithOTP`, `auth`; hard 5 attempts / 180 s limit |
| POST | `/api/collections/{collection}/request-password-reset` | Rate-limit tag `requestPasswordReset` |
| POST | `/api/collections/{collection}/confirm-password-reset` | Rate-limit tag `confirmPasswordReset` |
| POST | `/api/collections/{collection}/request-verification` | Rate-limit tag `requestVerification` |
| POST | `/api/collections/{collection}/confirm-verification` | Rate-limit tag `confirmVerification` |
| POST | `/api/collections/{collection}/request-email-change` | Rate-limit tag `requestEmailChange`; `requireSameCollectionContextAuth` |
| POST | `/api/collections/{collection}/confirm-email-change` | Rate-limit tag `confirmEmailChange` |
| POST | `/api/collections/{collection}/impersonate/{id}` | `requireSuperuserAuth` |
| POST | `/api/collections/{collection}/auth-anonymous` | Rate-limit tags `authAnonymous`, `auth` (Coronet extension; see [Anonymous auth](../concepts/anonymous-auth.md)) |
| POST | `/api/collections/{collection}/upgrade-anonymous` | Rate-limit tag `upgradeAnonymous`; `requireSameCollectionContextAuth` (Coronet extension) |
| GET / POST | `/api/oauth2-redirect` | No auth; success activity log skipped |
| POST | `/api/oauth2-redirect/confirm` | No auth; hard 3 attempts / 180 s per state |

`requireSameCollectionContextAuth` returns `401` `"The request requires valid record authorization token."` when unauthenticated and `403` `"The request requires auth record from <name> collection."` when the token belongs to another auth collection.

`GET /api/collections/{collection}/auth-methods` returns the collection's enabled methods. Example from a default `users` collection:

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

- `password.identityFields` is populated only when password auth is enabled (otherwise `[]`).
- `mfa.duration` and `otp.duration` are `0` when disabled.
- `oauth2.providers` entries contain: `name`, `displayName`, `logo`, `state` (random 30 alphanumerics), `codeVerifier` (random 43 alphanumerics when PKCE is used, else `""`), `codeChallenge`, `codeChallengeMethod` (`"S256"` or `""`), `authURL`, and alias `authUrl`.
- `authProviders` is the same list with `logo` forced to `""` (legacy field); it is `[]` when OAuth2 is disabled. Successful auth-methods responses honor the `?fields=` picker (the JS SDK asks for `mfa,otp,password,oauth2`).
- `usernamePassword`/`emailPassword` indicate whether password auth is enabled and the corresponding field is in `identityFields`.

## Password authentication

`POST /api/collections/{collection}/auth-with-password`

Body:

| Field | Required | Validation |
|---|---|---|
| `identity` | yes | non-empty, length 1..255 |
| `password` | yes | non-empty, length 1..255 |
| `identityField` | no | if non-empty, 1..255 and must be one of the collection `passwordAuth.identityFields` (`validation_in_invalid`, "Must be a valid value.") |

Behavior:

- If `passwordAuth.enabled` is false, returns `403` `"The collection is not configured to allow password authentication."`.
- If `identityField` is omitted, fields are tried in order; `email` is tried first when it is one of multiple identity fields, and email is skipped as an identity candidate when the value is not an email. Matching uses the unique index collation.
- Wrong identity or password returns `400` with message `"Failed to authenticate."` (a dummy password check is performed for timing).
- On success the record must satisfy `authRule`; otherwise `403` `"The request doesn't satisfy the collection requirements to authenticate."`.
- Requires MFA if enabled for the record (see below).
- Response: `{"token": "<auth JWT>", "record": {...}}` (plus `meta` when provided by an auth method such as OAuth2). The record is enriched with expand support, `onRecordEnrich`, and email visibility ignored for the response.
- Fires `onRecordAuthWithPasswordRequest` around the verification step and `onRecordAuthRequest` around the final response.

Example:

```bash
curl -s -X POST http://127.0.0.1:8090/api/collections/users/auth-with-password \
  -H 'Content-Type: application/json' \
  -d '{"identity":"user@example.com","password":"12345678"}'
```

```js
import PocketBase from 'pocketbase';
const pb = new PocketBase('http://127.0.0.1:8090');
const auth = await pb.collection('users').authWithPassword('user@example.com', '12345678');
console.log(auth.token, auth.record);
```

## Tokens

All tokens are HS256 JWTs. The JWT header is `{"alg":"HS256","typ":"JWT"}`. Every token receives `exp = now + duration`; no `iat`/`nbf` claims are emitted, but `parseJwt` validates `exp`, `nbf` and `iat` when present (rejecting expired tokens, tokens not yet valid, and tokens used before issued).

### Token types and defaults

| Config key (`authOptions`) | JWT `type` | Default duration (s) | Extra claims | Creator |
|---|---|---|---|---|
| `authToken` | `auth` | `432000` (5 days); `_superusers` uses `86400` | `refreshable: true` (normal) or `false` (static) | `newAuthToken`, `newStaticAuthToken` |
| `fileToken` | `file` | `180` | none | `newFileToken` (`POST /api/files/token`) |
| `verificationToken` | `verification` | `86400` | `email` (record email at issue) | `newVerificationToken` |
| `passwordResetToken` | `passwordReset` | `1800` | `email` | `newPasswordResetToken` |
| `emailChangeToken` | `emailChange` | `1800` | `email`, `newEmail` | `newEmailChangeToken` |

Common claims: `type`, `id` (record id), `collectionId`.

- A token's signing key is the record's `tokenKey` field concatenated with the collection's `<tokenName>.secret` value. `tokenKey` is generated as 50 alphanumeric characters on auth record creation and validated by the field (30..60).
- `newStaticAuthToken(app, record, durationSecs)` uses the `authToken` config, sets `refreshable: false`, and uses its `durationSecs` when > 0; 0 or negative falls back to the collection's `authToken.duration`. It is used by impersonation and by the first-superuser installer URL.
- Secrets default to random 50-character alphanumerics and must be 30..255 characters. Changing a secret invalidates every token of that type for that collection. Changing `authRule` rotates only `authToken.secret`.
- `tokenKey` invalidation: saving an auth record whose stored password hash changed or whose email changed while `tokenKey` was not explicitly changed automatically calls `refreshTokenKey` (new 50-char tokenKey). Explicit `r.refreshTokenKey()` does the same. Also:
  - setting a random password after OTP/verification/OAuth flows refreshes `tokenKey`;
  - upgrading an unverified record to verified deletes its `_externalAuths` and refreshes `tokenKey` when any external auths exist;
  - deleting the record or its collection makes tokens fail lookup.
- `findRecordByToken(app, token, tokenTypes...)` requires non-empty `id`, `collectionId` and `type` string claims, an allowed token type, an auth collection with a matching collection secret, an existing record, and a valid signature/time claims. It returns `nil` on any failure.
- Auth middleware (`loadAuthToken`) reads the `Authorization: Bearer <token>` header (optional `Bearer ` prefix, case-insensitive) and loads only `auth` tokens. An unrecognized non-empty token header is rejected by `rejectUnknownToken` with `401` `"Missing or invalid authentication."` when no auth was loaded.

### `auth-refresh`

`POST /api/collections/{collection}/auth-refresh` requires a valid auth token for the same collection. It reads the raw `Authorization` token, parses it unverified, and:

- if the claim `refreshable` is `true`, issues a new `authToken` with the collection's current duration;
- otherwise (static token), returns the same token unchanged.

It then returns the standard auth response (`{"token": ..., "record": ...}`) with `authMethod = ""`: no MFA challenge and no login alert are performed, but `authRule` and superuser IP restrictions still apply. Static tokens from impersonation therefore refresh as a no-op returning the same token. If the token is missing/expired `/` invalid, the request fails `401` before the handler.

Example:

```bash
curl -s -X POST http://127.0.0.1:8090/api/collections/users/auth-refresh \
  -H "Authorization: Bearer $TOKEN"
```

## OTP authentication

Enable with `authOptions.otp.enabled = true`. `otp.duration` is seconds (default 180, validated 10..86400); `otp.length` is the number of decimal digits (default 8, validated >= 4). OTP records live in the system collection `_otps` (fields `collectionRef`, `recordRef`, `password` hashed with bcrypt cost 8, `sentTo` hidden text).

`POST /api/collections/{collection}/request-otp`

- Requires `otp.enabled`, else `403` `"The collection is not configured to allow OTP authentication."`.
- Body `email`: required, 1..255, valid email.
- Finds the record by email case-insensitively. If no record exists, returns `200 {"otpId": "<random 15-char id>"}` without sending mail (a synthetic id).
- Otherwise, when not in dev mode (`--dev` / `config.isDev`), if there are already 10 non-expired OTP records for this record, the newest existing OTP id is returned and no new OTP is created or sent.
- Otherwise creates an `_otps` record with a random numeric password of `otp.length` digits (alphabet `1234567890`), saves it, and sends it with `sendRecordOTP` (see [Email](email.md)). On success it returns `200 {"otpId": "<id>"}`.
- After the send hook delivers, the mailer hook sets `_otps.sentTo` to the first recipient address if it is still empty.
- If sending throws (for example a synchronous mail hook raises), the error is logged, the OTP record is deleted, and the endpoint still returns the generated `otpId`.

`POST /api/collections/{collection}/auth-with-otp`

- Requires `otp.enabled`, else `403` as above.
- Body: `otpId` required 1..255, `password` required 1..71 (validation message `"An error occurred while validating the submitted data."`).
- Looks up the `_otps` record by id; rejects with `400` `"Invalid or expired OTP."` if missing, from another collection, expired (`now - created > duration`), or its record is missing.
- Hard rate limit before password verification: 5 attempts per 180 seconds keyed by `@pb_otp_<recordId>` + client IP. On exhaustion returns `429` `"Too many attempts, please try again later with a new OTP."`
- Wrong password returns `400` `"Invalid or expired OTP."`.
- On success: deletes the OTP record; if the record is unverified, `sentTo` is non-empty and equals the record email, marks `verified = true`; if MFA is not enabled, sets a random 30-character password and refreshes `tokenKey`; saves; then returns the standard auth response with `authMethod = "otp"`.
- Fires `onRecordRequestOTPRequest` / `onRecordAuthWithOTPRequest` and the common auth hooks.

Example:

```bash
curl -s -X POST http://127.0.0.1:8090/api/collections/users/request-otp \
  -H 'Content-Type: application/json' -d '{"email":"user@example.com"}'
# {"otpId":"..."} — then:
curl -s -X POST http://127.0.0.1:8090/api/collections/users/auth-with-otp \
  -H 'Content-Type: application/json' \
  -d '{"otpId":"<otpId>","password":"<code from email>"}'
```

## MFA

Enable with `authOptions.mfa.enabled = true`; at least two auth methods (password, OAuth2, OTP) must be enabled. `mfa.duration` is seconds (default 600). `mfa.rule` is an API rule: an empty rule means MFA applies to every record; a non-empty rule is evaluated against the authenticating record (rule evaluation errors produce `400` `"Failed to authenticate."`).

Flow (applies to password, OTP and OAuth2 auth responses):

1. After credentials are verified and the authRule check passes, `checkMFA` runs when MFA is enabled and `authMethod` is non-empty (`"password"`, `"otp"`, or `"oauth2"`).
2. It reads `mfaId` from the `?mfaId=` query parameter, then from the request body `mfaId` field.
3. If no `mfaId` is supplied, a `_mfas` record is created with `collectionRef`, `recordRef`, `method = <current method>`, and the endpoint returns `401 {"mfaId": "<id>"}` (no token/record).
4. If `mfaId` is supplied: it must exist in `_mfas` and not be expired (`now - created > duration`; expired records are deleted) or the response is `400` `"Invalid or expired MFA session."`. It must belong to the same record and collection or `400` `"Invalid MFA session."`. It must have a different method than the current auth method or `400` `"A different authentication method is required."` (the MFA record is kept).
5. On success the `_mfas` record is deleted and the auth response proceeds.

To complete a second factor, send the second auth request for the same record (for example `POST .../auth-with-password?mfaId=...` or `POST .../auth-with-otp` with `"mfaId"` in the JSON body) using a different method. `auth-refresh` and impersonation use `authMethod = ""` and therefore do not require MFA.

A system cron hourly deletes expired `_mfas` records (`__pbMFACleanup__`, fallback duration 1800 s) and expired `_otps` records (`__pbOTPCleanup__`, fallback 180 s) using each collection's configured duration when present.

## OAuth2

OAuth2 is enabled with `authOptions.oauth2.enabled`. Provider configurations are stored in `authOptions.oauth2.providers`. Coronet implements a fixed provider defaults table of **32 providers**:

| `name` | `displayName` | PKCE | Default scopes |
|---|---|---|---|
| `apple` | Apple | yes | `name email` (user fetched from unverified `id_token`) |
| `google` | Google | yes | `.../userinfo.profile .../userinfo.email` |
| `microsoft` | Microsoft | yes | `User.Read` |
| `yandex` | Yandex | yes | `login:email login:avatar login:info` |
| `facebook` | Facebook | yes | `email` |
| `instagram2` | Instagram | yes | `instagram_business_basic` |
| `github` | GitHub | yes | `read:user user:email` |
| `gitlab` | GitLab | yes | `read_user` |
| `bitbucket` | Bitbucket | no | `account` |
| `gitee` | Gitee | yes | `user_info emails` |
| `gitea` | Gitea/Forgejo | yes | `read:user user:email` |
| `discord` | Discord | yes | `identify email` |
| `twitter` | X/Twitter | yes | `users.read users.email tweet.read` |
| `kakao` | Kakao | yes | `account_email profile_nickname profile_image` |
| `vk` | ВКонтакте | no | `email` |
| `linear` | Linear | no | `read` |
| `notion` | Notion | yes | *(empty)* |
| `monday` | monday.com | yes | `me:read` |
| `lark` | Lark | yes | *(empty)* |
| `box` | Box | yes | `root_readonly` |
| `spotify` | Spotify | yes | `user-read-private` |
| `trakt` | Trakt | yes | *(empty)* |
| `twitch` | Twitch | yes | `user:read:email` |
| `patreon` | Patreon | yes | `identity identity[email]` |
| `strava` | Strava | yes | `profile:read_all` |
| `wakatime` | WakaTime | yes | `email` |
| `livechat` | LiveChat | yes | *(empty)* |
| `mailcow` | mailcow | yes | `profile` (no default URLs; configure them) |
| `planningcenter` | Planning Center | yes | `people` |
| `oidc` | OIDC | yes | `openid email profile` (no default URLs) |
| `oidc2` | OIDC | yes | `openid email profile` (no default URLs) |
| `oidc3` | OIDC | yes | `openid email profile` (no default URLs) |

Collection validation's `KnownOAuth2Providers` list (`core/collections.nim`) is exactly these 32 names (the same list PocketBase accepts), and `OAuth2ProviderDefaultsTable` (`apis/records_auth.nim`) defines defaults for every one of them. `instagram` and `okta` are not accepted by collection validation (`validation_missing_provider`); `instagram2` is the Instagram provider and is accepted.

Provider config JSON fields:

| Field | Description |
|---|---|
| `name` | Required provider name from the 32-provider table |
| `clientId`, `clientSecret` | Required strings; `clientSecret` is omitted from collection API responses (use includeSecrets internally) |
| `displayName` | Optional override; falls back to table display name/name |
| `authURL`, `tokenURL`, `userInfoURL` | Optional overrides when non-empty; otherwise table defaults. OIDC/oidc2/oidc3/mailcow have empty defaults and must be supplied for a working flow. |
| `pkce` | Optional bool; when null/absent uses the table default; when bool overrides |
| `extra` | Optional JSON object passed to `OAuth2Provider.extra` |

`GET /api/collections/meta/oauth2-providers` returns the static list of 32 providers (`name`, `displayName`, `logo` inline SVG).

### `auth-methods` OAuth2 URLs

For each configured provider that initializes successfully:

- Generates `state = randomString(30)` and, when PKCE is enabled, `codeVerifier = randomString(43)` with `codeChallenge = base64url(sha256(codeVerifier))` and method `S256`.
- Builds `authURL` from the provider's `authURL` plus sorted query parameters: `client_id`, `response_type=code`, `scope` (if scopes non-empty), `state`, plus `response_mode=form_post` for Apple, and `code_challenge`/`code_challenge_method=S256` when PKCE; the string ends with `&redirect_uri=` (empty value; clients append the redirect URI). `state` is not stored server-side; the redirect handler expects it to match a connected realtime client id subscribed to `@oauth2`.
- The provider's `logo` comes from the static providers JSON (`""` if not found).

### `POST /api/collections/{collection}/auth-with-oauth2`

Body:

| Field | Required | Description |
|---|---|---|
| `provider` | yes | Must name a configured provider of this collection (`validation_invalid_provider`, "Provider with name X is missing or is not enabled."), non-empty and <= 100 runes (`validation_length_out_of_range`) |
| `code` | yes | Authorization code (`validation_required`) |
| `codeVerifier` | no | Passed to the token request only when the provider uses PKCE |
| `redirectURL` | no | Also accepts legacy `redirectUrl`; forwarded as `redirect_uri` to the token endpoint when non-empty |
| `createData` | no | Object of fields used when creating a new user (non-object/non-null -> `400` load error) |

Flow:

1. Requires `oauth2.enabled`, else `403` `"The collection is not configured to allow OAuth2 authentication."`.
2. Exchanges the code at `tokenURL` (`POST application/x-www-form-urlencoded`, 30 s timeout) with `grant_type=authorization_code`, `code`, `client_id`, `client_secret`, optional `redirect_uri`, optional `code_verifier`; parses JSON or form-encoded response; requires `access_token`. `oauth2FetchToken` / `oauth2FetchUser` package variables can replace the HTTP calls (used by tests/integrations). Failures answer `400` `"Failed to fetch OAuth2 token."` / `"Failed to fetch OAuth2 user."`.
3. Fetches the user:
   - Apple (and any provider without `userInfoURL`) reads claims from the unverified `id_token`;
   - otherwise performs `GET userInfoURL` with `Authorization: Bearer <access_token>` and `Accept: application/json` (adds `Notion-Version: 2022-06-28` for `notion`).
   - Maps id from `sub`/`id`/`user_id`/`account_id`/`uuid`, name from `name`/`display_name`/`full_name`/etc. (or joins `given_name`/`family_name`), username from `username`/`login`/`preferred_username`/`screen_name`/`nickname`, avatar from `picture`/`avatar_url`/`avatar`/`profile_image_url`/`image_url` (including Facebook `picture.data.url`), email from `email`/`confirmed_email`/`mail`/`userPrincipalName` unless `email_verified` is explicitly false.
4. Record resolution order:
   - existing `_externalAuths` link matching collection + provider + providerId;
   - if the request is authenticated with a record from this same collection, that record (`fallbackAuthRecord`);
   - otherwise a record found by the provider user's email (case-insensitive).
5. New record path:
   - Disallowed for `_superusers` (returns `400` `"Failed to authenticate."`).
   - Starts payload from `createData`, fills `email` if absent/empty, maps configured `mappedFields`: `id`, `name`, `username` (only if the mapped field validates and is unique), `avatarURL` (only if the mapped field is not a `file` field; avatar file download is intentionally not implemented).
   - If no password is supplied, sets a random 30-character password; saves the record. Then marks it verified if its email equals the provider email and saves again.
6. Existing record path:
   - If not the currently logged-in same record and not verified: sets a random 30-character password; if unverified, deletes existing `_externalAuths` links and clears the current external auth link;
   - fills empty email from provider email; marks verified if unverified and either email is empty or equals provider email; saves when changed.
7. Ensures an `_externalAuths` link exists (collectionRef, recordRef, provider, providerId) unless one was already passed in.
8. Response is the standard auth response with `meta` = provider user JSON (`id`, `name`, `username`, `avatarURL` and `avatarUrl`, `email`, `accessToken`, `refreshToken`, `expiry`, `rawUser`) plus `isNew: true/false`.

Apple name workaround: when Apple returns no name in the token response, the redirect handler parses the POSTed `user` JSON (`firstName`/`lastName`, joined, max 150 chars, stripped) and stores it under `@redirect_name_<code>` in `app.store` (rejected if the key would exceed 1000 chars). The later `auth-with-oauth2` request consumes and deletes that store entry to fill an empty user name.

### OAuth2 redirect endpoints

`GET` or `POST /api/oauth2-redirect` receives `state`, `code`, `error` (POST form body also `user` for Apple; GET reads query parameters). Behavior:

- Missing `state`, unknown/closed realtime client id, or a client not subscribed to `@oauth2` returns HTML `400` "Authentication failed".
- For a code without error, the `realIp` of the redirect request is compared with the realtime client's stored IP (`context["pbRealtimeClientIP"]`). If they differ, a random 50-char confirmation key is stored in the client context and an HTML `200` "Confirm authentication" page is returned with a form posting `state` and `key` to `/api/oauth2-redirect/confirm`.
- Otherwise an SSE event named `@oauth2` with data `{"state": ..., "code": ...}` (plus `"error"` when non-empty) is queued through `queueRealtimeMessage` (firing `onRealtimeMessageSend`), the client is unsubscribed from `@oauth2`, and the HTTP response is HTML `200` "Authentication completed" when there is a code and no error, or HTML `400` "Authentication failed" otherwise. The HTML page matches PocketBase's systemui layout (title, blank-line whitespace, and the embedded admin UI CSS link when available). The JS SDK all-in-one `authWithOAuth2()` flow works live: it opens a realtime connection, subscribes `@oauth2`, and replaces the `state` parameter of the provider auth URL with that 40-char realtime `clientId`, which the redirect handler matches against `app.realtimeClients`.

`POST /api/oauth2-redirect/confirm` accepts form/JSON `state` and `key`:

- No/unknown client or missing `@oauth2` subscription -> HTML `400` failure page.
- Rate limited to 3 attempts / 180 s keyed at `@pb_oauth2_confirm_<state>` + IP; on limit it emits an `@oauth2` event with `error: "Too many attempts, please try again later."` and returns the failure page.
- Empty `key` -> `error: "Cancelled authentication."`; unknown key -> `error: "Missing or invalid OAuth2 client data."`; valid key -> stored redirect data is emitted. In all cases the client is unsubscribed and the response is success/failure HTML based on the emitted data.

## Email verification, password reset and email change

All three token flows use records' `email` field plus the collection's token secrets. Emails are sent through the hooks/templates described in [Email](email.md). "Resend" throttling uses in-memory keys in `app.store` that expire after **2 minutes** (matching PocketBase; removed by timer and checked lazily on access) and are not persisted across restarts:

- verification key: `@limitVerificationEmail_<collectionId><recordId>`
- password reset key: `@limitPasswordResetEmail_<collectionId><recordId>`

### Verification

`POST /api/collections/{collection}/request-verification`

- `_superusers`: `400` `"All superusers are verified by default."`.
- Body `email` required 1..255 and valid email.
- Unknown record: `204` (no email).
- If record is not verified and the resend key exists: `204` without sending.
- Hook finalizer: if record is already verified, `204`; otherwise sends a verification email (`sendRecordVerification`), logs mail errors, sets the resend key (with a 2-minute expiry), returns `204`. Sending errors are swallowed after logging and the endpoint still returns `204`.

`POST /api/collections/{collection}/confirm-verification`

- `_superusers`: same `400` message.
- Body `token` required. Validation errors under `token` (validation message `"An error occurred while validating the submitted data."`):
  - missing `email` claim -> `validation_invalid_token_claims`, `"Missing email token claim."`
  - invalid/expired/wrong-key/wrong-type token or missing record -> `validation_invalid_token`, `"Invalid or expired token."`
  - token for another collection -> `validation_token_collection_mismatch`, `"The provided token is for different auth collection."`
  - token email claim differs from current record email -> `validation_token_email_mismatch`, `"The record email doesn't match with the requested token claims."`
- After re-validating the token (if it disappeared, `400` `"Invalid or expired verification token."`): marks `verified = true` when not already verified; if password auth is disabled sets a random 30-char password (which also refreshes `tokenKey`); saves the record; deletes the verification resend key; returns `204`. Saving errors become validation errors or `400` `"An error occurred while saving the verified state."`.
- When an update changes `verified` from false to true and the record has `_externalAuths` links, the cleanup hook deletes all its external auth links and refreshes `tokenKey`.

### Password reset

`POST /api/collections/{collection}/request-password-reset`

- Requires password auth enabled, else `400` `"The collection is not configured to allow password authentication."` (note: `400` here, unlike `auth-with-password` which uses `403`).
- Body `email` required 1..255 and valid email. Unknown record -> `204`.
- If the resend key exists -> `204` without sending.
- Hook finalizer tries `sendRecordPasswordReset`; on success sets the resend key (with a 2-minute expiry); mail errors are logged; always returns `204`.
- `sendRecordPasswordReset` raises for the installer superuser (`__pbinstaller@example.com`), so no reset email is sent for it.

`POST /api/collections/{collection}/confirm-password-reset`

- Body `token`, `password`, `passwordConfirm` (all required).
- `token` validation: invalid/expired/wrong-type -> `validation_invalid_token`, `"Invalid or expired token."`; wrong collection -> `validation_token_collection_mismatch`.
- `password` length must be between the collection password field's `min` (default 8; if `min <= 0` the handler uses 1) and 255 (`validation_length_out_of_range`, params min/max). `passwordConfirm` must equal `password` (`validation_values_mismatch`, `"Values don't match."`).
- After validation, re-fetches the record by token; if gone `400` `"Invalid or expired password reset token."`.
- Hook finalizer sets the new password; if the record is unverified and the token's `email` claim equals the current record email, sets `verified = true`; saves the record (field validation errors propagate); deletes the password reset resend key; returns `204`. Other save failures answer `400` `"Failed to set new password."`.
- Password change triggers the record cleanup hooks: `_mfas` and `_authOrigins` are deleted, and the record's `tokenKey` is refreshed (invalidating all existing tokens). Verified-upgrade external auth cleanup applies if the record became verified.

### Email change

`POST /api/collections/{collection}/request-email-change`

- `_superusers`: `400` `"All superusers can change their emails directly."`.
- Requires auth record from the same collection (`requireSameCollectionContextAuth`).
- Body `newEmail` required 1..255:
  - invalid email -> `validation_is_email`
  - equal to current email -> `validation_not_in_invalid`, `"Must not be in list."`
  - already used by another record (case-insensitive) -> `validation_invalid_new_email`, `"Invalid new email address."`
- Sends the confirmation email to `newEmail` (token has `email` = current email and `newEmail`); errors from sending become `400` `"Failed to request email change."`; success returns `204`.

`POST /api/collections/{collection}/confirm-email-change`

- `_superusers`: same `400` message.
- Body `token`, `password` required.
- Token validation errors under `token`:
  - `newEmail` claim missing -> `validation_invalid_token_payload`, `"Invalid token payload - newEmail must be set."`
  - invalid/expired token -> `validation_invalid_token`, `"Invalid or expired token."`
  - wrong collection -> `validation_token_collection_mismatch`
  - any record already uses `newEmail` (case-insensitive) -> `validation_invalid_token_email`, `"The new email address is invalid."`
- `password` length 1..100; must validate against the token record's password hash or `validation_invalid_password`, `"Missing or invalid auth record password."`.
- After validation re-parses the token; failure -> `400` `"Invalid or expired token."`. Hook finalizer sets `email = newEmail` and `verified = true`, saves (saving auto-refreshes `tokenKey` because email changed), and returns `204`; save failures answer `400` `"Failed to confirm email change."`.

## Impersonation

`POST /api/collections/{collection}/impersonate/{id}` requires superuser auth (`requireSuperuserAuth`).

- `{collection}` must be an auth collection (else `404` `"Missing or invalid auth collection context."`); record `{id}` must exist (`404` default).
- Body optional `duration`: integer, float, or numeric string; other types -> `400` `"An error occurred while loading the submitted data."`. Negative values -> `400` with `duration` error `validation_min_greater_equal_than_required`, `"Must be no less than 0."` (validation message `"An error occurred while validating the submitted data."`).
- Creates a static auth token (`refreshable: false`) with the given duration (0/omitted -> the collection's `authToken.duration`) and returns the normal auth response with `authMethod = ""` and no `meta`.
- Because `authMethod` is empty, no MFA challenge and no auth alert are created. The collection's `authRule` and superuser IP restrictions still apply.

```bash
curl -s -X POST http://127.0.0.1:8090/api/collections/users/impersonate/<recordId> \
  -H "Authorization: Bearer $SUPERUSER_TOKEN" \
  -H 'Content-Type: application/json' -d '{"duration":3600}'
```

## Auth alerts (login from a new location)

Controlled by `authOptions.authAlert.enabled` (default `true`) and `authAlert.emailTemplate` (default subject `"Login from a new location"`).

On every successful auth response with a non-empty `authMethod` (`password`, `otp`, `oauth2`):

1. `ip = realIp(e)`. `User-Agent` is read and truncated to 200 characters plus `...` if longer.
2. Fingerprint = MD5 hex of `ip & userAgent` (no separator). Alert info string = `<PB datetime> - <ip> <userAgent>`, HTML-escaped when rendered.
3. Reads `_authOrigins` records for this record ordered by `created DESC`. The origin list is bounded to 5 entries:
   - first login (`origins.len == 0`) does not send an alert;
   - if no origin matches the fingerprint, a new `_authOrigins` record is created (unique index on collectionRef, recordRef, fingerprint);
   - if this is not the first login and the origin is new and the record has an email, `sendRecordAuthAlert` sends the alert email;
   - when the list has 5 entries, the oldest entries are deleted from the tail so the new one keeps the total at 5;
   - the origin record is saved.
4. Failures in the alert flow are logged as a warning and do not fail login.

`_authOrigins` records are deleted when the auth record is deleted or when the record's password changes. Password changes also refresh `tokenKey`, which deletes the record's `_otps` records, and `_mfas` records are deleted by the password-change cleanup hook.

## Superusers

`_superusers` is a system auth collection created on bootstrap with all system fields; every superuser record is forced to `verified = true` on create/update (both record persistence and hooks). Its `authToken` duration is `86400`; OAuth2 is disabled by default.

### CLI management

```bash
coronet superuser upsert EMAIL PASS   # create or update
coronet superuser create EMAIL PASS   # fail if exists
coronet superuser update EMAIL PASS   # fail if missing
coronet superuser delete EMAIL        # fail if missing
```

Pass `--dir=PATH` as a global flag. `create` fails with "superuser already exists"; `update`/`delete` fail with "superuser not found"; validation failures print "failed to save superuser: ..." and exit 1. The CLI comment header mentions `superuser otp EMAIL`, but no `otp` action is implemented (unknown action fails).

### API behavior and guards

- Superuser records are accessed through the normal records API; their system collection rules are unset, so only superusers can list/view/create/update/delete them.
- Deleting the only remaining superuser is rejected with `400` `"You can't delete the only existing superuser."` (hook on `_superusers` delete).
- **Installer**: when the server starts and there is no superuser other than the temporary installer, `serve` prints a URL `/_/#/pbinstall/<token>` where the record `__pbinstaller@example.com` is created with a random password and a static auth token valid for 30 minutes (`newStaticAuthToken(..., 30 * 60)`). Creating a new superuser with a different email deletes the installer record (hooks in `apis/base.nim` and `apis/records_auth.nim`). Password reset emails for the installer are refused.
- Verification and email-change request/confirm endpoints reject `_superusers` as described above (`"All superusers are verified by default."`, `"All superusers can change their emails directly."`). Superusers can edit their own email directly through the records API when authenticated as superuser.
- `settings.superuserIPs` (array of IPs/CIDRs): when non-empty, requests authenticated as a superuser from a non-matching `realIp` are rejected with `403` `"You are not allowed to perform this request."` by the global `superuserIPsWhitelist` middleware, during superuser auth responses (login), for protected file downloads using a superuser file token, and for backup downloads. An empty array allows every IP.
- An empty auth response with superusers works like other auth collections; `onRecordEnrich` marks all fields except `password`/`tokenKey` visible on auth responses for superusers.

## Related cleanup rules

- Password change (auth record update where stored password hash changed): deletes all `_mfas` and `_authOrigins` records for the record; `tokenKey` refresh deletes all `_otps` records.
- `tokenKey` change on an existing auth record: deletes all `_otps` records.
- Deleting an auth record: deletes its `_otps`, `_mfas`, `_authOrigins`, and `_externalAuths` records.
- `_externalAuths` links are deleted when an unverified record becomes verified (if any links exist), and also when a previously unverified record authenticates through OAuth2.

## Validation and error conventions

Auth endpoints use the common API error shape `{"status": 400, "message": "...", "data": {...}}` (see [API overview](../api/overview.md)). Common messages used above:

| Situation | Status | Message |
|---|---|---|
| Invalid/missing collection | 404 | `"Missing or invalid collection context."` / `"Missing or invalid auth collection context."` |
| Bad JSON body | 400 | `"An error occurred while loading the submitted data."` |
| Body validation failure | 400 | `"An error occurred while validating the submitted data."` |
| Wrong password/identity | 400 | `"Failed to authenticate."` |
| `authRule` not satisfied | 403 | `"The request doesn't satisfy the collection requirements to authenticate."` |
| MFA required (no `mfaId`) | 401 | `{"mfaId": "..."}` |
| Rate limit exceeded (settings rules) | 429 | `"Too Many Requests."` |

Rate limiting details (the default rules and `settings.rateLimits`) are documented in [Settings](settings.md); rate limits are disabled by default.

## See also

- [Collections](collections.md)
- [Fields](fields.md)
- [Records](records.md)
- [API rules](api-rules.md)
- [Anonymous auth (Coronet extension)](anonymous-auth.md)
- [Email](email.md)
- [Settings](settings.md)
- [Files and thumbnails](files-and-thumbnails.md)
- [HTTP API: Record auth](../api/auth.md)
- [HTTP API: Overview](../api/overview.md)
- [Hooks reference](../library/hooks.md)
