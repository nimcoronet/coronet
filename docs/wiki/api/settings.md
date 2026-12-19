# Settings

Source: `src/coronet/apis/settings.nim`, `src/coronet/core/settings.nim`, `src/coronet/core/app.nim`, `src/coronet/apis/llms.nim`

The Settings API reads and updates application settings stored in the `_params`
table under row id `"settings"`, tests S3 connectivity, and validates test
email requests. All routes require a superuser auth record. Responses always
omit secret fields.

Global notes:

- All four routes share the group middleware
  `coronetRequireSuperuserAuthSettings`:
  - missing/invalid/expired/guest auth → `401`
    `The request requires valid record authorization token.`;
  - authenticated non-superuser → `403`
    `The authorized record is not allowed to perform this action.`
- The global `superuserIPsWhitelist` runs before the group middleware and can
  return `403 You are not allowed to perform this request.` for a superuser
  whose `realIP` is not in `settings.superuserIPs`.
- Global body limit 32 MiB, rate limiter, CORS and security headers apply.
  A `POST`/`PATCH` sent without `Content-Length` gets the server-level `411
  Length Required` response; send a body or `-d ''`.
- Settings are persisted in `_params` id `"settings"` (`id, value, created,
  updated`). When `config.encryptionEnv` names an environment variable holding
  a non-empty 32-char key, the JSON value is encrypted; otherwise plain JSON is
  stored. Loading fails with
  `invalid settings db data or missing encryption key "<env>"` if stored data
  cannot be parsed and no encryption key is available.
- Generic `onModel*` hooks exist and wrap record/collection hooks, but settings saves
  do not fire them: `saveSettings` persists `_params` directly, firing only the
  settings request hooks and `onSettingsReload` described below (known difference from
  PocketBase, which saves settings through its model layer).
- Responses include the Coronet-only top-level key `llms` (default
  `{"enabled": true}`, ignored by the e2e harness); see
  [`llms`](#llms-coronet-extension).

## GET /api/settings

Returns the current settings with secrets removed (`redactedSettings` deep
copy: `smtp.password`, `s3.secret` and `backups.s3.secret` keys are deleted
from the JSON object entirely).

### Authentication

Superuser auth required (see above).

### Parameters

None. The global `?fields=` picker is applied to any `2xx` JSON response.

### Response

`200 OK`, `Content-Type: application/json`. Default response captured from a
fresh server:

```json
{"superuserIPs":[],"smtp":{"enabled":false,"port":587,"host":"smtp.example.com","username":"","authMethod":"","tls":false,"localName":""},"backups":{"cron":"","cronMaxKeep":3,"s3":{"enabled":false,"bucket":"","region":"","endpoint":"","accessKey":"","forcePathStyle":false}},"s3":{"enabled":false,"bucket":"","region":"","endpoint":"","accessKey":"","forcePathStyle":false},"meta":{"accentColor":"#1055c9","appName":"Acme","appURL":"http://localhost:8090","senderName":"Support","senderAddress":"support@example.com","hideControls":false},"rateLimits":{"rules":[{"label":"*:auth","audience":"","duration":3,"maxRequests":2},{"label":"*:create","audience":"","duration":5,"maxRequests":20},{"label":"/api/batch","audience":"","duration":1,"maxRequests":3},{"label":"/api/","audience":"","duration":10,"maxRequests":300}],"excludedIPs":[],"enabled":false},"trustedProxy":{"headers":[],"useLeftmostIP":false},"llms":{"enabled":true},"batch":{"enabled":false,"maxRequests":50,"timeout":3,"maxBodySize":0},"logs":{"maxDataSize":0,"maxDays":5,"minLevel":0,"logIP":true,"logAuthId":false}}
```

### Hooks

`onSettingsListRequest` (`SettingsRequestEvent`: inherited request fields,
`oldSettings`, `newSettings`). Both are clones of the current settings when the
event is created. The finalizer responds with `newSettings` passed through
`redactedSettings` after the hook chain; a handler may modify `newSettings`
(call `ev.next()` to respond).

### Errors

| Status | Message | When |
|---|---|---|
| 401 | `The request requires valid record authorization token.` | Missing/invalid auth token. |
| 403 | `The authorized record is not allowed to perform this action.` | Auth record is not a superuser. |
| 403 | `You are not allowed to perform this request.` | Superuser IP whitelist rejection. |
| 429 | `Too Many Requests.` | Global rate limit matched. |

## PATCH /api/settings

Partial or full settings update. The submitted JSON object is deep-merged into
a clone of the current settings: nested JSON objects merge recursively, arrays
and scalars replace the existing value, and omitted fields are preserved
(including secrets omitted from a previous GET response). Unknown keys are
retained by the merge and saved. An empty body (for example `-d ''` with
Content-Length 0) parses as `{}`, re-saves unchanged settings, and still fires
the update/reload hooks.

### Authentication

Superuser auth required.

### Body

A JSON object (PATCH via multipart/form-data or urlencoded also parses into
form values through `e.body`, but normal use is JSON). Invalid JSON or a
non-object JSON value (arrays/scalars) → `400` loading error below.

Secret round-trip behaviour:

- `smtp.password`, `s3.secret` and `backups.s3.secret` may be submitted and are
  persisted in `app.settings` and the database.
- Sending back a redacted GET response (without secret keys) preserves the
  existing stored secrets because those keys are absent from the merge patch.
- Explicit `""` overwrites the stored secret to empty (`smtp.password` is
  stored empty; empty S3 secrets are omitted from the stored JSON like
  PocketBase's `omitempty`).
- The response always omits all three secret keys entirely.

### Response

`200 OK` with the saved redacted settings (same shape as GET). Captured after
patching `meta.appName` plus secrets:

```json
{"superuserIPs":[],"smtp":{"enabled":false,"port":587,"host":"smtp.example.com","username":"","authMethod":"","tls":false,"localName":""},"backups":{"cron":"","cronMaxKeep":3,"s3":{"enabled":false,"bucket":"","region":"","endpoint":"","accessKey":"","forcePathStyle":false}},"s3":{"enabled":false,"bucket":"","region":"","endpoint":"","accessKey":"","forcePathStyle":false},"meta":{"accentColor":"#1055c9","appName":"WikiDemo","appURL":"http://localhost:8090","senderName":"Support","senderAddress":"support@example.com","hideControls":false},"rateLimits":{"rules":[{"label":"*:auth","audience":"","duration":3,"maxRequests":2},{"label":"*:create","audience":"","duration":5,"maxRequests":20},{"label":"/api/batch","audience":"","duration":1,"maxRequests":3},{"label":"/api/","audience":"","duration":10,"maxRequests":300}],"excludedIPs":[],"enabled":false},"trustedProxy":{"headers":[],"useLeftmostIP":false},"llms":{"enabled":true},"batch":{"enabled":false,"maxRequests":50,"timeout":3,"maxBodySize":0},"logs":{"maxDataSize":0,"maxDays":5,"minLevel":0,"logIP":true,"logAuthId":false}}
```

### Hooks and persistence

1. `onSettingsUpdateRequest` fires with `oldSettings` (clone before merge) and
   `newSettings` (merged candidate).
2. Default finalizer calls `saveSettings(app, newSettings)`:
   - `validateSettings` merges `defaultSettings()` under the candidate and
     validates; failures raise `ValidationError`;
   - persists the JSON (encrypted if configured) into `_params` id `"settings"`;
   - fires `onSettingsReload` with `app` (`SettingsReloadEvent`), whose
     built-in handler (priority `1_000_000`) rebuilds `app.filesystem` from the
     new `settings.s3` after handlers call `e.next()`.
3. On validation error, responds `400` with message
   `An error occurred while saving the new settings.` and `data` = validation
   errors; other save/load errors return the same message with `data: {}`.
4. On success, responds `200` with `redactedSettings(app.settings)`.

### Errors

| Status | Message | When |
|---|---|---|
| 400 | `An error occurred while loading the submitted data.` | Invalid JSON or non-object body (`data: {}`). |
| 400 | `An error occurred while saving the new settings.` | Validation failure (`data` nested field errors) or other save error (`data: {}`). |
| 401 | `The request requires valid record authorization token.` | Missing/invalid auth. |
| 403 | `The authorized record is not allowed to perform this action.` | Non-superuser auth. |
| 403 | `You are not allowed to perform this request.` | Superuser IP whitelist rejection. |
| 429 | `Too Many Requests.` | Global rate limit matched. |

Captured validation failure (`{"meta":{"appName":""}}`):

```json
{"data":{"meta":{"appName":{"code":"validation_required","message":"Cannot be blank."}}},"message":"An error occurred while saving the new settings.","status":400}
```

Captured invalid JSON (`{bad`):

```json
{"data":{},"message":"An error occurred while loading the submitted data.","status":400}
```

## POST /api/settings/test/s3

Tests the configured S3 filesystem by constructing it, uploading a test object,
and deleting it.

### Authentication

Superuser auth required.

### Body

| Field | Type | Required | Description |
|---|---|---|---|
| `filesystem` | string | yes | `"storage"` (uses `settings.s3`) or `"backups"` (uses `settings.backups.s3`). |

Invalid JSON or non-string/non-null `filesystem` → `400` `An error occurred while loading the submitted data.` (`data: {}`). Missing/null/empty `filesystem` → `validation_required` `Cannot be blank.`; any other value → `validation_in_invalid` `Must be a valid value.` Both return `400 Failed to test the S3 filesystem.` with `data.filesystem`.

### Behaviour

- The selected config must be an object with `enabled: true`; otherwise `400`
  `Failed to test the S3 filesystem. Raw error: \nS3 storage filesystem is not enabled.` (`data: {}`).
- The default implementation (`testS3Impl`) constructs an S3 filesystem from
  `bucket`, `region`, `endpoint`, `accessKey`, `secret`,
  `forcePathStyle`; uploads content `"test"` to key
  `pb_settings_test_<5 pseudorandom chars>/test.txt`, then calls
  `deletePrefix` on the prefix. Raw failures are returned as:
  - `failed to initialize the S3 filesystem: <err>`
  - `failed to upload a test file: <err>`
  - `failed to delete a test file: <err>`
  and wrapped as `400 Failed to test the S3 filesystem. Raw error: \n<message>`.
- Success returns `204 No Content` with an empty body.
- Library users can replace the proc variable `settingsApi.testS3Impl`
  (`proc(app, config): string`; empty string = success, non-empty = raw error
  message). An `ApiError` raised by the implementation is re-raised as-is.

### Response

Success: `204 No Content`, empty body. Error captured when S3 is disabled:

```json
{"data":{},"message":"Failed to test the S3 filesystem. Raw error: \nS3 storage filesystem is not enabled.","status":400}
```

Captured validation error (`{}`):

```json
{"data":{"filesystem":{"code":"validation_required","message":"Cannot be blank."}},"message":"Failed to test the S3 filesystem.","status":400}
```

### Hooks

None beyond request logging.

### Errors

| Status | Message | When |
|---|---|---|
| 400 | `An error occurred while loading the submitted data.` | Invalid JSON or wrong `filesystem` type (`data: {}`). |
| 400 | `Failed to test the S3 filesystem.` | Validation error (`data.filesystem`). |
| 400 | `Failed to test the S3 filesystem. Raw error: \n<msg>` | S3 disabled or initialization/upload/delete failure (`data: {}`). |
| 401/403/429 | See common auth errors | — |

## POST /api/settings/test/email

Validates a test-email payload and invokes a pluggable test implementation.

> **Coronet limitation:** the default `testEmailImpl` always returns
> `"SMTP is not configured."`; it does not send a real email and is not wired
> to the mailer. Library code can set
> `settingsApi.testEmailImpl` (`proc(app, body): string`) to implement real
> sending/test behaviour; returning `""` yields `204`, returning a non-empty
> string yields `400 Failed to send the test email. Raw error: \n<msg>`.

### Authentication

Superuser auth required.

### Body

| Field | Type | Required | Validation |
|---|---|---|---|
| `email` | string | yes | Non-empty (else `validation_required` `Cannot be blank.`), length 1..255 (else `validation_length_out_of_range` `The length must be between 1 and 255.` with params `{"min":1,"max":255}`), valid email syntax (else `validation_is_email` `Must be a valid email address.`). |
| `template` | string | yes | Required (`validation_required`); must be one of `verification`, `password-reset`, `email-change`, `otp`, `login-alert` (else `validation_in_invalid` `Must be a valid value.`). |
| `collection` | string | no | If non-empty: length >255 → `validation_length_out_of_range` (`The length must be between 1 and 255.`, params min 1/max 255); must resolve by id or name to an **auth** collection, else `validation_invalid_auth_collection` `Must be a valid auth collection id or name.`. Empty/missing collection is accepted and passed through to the implementation. |

Non-string/non-null values for these keys, invalid JSON, or malformed body →
`400 An error occurred while loading the submitted data.` (`data: {}`).
Validation failures aggregate into `400 Failed to send the test email.` with
`data` field errors.

### Response

- Validation passes and implementation returns `""` → `204 No Content` empty
  body.
- Default implementation (no override) → `400` captured:

```json
{"data":{},"message":"Failed to send the test email. Raw error: \nSMTP is not configured.","status":400}
```

- Validation failure (`{}`) captured:

```json
{"data":{"email":{"code":"validation_required","message":"Cannot be blank."},"template":{"code":"validation_required","message":"Cannot be blank."}},"message":"Failed to send the test email.","status":400}
```

### Hooks

No mailer or settings hooks are fired by this endpoint; the pluggable
`testEmailImpl` receives the parsed body JSON.

### Errors

| Status | Message | When |
|---|---|---|
| 400 | `An error occurred while loading the submitted data.` | Invalid JSON/body or wrong field types (`data: {}`). |
| 400 | `Failed to send the test email.` | Field validation errors (`data` validation map). |
| 400 | `Failed to send the test email. Raw error: \n<msg>` | Implementation failure (default: `SMTP is not configured.`), `data: {}`. |
| 401/403/429 | See common auth errors | — |

## POST /api/settings/apple/generate-client-secret

Generates a Sign in with Apple **client secret**: a short-lived ES256 JWT
signed with the account's Apple .p8 private key, ready to be pasted into the
`clientSecret` field of the Apple auth provider. The private key itself is
never stored; only the resulting token is kept by the caller.

The signature is produced by Coronet's pure-Nim ES256 implementation
(`coronet/tools/ecdsa`: RFC 6979 deterministic nonces), so no OpenSSL or other
crypto backend is involved.

### Authentication

Superuser auth required.

### Body

| Field | Type | Required | Validation |
|---|---|---|---|
| `clientId` | string | yes | Non-empty (else `validation_required` `Cannot be blank.`). The app's identifier (aka Service ID). |
| `teamId` | string | yes | Non-empty; exactly 10 characters (else `validation_length_invalid` `The length must be exactly 10.` with params `{"max":10,"min":10}`). |
| `keyId` | string | yes | Non-empty; exactly 10 characters (same error as `teamId`). |
| `privateKey` | string | yes | Non-empty and must match `(?m)-----BEGIN PRIVATE KEY----[\s\S]+-----END PRIVATE KEY-----` (else `validation_match_invalid` `Must be in a valid format.`). Apple .p8 content (PKCS#8); leading/trailing whitespace is tolerated. |
| `duration` | int | yes | Seconds the secret stays valid; not 0/blank, min 1 (else `validation_min_greater_equal_than_required` `Must be no less than 1.` with params `{"threshold":1}`), max 15777000 (~6 months; else `validation_max_less_equal_than_required` `Must be no greater than 15777000.` with params `{"threshold":15777000}`). |

All field errors are reported together under `data` (keys sorted
alphabetically, like the Go reference). A `duration` of `0`, `null` or missing
counts as blank (`validation_required`), as in the reference.

### Behaviour

- Validation failure → `400 Invalid client secret data.` with the per-field
  `data` errors.
- A key that passes the regex but does not parse as an EC P-256 key →
  `400 Failed to generate client secret. Raw error: \n<msg>` (`data: {}`).
  Known messages match the Go reference exactly:
  - invalid base64/PEM structure:
    `invalid key: Key must be a PEM encoded PKCS1 or PKCS8 key.`
  - RSA or other non-EC keys: `key is not a valid ECDSA private key.`
  - EC keys on other curves (e.g. P-384): `key is invalid.`
- Otherwise the endpoint returns the signed secret.

### Response

`200` with the token:

```json
{"secret": "<jwt>"}
```

The JWT header is `{"alg":"ES256","kid":"<keyId>","typ":"JWT"}` and the
claims follow golang-jwt v5's `RegisteredClaims` order:
`iss` = teamId, `sub` = clientId, `aud` =
`["https://appleid.apple.com"]` (single-element array), `iat` = now (unix
seconds), `exp` = now + duration. The signature is the raw 64-byte `r || s`
ECDSA signature, base64url-encoded without padding.

Example:

```bash
curl -X POST http://127.0.0.1:8090/api/settings/apple/generate-client-secret \
  -H "Authorization: <superuser token>" \
  -H "Content-Type: application/json" \
  -d '{
    "clientId": "com.example.app",
    "teamId": "TEAMID1234",
    "keyId": "KEYID12345",
    "privateKey": "-----BEGIN PRIVATE KEY-----\n...\n-----END PRIVATE KEY-----",
    "duration": 15777000
  }'
```

### Errors

| Status | Message | When |
|---|---|---|
| 400 | `An error occurred while loading the submitted data.` | Invalid JSON/body or wrong field types (`data: {}`). |
| 400 | `Invalid client secret data.` | Field validation errors (`data` validation map). |
| 400 | `Failed to generate client secret. Raw error: \n<msg>` | Key parse/curve failure (messages above), `data: {}`. |
| 401/403/429 | See common auth errors | — |

## Settings shape, defaults and validation

`validateSettings` merges `defaultSettings()` under the submitted object and
validates the result. The PATCH handler also merges into a full clone of
current settings, so stored settings always contain all default keys. The
following tables list every key, its type/default, and validation.

### Top level and `superuserIPs`

| Name | Type | Default | Description / validation |
|---|---|---|---|
| `superuserIPs` | string[] | `[]` | Each entry required (`validation_required`) and must be an IP or CIDR subnet (`validation_invlaid_ip_or_subnet` — note the typo in the code — message `Invalid IP or CIDR subnet.`). |

### `smtp`

| Name | Type | Default | Description / validation |
|---|---|---|---|
| `smtp.enabled` | bool | `false` | — |
| `smtp.port` | int | `587` | When `enabled`: `0` → `validation_required` (`Cannot be blank.`). Negative → `validation_min_greater_equal_than_required` (`Must be no less than 0.`, params `{"threshold":0}`). |
| `smtp.host` | string | `"smtp.example.com"` | When `enabled` empty → `validation_required`. Any non-empty value must be a valid IP or DNS name → else `validation_is_host` (`Must be a valid IP address or DNS name.`). |
| `smtp.username` | string | `""` | — |
| `smtp.password` | string | `""` | Never returned by API responses; stored in DB. |
| `smtp.authMethod` | string | `""` | If non-empty must be `LOGIN` or `PLAIN` → else `validation_in_invalid` (`Must be a valid value.`). |
| `smtp.tls` | bool | `false` | — |
| `smtp.localName` | string | `""` | If non-empty must be valid IP/DNS name → else `validation_is_host`. |

### `s3` and `backups.s3`

Both configs have the same shape and validation:

| Name | Type | Default | Description / validation |
|---|---|---|---|
| `enabled` | bool | `false` | — |
| `bucket` | string | `""` | Required when enabled (`validation_required`). |
| `region` | string | `""` | Required when enabled (`validation_required`). |
| `endpoint` | string | `""` | If non-empty must be a valid URL → else `validation_is_url` (`Must be a valid URL.`); when enabled and empty → `validation_required`. |
| `accessKey` | string | `""` | Required when enabled (`validation_required`). |
| `secret` | string | `""` | Required when enabled (`validation_required`); omitted from API responses; empty secret omitted from stored JSON. |
| `forcePathStyle` | bool | `false` | — |

### `backups`

| Name | Type | Default | Description / validation |
|---|---|---|---|
| `backups.cron` | string | `""` | If non-empty must parse as cron; errors become `validation_invalid_cron` with sentenized parser text (e.g. `Invalid cron expression - must be a valid macro or to have exactly 5 space separated segments.`). Non-empty registers/replaces the `__pbAutoBackup__` cron job on bootstrap and settings reload; clearing removes it (see [Automatic backups](../concepts/backups.md#automatic-backups)). |
| `backups.cronMaxKeep` | int | `3` | If `backups.cron` is non-empty and `0` → `validation_required`. Negative → `validation_min_greater_equal_than_required` threshold 1. The job prunes `@auto_pb_backup_*` files to the newest `cronMaxKeep` by modification time; `0` disables pruning. |
| `backups.s3` | object | same as `s3` | Validated as above; errors nested under `backups.s3`. |

### `meta`

| Name | Type | Default | Description / validation |
|---|---|---|---|
| `meta.accentColor` | string | `"#1055c9"` | If non-empty: length must be exactly 7 (`validation_length_invalid` `The length must be exactly 7.`, params min 7/max 7), then must be a hex color (`validation_is_hex_color` `Must be a valid hexadecimal color code.`). Empty is accepted. |
| `meta.appName` | string | `"Acme"` | Required (`validation_required`), max 255 (`validation_length_too_long` `The length must be no more than 255.`). |
| `meta.appURL` | string | `"http://localhost:8090"` | Required; must be a valid URL (`validation_is_url`). |
| `meta.senderName` | string | `"Support"` | Required; max 255 (`validation_length_too_long`). |
| `meta.senderAddress` | string | `"support@example.com"` | If non-empty must be a valid email (`validation_is_email`); if empty → `validation_required`. |
| `meta.hideControls` | bool | `false` | — |

### `logs`

| Name | Type | Default | Description / validation |
|---|---|---|---|
| `logs.maxDataSize` | int64 | `0` | `Min(0)`, `Max(9007199254740991)`. Max serialized `data` bytes per stored row; `0` uses the default 16384. Enforced on flush: keeps complete top-level members that fit plus `"__pb_truncated__": true`; message is separately capped at 8000 bytes. See [Logs](../concepts/logs.md). |
| `logs.maxDays` | int | `5` | `Min(0)`, `Max(9007199254740991)`. `<= 0` disables log writing and makes cleanup delete all logs. |
| `logs.minLevel` | int | `0` | Only `Max(9007199254740991)` is checked; negative values are allowed. Entries with level below this are dropped. |
| `logs.logIP` | bool | `true` | Controls `userIP`/`remoteIP` in request log data. |
| `logs.logAuthId` | bool | `false` | Controls inclusion of `authId` in request log data. |

### `trustedProxy`

| Name | Type | Default | Description |
|---|---|---|---|
| `trustedProxy.headers` | string[] | `[]` | Header names checked in order by `realIp()` and reported by health's `possibleProxyHeader`. No validation. |
| `trustedProxy.useLeftmostIP` | bool | `false` | If true take the leftmost valid IP from the header value, else the rightmost valid IP. No validation. |

### `llms` (Coronet extension)

Coronet-only key (e2e strips it from settings comparisons). No validation rules.

| Name | Type | Default | Description |
|---|---|---|---|
| `llms.enabled` | bool | `true` | True (or missing/non-boolean) serves `/llm.txt`, `/llms.txt`, `/llms-full.txt` (`text/plain; charset=utf-8`, `Cache-Control: public, max-age=3600`) with compile-time docs; explicit `false` returns `404 {"data":{},"message":"File not found.","status":404}` for all three. `validateSettings` ignores `llms`; `llmTextEnabled` treats non-boolean as true. |

### `rateLimits`

| Name | Type | Default | Description / validation |
|---|---|---|---|
| `rateLimits.enabled` | bool | `false` | Enables the global rate-limit middleware. |
| `rateLimits.rules` | object[] | four default rules below | When enabled, empty rules → `validation_required` (`Cannot be blank.`). Duplicate/prefix-conflicting `(label, audience)` pairs → `validation_conflicting_rate_limit_rule` nested at `rules.<i>.label` with message `Rate limit rule configuration with label <label> already exists or conflicts with another rule.` and params `{"label": <label>}`. Conflicting means one `label@@audience` is a prefix of another. |
| `rateLimits.rules[].label` | string | — | Required (`validation_required`). Allowed forms (checked by `isValidRateLimitLabel`): a plain word `[A-Za-z0-9_]+`; `NAME /path` (exactly two space-separated parts: non-empty `[A-Za-z0-9_]+`, then `/` plus `[A-Za-z0-9_/-]*`); a path starting with `/` using `[A-Za-z0-9_/-]`; or `left:right` (exactly one colon, `left` is `*` or non-empty `[A-Za-z0-9_]+`, `right` is non-empty `[A-Za-z0-9_]+`). Anything else → `validation_match_invalid` `Must be in a valid format.`. |
| `rateLimits.rules[].audience` | string | `""` | Optional; if non-empty must be `@guest` or `@auth` → else `validation_in_invalid` `Must be a valid value.`. |
| `rateLimits.rules[].duration` | int | — | Required (0 → `validation_required`); `Min(1)` → `validation_min_greater_equal_than_required` with threshold 1. Seconds. |
| `rateLimits.rules[].maxRequests` | int | — | Required (0 → `validation_required`); `Min(1)` → `validation_min_greater_equal_than_required` with threshold 1. |
| `rateLimits.excludedIPs` | string[] | `[]` | Each entry required (`validation_required`) and valid IP/CIDR (`validation_invlaid_ip_or_subnet`, message `Invalid IP or CIDR subnet.`), errors keyed by index. |

Default rules:

```json
[
  {"label":"*:auth","audience":"","duration":3,"maxRequests":2},
  {"label":"*:create","audience":"","duration":5,"maxRequests":20},
  {"label":"/api/batch","audience":"","duration":1,"maxRequests":3},
  {"label":"/api/","audience":"","duration":10,"maxRequests":300}
]
```

### `batch`

| Name | Type | Default | Description / validation |
|---|---|---|---|
| `batch.enabled` | bool | `false` | Must be true for `/api/batch` to work. |
| `batch.maxRequests` | int | `50` | When enabled `0` → `validation_required`; `Min(0)` applies values `< 0` → `validation_min_greater_equal_than_required` with threshold 0. At runtime `<= 0` also disables batch (`403`). |
| `batch.timeout` | int64 | `3` | Seconds. When enabled `0` → `validation_required`; negative → min threshold 0. Runtime `<= 0` falls back to 3. |
| `batch.maxBodySize` | int64 | `0` | Bytes. Negative → min threshold 0. Runtime `<= 0` falls back to 128 MiB. |

### Validation error codes

All validation errors are returned under the relevant nested key as
`{"code":"...","message":"...","params":{...}}` (params present only where
the code supplies them):

| Code | Message | Params |
|---|---|---|
| `validation_required` | `Cannot be blank.` | — |
| `validation_length_too_long` | `The length must be no more than <max>.` | `min`, `max` |
| `validation_length_invalid` | `The length must be exactly <min>.` | `min`, `max` |
| `validation_length_out_of_range` | `The length must be between <min> and <max>.` | `min`, `max` |
| `validation_min_greater_equal_than_required` | `Must be no less than <threshold>.` | `threshold` |
| `validation_max_less_equal_than_required` | `Must be no greater than <threshold>.` | `threshold` |
| `validation_in_invalid` | `Must be a valid value.` | — |
| `validation_match_invalid` | `Must be in a valid format.` | — |
| `validation_is_email` | `Must be a valid email address.` | — |
| `validation_is_url` | `Must be a valid URL.` | — |
| `validation_is_host` | `Must be a valid IP address or DNS name.` | — |
| `validation_is_hex_color` | `Must be a valid hexadecimal color code.` | — |
| `validation_invlaid_ip_or_subnet` | `Invalid IP or CIDR subnet.` | — |
| `validation_invalid_cron` | Sentenized cron parser error | — |
| `validation_conflicting_rate_limit_rule` | `Rate limit rule configuration with label <label> already exists or conflicts with another rule.` | `label` |

## Examples

```bash
# fetch settings (superuser token)
curl -s http://127.0.0.1:8441/api/settings \
  -H "Authorization: Bearer $SUPERUSER_TOKEN"

# partial update
curl -s -X PATCH http://127.0.0.1:8441/api/settings \
  -H "Authorization: Bearer $SUPERUSER_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"meta":{"appName":"WikiDemo"},"smtp":{"password":"secret"}}'

# toggle Coronet-only LLM docs
curl -s -X PATCH http://127.0.0.1:8441/api/settings \
  -H "Authorization: Bearer $SUPERUSER_TOKEN" \
  -H "Content-Type: application/json" -d '{"llms":{"enabled":false}}'

# test S3 config (when enabled)
curl -s -X POST http://127.0.0.1:8441/api/settings/test/s3 \
  -H "Authorization: Bearer $SUPERUSER_TOKEN" \
  -H "Content-Type: application/json" -d '{"filesystem":"storage"}'
```

```js
import PocketBase from 'pocketbase';
const pb = new PocketBase('http://127.0.0.1:8441');
pb.authStore.save(superuserToken, superuserRecord);

const settings = await pb.settings.getAll();
await pb.settings.update({ meta: { appName: 'WikiDemo' } });
const s3Ok = await pb.settings.testS3('storage'); // true on 204
const emailOk = await pb.settings.testEmail('users', 'test@example.com', 'verification');
```

## Not implemented

- No `onModelUpdate` / `onModelValidate` / `onModelAfterUpdateSuccess` hooks
  are fired for settings saves (known difference: `saveSettings` persists `_params`
  directly instead of through model hooks).

## See also

- [Settings concepts](../concepts/settings.md)
- [API overview](overview.md)
- [Logs](logs.md)
- [Backups](backups.md)
- [Batch](batch.md)
- [Configuration and the data directory](../getting-started/configuration.md)
- [S3 storage](../concepts/s3-storage.md)
- [Hooks reference](../library/hooks.md)
- [Coronet wiki](../Home.md)
