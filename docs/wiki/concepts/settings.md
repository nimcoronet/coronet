# Settings

Source: `src/coronet/core/settings.nim`, `src/coronet/apis/settings.nim`, `src/coronet/core/app.nim`, `src/coronet/apis/middlewares.nim`, `src/coronet/apis/records_auth.nim`, `src/coronet/apis/records_crud.nim`, `src/coronet/apis/batch.nim`, `src/coronet/apis/llms.nim`, `src/coronet/core/mails.nim`, `src/coronet/core/logs.nim`, `src/coronet/tools/mailer.nim`, `src/coronet/cli.nim`, `docs/DECISIONS.md`

Application settings are a single JSON object stored in the `_params` table of `data.db` under the row id `"settings"`. `defaultSettings()` returns the full default object; `loadSettings` merges stored values over the defaults; `saveSettings` validates, optionally encrypts, persists, and updates `app.settings`. The settings API exposes `GET/PATCH /api/settings` and two connection-test endpoints, all requiring a superuser auth record.

## Settings keys and defaults

### Top-level keys

| Key | Type | Default | Used by / effect |
|---|---|---|---|
| `superuserIPs` | string[] | `[]` | IP/CIDR allow-list for superuser operations. Empty allows any IP. Enforced by the global `superuserIPsWhitelist` middleware, superuser auth responses, protected file downloads with superuser file tokens, and backup downloads. Entries validated as IPv4/IPv6/IPv4-CIDR/IPv6-CIDR. |
| `smtp` | object | see below | Outgoing mail transport used by the background mailer. |
| `backups` | object | see below | Backup cron scheduling (`__pbAutoBackup__`) / retention (`cronMaxKeep`) and backup S3 storage config. |
| `s3` | object | see below | Record files storage backend. |
| `meta` | object | see below | Application metadata, mail sender defaults, admin UI appearance. |
| `rateLimits` | object | see below | Request rate limiting rules (disabled by default). |
| `trustedProxy` | object | see below | Proxy header handling for client IP resolution (`realIp`). No validation rules. |
| `llms` | object | `{"enabled": true}` | **Coronet-only extension** (not in PocketBase): switches the `/llm.txt` / `/llms.txt` / `/llms-full.txt` routes. See below. |
| `batch` | object | see below | `/api/batch` feature flag and limits. |
| `logs` | object | see below | Request/application log filtering, cleanup and fields. |

### `smtp`

| Key | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | If `true`, use the SMTP client; if `false`, the mailer pipes messages to `/usr/sbin/sendmail -t -i`. |
| `host` | string | `"smtp.example.com"` | SMTP server hostname or IP. Required when enabled; if non-empty must be a valid IP or DNS name (`validation_is_host`). |
| `port` | number | `587` | SMTP port. Required (non-zero) when enabled; negative values fail `validation_min_greater_equal_than_required` (min 0). |
| `username` | string | `""` | SMTP AUTH username; when non-empty, SMTP AUTH is attempted. |
| `password` | string | `""` | SMTP AUTH password. Omitted from API responses; stored in plaintext inside the settings JSON (unless settings encryption is enabled). |
| `authMethod` | string | `""` | `""`, `"PLAIN"`, or `"LOGIN"` (`validation_in_invalid` otherwise). Anything other than `"LOGIN"` (case-insensitive at send time) falls back to `PLAIN`. |
| `tls` | bool | `false` | Implicit TLS from connect (e.g. port 465). When false, the client opportunistically upgrades with STARTTLS if the server advertises it. |
| `localName` | string | `""` | EHLO/HELO name; defaults to `"localhost"` when empty. If non-empty must be a valid IP or DNS name. |

SMTP has no timeout settings in the settings model; `core/mails.nim` builds an `SmtpConfig` with the mailer's default timeouts (30 s connect/read/write). See [Email](email.md).

### `s3` and `backups.s3`

Both use the same shape (`defaultS3Config()`):

| Key | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Use S3 instead of local storage. |
| `bucket` | string | `""` | Bucket name; required when enabled. |
| `region` | string | `""` | AWS region; required when enabled. |
| `endpoint` | string | `""` | S3 endpoint host/URL. If non-empty must pass `validation_is_url`; required when enabled. `http://` selects plain HTTP; otherwise HTTPS is assumed. |
| `accessKey` | string | `""` | Access key id; required when enabled. |
| `secret` | string | `""` | Secret access key; required when enabled. Omitted from API responses and omitted from stored JSON when empty (`storageReady`). |
| `forcePathStyle` | bool | `false` | Use path-style (`endpoint/bucket/key`) instead of virtual-hosted (`bucket.endpoint/key`) URLs. |

`settings.s3` selects the storage for record files (`app.filesystem`); `settings.backups.s3` selects the storage for backups (`newBackupsFilesystem()`). Saving settings rebuilds `app.filesystem` and refreshes the `__pbAutoBackup__` job via `onSettingsReload`. Existing files are not migrated when switching between local and S3.

### `backups`

| Key | Type | Default | Description |
|---|---|---|---|
| `cron` | string | `""` | Validated as a cron expression when non-empty (`validation_invalid_cron`). When non-empty, bootstrap and every settings reload register/replace the `__pbAutoBackup__` system cron job with this expression; empty removes the job (see [Backups](backups.md#automatic-backups)). |
| `cronMaxKeep` | number | `3` | When `cron` is set, must be non-zero (`validation_required`); otherwise 0 is accepted; when non-zero must be >= 1. The auto backup job prunes older `@auto_pb_backup_*` files to the newest `cronMaxKeep` by modification time; 0 disables pruning when present (e.g. loaded settings). |
| `s3` | object | default S3 config | S3 config for backups. Enabled status requires bucket/region/endpoint/accessKey/secret; validated under `backups.s3`. |

### `meta`

| Key | Type | Default | Description |
|---|---|---|---|
| `accentColor` | string | `"#1055c9"` | Admin UI accent color. Empty allowed; if non-empty must be exactly 7 bytes (`validation_length_invalid`) and a hex color (`validation_is_hex_color`, e.g. `#rrggbb`). |
| `appName` | string | `"Acme"` | Required, 1..255 chars (`validation_required` / `validation_length_out_of_range`). Used as `{APP_NAME}` in email templates and in generated backup names (`snakecase(appName)` truncated to 50 chars). |
| `appURL` | string | `"http://localhost:8090"` | Required valid URL (`validation_required` / `validation_is_url`). Used as `{APP_URL}` in email templates (auth links). |
| `senderName` | string | `"Support"` | Required, 1..255 chars. Default mail `From` display name. |
| `senderAddress` | string | `"support@example.com"` | Required valid email. Default mail `From` address. |
| `hideControls` | bool | `false` | No validation; used by the admin UI to hide dangerous SQL query controls in the SQL settings page. |

### `rateLimits`

| Key | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Enables request rate limiting globally. Superusers and `excludedIPs` are always skipped. |
| `rules` | array | 4 default rules (below) | When `enabled` is true, must not be empty (`validation_required`). Each rule: `label` (string), `audience` (string: `""`, `"@guest"`, or `"@auth"`), `duration` (seconds, required, min 1), `maxRequests` (required, min 1). |
| `excludedIPs` | string[] | `[]` | IPs/CIDRs exempt from rate limits. Empty entries fail `validation_required`; invalid values fail `validation_invlaid_ip_or_subnet` (note the typo in the error code) with message `"Invalid IP or CIDR subnet."`. |

Default `rules`:

| label | audience | duration (s) | maxRequests |
|---|---|---|---|
| `*:auth` | `""` | 3 | 2 |
| `*:create` | `""` | 5 | 20 |
| `/api/batch` | `""` | 1 | 3 |
| `/api/` | `""` | 10 | 300 |

Rule label format validation (`validateRateLimitRule`) accepts:

- `WORD /path` (exactly two space-separated parts; first part `[A-Za-z0-9_]+`, second starts with `/` and contains only `[A-Za-z0-9_/-]`),
- `/path` (chars `[A-Za-z0-9_/-]`),
- `WORD:WORD` or `*:WORD` (one colon; left side `*` or `[A-Za-z0-9_]+`, right side non-empty `[A-Za-z0-9_]+`),
- `WORD` (`[A-Za-z0-9_]+`).

Errors: empty label `validation_required` "Cannot be blank."; bad format `validation_match_invalid` "Must be in a valid format.".

Rule conflict detection runs before per-field rule validation. It builds `fullKey = label & "@@" & audience`; a rule conflicts when an earlier rule's `fullKey` is a prefix of the new key or vice versa. The later rule gets `validation_conflicting_rate_limit_rules` on `label` with message `"Rate limit rule configuration with label <label> already exists or conflicts with another rule."` and params `{"label": label}`. This means the same label with an empty audience conflicts with a specific audience, while two different specific audiences (`@auth` and `@guest`) do not conflict.

Runtime matching:

- Global middleware `rateLimit()` searches labels `[METHOD path, path]` and audiences `["", "@guest"]` for guests or `["", "@auth"]` for authenticated users. Rules whose label ends with `/` are additionally treated as prefix rules: `(searchLabel & "/").startsWith(ruleLabel)` is checked for the search labels. Every matched request consumes one token per `realIp` in an in-memory bucket in `app.store["__pbRateLimiters__"]`; limit exceeded answers `429` `"Too Many Requests."`.
- Collection record routes unbind the global middleware and apply inline collection rate limiting (`checkCollectionRateLimit`) with labels `<collectionName>:<tag>`, `*:<tag>`, `METHOD path`, `path` for tags `list`, `view`, `create`, `update`, `delete`. On list requests that use a filter, return zero records, and have a non-empty list rule (non-superuser), a timing-throttle limiter (`@pb_list_timing_check_<collectionId>`, 3 requests / 3 s) adds a random 0–500 ms sleep after the 3rd request in the window.
- Auth routes use labels described in [Authentication](authentication.md).
- OTP verification has a hard-coded 5 attempts / 180 s limit and OAuth2 redirect confirmation 3 attempts / 180 s per state.
- Rate-limit counters are in memory and reset on restart.

### `trustedProxy`

| Key | Type | Default | Description |
|---|---|---|---|
| `headers` | string[] | `[]` | Header names checked in order by `realIp(e)` to determine the client IP. No validation. |
| `useLeftmostIP` | bool | `false` | When true, the leftmost parseable IP in a header value (comma-separated) is used; otherwise the rightmost parseable IP is used. Falls back to the socket peer IP when no configured header yields an IP. |

`GET /api/health` for a superuser reports `realIP` (computed via `realIp`) and `possibleProxyHeader` (first non-empty header among `trustedProxy.headers`, `CF-Connecting-IP`, `Fly-Client-IP`, `X-Forwarded-For`).

### `llms`

Coronet-only key (not in PocketBase), present in GET/PATCH settings responses:

| Key | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `true` | True (or missing/non-boolean) serves `/llm.txt`, `/llms.txt`, `/llms-full.txt` with the embedded docs (assembled once on first use); `false` returns `404 {"data":{},"message":"File not found.","status":404}` for all three. |

No validation rules; PATCH deep-merge accepts whole or partial `llms`. `llmTextEnabled(app)` treats missing/`null`/non-boolean as `true`; only explicit `false` disables. See [HTTP API overview](../api/overview.md#documentation-routes), [Installation and building](../getting-started/installation.md) and [Settings pages](../admin-ui/settings.md).

### `batch`

| Key | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | Enables `POST /api/batch`. When false (or `maxRequests <= 0`) the route answers `403 "Batch requests are not allowed."`. |
| `maxRequests` | number | `50` | Maximum sub-requests in a batch. Required and non-zero when enabled; otherwise min 0. |
| `timeout` | number | `3` | Seconds allowed for the batch transaction. Required and non-zero when enabled; otherwise min 0. At runtime values <= 0 fall back to 3 s. Enforced around each sub-request (before/after), since the server is single-threaded. On timeout the batch rolls back and returns `400 "Batch transaction failed."`. |
| `maxBodySize` | number | `0` | Maximum batch request body bytes; validated min 0. `0` (or negative) selects the runtime default `128 MiB` (`134217728`). Exceeding it answers `413 "Request entity too large."`. |

### `logs`

| Key | Type | Default | Description |
|---|---|---|---|
| `maxDataSize` | number | `0` | Validated as min 0 and max `9007199254740991` (`MaxSafeJSONInt`). Maximum serialized `data` bytes per stored log row; `0` uses PocketBase's default 16384 bytes. Oversized data is truncated to complete top-level JSON members within the limit and marked with `"__pb_truncated__": true` on flush. Message strings are separately capped at 8000 bytes. |
| `maxDays` | number | `5` | Retention days. Validated min 0 and max `MaxSafeJSONInt`. When `<= 0`: request logging is skipped, `log()` drops all entries, and log cleanup deletes every log row. Cleanup deletes rows with `created <= now - maxDays*86400`. |
| `minLevel` | number | `0` | Minimum numeric level kept by `log()` (entries with `level < minLevel` are dropped). Validated only against max `MaxSafeJSONInt` (negative values allowed). Levels: debug `-4`, info `0`, warn `4`, error `8`. **With the default `0`, debug logs are not stored.** |
| `logIP` | bool | `true` | When true, request log `data` includes `userIP` (real IP) and `remoteIP` (socket peer IP). |
| `logAuthId` | bool | `false` | When true and the request is authenticated, request log `data` includes `authId`. `auth` (collection name or `""`) is always included. |

See [Logs](logs.md) for log storage, buffering, request log fields and cleanup.

## Validation behavior

`validateSettings(s)` deep-merges the supplied JSON over `defaultSettings()` (arrays and scalars replace; objects merge recursively) and validates the merged object, so a partial object is validated against defaults for missing keys. It raises a `ValidationError` whose `errors` object mirrors the nested paths, e.g. `meta.appName`, `smtp.host`, `backups.s3.bucket`, `rateLimits.rules.0.label`, `superuserIPs.1`.

Common validation error codes/messages:

| Code | Message | Typical trigger |
|---|---|---|
| `validation_required` | `Cannot be blank.` | Missing/zero required field |
| `validation_invalid_cron` | sentenized cron parser error | `backups.cron` cannot be parsed |
| `validation_min_greater_equal_than_required` | `Must be no less than <threshold>.` | Negative numbers, below min maxRequests/duration/cronMaxKeep |
| `validation_max_less_equal_than_required` | `Must be no greater than <threshold>.` | Over `MaxSafeJSONInt` limits |
| `validation_is_url` | `Must be a valid URL.` | `meta.appURL`, non-empty S3 `endpoint` |
| `validation_is_email` | `Must be a valid email address.` | `meta.senderAddress` |
| `validation_is_hex_color` | `Must be a valid hexadecimal color code.` | `meta.accentColor` |
| `validation_is_host` | `Must be a valid IP address or DNS name.` | `smtp.host` / `smtp.localName` |
| `validation_length_invalid` | `The length must be exactly 7.` | `meta.accentColor` |
| `validation_length_out_of_range` | `The length must be between 1 and 255.` | `meta.appName` / `senderName` |
| `validation_in_invalid` | `Must be a valid value.` | `smtp.authMethod`, `rateLimits.rules.*.audience` |
| `validation_invlaid_ip_or_subnet` | `Invalid IP or CIDR subnet.` | `superuserIPs`, `rateLimits.excludedIPs` (typo is in the code) |
| `validation_conflicting_rate_limit_rule` | `Rate limit rule configuration with label ... already exists or conflicts with another rule.` | Conflicting rate limit rules |

`trustedProxy` and `llms` have no validation rules. Note that `saveSettings` validates against defaults but persists the object it was given (after removing empty S3 secrets); the HTTP PATCH handler always merges the patch over the current settings first, and `loadSettings` merges stored JSON over defaults.

## Persistence, encryption and reload hooks

- Storage: `INSERT`/`UPDATE` on `_params` where `id = 'settings'`, `value` = JSON string (or encrypted string), `created`/`updated` as PocketBase datetime strings.
- `loadSettings(app)`:
  - If the row is missing: uses current `app.settings` if it is an object, otherwise `defaultSettings()`, and saves it via `saveSettings` (persisting defaults/current settings).
  - If the row exists: tries `parseJson(value)`. If parsing fails, it treats the value as encrypted, requires a non-empty encryption key from the env var named by `app.config.encryptionEnv` (otherwise raises `ValueError` `"invalid settings db data or missing encryption key \"<envName>\""`), decrypts with `tools/security.decrypt` (AES-256-GCM, base64 standard padding, nonce 12 + tag 16) and parses. Non-object JSON raises `ValueError "invalid settings db data"`.
  - Merges the parsed object over `defaultSettings()` (`mergeDeep`) and triggers `onSettingsReload` with a finalizer assigning `app.settings`.
- `saveSettings(app, s)`:
  - Calls `validateSettings(s)` (raises `ValidationError` without writing on failure).
  - Creates `stored = storageReady(s)`: copies `s` and deletes `s3.secret` / `backups.s3.secret` when empty (the `smtp.password` key is kept even when empty).
  - If `app.config.encryptionEnv` names a non-empty env var, encrypts `$stored` with that key (must be exactly 32 bytes; `encrypt` raises `ValueError` otherwise) before writing.
  - Upserts the `_params` row.
  - Triggers `onSettingsReload`; its finalizer assigns `app.settings = s.copy()` (the supplied settings, not the storage copy). The default hook bound by `newApp` (id `__coronetFilesystemRefresh__`, priority 1,000,000) runs after other handlers and rebuilds `app.filesystem` via `newFilesystem(app)` when the database is open, so switching `s3.enabled` takes effect immediately.
- CLI flag `--encryptionEnv=NAME` sets `AppConfig.encryptionEnv`. Settings saved without an encryption env can still be loaded when an env is configured if the stored value is valid JSON; plaintext is used.
- `redactedSettings(s)` returns a deep copy with `smtp.password`, `s3.secret`, and `backups.s3.secret` keys deleted entirely (even if empty).

## Settings REST API

All `/api/settings` routes require a superuser auth record; a missing token returns `401 "The request requires valid record authorization token."`, a non-superuser token returns `403 "The authorized record is not allowed to perform this action."`.

| Method | Path | Description |
|---|---|---|
| GET | `/api/settings` | Returns the redacted settings object. Fires `onSettingsListRequest` with clones of current settings as `oldSettings`/`newSettings`; response uses redacted `newSettings`. |
| PATCH | `/api/settings` | Deep-merges the JSON body over the current settings, fires `onSettingsUpdateRequest`, saves, and returns redacted settings. |
| POST | `/api/settings/test/s3` | Tests the saved `s3` (`"storage"`) or `backups.s3` (`"backups"`) config. |
| POST | `/api/settings/test/email` | Validates test-email parameters and calls the pluggable `testEmailImpl`. |

`PATCH /api/settings` details:

- Empty body is accepted and leaves settings unchanged (`200`).
- Invalid JSON/non-object body -> `400 "An error occurred while loading the submitted data."`, empty `data`.
- Validation failure -> `400 "An error occurred while saving the new settings."` with the nested validation errors in `data`. Other save errors -> same message with empty `data`.
- Because PATCH deep-merges over the current settings, sending a previously fetched redacted settings object preserves existing secrets (absent `password`/`secret` keys leave current values untouched). Sending `""` explicitly overwrites the secret with the empty string (and for S3 secrets, the stored JSON omits the key).
- Response is always redacted (`password`/`secret` keys omitted).

Example:

```bash
# fetch settings
curl -s http://127.0.0.1:8090/api/settings \
  -H "Authorization: Bearer $SUPERUSER_TOKEN"

# update application name (nested fields are merged)
curl -s -X PATCH http://127.0.0.1:8090/api/settings \
  -H "Authorization: Bearer $SUPERUSER_TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"meta":{"appName":"MyApp"}}'
```

```js
await pb.settings.getAll();
await pb.settings.update({ meta: { appName: 'MyApp' } });
```

### `POST /api/settings/test/s3`

Body:

| Field | Required | Validation |
|---|---|---|
| `filesystem` | yes | String `"storage"` or `"backups"`. Missing/empty -> `validation_required`; invalid value -> `validation_in_invalid` "Must be a valid value."; non-string/non-null -> load error. |

- Invalid JSON/body -> `400 "An error occurred while loading the submitted data."`.
- Validation errors -> `400` message `"Failed to test the S3 filesystem."` with `data.filesystem`.
- Selects the **saved** config (`app.settings.s3` or `app.settings.backups.s3`); if it is not `enabled: true` -> `400 "Failed to test the S3 filesystem. Raw error: \nS3 storage filesystem is not enabled."`.
- Calls `testS3Impl(app, config)` (default `defaultTestS3`): creates an S3 filesystem, uploads `"test"` to key `pb_settings_test_<5 random>/test.txt`, then calls `deletePrefix` on the prefix to exercise upload/list/delete. It returns an empty string on success; errors are returned as raw messages (e.g. `"failed to initialize the S3 filesystem: ..."`, `"failed to upload a test file: ..."`, `"failed to delete a test file: ..."`).
- Non-empty raw error -> `400` message `"Failed to test the S3 filesystem. Raw error: \n<raw>"` with empty `data`; success -> `204` empty body.
- `testS3Impl` is an exported package variable that embedding code/tests can replace.

### `POST /api/settings/test/email`

Body (all values must be string or null, otherwise load error):

| Field | Required | Validation |
|---|---|---|
| `collection` | no | If non-empty, max 255 (`validation_length_out_of_range` 1..255) and must resolve to an auth collection by id or name (`validation_invalid_auth_collection`, `"Must be a valid auth collection id or name."`). |
| `email` | yes | Non-empty, max 255 (`validation_length_out_of_range` 1..255), valid email (`validation_is_email`). |
| `template` | yes | One of `verification`, `password-reset`, `email-change`, `otp`, `login-alert` (`validation_in_invalid`, `"Must be a valid value."`). |

- Invalid JSON/body -> `400 "An error occurred while loading the submitted data."`.
- Validation errors -> `400` message `"Failed to send the test email."` with field errors in `data`.
- Calls `testEmailImpl(app, body)`. The default implementation returns `"SMTP is not configured."`; **Coronet has no built-in test-email sender**, so out of the box this endpoint always answers `400 "Failed to send the test email. Raw error: \nSMTP is not configured."`. Embedding code or tests can replace the exported `testEmailImpl` variable; returning `""` yields `204`, any non-empty string yields `400 "Failed to send the test email. Raw error: \n<raw>"`.
- `POST /api/settings/apple/generate-client-secret` **is implemented** (pure-Nim ES256 via `coronet/tools/ecdsa`); see [Settings API](../api/settings.md) for the body, validation and JWT shape.

## See also

- [Email](email.md)
- [S3 storage](s3-storage.md)
- [Backups](backups.md)
- [Logs](logs.md)
- [Authentication](authentication.md)
- [HTTP API: Settings](../api/settings.md)
- [Configuration and the data directory](../getting-started/configuration.md)
- [App lifecycle](../library/app-lifecycle.md)
- [Hooks reference](../library/hooks.md)
