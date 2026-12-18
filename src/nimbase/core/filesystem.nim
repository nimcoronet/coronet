## Local filesystem storage for uploaded record files.
##
## Keys are relative paths using `/` separators, e.g.
## `"<collectionId>/<recordId>/<filename>"`.

import std/[os, strutils, algorithm, syncio]
import types

type
  LocalFileSystem* = ref object of FileSystem
    root*: string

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
