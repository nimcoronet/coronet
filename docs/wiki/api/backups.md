# Backups

Source: `src/coronet/apis/backups.nim`, `src/coronet/core/app.nim`, `src/coronet/core/filesystem.nim`, `src/coronet/tools/zip.nim`, `src/coronet/tools/inflate.nim`, `src/coronet/apis/server.nim`

The Backups API lists, creates, uploads, downloads, deletes and restores data
directory backups. Backups are stored in the local filesystem at
`<dataDir>/backups` by default, or in S3 when `settings.backups.s3.enabled` is
true (using the `settings.backups.s3` config). Each backup is a zip file.

Backup zip contents:

- `data.db` — consistent copy of the main SQLite database made with SQLite's
  online backup API (`backupTo`).
- `auxiliary.db` — consistent copy of the auxiliary DB (`_logs`, etc.).
- Every file under `<dataDir>` excluding the top-level/prefix directories
  `backups`, `.pb_temp_to_delete`, `.pb_notify`, `.autocert_cache`,
  `lost+found`, and excluding the raw DB files `data.db`, `data.db-wal`,
  `data.db-shm`, `auxiliary.db`, `auxiliary.db-wal`, `auxiliary.db-shm`
  (replaced by the consistent copies above). Files are sorted by relative path.

Zip implementation notes:

- Archives are written with the **stored** (uncompressed, method 0) zip entry
  format; zip64 is not supported.
- The reader (`tools/zip`) supports **stored (0) and deflated (8) entries**.
  Deflate is decoded with a pure-Nim RFC 1951 decoder (`tools/inflate.nim`,
  supporting stored, fixed-Huffman and dynamic-Huffman blocks), so backups
  created by PocketBase or Python/other zip tools can be restored. Unsupported
  methods and corrupt streams raise `ZipError`.
- Both entry size and CRC-32 are verified. Each entry is limited to
  `MaxZipEntrySize` = 1 GiB uncompressed (decompression-bomb guard).
- Extraction rejects absolute paths, drive-letter paths, NUL bytes and `..`
  components (zip-slip protection).

Global notes:

- Routes except `GET /api/backups/{key}` require a superuser auth record via
  `requireSuperuserAuth()`:
  - missing/invalid auth → `401`
    `The request requires valid record authorization token.`;
  - authenticated non-superuser → `403`
    `The authorized record is not allowed to perform this action.`
- Superuser IP whitelist (`settings.superuserIPs`) can return `403 You are not
  allowed to perform this request.` via global middleware for superuser-auth
  routes. The download endpoint enforces the whitelist itself against the file
  token and returns `403 Insufficient permissions to access the resource.`.
- Global 32 MiB body limit applies except `POST /api/backups/upload`, which
  unbinds it (the server-level 256 MiB socket cap still applies). Global rate
  limiter, CORS and security headers apply. A bare `POST` with no
  `Content-Length` is treated as an empty body, as in PocketBase.
- Active backup marker: app store key `"@activeBackup"` (`ActiveBackupStoreKey`).
  It is set while `createBackup`/`restoreBackup` run; `canBackup` in health and
  the delete/create/restore guards consult it.
- Automatic backups: when `settings.backups.cron` is non-empty, bootstrap and
  every settings reload register the `__pbAutoBackup__` cron job (removed when
  `cron` is cleared). Each run creates a backup via `createBackup` named
  `@auto_pb_backup_<snakecase(appName≤50)>_<UTC yyyyMMddHHmmss>.zip` and prunes
  older `@auto_pb_backup_*` files to the newest `settings.backups.cronMaxKeep`
  by modification time. Auto names are not accepted by the create endpoint's
  `^[a-z0-9_-]+\.zip$` validation.
- **Hooks:** `onBackupCreate` / `onBackupRestore` (`BackupEvent{app, name,
  exclude}`) run inside `createBackup` / `restoreBackup` after the busy guard;
  handlers may change `e.name` / `e.exclude` before `e.next()`, or skip the
  operation by not calling it. The `__pbAutoBackup__` cron path fires
  `onBackupCreate` too. See the [Hooks reference](../library/hooks.md#backup-hooks).

## GET /api/backups

List backup files.

### Authentication

Superuser required.

### Parameters

None.

### Response

`200 OK`, JSON array of `{"modified": "<UTC date>", "key": "<filename>", "size": <int>}`
(items in the order returned by the filesystem `list("")`; local lists are
sorted lexicographically by key). `modified` is formatted
`YYYY-MM-DD HH:MM:SS.mmmZ`; `size` is bytes. Captured:

```json
[]
```

After creating `wiki_backup.zip`:

```json
[{"modified":"2026-12-18 18:02:22.061Z","key":"wiki_backup.zip","size":206928}]
```

### Errors

| Status | Message | When |
|---|---|---|
| 400 | `Failed to load backups filesystem.` | Backups filesystem initialization failed (`data: {}`). |
| 400 | `Failed to retrieve backup items. Raw error: \n<err>` | Listing keys or reading item attributes failed (`data: {}`). |
| 401 | `The request requires valid record authorization token.` | Missing/invalid auth. |
| 403 | `The authorized record is not allowed to perform this action.` | Non-superuser auth. |
| 403 | `You are not allowed to perform this request.` | Superuser IP whitelist rejection. |
| 429 | `Too Many Requests.` | Global rate limit matched. |

### Hooks

None.

## POST /api/backups

Create a new backup archive.

### Authentication

Superuser required.

### Body

JSON/form object with optional `name`:

| Field | Type | Default | Description |
|---|---|---|---|
| `name` | string \| null | `""` | Optional backup filename. Empty/null/absent autogenerates `pb_backup_<snakecase(meta.appName) truncated to 50>_<UTC yyyyMMddHHmmss>.zip`. Must be 1..150 chars and match `^[a-z0-9_-]+\.zip$` (lowercase letters/digits/underscore/hyphen stem + `.zip`); must not already exist in the backups filesystem. |

Validation order when `name` is non-empty: length >150 →
`validation_length_out_of_range` (`The length must be between 1 and 150.`,
params `{"max":150,"min":1}`); else invalid format →
`validation_match_invalid` (`Must be in a valid format.`); else existing name
→ `validation_backup_name_exists`
(`The backup file name is invalid or already exists.`). Any validation failure
returns `400 An error occurred while validating the submitted data.` with
`data.name` set to the error.

Invalid JSON/parse failure or a non-string/non-null `name` → `400 An error
occurred while loading the submitted data.` (`data` from the parse error,
normally `{}`).

If an active backup/restore is in progress, returns `400` (before parsing the
body):

```
Try again later - another backup/restore process has already been started.
```

(the trailing period is added by PocketBase-style error Sentenize, as on the restore endpoint).

### Response

`204 No Content`, empty body:

```http
HTTP/1.1 204 No Content
x-frame-options: SAMEORIGIN
vary: Origin
cross-origin-opener-policy: same-origin
x-content-type-options: nosniff
x-xss-protection: 1; mode=block
Content-Length: 0
```

### Errors

| Status | Message | When |
|---|---|---|
| 400 | `Try again later - another backup/restore process has already been started.` | Another create/restore holds `@activeBackup` (`data: {}`). |
| 400 | `An error occurred while loading the submitted data.` | Invalid body/JSON or wrong `name` type (`data: {}`). |
| 400 | `An error occurred while validating the submitted data.` | `name` length/format/duplicate validation (`data.name` error). |
| 400 | `Failed to create backup.` | Archive creation/upload failed (`data: {}`; raw error not exposed). |
| 401/403/429 | See common auth errors | — |

Captured validation errors:

```json
{"data":{"name":{"code":"validation_match_invalid","message":"Must be in a valid format."}},"message":"An error occurred while validating the submitted data.","status":400}
```

```json
{"data":{"name":{"code":"validation_backup_name_exists","message":"The backup file name is invalid or already exists."}},"message":"An error occurred while validating the submitted data.","status":400}
```

```json
{"data":{"name":{"code":"validation_length_out_of_range","message":"The length must be between 1 and 150.","params":{"max":150,"min":1}}},"message":"An error occurred while validating the submitted data.","status":400}
```

### Hooks

None.

## POST /api/backups/upload

Upload an existing backup zip.

### Authentication

Superuser required. This route unbinds the global 32 MiB body limit.

### Body

`multipart/form-data` with uploaded file field name `file`. The first uploaded
file whose form field name is exactly `file` is used; other fields/files are
ignored. File content is sniffed with magic bytes (`detectMime(content, "")`)
and must be `application/zip` (the client-declared content type and filename
extension are not trusted). The original uploaded filename (from
`Content-Disposition`) is used as the backup key; no backup-name regex is
applied. It must not already exist.

### Response

`204 No Content`, empty body.

### Errors

| Status | Message | When |
|---|---|---|
| 400 | `Failed to load the submitted data due to invalid formatting.` | Body is malformed multipart/form data (parse error from `e.files`). |
| 400 | `An error occurred while validating the submitted data.` with `data.file` | No `file` part → `validation_required` `Cannot be blank.`; content is not zip → `validation_invalid_mime_type` `"<filename>" mime type must be one of: application/zip.`; name exists → `validation_backup_name_exists` `Backup file with the specified name already exists.`. |
| 400 | `Failed to upload backup.` | Backups filesystem initialization or upload failed (`data: {}`). |
| 401/403/429 | See common auth errors | — |

Captured errors:

```json
{"data":{"file":{"code":"validation_required","message":"Cannot be blank."}},"message":"An error occurred while validating the submitted data.","status":400}
```

```json
{"data":{"file":{"code":"validation_invalid_mime_type","message":"\"bad.zip\" mime type must be one of: application/zip."}},"message":"An error occurred while validating the submitted data.","status":400}
```

```json
{"data":{"file":{"code":"validation_backup_name_exists","message":"Backup file with the specified name already exists."}},"message":"An error occurred while validating the submitted data.","status":400}
```

### Hooks

None.

## GET /api/backups/{key}

Download a backup archive.

### Authentication

No `Authorization` header auth is accepted for this route. Access is granted
only by a **superuser file token** in the query parameter `?token=`:

1. `findRecordByToken(token, "file")` must succeed and resolve to a superuser
   record (`_superusers` collection). Any missing, malformed, expired,
   wrong-type, or non-superuser token (including a normal superuser auth token
   placed in `token=`) returns `403 Insufficient permissions to access the resource.`.
2. If `settings.superuserIPs` is non-empty and `realIP` is not in the list,
   returns the same `403`.

An `Authorization` header is otherwise ignored by the handler (but an invalid
`Authorization` header is still rejected by global `rejectUnknownToken` with
`401 Missing or invalid authentication.`).

### Path parameters

| Name | Type | Description |
|---|---|---|
| `key` | string | Backup filename/key (URL-decoded path segment). |

### Query parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `token` | string | `""` | Required superuser file token (obtain via `POST /api/files/token` while authenticated as a superuser). |

### Response

`200 OK` with the raw zip bytes. Captured headers:

```http
HTTP/1.1 200 OK
x-frame-options: SAMEORIGIN
vary: Origin
content-disposition: attachment; filename="wiki_backup.zip"
cross-origin-opener-policy: same-origin
x-content-type-options: nosniff
content-type: application/zip
cache-control: max-age=2592000, stale-while-revalidate=86400
x-xss-protection: 1; mode=block
Content-Length: 206928
```

The handler loads the whole file into memory (`e.blob`), sets
`Content-Disposition: attachment; filename="<basename>"` and
`Cache-Control: max-age=2592000, stale-while-revalidate=86400`; Content-Type is
sniffed with `detectMime(content, basename)`. No file-specific CSP header or
`X-Frame-Options` removal is applied here.

### Errors

| Status | Message | When |
|---|---|---|
| 401 | `Missing or invalid authentication.` | Invalid `Authorization` header (global middleware). |
| 403 | `Insufficient permissions to access the resource.` | Missing/invalid/expired/non-superuser file token, or superuser IP not whitelisted (`data: {}`). |
| 404 | `The requested resource wasn't found.` | `key` empty or backup does not exist (`data: {}`). |
| 500 | `Failed to load backups filesystem.` | Backups filesystem initialization or file read failed (`data: {}`). |
| 403 | `You are not allowed to perform this request.` | Global superuser IP whitelist if a superuser Authorization header was supplied. |
| 429 | `Too Many Requests.` | Global rate limit matched. |

Captured errors:

```json
{"data":{},"message":"Insufficient permissions to access the resource.","status":403}
```

```json
{"data":{},"message":"The requested resource wasn't found.","status":404}
```

### Hooks

None.

## DELETE /api/backups/{key}

Delete a backup archive.

### Authentication

Superuser required.

### Path parameters

| Name | Type | Description |
|---|---|---|
| `key` | string | Backup filename/key. |

### Behaviour and response

- If `key` is non-empty and equals the active backup marker
  (`app.store["@activeBackup"]`), returns `400 The backup is currently being
  used and cannot be deleted.`.
- Backups filesystem initialization failure → `400 Invalid or already deleted
  backup file. Raw error: \n<err>`.
- For a local filesystem, an empty key or nonexistent file returns `400
  Invalid or already deleted backup file. Raw error: \n[key: <key>] file not
  found: <dataDir>/backups/<key>`.
- For S3, existence is not pre-checked via `localPath`; `DeleteObject` is
  idempotent so deleting a missing S3 key still returns `204`. Delete errors →
  `400 Invalid or already deleted backup file. Raw error: \n<err>`.
- Success → `204 No Content` empty body.

### Errors

| Status | Message | When |
|---|---|---|
| 400 | `The backup is currently being used and cannot be deleted.` | `key` equals `@activeBackup`. |
| 400 | `Invalid or already deleted backup file. Raw error: \n<err>` | Filesystem init/delete error, or local missing/empty key (includes `[key: <key>] file not found: <path>`). |
| 401/403/429 | See common auth errors | — |

Captured missing local backup:

```json
{"data":{},"message":"Invalid or already deleted backup file. Raw error: \n[key: missing.zip] file not found: tmp/wiki_wiki-api-b/backups/missing.zip","status":400}
```

### Hooks

None.

## POST /api/backups/{key}/restore

Restore the data directory from a backup.

### Authentication

Superuser required.

### Path parameters

| Name | Type | Description |
|---|---|---|
| `key` | string | Backup filename/key. |

### Behaviour and response

1. If an active backup/restore marker exists → `400 Try again later - another
   backup/restore process has already been started.` (trailing period added by
   error Sentenize on both create and restore).
2. Check the backup exists in the backups filesystem; missing/invalid (or
   filesystem error) → `400 Missing or invalid backup file.`.
3. Compose `204 No Content` with an empty body.
4. Perform `restoreBackup(app, key)` **synchronously inline** after composing
   the response (not backgrounded with a sleep as in PocketBase). On failure
   the error is swallowed for the client and written to stderr:
   `[coronet] failed to restore backup "<key>": <msg>`; the client still
   receives `204`.
5. On success:
   - extract the zip (stored or deflated entries, 1 GiB per-entry bomb guard,
     CRC-32 verified, zip-slip checks); require extracted `data.db` (else
     error `data.db file is missing or invalid`);
   - move current data dir contents (excluding `backups`,
     `.pb_temp_to_delete`, `.autocert_cache`, `lost+found`) to a temp old-data
     directory and move extracted contents in; revert moves if the swap fails;
   - set `app.store["__restartRequested"] = true`;
   - call `app.terminate(isRestart = true)` (closes databases, fires
     `onTerminate`);
   - remove the old data directory (warnings ignored).
6. The CLI `serve` binds an `onTerminate` handler that, when `isRestart` is
   true, waits 500 ms and re-executes the current binary with the same command
   line arguments (`execv`, POSIX). A host embedding Coronet as a library must
   observe `store["__restartRequested"]` / `onTerminate` and perform its own
   restart/re-bootstrap.

Captured success:

```http
HTTP/1.1 204 No Content
x-frame-options: SAMEORIGIN
vary: Origin
cross-origin-opener-policy: same-origin
x-content-type-options: nosniff
x-xss-protection: 1; mode=block
Content-Length: 0
```

(Captured on a live server: the response was `204`, the server re-executed
itself and `/api/health` answered `200` afterwards; the restored data
directory replaced state changed after the backup was created.)

### Errors

| Status | Message | When |
|---|---|---|
| 400 | `Try again later - another backup/restore process has already been started.` | `@activeBackup` marker present. |
| 400 | `Missing or invalid backup file.` | Empty key, backup not found, or filesystem error during existence check. |
| 401/403/429 | See common auth errors | — |

Restore errors during extraction/swap/restart happen **after** `204` and are
only logged to stderr (see above).

### Hooks

`onBackupRestore` fires inside `restoreBackup` after the active-backup guard
and filesystem existence check; handlers may change `e.name` / `e.exclude`
(default `["backups", ".pb_temp_to_delete", ".autocert_cache", "lost+found"]`)
or stop the chain to skip the restore. Handler errors during the restore run
after `204` and are logged to stderr like other restore failures. `onTerminate`
(`TerminateEvent` with `isRestart = true`) fires as part of `app.terminate` on a
successful restore; the CLI restart handler is bound to that hook.

## Autogenerated backup names

`generateBackupName(app, "pb_backup_")` produces:

```
pb_backup_<snakecase(meta.appName) truncated to 50 chars>_<UTC yyyyMMddHHmmss>.zip
```

If `meta.appName` is empty the name contains a double underscore
(`pb_backup__<timestamp>.zip`). Timestamps are UTC.

## Not implemented / divergences

- `settings.backups.cron` / `backups.cronMaxKeep` are wired to the
  `__pbAutoBackup__` job (see above); unlike PocketBase, auto-backup failure
  alerts are only written to the app log (no system alert email to
  superusers).
- Coronet writes backup zips uncompressed (stored method 0) but restores both
  stored and deflated entries; each entry is capped at 1 GiB uncompressed.
- Restore is synchronous inline within the request rather than a delayed
  goroutine; the CLI waits 500 ms then `execv`s itself. `OnBackupCreate` /
  `OnBackupRestore` (`onBackupCreate` / `onBackupRestore`) hooks are supported.
- `GET /api/backups/{key}` loads the entire archive into memory (no streaming
  or Range support).

## Examples

```bash
# list backups (superuser)
curl -s http://127.0.0.1:8441/api/backups \
  -H "Authorization: Bearer $SUPERUSER_TOKEN"

# create with autogenerated name
curl -s -X POST http://127.0.0.1:8441/api/backups \
  -H "Authorization: Bearer $SUPERUSER_TOKEN" \
  -H "Content-Type: application/json" -d '{}'

# create with explicit name
curl -s -X POST http://127.0.0.1:8441/api/backups \
  -H "Authorization: Bearer $SUPERUSER_TOKEN" \
  -H "Content-Type: application/json" -d '{"name":"wiki_backup.zip"}'

# upload an existing zip
curl -s -X POST http://127.0.0.1:8441/api/backups/upload \
  -H "Authorization: Bearer $SUPERUSER_TOKEN" \
  -F 'file=@backup.zip;filename=upload_test.zip;type=application/zip'

# download with a superuser file token
curl -s -X POST http://127.0.0.1:8441/api/files/token \
  -H "Authorization: Bearer $SUPERUSER_TOKEN" -d ''
# -> {"token":"<FILE_TOKEN>"}
curl -s -o wiki_backup.zip \
  "http://127.0.0.1:8441/api/backups/wiki_backup.zip?token=$FILE_TOKEN"

# delete
curl -s -X DELETE http://127.0.0.1:8441/api/backups/wiki_backup.zip \
  -H "Authorization: Bearer $SUPERUSER_TOKEN"

# restore
curl -s -X POST http://127.0.0.1:8441/api/backups/wiki_backup.zip/restore \
  -H "Authorization: Bearer $SUPERUSER_TOKEN" -d ''
```

```js
import PocketBase from 'pocketbase';
const pb = new PocketBase('http://127.0.0.1:8441');
pb.authStore.save(superuserToken, superuserRecord);

const list = await pb.backups.getFullList();
await pb.backups.create('wiki_backup.zip');
await pb.backups.upload({ file: new Blob([zipBytes], { type: 'application/zip' }) });
const fileToken = await pb.files.getToken();
const downloadUrl = pb.backups.getDownloadURL(fileToken, 'wiki_backup.zip');
await pb.backups.delete('wiki_backup.zip');
await pb.backups.restore('wiki_backup.zip');
```

## See also

- [Backups concepts](../concepts/backups.md)
- [API overview](overview.md)
- [Files](files.md)
- [Health](health.md)
- [Settings](settings.md)
- [Configuration and the data directory](../getting-started/configuration.md)
- [Deployment](../getting-started/deployment.md)
- [S3 storage](../concepts/s3-storage.md)
- [Coronet wiki](../Home.md)
