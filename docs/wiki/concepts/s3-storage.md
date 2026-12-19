# S3 storage

Source: `src/coronet/tools/s3.nim`, `src/coronet/core/filesystem.nim`, `src/coronet/core/app.nim`, `src/coronet/apis/settings.nim`, `src/coronet/apis/files.nim`, `src/coronet/apis/backups.nim`, `docs/S3-SPEC.md`, `docs/DECISIONS.md`

Coronet can store uploaded record files and backups in any S3-compatible object store (AWS S3, MinIO, R2, Backblaze B2, Wasabi, ...). The S3 client is a synchronous port of PocketBase's minimal `s3blob/s3` implementation using `std/httpclient` (TLS enabled by the project's `-d:ssl` build configuration), `nimcrypto` for SHA-256/HMAC, and stdlib XML parsing. It implements AWS Signature Version 4, virtual-hosted or path-style URLs, single and multipart uploads, object get/head/delete/copy, and ListObjectsV2.

## Configuration

S3 is configured through two settings objects with the same shape: `settings.s3` (record files) and `settings.backups.s3` (backups). See [Settings](settings.md) for the full settings object.

| Key | Type | Default | Description |
|---|---|---|---|
| `enabled` | bool | `false` | When true, `newFilesystem(app)` / `newBackupsFilesystem(app)` return an `S3FileSystem`; otherwise a local filesystem under `<dataDir>/storage` / `<dataDir>/backups`. |
| `bucket` | string | `""` | Bucket name. Required when enabled (and required by `newS3FileSystem`, along with region and endpoint). |
| `region` | string | `""` | Region used in SigV4 credential scope (`yyyyMMdd/<region>/s3/aws4_request`) and request signing. Required when enabled. |
| `endpoint` | string | `""` | Endpoint host or URL. If it starts with `http://`, the client uses HTTP; otherwise HTTPS is assumed. The client strips a scheme and trailing `/` before building virtual-host or path-style URLs. If non-empty must be a valid URL; required when enabled. |
| `accessKey` | string | `""` | AWS access key id used in the Authorization credential. Required when enabled. |
| `secret` | string | `""` | AWS secret access key used to derive the signing key. Required when enabled. Omitted from settings API responses and from stored JSON when empty. |
| `forcePathStyle` | bool | `false` | When true URLs are `<endpoint>/<bucket>/<key>`; when false `<bucket>.<endpoint>/<key>`. |

`newS3FileSystem(bucket, region, endpoint, accessKey, secretKey, usePathStyle)` and the JSON overload `newS3FileSystem(cfg)` reject a nil client, empty bucket, empty endpoint, or empty region with `ValueError` (`"s3blob.New: missing ..."`). Access key and secret may be empty at construction (for example anonymous endpoints) but settings validation requires them when `enabled` is true.

### Filesystem switching

- `newFilesystem(app)` uses `settings.s3`; `newBackupsFilesystem(app)` uses `settings.backups.s3`.
- `newApp` binds an `onSettingsReload` hook (priority 1,000,000) that rebuilds `app.filesystem` after every settings load and save. Saving settings through `PATCH /api/settings` or library `saveSettings` switches storage without restarting the server.
- Existing files are not moved when switching between local and S3 (same as PocketBase); old files remain in the previous backend and become unreachable through the API.
- On `serve`, `app.filesystem` is also created during bootstrap.

## S3 client (`tools/s3.nim`)

### Types and operations

`S3Client` holds `bucket`, `region`, `endpoint`, `accessKey`, `secretKey`, `usePathStyle`, `timeoutMs` (0 -> `S3DefaultTimeoutMs = 30_000` ms), and an injectable `transport: S3Transport` (nil uses real HTTP). Requests are represented by `S3Request` (HTTP method, URL, ordered headers, body) and responses by `S3Response` (status, lower-cased headers, body).

Exported operations:

| Operation | HTTP request / behavior |
|---|---|
| `url(c, path)` | Builds the full URL for a key (optionally with query/fragment). Escapes the path with AWS UriEncode rules after parsing/unescaping to avoid double escaping; strips leading slashes; chooses path style vs virtual-host style; selects `https` unless endpoint starts with `http://`. |
| `sign(c, req, now)` | Signs the request in place with AWS4-HMAC-SHA256. Adds `accept-encoding: identity` if absent; adds `x-amz-content-sha256: UNSIGNED-PAYLOAD` if absent; adds/sets `x-amz-date` (from an existing valid header, otherwise `now` UTC as `yyyyMMdd'T'HHmmss'Z'`); sets `host` from parsed URL; signs only `host`, `content-type`, and `x-amz-*` headers (lowercased, sorted, whitespace normalized); computes the canonical request, string-to-sign, signing key (`HMAC("AWS4"+secret, date)` -> region -> `s3` -> `aws4_request`) and sets `authorization`. `region` and `s3` are fixed in the scope. |
| `signAndSend(c, req)` | Signs and sends via injected `transport` or real HTTP (`newHttpClient(timeout, maxRedirects=10)`). Any response status >= 300 is parsed into `S3Error` (or `S3NotFound` for 404 / `NoSuchKey`); transport-level exceptions propagate as-is. |
| `getObject(c, key)` | `GET <key>`; returns `(head, body)` with headers parsed into `HeadObjectResponse`. |
| `headObject(c, key)` | `HEAD <key>`; returns `HeadObjectResponse` (content type, disposition, encoding, language, range, cache-control, etag, content-length, last-modified parsed RFC1123, `x-amz-meta-*` metadata). |
| `deleteObject(c, key)` | `DELETE <key>`. |
| `copyObject(c, srcKey, dstKey)` / `copyObjectResult` | `PUT` on destination with URL-path-escaped `x-amz-copy-source: <bucket>/<srcKey>`; parses `CopyObjectResult` for ETag and LastModified (`copyObject` discards the result). |
| `listObjects(c, params)` | `GET ?list-type=2...` (`ListObjectsV2`). `ListParams` supports `prefix`, `delimiter`, `continuationToken`, `startAfter`, `encodingType`, `maxKeys`, `fetchOwner`; encodes sorted query keys with Go query escaping; parses `ListBucketResult` (`Contents`, `CommonPrefixes`, `IsTruncated`, `NextContinuationToken`, `KeyCount`, `MaxKeys`). |
| `uploadObject(c, key, payload, contentType, metadata, minPartSize, maxConcurrency)` | Uploader: if `payload.len < minPartSize` (default `6 MiB` = `6 shl 20`) performs a single `PUT` with `content-length`, metadata headers (`x-amz-meta-*`), and optional `content-type`. Otherwise initiates multipart (`POST <key>?uploads`), uploads parts of `minPartSize` (`PUT` with `partNumber` and `uploadId`, collecting ETags), completes (`POST ...?uploadId=...` with XML list of parts sorted by part number and Go XML header) and aborts on any failure. Parts are uploaded sequentially; `maxConcurrency` is accepted for API parity and ignored. Completion bodies are also checked for embedded S3 errors despite HTTP 200. |
| `putObject(c, key, content, contentType, metadata)` | Convenience wrapper around `uploadObject` with default part size/concurrency. |

`ListObjectsV2` continuation tokens are followed by the filesystem listing until not truncated (or a repeated token is seen). Upload keys with metadata are exposed through `S3FileSystem.putObjectWithMetadata`.

### Error handling

- Responses with status >= 300 are parsed from the S3 XML `<Error><Code>...` body into `S3Error` with `status`, `code`, `s3Message`, `requestId`, `resource`, and `raw` (unparsed body). If the body is not XML, a generic error message includes the HTTP status and body.
- 404 responses raise `S3NotFound` (a subclass of `S3Error`).
- `S3FileSystem` translates `S3NotFound` into `IOError("file not found: <key>")` on read/size/attributes, returns `false` from `exists`, and treats delete of a missing object as a no-op.
- Malformed XML responses from list/copy/multipart-init raise `ValueError` with messages like `"failed to parse ListBucketResult response"`.

### Escaping rules

`S3FileSystem` mirrors PocketBase's `s3blob` and `blob.HexEscape`:

| Helper | Rule |
|---|---|
| `escapeKey(key)` | Escapes runes with codepoint < 32 and the `/` in any `../` sequence to `__0x<lowercase hex>__`. Returns the key unchanged when nothing needs escaping. `unescapeKey` reverses it. |
| `escapeMetadataKey(key)` | Applies Go `url.PathEscape` (using PocketBase's path-segment escaping), then escapes `@`, `:`, and `=` to `__0x<hex>__`. |
| `escapeMetadataValue(value)` | Go `url.PathEscape`. |
| `unescapeMetadataKey/Value` | Reverse the above using Go unescaping (path segment mode). |
| `normalizeS3Key` | Rejects empty key; strips leading `/`; strips NUL? NUL is preserved and escaped by `escapeKey`. |
| `normalizeS3Prefix` | Empty allowed for `list`, rejected for `deletePrefix`; strips leading `/`. |

`S3FileSystem` methods:

| Method | Behavior |
|---|---|
| `upload(content, key)` | Uploads via `putObjectWithMetadata`; content type is auto-detected from bytes (with `; charset=utf-8` for valid UTF-8 text/html/xml) if not supplied; metadata keys/values escaped. |
| `read(key)` | `getObject(escapeKey(normalized))` body; `S3NotFound` -> `IOError`. |
| `exists(key)` | `headObject`; true unless `S3NotFound`. |
| `delete(key)` | `deleteObject`; swallowed `S3NotFound`. |
| `deletePrefix(prefix)` | Lists all keys with escaped prefix and deletes each; ignores `S3NotFound` per object. |
| `list(prefix)` | Lists all pages, unescapes returned keys, sorts ascending. |
| `size(key)` | `headObject.contentLength`; `S3NotFound` -> `IOError`. |
| `localPath(key)` | Returns `""` (S3 is never a local path). |
| `attributes(key)` | Returns `size`, `modTime` (LastModified), `contentType` from `headObject`; used by the backups list. |

Local filesystem keys (`LocalFileSystem`) reject absolute keys, NUL bytes, and `..` segments; this differs from S3 where keys are arbitrary UTF-8 after leading-slash stripping and escaping. Record storage keys are always `<collectionId>/<recordId>/<filename>`; thumbnail caches live under `<collectionId>/<recordId>/thumbs_<filename>/...`.

## Integration with the app

### Record files

- `app.filesystem` is either `LocalFileSystem(dataDir/storage)` or `S3FileSystem` from `settings.s3`. All uploads, reads, existence checks, thumbnail caches, prefix deletions, and file-plus-thumbnail cleanup go through the `FileSystem` interface.
- File downloads and thumbnail generation read from `app.filesystem`; generated thumbnails are uploaded back to the same filesystem (`thumbs_...` keys).
- `deleteFileWithThumbs(fs, path)` deletes the object then `deletePrefix("<dir>/thumbs_<filename>/")`; on S3, both use S3 delete/list operations.
- Switching `settings.s3.enabled` rebuilds `app.filesystem`; local files are not copied to S3 or vice versa.

### Backups

- `newBackupsFilesystem(app)` returns an `S3FileSystem` when `settings.backups.s3.enabled` is true, otherwise a local filesystem rooted at `<dataDir>/backups`.
- Backup create builds the zip in a local temp directory under `<dataDir>/.pb_temp_to_delete` and uploads it to the backups filesystem under the backup name.
- Backup list uses `list("")` and `attributes(key)` to return `{modified, key, size}` (`modified` as a PocketBase datetime).
- Backup download reads the object and serves it as `application/zip` with `Content-Disposition: attachment; filename="<basename>"` and `Cache-Control: max-age=2592000, stale-while-revalidate=86400`.
- Backup upload stores the uploaded multipart file object under its filename; duplicate detection uses `exists`.
- Backup delete uses `localPath` to distinguish local vs S3: on local it rejects a missing key with `400` `"Invalid or already deleted backup file. Raw error: ..."`; on S3 `localPath` is empty so deletion is idempotent (`S3NotFound` is swallowed and a missing key returns `204`).
- Backup restore downloads the object from the backups filesystem to a local temp zip, extracts, validates `data.db`, and swaps the data directory (see [Backups](backups.md)).

### Settings connection test

`POST /api/settings/test/s3` takes `{"filesystem": "storage" | "backups"}`, reads the corresponding **saved** `settings.s3` or `settings.backups.s3` config, and requires `enabled: true`. The default test implementation creates an S3 filesystem, uploads `"test"` to `pb_settings_test_<5 random>/test.txt`, and deletes the prefix (`deletePrefix`) to exercise upload, list, and delete. Success returns `204`; errors are wrapped in `400` with message `"Failed to test the S3 filesystem. Raw error: \n<message>"`. The implementation is replaceable via the exported `testS3Impl` variable in `apis/settings.nim`.

### Backup naming and S3

Backup names for S3 use the same validation as local backups on create (`^[a-z0-9_-]+\.zip$`, max 150 characters, unique by `exists`). Upload does not validate the filename pattern, only that the content is detected as `application/zip`.

## Verification status and limitations

- The S3 implementation follows the PocketBase reference client and is tested against an in-process fake S3 server (`tests/fakes3.nim`) that verifies SigV4 signatures, supports GET/HEAD/PUT/multipart/DELETE/Copy/ListObjectsV2, and rejects bad signatures. `tests/test_s3.nim` includes golden Authorization signatures ported from the Go tests.
- **Not verified against a real AWS/MinIO bucket** (`docs/DECISIONS.md`); check once against a real bucket before production use.
- Multipart uploads are sequential (no concurrent part uploads); minimum part size is fixed at 6 MiB by default; zip64 is not supported for backups.
- `copyObject` exists in the client library but is not exposed by the HTTP API.
- No S3 server-side encryption options, presigned URLs, or lifecycle management are implemented.
- No migration of existing local files when enabling S3, and no `settings.s3` config change validation beyond the settings field checks (invalid configuration errors surface when constructing the filesystem or performing S3 requests).

## Examples

```bash
# enable S3 for record files and backups
curl -s -X PATCH http://127.0.0.1:8090/api/settings \
  -H "Authorization: Bearer $SUPERUSER_TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{
    "s3": {
      "enabled": true, "bucket": "my-bucket", "region": "us-east-1",
      "endpoint": "https://s3.example.com", "accessKey": "KEY",
      "secret": "SECRET", "forcePathStyle": false
    }
  }'

# test the saved storage config (upload + list + delete a test object)
curl -s -X POST http://127.0.0.1:8090/api/settings/test/s3 \
  -H "Authorization: Bearer $SUPERUSER_TOKEN" \
  -H 'Content-Type: application/json' -d '{"filesystem":"storage"}'
```

```js
await pb.settings.update({
  s3: {
    enabled: true,
    bucket: 'my-bucket',
    region: 'us-east-1',
    endpoint: 'https://s3.example.com',
    accessKey: 'KEY',
    secret: 'SECRET',
    forcePathStyle: false,
  },
});
```

Nim usage of the S3 filesystem directly:

```nim
import coronet/core/filesystem
import coronet/tools/s3

# Construct a client (endpoint may be "http://host:port" for path-style/MinIO)
let fs = newS3FileSystem("my-bucket", "us-east-1",
                         "https://s3.example.com", "KEY", "SECRET", false)
fs.upload("hello", "path/to/file.txt")
let content = fs.read("path/to/file.txt")
let meta = fs.attributes("path/to/file.txt")
fs.deleteFileWithThumbs("path/to/file.txt")
```

## See also

- [Files and thumbnails](files-and-thumbnails.md)
- [Backups](backups.md)
- [Settings](settings.md)
- [Filesystem library reference](../library/filesystem.md)
- [HTTP API: Files](../api/files.md)
- [HTTP API: Backups](../api/backups.md)
- [HTTP API: Settings](../api/settings.md)
- [Compatibility with PocketBase](../internals/compatibility.md)
