## Local and S3 filesystem storage for uploaded record files and backups.
##
## Keys are relative paths using `/` separators, e.g.
## `"<collectionId>/<recordId>/<filename>"`.
##
## The S3 implementation mirrors PocketBase's `tools/filesystem/internal/s3blob`
## driver, including its key and metadata escaping.

import std/[os, strutils, algorithm, syncio, times, unicode, json]
import types
import ../tools/mime
from ../tools/s3 import S3Client, S3Error, S3NotFound, newS3Client, getObject,
                       headObject, deleteObject, uploadObject, listObjects,
                       ListParams, goPathEscape, unescapeGo, gmPathSegment

type
  LocalFileSystem* = ref object of FileSystem
    root*: string

  S3FileSystem* = ref object of FileSystem
    ## S3-backed filesystem. Keys are escaped with PocketBase's s3blob rules
    ## before they reach the S3 client.
    client*: S3Client

  FileAttributes* = object
    ## The file metadata needed by the backups list.
    size*: int64
    modTime*: Time
    contentType*: string

# ---------------------------------------------------------------------------
# Key / path helpers

proc normalizeKey(key: string): string =
  ## Validates a file key and returns a normalized `/`-separated relative path.
  if key.len == 0:
    raise newException(ValueError, "file key must not be empty")
  if key.startsWith("/") or key.startsWith("\\") or '\0' in key:
    raise newException(ValueError, "invalid file key: " & key)
  var parts: seq[string]
  for part in key.replace('\\', '/').split('/'):
    if part.len == 0 or part == ".":
      continue
    if part == "..":
      raise newException(ValueError, "invalid file key: " & key)
    parts.add part
  if parts.len == 0:
    raise newException(ValueError, "invalid file key: " & key)
  parts.join("/")

proc validatePrefix(prefix: string, allowEmpty = false) =
  if prefix.len == 0:
    if allowEmpty: return
    raise newException(ValueError, "prefix mustn't be empty")
  if prefix.startsWith("/") or prefix.startsWith("\\") or '\0' in prefix:
    raise newException(ValueError, "invalid file prefix: " & prefix)
  for part in prefix.replace('\\', '/').split('/'):
    if part == "..":
      raise newException(ValueError, "invalid file prefix: " & prefix)

proc resolveKey(fs: LocalFileSystem, key: string): string =
  fs.root / normalizeKey(key)

proc relativeKeys(fs: LocalFileSystem): seq[string] =
  if fs.isNil or fs.root.len == 0 or not dirExists(fs.root):
    return @[]
  for rel in walkDirRec(fs.root, relative = true):
    result.add rel.replace('\\', '/')

# ---------------------------------------------------------------------------
# Base API

method upload*(fs: FileSystem, content: string, key: string) {.base.} =
  raise newException(ValueError, "upload not implemented")

method read*(fs: FileSystem, key: string): string {.base.} =
  raise newException(ValueError, "read not implemented")

method readRange*(fs: FileSystem, key: string, offset,
                  length: int64): string {.base.} =
  ## Returns up to `length` bytes starting at `offset` (fewer at EOF, "" past
  ## EOF). Missing keys raise IOError like `read`.
  raise newException(ValueError, "readRange not implemented")

method exists*(fs: FileSystem, key: string): bool {.base.} =
  false

method delete*(fs: FileSystem, key: string) {.base.} =
  discard

method deletePrefix*(fs: FileSystem, prefix: string) {.base.} =
  discard

method list*(fs: FileSystem, prefix: string): seq[string] {.base.} =
  @[]

method size*(fs: FileSystem, key: string): int64 {.base.} =
  0

method localPath*(fs: FileSystem, key: string): string {.base.} =
  ""

method attributes*(fs: FileSystem, key: string): FileAttributes {.base.} =
  FileAttributes()

# ---------------------------------------------------------------------------
# Local implementation

proc newLocalFileSystem*(root: string): LocalFileSystem =
  result = LocalFileSystem(root: root)
  if root.len > 0:
    createDir(root)

method upload*(fs: LocalFileSystem, content: string, key: string) =
  let path = fs.resolveKey(key)
  let parent = path.parentDir()
  if parent.len > 0:
    createDir(parent)
  writeFile(path, content)

method read*(fs: LocalFileSystem, key: string): string =
  let path = fs.resolveKey(key)
  if not fileExists(path):
    raise newException(IOError, "file not found: " & key)
  readFile(path)

method readRange*(fs: LocalFileSystem, key: string, offset,
                  length: int64): string =
  if length <= 0:
    return ""
  if offset < 0:
    raise newException(ValueError, "negative read offset")
  let path = fs.resolveKey(key)
  if not fileExists(path):
    raise newException(IOError, "file not found: " & key)
  let total = int64(getFileSize(path))
  if offset >= total:
    return ""
  var toRead = min(length, total - offset)
  var f: File
  if not open(f, path, fmRead):
    raise newException(IOError, "file not found: " & key)
  defer:
    close(f)
  try:
    f.setFilePos(offset)
  except CatchableError:
    raise newException(IOError, "failed to seek file: " & key)
  result = newString(int(toRead))
  var got = 0
  while toRead > 0:
    let n = readBuffer(f, addr result[got], int(toRead))
    if n <= 0:
      break
    got += n
    toRead -= int64(n)
  if got < result.len:
    result.setLen(got)

method exists*(fs: LocalFileSystem, key: string): bool =
  let path = fs.resolveKey(key)
  fileExists(path)

method delete*(fs: LocalFileSystem, key: string) =
  let path = fs.resolveKey(key)
  if fileExists(path):
    removeFile(path)

method deletePrefix*(fs: LocalFileSystem, prefix: string) =
  validatePrefix(prefix, allowEmpty = false)
  if fs.isNil or fs.root.len == 0 or not dirExists(fs.root):
    return

  # Directory target (with or without trailing slash).
  let dirRel = prefix.strip(leading = false, trailing = true, chars = {'/'})
  let dirTarget = if dirRel.len > 0: fs.root / dirRel else: ""
  if dirTarget.len > 0 and dirExists(dirTarget):
    removeDir(dirTarget)
    return

  # Otherwise treat the prefix as a filename/object prefix.
  var matches: seq[string]
  for rel in fs.relativeKeys():
    if rel.startsWith(prefix):
      matches.add rel
  for rel in matches:
    let path = fs.root / rel
    if fileExists(path):
      removeFile(path)

method list*(fs: LocalFileSystem, prefix: string): seq[string] =
  validatePrefix(prefix, allowEmpty = true)
  if fs.isNil or fs.root.len == 0 or not dirExists(fs.root):
    return @[]
  for rel in fs.relativeKeys():
    if rel.startsWith(prefix):
      result.add rel
  result.sort()

method size*(fs: LocalFileSystem, key: string): int64 =
  let path = fs.resolveKey(key)
  if not fileExists(path):
    raise newException(IOError, "file not found: " & key)
  int64(getFileSize(path))

method localPath*(fs: LocalFileSystem, key: string): string =
  fs.resolveKey(key)

method attributes*(fs: LocalFileSystem, key: string): FileAttributes =
  let path = fs.resolveKey(key)
  if not fileExists(path):
    raise newException(IOError, "file not found: " & key)
  result.size = int64(getFileSize(path))
  result.modTime = getLastModificationTime(path)
  result.contentType = mimeFromExt(splitFile(path).ext)

# ---------------------------------------------------------------------------
# S3 key / metadata escaping (port of s3blob.go + blob/hex.go)

proc runeHexLower(r: Rune): string =
  ## Go `fmt.Sprintf("%#x", r)`: "0x" followed by lower-case hex digits.
  var n = uint32(int(r))
  if n == 0:
    return "0"
  const digits = "0123456789abcdef"
  var rev = ""
  while n > 0:
    rev.add digits[n and 0xF'u32]
    n = n shr 4
  result = newStringOfCap(rev.len)
  for i in countdown(rev.len - 1, 0):
    result.add rev[i]

proc hexEscape(s: string,
               shouldEscape: proc (runes: seq[Rune], i: int): bool): string =
  ## Port of `blob.HexEscape`: escapes selected runes to `__0x<hex>__`.
  ## Returns `s` unchanged when no rune needs escaping.
  let rs = toRunes(s)
  var escaped = false
  for i in 0 ..< rs.len:
    if shouldEscape(rs, i):
      escaped = true
      break
  if not escaped:
    return s
  result = newStringOfCap(s.len)
  for i in 0 ..< rs.len:
    if shouldEscape(rs, i):
      result.add "__0x" & runeHexLower(rs[i]) & "__"
    else:
      result.add rs[i]

proc parseHexRune(rs: seq[Rune], start, stop: int): tuple[ok: bool, value: int] =
  ## Go `strconv.ParseInt(s, 16, 32)` for the hex digits between `start` and
  ## `stop`. Only unsigned non-negative rune values are valid here.
  if start >= stop:
    return (false, 0)
  var v = 0'i64
  for i in start ..< stop:
    let c = int(rs[i])
    var d = -1
    if c >= ord('0') and c <= ord('9'): d = c - ord('0')
    elif c >= ord('a') and c <= ord('f'): d = c - ord('a') + 10
    elif c >= ord('A') and c <= ord('F'): d = c - ord('A') + 10
    if d < 0:
      return (false, 0)
    v = v * 16 + d
    if v > 0x7fff_ffff'i64:
      return (false, 0)
  (true, int(v))

proc unescapeAt(rs: seq[Rune], start: int):
    tuple[ok: bool, value: Rune, newI: int] =
  ## Port of `hex.go` `unescape`: returns the index of the second trailing
  ## underscore on success.
  var i = start
  if i >= rs.len or int(rs[i]) != ord('_'): return (false, Rune(0), 0)
  inc i
  if i >= rs.len or int(rs[i]) != ord('_'): return (false, Rune(0), 0)
  inc i
  if i >= rs.len or int(rs[i]) != ord('0'): return (false, Rune(0), 0)
  inc i
  if i >= rs.len or int(rs[i]) != ord('x'): return (false, Rune(0), 0)
  inc i
  let digitsStart = i
  while i < rs.len and int(rs[i]) != ord('_'):
    inc i
  let digitsStop = i
  if i >= rs.len or int(rs[i]) != ord('_'): return (false, Rune(0), 0)
  inc i
  if i >= rs.len or int(rs[i]) != ord('_'): return (false, Rune(0), 0)
  let parsed = parseHexRune(rs, digitsStart, digitsStop)
  if not parsed.ok:
    return (false, Rune(0), 0)
  (true, Rune(parsed.value), i)

proc hexUnescape(s: string): string =
  ## Port of `blob.HexUnescape` (reverses `hexEscape` / `escapeKey`).
  let rs = toRunes(s)
  var buf = ""
  var changed = false
  var i = 0
  while i < rs.len:
    let res = unescapeAt(rs, i)
    if res.ok:
      buf.add res.value
      changed = true
      i = res.newI + 1
    else:
      buf.add rs[i]
      inc i
  if not changed:
    s
  else:
    buf

proc escapeKey*(key: string): string =
  ## Port of `s3blob.go` `escapeKey`: escapes control characters (< 32) and
  ## the slash in "../" to `__0x<hex>__`.
  hexEscape(key, proc (runes: seq[Rune], i: int): bool =
    let c = int(runes[i])
    if c < 32:
      return true
    if i > 1 and c == ord('/') and
       int(runes[i - 1]) == ord('.') and int(runes[i - 2]) == ord('.'):
      return true
    false)

proc unescapeKey*(key: string): string =
  ## Reverses `escapeKey`.
  hexUnescape(key)

proc escapeMetadataKey*(key: string): string =
  ## Port of `s3blob.go` `NewTypedWriter` metadata key escaping:
  ## url.PathEscape, then `@`, `:` and `=` escaped to `__0x<hex>__`.
  hexEscape(goPathEscape(key), proc (runes: seq[Rune], i: int): bool =
    let c = int(runes[i])
    c == ord('@') or c == ord(':') or c == ord('='))

proc escapeMetadataValue*(value: string): string =
  ## Port of `s3blob.go` `NewTypedWriter` metadata value escaping.
  goPathEscape(value)

proc unescapeMetadataKey*(key: string): string =
  ## Reverses `escapeMetadataKey` (used by `attributes`).
  let (ok, urlDecoded) = unescapeGo(key, gmPathSegment)
  hexUnescape(if ok: urlDecoded else: key)

proc unescapeMetadataValue*(value: string): string =
  ## Reverses `escapeMetadataValue`.
  let (ok, urlDecoded) = unescapeGo(value, gmPathSegment)
  if ok: urlDecoded else: value

# ---------------------------------------------------------------------------
# S3 implementation

proc normalizeS3Key(key: string): string =
  ## S3 keys are arbitrary UTF-8 strings (escaped by `escapeKey`), but never
  ## start with a leading slash.
  if key.len == 0:
    raise newException(ValueError, "file key must not be empty")
  if '\0' in key:
    # NUL is escaped by escapeKey(); keep it as part of the key.
    discard
  let stripped = key.strip(leading = true, trailing = false, chars = {'/'})
  if stripped.len == 0:
    raise newException(ValueError, "invalid file key: " & key)
  stripped

proc normalizeS3Prefix(prefix: string, allowEmpty: bool): string =
  if prefix.len == 0:
    if allowEmpty:
      return ""
    raise newException(ValueError, "prefix mustn't be empty")
  let stripped = prefix.strip(leading = true, trailing = false, chars = {'/'})
  if stripped.len == 0:
    raise newException(ValueError, "invalid file prefix: " & prefix)
  stripped

proc newS3FileSystem*(client: S3Client): S3FileSystem =
  if client.isNil:
    raise newException(ValueError, "s3blob.New: missing S3 client")
  if client.bucket.len == 0:
    raise newException(ValueError, "s3blob.New: missing bucket name")
  if client.endpoint.len == 0:
    raise newException(ValueError, "s3blob.New: missing endpoint")
  if client.region.len == 0:
    raise newException(ValueError, "s3blob.New: missing region")
  S3FileSystem(client: client)

proc newS3FileSystem*(bucket, region, endpoint, accessKey, secretKey: string,
                      usePathStyle: bool): S3FileSystem =
  newS3FileSystem(newS3Client(bucket, region, endpoint, accessKey, secretKey,
                              usePathStyle))

proc jsonStr(n: JsonNode, key: string): string =
  if n.isNil or n.kind != JObject: return ""
  let v = n.getOrDefault(key)
  if not v.isNil and v.kind == JString: v.str else: ""

proc jsonBool(n: JsonNode, key: string): bool =
  if n.isNil or n.kind != JObject: return false
  let v = n.getOrDefault(key)
  if not v.isNil and v.kind == JBool: v.bval else: false

proc newS3FileSystem*(cfg: JsonNode): S3FileSystem =
  ## Builds an S3 filesystem from a PocketBase S3 config JSON object.
  newS3FileSystem(
    jsonStr(cfg, "bucket"),
    jsonStr(cfg, "region"),
    jsonStr(cfg, "endpoint"),
    jsonStr(cfg, "accessKey"),
    jsonStr(cfg, "secret"),
    jsonBool(cfg, "forcePathStyle"),
  )

proc contentTypeForUpload(content: string): string =
  let detected = detectMime(content)
  if detected.len == 0:
    return "application/octet-stream"
  if detected in ["text/plain", "text/html", "text/xml"] and
      validateUtf8(content) == -1:
    return detected & "; charset=utf-8"
  detected

proc listKeys(fs: S3FileSystem, prefix: string): seq[string] =
  ## Lists all keys under `prefix`, following continuation tokens.
  var params = ListParams(prefix: escapeKey(prefix))
  var seenTokens: seq[string] = @[]
  while true:
    let resp = fs.client.listObjects(params)
    for item in resp.contents:
      result.add unescapeKey(item.key)
    if not resp.isTruncated or resp.nextContinuationToken.len == 0:
      break
    if resp.nextContinuationToken in seenTokens:
      break
    seenTokens.add resp.nextContinuationToken
    params.continuationToken = resp.nextContinuationToken
  result.sort()

proc putObjectWithMetadata*(fs: S3FileSystem, key, content: string,
                            contentType = "",
                            metadata: openArray[(string, string)] = @[]) =
  ## Uploads `content` escaping the key and metadata the same way
  ## PocketBase's s3blob driver does.
  let normalized = normalizeS3Key(key)
  var escapedMeta: seq[(string, string)] = @[]
  for (k, v) in metadata:
    escapedMeta.add (escapeMetadataKey(k), escapeMetadataValue(v))
  let ct = if contentType.len > 0: contentType else:
    contentTypeForUpload(content)
  fs.client.uploadObject(escapeKey(normalized), content, ct, escapedMeta)

method upload*(fs: S3FileSystem, content: string, key: string) =
  fs.putObjectWithMetadata(key, content)

method read*(fs: S3FileSystem, key: string): string =
  let normalized = normalizeS3Key(key)
  try:
    let obj = fs.client.getObject(escapeKey(normalized))
    result = obj.body
  except S3NotFound:
    raise newException(IOError, "file not found: " & key)

method readRange*(fs: S3FileSystem, key: string, offset,
                  length: int64): string =
  if length <= 0:
    return ""
  if offset < 0:
    raise newException(ValueError, "negative read offset")
  let normalized = normalizeS3Key(key)
  let endPos = offset + length - 1
  let rangeHeader = "bytes=" & $offset & "-" & $endPos
  try:
    let obj = fs.client.getObject(escapeKey(normalized), rangeHeader)
    if obj.head.contentRange.len > 0:
      # Real S3 honoured the Range header (206 Partial Content).
      result = obj.body
    else:
      # Servers that ignore Range return the whole object with 200.
      if offset >= obj.body.len:
        return ""
      let start = int(offset)
      let stop = min(obj.body.len, start + int(length))
      result = if start >= stop: "" else: obj.body[start ..< stop]
  except S3NotFound:
    raise newException(IOError, "file not found: " & key)

method exists*(fs: S3FileSystem, key: string): bool =
  let normalized = normalizeS3Key(key)
  try:
    discard fs.client.headObject(escapeKey(normalized))
    true
  except S3NotFound:
    false

method delete*(fs: S3FileSystem, key: string) =
  let normalized = normalizeS3Key(key)
  try:
    fs.client.deleteObject(escapeKey(normalized))
  except S3NotFound:
    discard

method deletePrefix*(fs: S3FileSystem, prefix: string) =
  let normalized = normalizeS3Prefix(prefix, allowEmpty = false)
  let keys = fs.listKeys(normalized)
  for key in keys:
    try:
      fs.client.deleteObject(escapeKey(key))
    except S3NotFound:
      discard

method list*(fs: S3FileSystem, prefix: string): seq[string] =
  let normalized = normalizeS3Prefix(prefix, allowEmpty = true)
  fs.listKeys(normalized)

method size*(fs: S3FileSystem, key: string): int64 =
  let normalized = normalizeS3Key(key)
  try:
    let head = fs.client.headObject(escapeKey(normalized))
    head.contentLength
  except S3NotFound:
    raise newException(IOError, "file not found: " & key)

method localPath*(fs: S3FileSystem, key: string): string =
  ""

method attributes*(fs: S3FileSystem, key: string): FileAttributes =
  let normalized = normalizeS3Key(key)
  try:
    let head = fs.client.headObject(escapeKey(normalized))
    result.size = head.contentLength
    result.modTime = head.lastModified
    result.contentType = head.contentType
  except S3NotFound:
    raise newException(IOError, "file not found: " & key)

# ---------------------------------------------------------------------------
# Record file keys

proc recordFileKey*(r: Record, filename: string): string =
  ## PocketBase storage key for a record file:
  ## `"<collectionId>/<recordId>/<filename>"`.
  if r.isNil:
    return ""
  let collectionId = if r.collection.isNil: "" else: r.collection.id
  collectionId & "/" & r.id & "/" & filename

proc deleteFileWithThumbs*(fs: FileSystem, path: string) =
  ## Deletes the uploaded file at `path` together with its generated
  ## thumbnails directory `<dir>/thumbs_<filename>` (PocketBase cleanup).
  if fs.isNil or path.len == 0:
    return
  let normalized = path.replace('\\', '/')
  let slash = normalized.rfind('/')
  let dir = if slash >= 0: normalized[0 ..< slash] else: ""
  let filename = if slash >= 0: normalized[slash + 1 .. ^1] else: normalized
  if filename.len == 0 or filename == "." or filename == "..":
    return
  try:
    fs.delete(path)
  except CatchableError:
    discard
  let thumbsDir = (if dir.len > 0: dir & "/" else: "") & "thumbs_" & filename
  try:
    fs.deletePrefix(thumbsDir & "/")
  except CatchableError:
    discard
