# Filesystem
Source: `src/coronet/core/filesystem.nim`, `src/coronet/tools/s3.nim`, `src/coronet/core/app.nim`, `src/coronet/tools/thumbs.nim`, `src/coronet/tools/zip.nim`

Coronet stores uploaded record files and backups through an abstract `FileSystem`.
Two implementations are provided: `LocalFileSystem` (a directory on disk) and
`S3FileSystem` (any S3-compatible object store using SigV4). Keys are relative paths
using `/` separators; record files use `<collectionId>/<recordId>/<filename>`.

## `FileSystem` API

```nim
type
  FileSystem* = ref object of RootObj

  LocalFileSystem* = ref object of FileSystem
    root*: string

  S3FileSystem* = ref object of FileSystem
    client*: S3Client

  FileAttributes* = object
    size*: int64
    modTime*: Time
    contentType*: string
```

| Method | Signature | Local | S3 |
|---|---|---|---|
| `upload` | `method upload*(fs: FileSystem, content: string, key: string) {.base.}` | Creates parent directories, writes/overwrites the file | `uploadObject` with escaped key and content type detected from content; metadata allowed via `putObjectWithMetadata` |
| `read` | `method read*(fs: FileSystem, key: string): string {.base.}` | Reads the file; missing file raises `IOError("file not found: " & key)` | GET object; `S3NotFound` converted to `IOError("file not found: " & key)` |
| `exists` | `method exists*(fs: FileSystem, key: string): bool {.base.}` | `fileExists` | HEAD object; `S3NotFound` → false |
| `delete` | `method delete*(fs: FileSystem, key: string) {.base.}` | Removes the file if it exists (no error if missing) | DELETE object; `S3NotFound` ignored |
| `deletePrefix` | `method deletePrefix*(fs: FileSystem, prefix: string) {.base.}` | Validates prefix; if `<root>/<prefix>` is an existing directory removes the whole directory recursively, otherwise deletes every file whose relative path starts with `prefix` | Lists all keys under `prefix` (following continuation tokens), deletes each; `S3NotFound` ignored |
| `list` | `method list*(fs: FileSystem, prefix: string): seq[string] {.base.}` | All relative keys starting with `prefix` (empty prefix allowed), sorted | Lists keys under `prefix` (escaped), unescaped and sorted |
| `size` | `method size*(fs: FileSystem, key: string): int64 {.base.}` | File size; missing raises `IOError("file not found: " & key)` | HEAD `contentLength`; missing raises the same `IOError` |
| `localPath` | `method localPath*(fs: FileSystem, key: string): string {.base.}` | Absolute/joined local path `<root>/<key>` | Always `""` |
| `attributes` | `method attributes*(fs: FileSystem, key: string): FileAttributes {.base.}` | Size, mtime, content type from file extension (`mimeFromExt`) | Size, `lastModified`, `contentType` from HEAD; missing raises `IOError` |

The base methods raise `ValueError("... not implemented")` for `upload`/`read`, return
false/empty/no-op/0 for the others, except `attributes` returns an empty object.

Key and prefix rules:

- `upload`, `read`, `exists`, `delete`, `size`, `localPath`, `attributes` normalize keys
  through `normalizeKey`: empty key, keys starting with `/` or `\`, keys containing
  `\0`, or keys with a `..` path segment raise `ValueError("invalid file key: " & key)`
  (empty: `"file key must not be empty"`). Backslashes are converted to `/`; empty and
  `.` segments are skipped; repeated slashes collapse.
- `deletePrefix` requires a non-empty prefix (unless the internal `allowEmpty` flag is
  true) and rejects leading `/`/`\`, NUL and `..` segments with `ValueError("invalid
  file prefix: " & prefix)` (empty: `"prefix mustn't be empty"`). `list` allows an
  empty prefix.
- `newLocalFileSystem(root)` creates `root` if non-empty. A local root of `""` is not
  rejected at construction time.

## Record file keys and deletion helpers

```nim
proc recordFileKey*(r: Record, filename: string): string
proc deleteFileWithThumbs*(fs: FileSystem, path: string)
```

- `recordFileKey(r, filename)` returns
  `<r.collection.id>/<r.id>/<filename>`, or `""` for a nil record (uses `""` when
  `collection` is nil). This is the key used by `saveRecord` for uploads and by the
  file download API for serving files and thumbnails.
- `deleteFileWithThumbs(fs, path)` deletes the file at `path` (errors ignored) and then
  deletes the thumbnails directory `<dir>/thumbs_<filename>/` (prefix
  `thumbs_<filename>/`). The thumbnail directory name is derived from the final path
  segment; empty/`.`/`..` filenames are ignored.
- On record save, replaced/deleted file names delete the file key plus the thumbnail
  prefix `<collectionId>/<recordId>/thumbs_<filename>/` after the transaction commits;
  on record delete, the whole prefix `<collectionId>/<recordId>` is deleted.
- Thumbnails are generated on demand by the file download API with `createThumb`
  (`tools/thumbs.nim`): supports `WxH` (center fill), `WxHt` (top), `WxHb` (bottom),
  `WxHf` (fit); input decode supports PNG/JPEG/GIF/BMP; output is JPEG for JPEG input
  and PNG otherwise (GIF/BMP become PNG; WebP cannot be decoded by the vendored stb
  and falls back to the original file; sources over 64 MP are refused). See
  `docs/DECISIONS.md` for these divergences.

## App-level filesystem selection

```nim
proc newFilesystem*(app: App): FileSystem
proc newBackupsFilesystem*(app: App): FileSystem
```

- `newFilesystem(app)` reads `app.settings.s3`. If it is an object with
  `enabled == true`, returns `newS3FileSystem(cfg)`; otherwise returns
  `newLocalFileSystem(app.dataPath("storage"))`.
- `newBackupsFilesystem(app)` reads `app.settings.backups.s3` with the same rule;
  otherwise `newLocalFileSystem(app.dataPath("backups"))`.
- `bootstrap` sets `app.filesystem = newFilesystem(app)`. The internal
  `onSettingsReload` handler rebuilds `app.filesystem` after every settings
  load/save once the database is open, so switching between local and S3 settings
  takes effect without restarting. `app.newBackupsFilesystem()` is constructed on each
  use (for example by backup list/create/restore/delete).
- S3 config JSON keys: `enabled` (bool), `bucket`, `region`, `endpoint`, `accessKey`,
  `secret`, `forcePathStyle` (bool); `newS3FileSystem(cfg)` maps them to
  `newS3FileSystem(bucket, region, endpoint, accessKey, secret, forcePathStyle)`.
  Missing bucket/endpoint/region raise `ValueError` from `newS3FileSystem(client)`
  (`"s3blob.New: missing bucket name"`, `"... missing endpoint"`, `"... missing
  region"`).
- Note: S3 support is implemented and tested against the in-process fake S3 in the
  test suite, not against a real AWS/MinIO bucket (see `docs/DECISIONS.md`).

## S3 client (`coronet/tools/s3.nim`)

`S3FileSystem` wraps an `S3Client`; you can use the client directly:

```nim
type
  S3Client* = ref object
    bucket*, region*, endpoint*, accessKey*, secretKey*: string
    usePathStyle*: bool
    timeoutMs*: int              ## 0 -> S3DefaultTimeoutMs (30_000 ms)
    transport*: S3Transport      ## nil -> real HTTP client (stub in tests)

proc newS3Client*(bucket, region, endpoint, accessKey, secretKey: string,
                  usePathStyle: bool): S3Client
proc newS3FileSystem*(client: S3Client): S3FileSystem
proc newS3FileSystem*(bucket, region, endpoint, accessKey, secretKey: string,
                      usePathStyle: bool): S3FileSystem
proc newS3FileSystem*(cfg: JsonNode): S3FileSystem
proc putObjectWithMetadata*(fs: S3FileSystem, key, content: string,
                            contentType = "",
                            metadata: openArray[(string, string)] = @[])
```

- `endpoint` may omit a scheme (HTTPS is assumed) or include `http://` for plain HTTP;
  `usePathStyle` selects path-style vs virtual-host URLs.
- Object operations: `getObject*(c, key)` returns
  `(head: HeadObjectResponse, body: string)`, `headObject*(c, key): HeadObjectResponse`,
  `deleteObject*(c, key)`, `copyObject*(c, srcKey, dstKey)`,
  `copyObjectResult*(c, srcKey, dstKey): CopyObjectResponse`,
  `listObjects*(c, params: ListParams): ListObjectsResponse`,
  `uploadObject*(c, key, payload: string, contentType = "",
  metadata: openArray[(string, string)] = @[],
  minPartSize = S3DefaultMinPartSize, maxConcurrency = S3DefaultMaxConcurrency)`,
  `putObject*(c, key, content: string, contentType = "", metadata = @[])`.
- Errors with status >= 300 are parsed from the S3 XML body into `S3Error`
  (`status`, `code`, `s3Message`, `requestId`, `resource`, `raw`); 404/NoSuchKey becomes
  `S3NotFound` (a subclass). Transport errors propagate as their original exception
  types. `signAndSend*(c, req: S3Request)` signs with SigV4 and sends; a custom
  `S3Transport` can replace HTTP for tests.
- Uploads below `minPartSize` (default 6 MiB) use a single PUT; larger payloads use
  multipart upload with parts uploaded sequentially and abort on failure.
  `maxConcurrency` is accepted for API parity but not used for parallelism.
- `ListParams` fields: `prefix`, `delimiter`, `continuationToken`, `startAfter`,
  `encodingType`, `maxKeys`, `fetchOwner`; `encode(params)` builds the sorted query
  string; `listObjects` returns `contents` (`key`, `etag`, `storageClass`, `size`,
  `lastModified`), `commonPrefixes`, `isTruncated`, `nextContinuationToken`, `keyCount`,
  `maxKeys`.
- Headers/metadata helpers: `getHeader`, `setHeader`, `extractMetadata`, `loadHead`.
- Key/metadata escaping (PocketBase `s3blob` compatible): `escapeKey`/`unescapeKey`
  encode control characters (< 32) and the slash in `../` as `__0x<hex>__`;
  `escapeMetadataKey` path-escapes then hex-escapes `@`, `:`, `=`; metadata values are
  path-escaped; `unescapeMetadataKey`/`unescapeMetadataValue` reverse them. General URL
  helpers (`escape`, `escapePath`, `escapeQuery`, Go-compatible `goQueryEscape`,
  `goPathEscape`, `goUrl`, `unescapeGo`, `parseGoQuery`, `parseGoUrl`) are exported as
  well. `putObjectWithMetadata` applies these escapes before calling the client.

## Complete example

```nim
import std/[json, os, times]
import coronet
import coronet/tools/s3 as s3tool

let fs = newLocalFileSystem("tmp/wiki_wiki-library-fs")
fs.upload("hello", "a/b/file.txt")
echo fs.exists("a/b/file.txt"), " ", fs.read("a/b/file.txt")
echo fs.list("a/"), " ", fs.size("a/b/file.txt"), " ", fs.localPath("a/b/file.txt")
let attrs = fs.attributes("a/b/file.txt")
echo attrs.size, " ", attrs.contentType
fs.delete("a/b/file.txt")
fs.deletePrefix("a/")

# S3 client/backend constructed directly (no network call here).
let client = s3tool.newS3Client(
  bucket = "my-bucket", region = "us-east-1", endpoint = "http://127.0.0.1:9000",
  accessKey = "key", secretKey = "secret", usePathStyle = true)
let s3fs = newS3FileSystem(client)
echo s3fs.localPath("collection/record/file.txt")  # "" for S3

# App-level storage selection uses settings.s3 (and settings.backups.s3 for backups).
let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-fs-app"))
app.bootstrap()
echo app.filesystem.localPath("collection/record/file.txt")
echo app.newBackupsFilesystem().localPath("backup.zip")
app.close()
```

## See also

- [Files and thumbnails](../concepts/files-and-thumbnails.md)
- [S3 storage](../concepts/s3-storage.md)
- [Files API](../api/files.md)
- [Backups](../concepts/backups.md)
- [Working with records](records.md)
- [Tools (security, cron, datetime, ...)](tools.md)
