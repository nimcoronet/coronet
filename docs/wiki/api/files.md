# Files

Source: `src/coronet/apis/files.nim`, `src/coronet/core/tokens.nim`, `src/coronet/core/types.nim`, `src/coronet/core/filesystem.nim`, `src/coronet/tools/thumbs.nim`, `src/coronet/tools/mime.nim`, `src/coronet/tools/servecontent.nim`, `src/coronet/tools/s3.nim`, `src/coronet/apis/middlewares.nim`

The Files API issues short-lived file access tokens and serves files stored in
record file fields. Files live under the local storage directory
`<dataDir>/storage` as `<collectionId>/<recordId>/<filename>`, or in S3 when
`settings.s3.enabled` is true. Thumbnails are generated lazily and cached under
`<collectionId>/<recordId>/thumbs_<filename>/<size>_<filename>`.

Global route behaviour that applies to this page:

- Authentication uses the `Authorization` header (optional `Bearer ` prefix).
  For a GET download without route auth, a syntactically present but invalid
  `Authorization` header is rejected by the global `rejectUnknownToken`
  middleware with `401` `{"data":{},"message":"Missing or invalid authentication.","status":401}`.
- The global 32 MiB body limit, rate limiter (when enabled) and security
  headers apply. File downloads also apply PocketBase's collection-aware
  `<collection>:file` and `*:file` rate-limit labels; a collection-specific
  rule takes precedence over the `*:file` wildcard.

## POST /api/files/token

Issue a short-lived file token for the authenticated record.

### Authentication

Requires any authenticated auth-collection record (including a `_superusers`
record) via `requireAuth()`.

| Name | In | Type | Default | Description |
|---|---|---|---|---|
| `Authorization` | header | string | — | Auth record token (`Bearer <token>` or raw token). |

### Response

`200 OK`, `Content-Type: application/json`:

```json
{"token":"eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJleHAiOjE3OTc2MTcwNjEsInR5cGUiOiJmaWxlIiwiaWQiOiJ3ZmdiMzQ2c2I4aWF4YXAiLCJjb2xsZWN0aW9uSWQiOiJwYmNfMzE0MjYzNTgyMyJ9.BbANJRejsJj7o5OQbGtq0FqQcLpuSMG9rguQ4NRlfj8"}
```

The token is a JWT HS256 with claims `type:"file"`, `id`, `collectionId` and
`exp`. It is signed with `record.tokenKey + collection.authOptions.fileToken.secret`.
The duration comes from the collection's `authOptions.fileToken.duration`
(default `180` seconds for new auth collections). The request body is ignored.

### Errors

| Status | Message | When |
|---|---|---|
| 401 | `The request requires valid record authorization token.` | Missing, invalid, expired or wrong-type auth token. |
| 401 | `Missing auth context.` | Defensive guard in the handler when `e.auth` is nil (unreachable through `requireAuth()`). |
| 500 | `Failed to generate file token.` | Token signing threw (for example a missing token secret or non-auth record). |
| 429 | `Too Many Requests.` | Global rate limit rule matched (when enabled). |

### Hooks

`onFileTokenRequest` (`FileTokenRequestEvent`: `record`, `token`; tagged by `record.collection.id`/`name`) fires after `requireAuth()` and token generation, before responding. `next()` writes `200 {"token": ev.token}`; handlers may replace `ev.token`. Without `next()` no built-in response runs (own response or `204`); hook errors propagate to normal API error handling. Guests/invalid tokens fail `401` before the hook. Requests are logged by the activity logger.

### Example

```bash
# note: -d '' supplies Content-Length: 0
curl -s -X POST http://127.0.0.1:8441/api/files/token \
  -H "Authorization: Bearer $USER_TOKEN" -d ''
```

```js
import PocketBase from 'pocketbase';
const pb = new PocketBase('http://127.0.0.1:8441');
pb.authStore.save(userToken, userRecord);
const token = await pb.files.getToken();
```

## GET /api/files/{collection}/{recordId}/{filename}

Download an uploaded file, optionally a thumbnail.

### Authentication

No auth is required for files in non-protected file fields. When the matching
file field has `protected: true`, the `?token=<fileToken>` query parameter is
resolved and record access is checked against the collection's `ViewRule`:

1. The token (if any) is resolved with `findRecordByToken(token, "file")` and
   becomes `@request.auth` in a `RequestInfo` whose `context` is
   `"protectedFile"` (the `Authorization` header auth is **not** used for this
   check; a missing/invalid token leaves auth `nil`).
2. If the token belongs to a superuser and `settings.superuserIPs` is
   non-empty and the request `realIP` is not in that list, the token is
   treated as unauthenticated.
3. `canAccessRecord(record, requestInfo, collection.viewRule)` is evaluated.
   A `false` result returns `404` `The requested resource wasn't found.`
   (the failure is masked as not-found). Note that an empty `viewRule` (`""`)
   allows anyone, even without a token; a `null` view rule denies everyone
   except superusers.

For a public file field, `?token=` and `viewRule` are ignored.

### Path parameters

| Name | Type | Description |
|---|---|---|
| `collection` | string | Collection name or id. |
| `recordId` | string | Record id inside the collection. |
| `filename` | string | Exact stored filename (must appear in one of the record's file fields). |

### Query parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `token` | string | `""` | File token used only for protected file fields. |
| `thumb` | string | `""` | Requested thumbnail size, e.g. `100x100` or `50x50`. Accepted only if it is `100x100` (always allowed) or listed in the field's `thumbs`. Other values are ignored and the original file is served. |
| `download` | bool | `false` | Parsed like Go `strconv.ParseBool`: only `1`, `t`, `T`, `TRUE`, `true`, `True` are true. Forces `Content-Disposition: attachment`. |

### Resolution and thumbnails

1. Look up collection by name or id. Missing → `404` `Missing or invalid collection context.`
2. Empty `recordId` → `404` default. Record not found → `404` default.
3. Find the first file field whose stored value list contains `filename`
   exactly. Not found → `404` default.
4. Protected-field access check as described above (against the path/view
   record and collection `viewRule`).
5. Resolve the storage base path:
   - For base/auth collections: `<collection.id>/<record.id>`.
   - For **view collections** (`collection.isView()`): resolve the original
     non-view record via `findRecordByViewFile(collection, fileField.name,
     filename)`. This parses the view query's selected fields (including
     nested views up to 5 levels and aliases) and looks up the source record by
     scalar equality or `json_each` for multi-file fields. Failure → `404`
     default. The base path becomes
     `<sourceCollection.id>/<sourceRecord.id>`.
6. Original storage key: `<basePath>/<filename>`.
7. If `thumb` is accepted (`100x100` or in `fileField.thumbs`):
   - Read the original; if it cannot be read → `404` default.
   - Compute its content type; only for `image/png`, `image/jpg`,
     `image/jpeg`, `image/gif`, `image/webp` is a thumbnail generated.
   - Served name becomes `<thumb>_<filename>` and served key becomes
     `<basePath>/thumbs_<filename>/<thumb>_<filename>`.
   - If the cached thumbnail does not exist, `createThumb` generates it and
     uploads it to storage. On generation failure the server logs a warning
     (`Fallback to original - failed to create thumb <servedName>` with
     `{"error":…,"original":…,"thumb":…}`) and serves the original file with
     `200` and the original filename.
   - For non-image content types no generation is attempted; the original is
     served with `200`. Coronet has no `ThumbError` field on the download
     event.
8. Trigger `onFileDownloadRequest` (see Hooks).
9. Default handler removes the `X-Frame-Options` header from the response and:
   - loads the stored file's metadata (size and modification time) from
     `servedPath` (hook may override `servedPath`/`servedName`; empty values
     fall back to the original path/name) and reads only the first 512 bytes
     for content sniffing; metadata/read error → `404` default;
   - computes `Content-Type` from `servedName` and those first bytes (see
     below);
   - sets `Content-Disposition` to `inline` only when `download` is not true
     and the content type is in the inline list; otherwise `attachment`.
     Filename is Go-quoted (`"..."` with `\\`, `\"`, `\n`, `\r`, `\t` and
     `\xNN` escapes for control characters);
   - sets these headers only if the hook has not already set them:
     `Content-Disposition: <disposition>; filename="<servedName>"`,
     `Content-Type`, `Content-Security-Policy: default-src 'none'; media-src 'self'; style-src 'unsafe-inline'; sandbox`,
     `Cache-Control: max-age=2592000, stale-while-revalidate=86400`.
     `Last-Modified` is set to the file modification time as an HTTP GMT date
     (omitted when the modification time is zero);
   - evaluates conditional request headers as Go's `http.ServeContent` does
     (no ETag is ever emitted):
     - `If-Match` (only `*` can pass) or, when `If-Match` is absent,
       `If-Unmodified-Since` → `412 Precondition Failed` with an empty body
       (`Content-Length: 0`);
     - otherwise `If-None-Match` (`*` matches; other tags never match because
       no ETag is emitted) or `If-Modified-Since` (second precision) → `304 Not Modified`
       with an empty body, no `Content-Type` and no `Content-Length`, keeping
       the other headers (including `Last-Modified`);
     - `If-Range`: an HTTP date equal to the file modification time keeps the
       `Range` header; any other date or an entity tag ignores the range and
       serves the full `200` response;
   - parses `Range` (`bytes=` only):
     - a single closed (`a-b`), open (`a-`) or suffix (`-n`) range returns
       `206 Partial Content` with `Content-Range: bytes a-b/size` and the
       requested bytes (ranges reaching past the end are clamped);
     - multiple ranges return `206` with
       `Content-Type: multipart/byteranges; boundary=<60 hex chars>` and one
       part per range carrying `Content-Range` and `Content-Type`; overlapping
       ranges are returned as requested;
     - unsatisfiable ranges return `416 Requested Range Not Satisfiable` with
       `Content-Range: bytes */size` and body `invalid range: failed to overlap\n`;
       malformed headers/units return `416` without `Content-Range` and with
       body `invalid range\n`; both are plain text
       (`Content-Type: text/plain; charset=utf-8`, `X-Content-Type-Options: nosniff`)
       without `Cache-Control` or `Last-Modified` (other headers such as
       `Content-Disposition` remain);
     - ranges whose total length exceeds the file size, and headers with more
       than 200 ranges, are ignored and the full file is served with `200`; a
       `Range` on an empty file also gets `200`;
   - every `200` and `206` response sets `Accept-Ranges: bytes` and the exact
     `Content-Length`; `HEAD` returns the same status and headers as `GET`
     with an empty body;
   - sends responses up to `StreamThreshold` = 1 MiB (1,048,576 bytes) as the
     response body. Larger responses are streamed in 64 KiB chunks: local
     storage streams the requested offset(s)/length(s) directly from disk
     without reading the whole file into memory; S3 uses a ranged GET
     (`Range: bytes=a-b`) for `206` responses (one per multipart part), while
     full `200` S3 responses still load the object into memory before
     streaming it.

Inline-served content types are: images `image/png`, `image/jpg`,
`image/jpeg`, `image/jxl`, `image/gif`, `image/webp`, `image/x-icon`,
`image/bmp`; videos `video/webm`, `video/mp4`, `video/3gpp`,
`video/quicktime`, `video/x-ms-wmv`; audio `audio/basic`, `audio/aiff`,
`audio/mpeg`, `audio/midi`, `audio/mp3`, `audio/wave`, `audio/wav`,
`audio/x-wav`, `audio/x-mpeg`, `audio/x-m4a`, `audio/aac`; documents
`application/pdf`, `application/x-pdf`. Everything else is served as
`attachment`.

`Content-Type` detection uses the served filename extension overrides first:
`.svg` → `image/svg+xml`, `.css` → `text/css`, `.js`/`.mjs` →
`text/javascript`, `.xlsx` → `application/vnd.openxmlformats-officedocument.spreadsheetml.sheet`,
`.docx` → `application/vnd.openxmlformats-officedocument.wordprocessingml.document`,
`.pptx` → `application/vnd.openxmlformats-officedocument.presentationml.presentation`.
Otherwise it sniffs the content bytes/extension (`tools/mime`), falls back to
`application/octet-stream`, and appends `; charset=utf-8` for
`text/plain`, `text/html`, `text/xml` when the bytes are valid UTF-8. The
stored S3 content type is not used.

### Response

Success is `200 OK` with the file bytes. Captured response for a text file:

```http
HTTP/1.1 200 OK
accept-ranges: bytes
vary: Origin
content-security-policy: default-src 'none'; media-src 'self'; style-src 'unsafe-inline'; sandbox
content-disposition: attachment; filename="hello_7a4jkanvjg.txt"
cross-origin-opener-policy: same-origin
x-content-type-options: nosniff
content-type: text/plain; charset=utf-8
cache-control: max-age=2592000, stale-while-revalidate=86400
x-xss-protection: 1; mode=block
last-modified: Sat, 19 Dec 2026 08:28:16 GMT
Content-Length: 10

hello file
```

Captured thumbnail request `?thumb=100x100`:

```http
HTTP/1.1 200 OK
content-security-policy: default-src 'none'; media-src 'self'; style-src 'unsafe-inline'; sandbox
content-disposition: inline; filename="100x100_img_hmq08q7gmd.png"
content-type: image/png
cache-control: max-age=2592000, stale-while-revalidate=86400
Content-Length: 540
```

An unaccepted thumb size (`?thumb=999x999`) serves the original with
`content-disposition: inline; filename="img_hmq08q7gmd.png"` and status `200`.

Conditional and range response summary:

| Case | Status | Notable headers / body |
|---|---|---|
| `Range: bytes=0-4` | `206` | `Content-Range: bytes 0-4/26`, `Content-Length: 5`, body `abcde` |
| `Range: bytes=0-1,4-6` | `206` | `Content-Type: multipart/byteranges; boundary=...`, one part per range with `Content-Range` and `Content-Type` |
| `Range: bytes=100-200` | `416` | `Content-Range: bytes */26`, body `invalid range: failed to overlap\n` |
| `Range: bytes=abc` | `416` | body `invalid range\n`, no `Content-Range` |
| `If-Modified-Since` equal | `304` | empty body, no `Content-Type`/`Content-Length`, `Last-Modified` kept |
| `If-Match: "x"` / old `If-Unmodified-Since` | `412` | empty body, `Content-Length: 0` |

Captured error bodies:

```json
{"data":{},"message":"Missing or invalid collection context.","status":404}
```

```json
{"data":{},"message":"The requested resource wasn't found.","status":404}
```

### Errors

| Status | Message | When |
|---|---|---|
| 404 | `Missing or invalid collection context.` | Path collection does not exist. |
| 404 | `The requested resource wasn't found.` | Record missing, `recordId` empty, filename not found in any file field, protected access denied, storage file missing/unreadable, or original unreadable during thumbnail resolution. |
| 401 | `Missing or invalid authentication.` | Invalid `Authorization` header on an otherwise public download (global `rejectUnknownToken`). |
| 403 | `You are not allowed to perform this request.` | Authenticated superuser whose IP is not in `settings.superuserIPs` (global whitelist middleware). |
| 412 | (empty body) | `If-Match` did not match or `If-Unmodified-Since` is older than the file modification time. |
| 416 | `invalid range` / `invalid range: failed to overlap` (plain text, with trailing newline) | Malformed or unsatisfiable `Range` header. |
| 429 | `Too Many Requests.` | Global, `<collection>:file` or `*:file` rate limit matched. |

### Hooks

`onFileDownloadRequest` (`FileDownloadRequestEvent`, inherits the request
event) is triggered once per successful resolution, after thumbnail resolution
and before serving. Fields: `collection`, `record`, `fileField`,
`servedPath`, `servedName`. Handlers may modify `servedPath`, `servedName`,
`response.headers` (for example `Content-Disposition`) or stop the chain; they
must call `ev.next()` to run the default file-serving finalizer. If a hook
raises an error it propagates through the normal API error handler. The event
is tagged by the path collection's id and name, so both direct
`app.onFileDownloadRequest.bindFn(...)` handlers and `.tagged(...)` views work;
the handler triggers the base hook.

### Curl examples

```bash
# public file
curl -s -O "http://127.0.0.1:8441/api/files/docs/RECORD_ID/hello_7a4jkanvjg.txt"

# thumbnail
curl -s -o thumb.png \
  "http://127.0.0.1:8441/api/files/docs/RECORD_ID/img_hmq08q7gmd.png?thumb=100x100"

# protected file with a file token
curl -s \
  "http://127.0.0.1:8441/api/files/private_docs/RECORD_ID/secret_f2zmvpv003.txt?token=$FILE_TOKEN"

# force download
curl -s -O \
  "http://127.0.0.1:8441/api/files/docs/RECORD_ID/hello_7a4jkanvjg.txt?download=1"
```

```js
const url = pb.files.getURL(record, record.doc, { thumb: '100x100', download: false });
const fileToken = await pb.files.getToken();
const protectedUrl = pb.files.getURL(protectedRecord, protectedRecord.doc, {
  token: fileToken,
});
// fetch(url) / fetch(protectedUrl)
```

### Limitations and divergences from PocketBase

- The download event has no `ThumbError` field.
- S3 full `200` responses load the whole object into memory before streaming
  it in 64 KiB chunks (local files stream from disk, and S3 `206` responses
  use ranged GETs). `Range`, `If-Range`, `Last-Modified` and conditional
  requests are implemented as in Go's `http.ServeContent`; no ETag is ever
  emitted.
- Thumbnail generation uses vendored stb: PNG/JPEG/GIF/BMP sources can be
  decoded, output is JPEG for JPEG sources and PNG otherwise (GIF/BMP thumbs
  become PNG); WebP sources cannot be decoded and fall back to the original;
  sources over 64,000,000 pixels are refused and fall back to the original.
  Thumb bytes therefore differ from PocketBase's encoders.
- View-collection downloads use the view record/collection for the protected
  check; files of view collections resolve to the source record.

## See also

- [API overview](overview.md)
- [Records](records.md)
- [Authentication](auth.md)
- [Files and thumbnails](../concepts/files-and-thumbnails.md)
- [API rules](../concepts/api-rules.md)
- [File storage / S3](../concepts/s3-storage.md)
- [Hooks reference](../library/hooks.md)
- [Coronet wiki](../Home.md)
