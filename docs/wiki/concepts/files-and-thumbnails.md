# Files and thumbnails

Source: `src/coronet/apis/files.nim`, `src/coronet/core/filesystem.nim`, `src/coronet/core/fields.nim`, `src/coronet/core/records.nim`, `src/coronet/apis/records_crud.nim`, `src/coronet/tools/thumbs.nim`, `src/coronet/tools/mime.nim`, `docs/DECISIONS.md`

Coronet stores uploaded record files (`file` fields) in a local directory or an S3-compatible bucket and serves them through `/api/files/...`. Thumbnails are generated on demand with stb image libraries. This page covers file fields, storage keys, upload/download behavior, image thumbnails, and the divergences from PocketBase.

## File field options

A `file` field (`FileField`) has these options:

| Option | Type | Default | Description |
|---|---|---|---|
| `maxSize` | number | `0` | Maximum bytes per uploaded file; `0` means the default `5 MiB` (`5 shl 20` = 5,242,880 bytes). |
| `maxSelect` | number | `0` | `> 1` makes the field multi-file (JSON array of filenames); `<= 1` stores a single filename string (empty string when no file). |
| `mimeTypes` | string[] | `[]` | Allowed MIME types; empty allows any type. Entries may be exact types (`image/png`), wildcards (`image/*`), a trailing `/` (`image/`), or a bare parent type (`image`). Matching checks both the magic-byte/content-sniffed type and the client-declared multipart `Content-Type`. |
| `thumbs` | string[] | `[]` | Extra allowed thumbnail size strings (in addition to the always-allowed default `100x100`). Each non-empty value must match `^(\d+)x(\d+)(t\|b\|f)?$` and must not be `0x0`, `0x0t`, `0x0b`, or `0x0f` (`validation_match_invalid` / `validation_not_in_invalid`). |
| `protected` | bool | `false` | When true, downloads require a file token and a passing collection `viewRule`. |
| `required` | bool | `false` | Validation fails with `validation_required` when no files are present. |

The system `password`, `tokenKey`, `email`, `emailVisibility`, and `verified` fields of auth collections are covered in [Authentication](authentication.md). Other field types are covered in [Fields](fields.md).

### File upload validation

When a record with pending uploads is saved (`FileField.validateValue`):

1. Existing stored filenames that are neither already on the record nor in the pending uploads fail with `validation_invalid_file` (`"Invalid new files: [...]."`, params `invalidFiles`).
2. Total file count (stored + pending) over `maxSelect` (effective `1` when `maxSelect <= 1`) fails with `validation_too_many_files` (`"The maximum allowed files is N."`, params `maxSelect`).
3. Empty when `required` fails with `validation_required`.
4. Each pending upload's generated filename must be 1..150 chars and match a loose filename pattern (`^[^\./\\][^/\\]+$`; no leading dot, slash or backslash) — `validation_length_out_of_range` or `validation_match_invalid`.
5. File bytes over `maxSize` (or the default 5 MiB) fail with `validation_file_size_limit`: `"Failed to upload <originalName> - the maximum allowed file size is <maxSize> bytes."`, params `file`, `maxSize`.
6. When `mimeTypes` is non-empty, an unsupported file fails with `validation_invalid_mime_type`: `"\"<name>\" mime type must be one of: <list>."` or, when neither detected nor declared type exists, `"Failed to upload \"<name>\" due to unsupported file type."`.

The collection record `POST`/`PATCH` routes replace the global 32 MiB body limit with a collection-specific limit: `32 MiB + sum(file field effective maxSize * effective maxSelect) + sum(json/editor field effective maxSize)`. Larger request bodies answer `413 "Request entity too large."`.

### Stored filenames

`addNewFiles` generates the stored filename from the uploaded filename and content (`normalizeStoredFileName` in `core/records.nim`):

1. Keep at most the last 300 characters of the original name.
2. Extract the extension using the last two dot segments when present (for example `archive.tar.gz` yields `.tar.gz`); strip characters outside `[a-zA-Z0-9_.*\-+=#]` and dots; if the result is empty, detect an extension from the content (`.png`, `.jpg`, `.gif`, `.webp`, `.svg`, `.ico`, `.bmp`, `.avif`, `.heic`, `.pdf`, `.zip`, `.mp4`, `.webm`, `.ogv`, `.mp3`, `.wav`, `.ogg`, `.txt`, `.json`, `.html`, `.css`, `.js`, `.xml`); cap the extension at 20 characters.
3. Remove the original extension from the base, strip leading/trailing dots, convert the base with `snakecase` (removes non-word characters and converts to lowercase snake_case).
4. If the cleaned base is shorter than 3 characters, append 10 random lowercase alphanumeric characters; if longer than 100, truncate to 100.
5. Append `_` + 10 random lowercase alphanumeric characters + extension.

Examples: `My Photo.JPG` becomes `my_photo_<10 chars>.jpg`; a file with an unrecognized/empty extension gets one detected from its bytes when possible.

### Upload modifiers and deletion

During record create/update with `multipart/form-data`:

- The field name (`avatar`) replaces the existing file list with uploaded files (and can combine with text filenames in the same form).
- `+avatar` prepends uploaded files to the existing list.
- `avatar+` appends uploaded files to the existing list.
- `avatar-` removes listed filenames (multi-file modifier; handled by record field modifiers).
- For single-file fields (`maxSelect <= 1`), only the last entry is kept.

Pending uploads are written to the storage filesystem inside the save transaction before the SQL write; if the save fails, newly uploaded objects are deleted. Replaced/removed old files and their thumbnail directories are deleted only after the outermost transaction commits. Each stored key is `<collectionId>/<recordId>/<filename>` and its thumbnails live under `<collectionId>/<recordId>/thumbs_<filename>/<size>_<filename>`; deleting a file removes both (`deleteFileWithThumbs`).

## Storage backends and keys

`App.filesystem` is rebuilt from settings (`newFilesystem` in `core/app.nim`) whenever settings are loaded or saved through `onSettingsReload`:

- If `settings.s3.enabled` is true, an `S3FileSystem` is created from the `settings.s3` config (`bucket`, `region`, `endpoint`, `accessKey`, `secret`, `forcePathStyle`).
- Otherwise files are stored locally under `<dataDir>/storage` (`LocalFileSystem`).

See [S3 storage](s3-storage.md) for S3-specific behavior and escaping. Switching storage does not move existing files.

Local filesystem keys (`core/filesystem.nim`):

- Keys are relative `/`-separated paths; empty keys, keys starting with `/` or `\`, keys containing NUL, and keys containing `..` segments are rejected with `ValueError`.
- `.` and empty path segments are removed by normalization.
- `upload` creates parent directories and overwrites existing files.
- `read`/`size`/`attributes` raise `IOError("file not found: <key>")` when missing; `delete` is a no-op when missing.
- `list(prefix)` returns sorted relative keys whose path starts with `prefix`; `prefix` is validated (empty allowed, `..` rejected).
- `deletePrefix(prefix)` validates a non-empty prefix; if the prefix names an existing directory it removes that directory recursively, otherwise it removes every file whose relative key starts with the prefix.
- `localPath(key)` returns `<root>/<normalized key>`; `attributes` returns size, modification time, and extension-based MIME type.

S3 keys are normalized by stripping leading `/` and using S3 escaping rules (see [S3 storage](s3-storage.md)). `localPath` for S3 returns `""`.

## HTTP file API

Routes in `apis/files.nim`:

| Method | Path | Middleware | Description |
|---|---|---|---|
| POST | `/api/files/token` | `requireAuth()` | Issues a short-lived `fileToken` JWT for the authenticated record. |
| GET | `/api/files/{collection}/{recordId}/{filename}` | none | Downloads an uploaded record file (optionally a thumbnail). |

### File token

`POST /api/files/token` requires any authenticated auth record (`requireAuth`), otherwise `401 "The request requires valid record authorization token."`. It returns `200 {"token": "<fileToken JWT>"}`: HS256 JWT with type `"file"`, signed with `record.tokenKey + collection.fileToken.secret`, duration from `authOptions.fileToken.duration` (default 180 s), validated by `findRecordByToken(..., TokenTypeFile)`. Signing failure → `500 "Failed to generate file token."`. Before responding it fires `onFileTokenRequest` (`FileTokenRequestEvent(record, token)`, tagged by record collection id/name); the finalizer writes `{"token": ev.token}` and a handler may replace `ev.token` before `e.next()`. A file token is not an auth token and cannot call `/api/files/token` (which requires auth via `loadAuthToken`).

### Download

`GET /api/files/{collection}/{recordId}/{filename}`

1. Resolve the collection by id or name. Missing collection -> `404 "Missing or invalid collection context."`.
2. Find the record by id (`404` default if missing) and find a file field on the record whose stored value contains `filename`. If no field contains that filename -> `404`.
3. If the field is `protected`:
   - Build a `RequestInfo` with context `"protectedFile"` and auth = the record resolved from the `?token=` query parameter as a **file** token (not the Authorization header).
   - If the token record is a superuser and `settings.superuserIPs` is non-empty and the request `realIp` is not in the list, the token is treated as invalid.
   - Check `canAccessRecord(record, requestInfo, collection.viewRule)`. If it fails (including missing token, wrong token, unauthorized collection rule, or `viewRule` null) answer `404`. Protected downloads never reveal whether the file exists vs is forbidden.
   - For superusers the view rule succeeds unless excluded by the superuser IP whitelist.
4. Non-protected fields skip token and view-rule checks entirely.
5. If the path collection is a **view collection**, resolve the original non-view record storing the file (`findRecordByViewFile` in `apis/files.nim`, port of PocketBase `FindRecordByViewFile`):
   - Parse the view's `viewQuery` (select columns, FROM/JOIN aliases and source collections, respecting quoted aliases) to find the selected column whose alias is `fileField.name`; follow nested view collections up to 5 levels (error beyond the recursion limit or when no query file field matches).
   - Look up the first record in the resolved source collection where that file field equals `filename` (scalar equality, or `json_each` for multi-file fields).
   - Missing/ambiguous resolution answers `404` default. The original record's base path `<sourceCollectionId>/<sourceRecordId>` is used for the storage key and thumbnail cache; the `FileDownloadRequestEvent` still reports the path collection, view record and view file field.

The handler creates a `FileDownloadRequestEvent` with `collection`, `record`, `fileField`, `servedPath = "<collectionId>/<recordId>/<filename>"` (using the original record's base path for view collections), `servedName = filename`. The thumbnail step runs before `onFileDownloadRequest` is triggered, so hooks see the final `servedPath`/`servedName`; a hook may change them or write its own response (`ev.response.written`).

#### Response headers and body

- The stored blob's metadata (size, modification time) is loaded via `FileSystem.attributes`; only the first 512 bytes are read for content sniffing. The content type is derived from the served name and those bytes (`contentTypeFor`):
  - Extension overrides are applied first: `.svg` -> `image/svg+xml`, `.css` -> `text/css`, `.js`/`.mjs` -> `text/javascript`, `.xlsx`/`.docx`/`.pptx` -> the Office Open XML types.
  - Otherwise MIME detection uses magic bytes, then extension lookup, then text/plain/octet-stream. If the detected type is `text/plain`, `text/html`, or `text/xml` and the bytes are valid UTF-8, `; charset=utf-8` is appended.
  - Fallback is `application/octet-stream`.
- `Content-Disposition`: `attachment` when `?download` is one of Go's `strconv.ParseBool` true values (`"1"`, `"t"`, `"T"`, `"TRUE"`, `"true"`, `"True"`); otherwise `inline` initially. If inline and the content type is not in the inline allow-list below, it becomes `attachment`. The filename is quoted with Go-style escaping.
- Inline-servable content types: `image/png`, `image/jpg`, `image/jpeg`, `image/jxl`, `image/gif`, `image/webp`, `image/x-icon`, `image/bmp`, `video/webm`, `video/mp4`, `video/3gpp`, `video/quicktime`, `video/x-ms-wmv`, `audio/basic`, `audio/aiff`, `audio/mpeg`, `audio/midi`, `audio/mp3`, `audio/wave`, `audio/wav`, `audio/x-wav`, `audio/x-mpeg`, `audio/x-m4a`, `audio/aac`, `application/pdf`, `application/x-pdf`. Everything else is served as attachment unless the hook overrides headers.
- Headers set if missing: `Content-Type`, `Content-Security-Policy: default-src 'none'; media-src 'self'; style-src 'unsafe-inline'; sandbox`, `Cache-Control: max-age=2592000, stale-while-revalidate=86400`, `Content-Disposition`. `Last-Modified` is set from the file modification time (HTTP GMT date, omitted when zero). The handler removes the global `X-Frame-Options: SAMEORIGIN` header on the response so uploaded files can be embedded.
- Every 200/206 response adds `Accept-Ranges: bytes` and the correct `Content-Length`. Conditional requests follow Go's `http.ServeContent` (no ETag is emitted): `If-Match` (only `*` passes) / `If-Unmodified-Since` -> `412`; `If-None-Match` (`*` matches) / `If-Modified-Since` (second precision) -> `304` with `Content-Type` and `Content-Length` removed; `If-Range` keeps the range only for a date equal to the modification time.
- `Range` (`bytes=` only) serves `206` with `Content-Range` for a single range, `206 multipart/byteranges` (each part with `Content-Range` and `Content-Type`) for multiple ranges, and `416` for unsatisfiable/malformed ranges (`Content-Range: bytes */size` only for out-of-bounds; plain-text `invalid range` / `invalid range: failed to overlap`). Range totals larger than the file size (or more than 200 ranges) are ignored and the full `200` file is sent.
- Responses of 1 MiB or less (`StreamThreshold = 1024 * 1024`) are written into the response body. Larger responses are streamed in 64 KiB chunks: local storage streams the requested file offset/length directly from disk, S3 `206` responses use a ranged GET per range, and full `200` S3 responses load the object then stream it from memory. Thumbnails use the same download path and support Range/conditional requests too.
- Missing stored objects or read failures answer `404` (or the hook's response if it wrote one). The S3/local differences are handled by the filesystem methods.

Examples:

```bash
# get a file token for the logged-in user
curl -s -X POST http://127.0.0.1:8090/api/files/token \
  -H "Authorization: Bearer $TOKEN"
# public file
curl -s -o download.jpg \
  "http://127.0.0.1:8090/api/files/posts/<recordId>/<storedFilename>"
# protected file (requires ?token=<fileToken>) and optional thumbnail
curl -s -o thumb.png \
  "http://127.0.0.1:8090/api/files/posts/<recordId>/<storedFilename>?token=$FILE_TOKEN&thumb=100x100"
```

```js
const record = await pb.collection('posts').getOne(id);
const fileUrl = pb.files.getURL(record, record.photo, { thumb: '100x100' });
// pb.files.getToken() returns the file token for protected files
```

## Thumbnails

### Request flow

`GET /api/files/.../{filename}?thumb=<size>`

1. The thumbnail size is handled only when it equals the always-allowed default `100x100` or is one of the file field's configured `thumbs`. Any other value (including invalid formats or size `0x0`) is ignored and the original file is served unchanged.
2. The original blob is read; failures are `404`.
3. The original content type is computed with `contentTypeFor(filename, bytes)`. Thumbnails are attempted only when that type is in `ImageContentTypes`: `image/png`, `image/jpg`, `image/jpeg`, `image/gif`, `image/webp`. Non-image files (and BMP files, whose type is `image/bmp`) are served as-is without creating a thumbnail.
4. For image types, the served name/path become:
   - name: `<thumbSize>_<filename>`
   - path: `<collectionId>/<recordId>/thumbs_<filename>/<thumbSize>_<filename>`
5. If the thumbnail object already exists in the configured filesystem (`exists`), it is served from cache. Otherwise `createThumb(originalBytes, thumbSize, originalContentType)` is called and the result is uploaded to the served path.
6. Any error while generating/uploading a thumbnail logs a warning (`"Fallback to original - failed to create thumb <name>"` with error/original/thumb data) and falls back to serving the original name/path unchanged.
7. `onFileDownloadRequest` is triggered after this step with the final `servedPath`/`servedName`. The response content type is recomputed from the served name and bytes, so a PNG-encoded thumbnail of a GIF input is served as `image/png`.

Thumbnail caches are deleted when the original file is deleted or replaced (the entire `thumbs_<filename>/` prefix is removed).

### Size format and geometry

Thumbnail size syntax is `WxH`, `WxHt`, `WxHb`, or `WxHf` (regex `^(\d+)x(\d+)(t|b|f)?$`). Width/height are non-negative integers; `0x0` and zero-by-zero variants are rejected by the size parser and field validation. Anchors apply to the `t`/`b`/`f` fill/fit modes; `W` or `H` equal to 0 preserves aspect ratio and ignores the anchor suffix (`0x10t` behaves like `0x10`).

| Size | Behavior |
|---|---|
| `WxH` | Fill (cover) to exactly `W x H`, center anchor; crops to aspect ratio and resizes. Upscales if the source is smaller. |
| `WxHt` | Same fill/crop to `W x H` anchored to the top. |
| `WxHb` | Same fill/crop to `W x H` anchored to the bottom. |
| `WxHf` | Fit inside `W x H` preserving aspect ratio; never upscales (returns the original dimensions if it already fits). |
| `0xH`, `Wx0` | Resize preserving aspect ratio, with height or width fixed. Computed dimension is `max(1, round(ratio))` (round-half-up via `floor(x + 0.5)`). |

Implementation details (`tools/thumbs.nim`):

- Fill with both source dimensions >= 100: crop to the target aspect ratio first (using the anchor), then resize to `W x H`.
- Fill with a source dimension < 100: resize to cover first, then crop to `W x H` with the anchor.
- Fit: if `src.w <= maxW and src.h <= maxH`, return a copy unchanged; otherwise shrink to the limiting dimension preserving aspect ratio (integer truncation).
- Resize uses stb `stbir_resize_uint8_linear` in RGBA (`STBIR_RGBA`).
- Encoding:
  - For `contentType == "image/jpeg"`, alpha is dropped and JPEG is written at quality **95** (`JpegQuality = 95`).
  - For all other content types (including PNG, GIF, WebP, and `image/jpg`), a 4-channel RGBA PNG is written and the result content type is `image/png`.

Examples with a 40x20 source: `0x10` -> 20x10, `20x0` -> 20x10, `20x20` fill -> 20x20, `20x20f` fit -> 20x10, `100x100` fill upscales -> 100x100, `100x100f` fit no upscale -> 40x20.

### stb divergences from PocketBase

Coronet uses vendored stb libraries (`src/coronet/vendor/stb` via `stb_impl.c`) instead of Go's image encoders. Documented divergences (`docs/DECISIONS.md`):

- **Decoding** supports PNG, JPEG, GIF, and BMP. WebP sources cannot be decoded by stb, so `?thumb=` on a WebP (which is in `ImageContentTypes`) fails `createThumb`, logs a warning, and falls back to serving the original file.
- **Encoding** supports PNG and JPEG only. GIF inputs are decoded (first frame) but encoded as PNG (stb cannot write GIF). BMP inputs are encoded as PNG when `createThumb` is called directly, but through the files API BMP content type `image/bmp` is not in `ImageContentTypes`, so the API serves the original BMP without attempting a thumbnail. (The `tools/thumbs` test covers BMP -> PNG.)
- **Decompression-bomb guard**: images with more than `64,000,000` pixels (`MaxThumbSourcePixels`) are refused with `ValueError("image is too large for a thumbnail: WxH")`; PocketBase has no such pixel limit. Through the API this triggers the fallback to the original file.
- Output bytes differ from Go's encoders (compression/header details); decoded dimensions and image content match. JPEG output quality is fixed at 95; PNG output is RGBA.
- Invalid thumb sizes passed directly to `createThumb` raise `ValueError` with messages: `"thumb size must be in WxH, WxHt, WxHb or WxHf format"`, `"invalid thumb size"`, or `"thumb width and height cannot be zero at the same time"`. Decode failures raise `ValueError("image decoding failed: ...")`.

## See also

- [Fields](fields.md)
- [Records](records.md)
- [Authentication](authentication.md) — file tokens and superuser IP restrictions
- [Settings](settings.md) — `settings.s3`
- [S3 storage](s3-storage.md)
- [HTTP API: Files](../api/files.md)
- [Filesystem library reference](../library/filesystem.md)
- [Tools (security, cron, datetime, ...)](../library/tools.md)
