# S3 storage spec

Goal: the same S3 support as PocketBase. Record files and backups can live in any
S3-compatible object store (AWS S3, MinIO, Cloudflare R2, Backblaze B2, Wasabi, ...),
configured from the existing `s3` and `backups.s3` settings, which the admin UI already edits.
It must not pull in dependencies beyond the stdlib, `nimcrypto` and `regex`.

Reference: PocketBase's own minimal S3 client in
`tmp/pocketbase/tools/filesystem/internal/s3blob/s3/` (about 2.7k lines incl. tests),
its blob adapter `internal/s3blob/s3blob.go`, `tools/filesystem/filesystem.go`,
`core/base.go` (`NewFilesystem`, `NewBackupsFilesystem`), `apis/backup*.go`,
`apis/settings.go` (`settingsTestS3`) and `forms/test_s3_filesystem.go`.

Settings shape (already in `core/settings.nim`, unchanged):
`{"enabled", "bucket", "region", "endpoint", "accessKey", "secret", "forcePathStyle"}`,
at `settings.s3` (record files) and `settings.backups.s3` (backups).

## Phase A: S3 client, `src/nimbase/tools/s3.nim` (GLM)

A port of PocketBase's `s3` package. It is synchronous: `std/httpclient` `HttpClient` with
`-d:ssl`, a timeout, and no async (storage calls run inside synchronous handlers, the same as SQLite).

```nim
type
  S3Client* = ref object
    bucket*, region*, endpoint*, accessKey*, secretKey*: string
    usePathStyle*: bool
    timeoutMs*: int                       # default 30_000 when 0
    transport*: S3Transport               # nil = real HTTP; tests inject a fake
  S3Request* = object
    httpMethod*: string                   # "GET", "PUT", ...
    url*: string
    headers*: seq[(string, string)]       # in insertion order; signing adds its own
    body*: string
  S3Response* = object
    status*: int
    headers*: seq[(string, string)]       # lower-cased names
    body*: string
  S3Transport* = proc (req: S3Request): S3Response {.closure.}
  S3Error* = object of CatchableError     # parsed from the XML error body
    status*: int
    code*, s3Message*, requestId*, resource*: string
  S3NotFound* = object of S3Error         # 404 / NoSuchKey
  HeadObjectResponse* = object
    contentType*, contentDisposition*, contentEncoding*, contentLanguage*,
      cacheControl*, contentRange*, etag*: string
    contentLength*: int64
    lastModified*: Time                   # std/times
    metadata*: seq[(string, string)]      # from x-amz-meta-* (lower-cased keys)
  ListObjectContent* = object
    key*, etag*, storageClass*: string
    size*: int64
    lastModified*: Time
  ListObjectsResponse* = object
    contents*: seq[ListObjectContent]
    commonPrefixes*: seq[string]
    isTruncated*: bool
    nextContinuationToken*: string
    keyCount*, maxKeys*: int
  ListParams* = object
    prefix*, delimiter*, continuationToken*, startAfter*, encodingType*: string
    maxKeys*: int
    fetchOwner*: bool

proc newS3Client*(bucket, region, endpoint, accessKey, secretKey: string,
                  usePathStyle: bool): S3Client
proc url*(c: S3Client, path: string): string                # PB S3.URL
proc signAndSend*(c: S3Client, req: S3Request): S3Response   # signs (SigV4), sends,
                                                             # raises S3Error on status >= 300
proc sign*(c: S3Client, req: var S3Request, now: Time)       # exposed for tests
proc getObject*(c: S3Client, key: string): tuple[head: HeadObjectResponse, body: string]
proc headObject*(c: S3Client, key: string): HeadObjectResponse
proc putObject*(c: S3Client, key, content: string, contentType = "",
                metadata: openArray[(string, string)] = [])    # via the Uploader
proc deleteObject*(c: S3Client, key: string)
proc copyObject*(c: S3Client, srcKey, dstKey: string)
proc listObjects*(c: S3Client, params: ListParams): ListObjectsResponse
```

Behaviour must match PocketBase's Go code exactly:
- **SigV4 signing** (`s3.go` `sign`, `canonicalAndSignedHeaders`), including which headers are
  signed, `x-amz-content-sha256` (the payload hash, or `UNSIGNED-PAYLOAD` where PB uses it),
  `x-amz-date`, the credential scope and the canonical query.
- **URL and escaping**: virtual-hosted vs path style; `escapePath`, `escapeQuery`, `escape`,
  `shouldEscape` (see `s3_escape_test.go`); endpoint with or without a scheme.
- **Uploader**: a single PUT below the part size; above it, multipart (init, parts, complete,
  abort on failure) with PB's default part size and limits.
- **XML** responses (list, multipart init/complete, errors): parse with the stdlib
  (`std/xmlparser` + `std/xmltree`, or `std/parsexml`). Check they exist in Nim 2.4 before use.
- **Errors**: parse `<Error><Code>..` the way `error.go` does; 404 raises `S3NotFound`.

Tests: `tests/test_s3.nim`. Port every Go test in the package (`*_test.go`) using a fake
`S3Transport` that checks method, URL, headers and body. This includes the golden
`Authorization` signatures, which are computed by Go and are the authoritative check of our
signing. Freeze the clock the same way the Go tests do.

Also deliver `tests/fakes3.nim`: a small in-process S3-compatible server for the Phase B tests and
manual checks. It should run in a thread on 127.0.0.1 with a given port and hold objects in memory,
supporting GET, HEAD, PUT (incl. multipart upload), DELETE, CopyObject, ListObjectsV2
(prefix, delimiter, continuation) and the S3 XML error format. It verifies the SigV4 signature with
`tools/s3`'s signer against a known key pair and answers 403 `SignatureDoesNotMatch` when it is
wrong. Path-style only. `tests/test_s3.nim` must also run the real HTTP transport against it.

## Phase B: integration (DeepSeek, after Phase A and the thumbnails worker)

1. `core/filesystem.nim`: add `S3FileSystem* = ref object of FileSystem` implementing every
   `FileSystem` method (`upload`, `read`, `exists`, `delete`, `deletePrefix`, `list`, `size`,
   `localPath` which returns `""` for S3, `deleteFileWithThumbs`), following `s3blob.go`.
   That includes `deletePrefix` = list and delete each object, and keys without a leading slash.
   Add a base method `attributes*(fs, key): FileAttributes` (size, modTime, contentType), with a
   local and an S3 implementation, for the backups list.
2. `core/app.nim`: `newFilesystem*(app): FileSystem` and `newBackupsFilesystem*(app): FileSystem`,
   built from the current settings like PB's `NewFilesystem`/`NewBackupsFilesystem`.
   `app.filesystem` must follow settings changes: rebuild it after the settings are saved,
   so enabling S3 in the UI takes effect without a restart. Every caller that read local paths
   (`apis/files.nim` serving, `localPath` users, the thumbs flow) must work through the
   FileSystem API only.
3. `apis/backups.nim`: all list, upload, download, delete and restore operations go through
   `newBackupsFilesystem()`. Create writes the zip to a local temp file and then uploads it.
   Restore downloads to a local temp file and then extracts it. The list uses `attributes`
   (key, size, modified) and shows exactly what PB shows for S3.
4. `apis/settings.nim` `testS3Impl`: port `forms/test_s3_filesystem.go`. Validate the
   `filesystem` param (`storage` or `backups`), take the matching saved config, and require
   `enabled`. Upload a test file, then delete it. Errors go into PB's 400 response
   (`Failed to test the S3 filesystem. Raw error: ...`).
5. Tests: extend `test_filesystem`, `test_api_backups`, `test_api_files` and `test_api_settings`
   with S3 variants against `tests/fakes3.nim`. A manual end-to-end check is also needed:
   run fakes3 and `nimbase serve`, enable S3 through `PATCH /api/settings`, then upload a record
   file, download it, request a thumbnail, back up, list, restore and test the connection.

Out of scope, same as PB: moving existing files when the storage switches between local and S3.
