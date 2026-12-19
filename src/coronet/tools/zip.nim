## Minimal ZIP archive writer/reader.
##
## NimBase needs zip support only for its backups (create + extract). The
## stdlib has no zip module and adding a dependency is not allowed, so this
## implements the zip format directly:
##
## * Writing uses the "stored" method (0, no compression) with correct
##   CRC-32, which every zip tool can read/extract.
## * Reading supports stored entries and deflated entries (method 8, decoded
##   with the pure-Nim RFC 1951 decoder in `tools/inflate.nim`). Other methods
##   are rejected with a clear error.
## * `extractZip` guards against zip-slip path traversal and against
##   decompression bombs by limiting the uncompressed size of each entry.
##
## Reference: PKWARE APPNOTE.TXT (https://pkware.cachefly.net/webdocs/casestudies/APPNOTE.TXT).

import std/[os, strutils, times, syncio]
import ./inflate

type
  ZipError* = object of CatchableError

  ZipEntry* = object
    ## One central-directory entry.
    name*: string
    `method`*: int             # 0 = stored
    crc32*: uint32
    compressedSize*: uint64
    uncompressedSize*: uint64
    localHeaderOffset*: uint64
    modTime*: uint16
    modDate*: uint16
    isDir*: bool

  ZipWriter* = ref object
    path*: string
    closed*: bool
    privateOffset: uint64
    privateFile: File
    privateEntries: seq[ZipEntry]

const
  LocalHeaderSig = 0x04034b50'u32
  CentralHeaderSig = 0x02014b50'u32
  EocdSig = 0x06054b50'u32
  ZipVersionNeeded = 20'u16         # 2.0: basic stored/deflate support
  ZipMethodStored = 0
  ZipMethodDeflate = 8
  MaxUint32 = 0xFFFFFFFF'u64
  MaxZipEntrySize* = 1024'u64 * 1024'u64 * 1024'u64  # 1 GiB bomb guard

# ---------------------------------------------------------------------------
# CRC-32 (the zip/IEEE 802.3 variant, poly 0xEDB88320)
# ---------------------------------------------------------------------------

func makeCrc32Table(): array[256, uint32] =
  for i in 0'u32 ..< 256:
    var c = i
    for _ in 0 ..< 8:
      c = if (c and 1'u32) != 0: (c shr 1) xor 0xEDB88320'u32 else: c shr 1
    result[int(i)] = c

const Crc32Table = makeCrc32Table()

proc crc32*(content: string): uint32 =
  ## CRC-32 of `content` as used by zip/gzip (init 0xFFFFFFFF, final xor).
  var c = 0xFFFFFFFF'u32
  for b in content:
    c = Crc32Table[int((c xor uint32(b)) and 0xFF)] xor (c shr 8)
  not c

# ---------------------------------------------------------------------------
# Little-endian helpers
# ---------------------------------------------------------------------------

proc u16le(v: uint16): string =
  result = newString(2)
  result[0] = char(v and 0xFF'u16)
  result[1] = char((v shr 8) and 0xFF'u16)

proc u32le(v: uint32): string =
  result = newString(4)
  for i in 0 ..< 4:
    result[i] = char((v shr uint32(8 * i)) and 0xFF'u32)

proc rdU16(buf: string, off: int): uint16 =
  uint16(buf[off].ord) or (uint16(buf[off + 1].ord) shl 8)

proc rdU32(buf: string, off: int): uint32 =
  uint32(buf[off].ord) or
    (uint32(buf[off + 1].ord) shl 8) or
    (uint32(buf[off + 2].ord) shl 16) or
    (uint32(buf[off + 3].ord) shl 24)

# ---------------------------------------------------------------------------
# DOS date/time
# ---------------------------------------------------------------------------

proc dosDateTime*(t: Time): tuple[time, date: uint16] =
  ## Converts a unix time to the DOS zip date/time pair (UTC).
  let dt = t.inZone(utc())
  let year = dt.year - 1980
  if year < 0 or year > 127:
    result = (0'u16, (1 shl 9) or (1 shl 5) or 1'u16) # 1980-01-01 00:00:00
  else:
    result = (
      uint16(dt.hour shl 11 or dt.minute shl 5 or (dt.second div 2)),
      uint16(year shl 9 or ord(dt.month) shl 5 or dt.monthDay))

# ---------------------------------------------------------------------------
# Entry name validation
# ---------------------------------------------------------------------------

proc validateEntryName(name: string) =
  ## Zip entry names must be relative, forward-slash separated paths.
  if name.len == 0:
    raise newException(ZipError, "zip entry name must not be empty")
  if '\0' in name:
    raise newException(ZipError, "invalid zip entry name (NUL byte): " & name)
  if name[0] == '/':
    raise newException(ZipError, "invalid zip entry name (absolute path): " & name)
  if name.len >= 2 and name[1] == ':' and name[0] in {'a'..'z', 'A'..'Z'}:
    raise newException(ZipError, "invalid zip entry name (drive letter): " & name)
  if '\\' in name:
    raise newException(ZipError,
      "invalid zip entry name (backslash is not allowed): " & name)
  for part in name.split('/'):
    if part == "..":
      raise newException(ZipError, "invalid zip entry name (path traversal): " & name)

proc zipSafePath*(name: string): string =
  ## Returns the normalized, traversal-safe relative path for a zip entry
  ## name, or raises `ZipError` when the entry would escape the extraction
  ## root (zip-slip guard).
  if name.len == 0:
    raise newException(ZipError, "zip entry name must not be empty")
  if '\0' in name:
    raise newException(ZipError, "invalid zip entry name (NUL byte)")
  var normalized = name.replace('\\', '/')
  if normalized.startsWith("/"):
    raise newException(ZipError, "zip entry escapes the extraction root: " & name)
  if normalized.len >= 2 and normalized[1] == ':' and
     normalized[0] in {'a'..'z', 'A'..'Z'}:
    raise newException(ZipError, "zip entry escapes the extraction root: " & name)
  var parts: seq[string]
  for part in normalized.split('/'):
    if part.len == 0 or part == ".":
      continue
    if part == "..":
      raise newException(ZipError, "zip entry escapes the extraction root: " & name)
    parts.add part
  if parts.len == 0:
    raise newException(ZipError, "zip entry has an empty path: " & name)
  parts.join("/")

# ---------------------------------------------------------------------------
# Writer
# ---------------------------------------------------------------------------

proc newZipWriter*(path: string): ZipWriter =
  ## Creates (or truncates) a zip archive at `path`.
  let dir = parentDir(path)
  if dir.len > 0 and dir != "." and not dirExists(dir):
    createDir(dir)
  let f = open(path, fmWrite)
  ZipWriter(path: path, privateFile: f)

proc addEntry*(z: ZipWriter, name, content: string, mtime = getTime()) =
  ## Appends a stored (uncompressed) entry to the archive.
  if z.isNil or z.closed:
    raise newException(ZipError, "zip writer is closed")
  validateEntryName(name)
  if uint64(content.len) > MaxUint32 or uint64(name.len) > MaxUint32:
    raise newException(ZipError,
      "zip entry is too large (zip64 is not supported): " & name)

  let (dosTime, dosDate) = dosDateTime(mtime)
  let crc = crc32(content)

  var header = newString(30)
  header[0] = char(LocalHeaderSig and 0xFF)
  header[1] = char((LocalHeaderSig shr 8) and 0xFF)
  header[2] = char((LocalHeaderSig shr 16) and 0xFF)
  header[3] = char((LocalHeaderSig shr 24) and 0xFF)
  var pos = 4
  header[pos .. pos + 1] = u16le(ZipVersionNeeded); inc pos, 2
  header[pos .. pos + 1] = u16le(0'u16); inc pos, 2                    # flags
  header[pos .. pos + 1] = u16le(uint16(ZipMethodStored)); inc pos, 2  # method
  header[pos .. pos + 1] = u16le(dosTime); inc pos, 2
  header[pos .. pos + 1] = u16le(dosDate); inc pos, 2
  header[pos .. pos + 3] = u32le(crc); inc pos, 4
  header[pos .. pos + 3] = u32le(uint32(content.len)); inc pos, 4
  header[pos .. pos + 3] = u32le(uint32(content.len)); inc pos, 4
  header[pos .. pos + 1] = u16le(uint16(name.len)); inc pos, 2
  header[pos .. pos + 1] = u16le(0'u16); inc pos, 2                     # extra len

  z.privateFile.write(header)
  z.privateFile.write(name)
  if content.len > 0:
    z.privateFile.write(content)

  z.privateEntries.add ZipEntry(
    name: name,
    `method`: ZipMethodStored,
    crc32: crc,
    compressedSize: uint64(content.len),
    uncompressedSize: uint64(content.len),
    localHeaderOffset: z.privateOffset,
    modTime: dosTime,
    modDate: dosDate,
    isDir: name.endsWith("/"))
  z.privateOffset += uint64(header.len + name.len + content.len)

proc close*(z: ZipWriter) =
  ## Writes the central directory and closes the archive file.
  if z.isNil or z.closed:
    return
  z.closed = true
  let cdOffset = z.privateOffset
  var cd = newStringOfCap(64 * 1024)
  for e in z.privateEntries:
    var h = newString(46)
    h[0] = char(CentralHeaderSig and 0xFF)
    h[1] = char((CentralHeaderSig shr 8) and 0xFF)
    h[2] = char((CentralHeaderSig shr 16) and 0xFF)
    h[3] = char((CentralHeaderSig shr 24) and 0xFF)
    var pos = 4
    h[pos .. pos + 1] = u16le((3'u16 shl 8) or ZipVersionNeeded); inc pos, 2 # made by (unix)
    h[pos .. pos + 1] = u16le(ZipVersionNeeded); inc pos, 2
    h[pos .. pos + 1] = u16le(0'u16); inc pos, 2                             # flags
    h[pos .. pos + 1] = u16le(uint16(e.`method`)); inc pos, 2
    h[pos .. pos + 1] = u16le(e.modTime); inc pos, 2
    h[pos .. pos + 1] = u16le(e.modDate); inc pos, 2
    h[pos .. pos + 3] = u32le(e.crc32); inc pos, 4
    h[pos .. pos + 3] = u32le(uint32(e.compressedSize)); inc pos, 4
    h[pos .. pos + 3] = u32le(uint32(e.uncompressedSize)); inc pos, 4
    h[pos .. pos + 1] = u16le(uint16(e.name.len)); inc pos, 2
    h[pos .. pos + 1] = u16le(0'u16); inc pos, 2                             # extra len
    h[pos .. pos + 1] = u16le(0'u16); inc pos, 2                             # comment len
    h[pos .. pos + 1] = u16le(0'u16); inc pos, 2                             # disk start
    h[pos .. pos + 1] = u16le(0'u16); inc pos, 2                             # internal attrs
    h[pos .. pos + 3] = u32le(0'u32); inc pos, 4                             # external attrs
    h[pos .. pos + 3] = u32le(uint32(e.localHeaderOffset)); inc pos, 4
    cd.add h
    cd.add e.name
  z.privateFile.write(cd)

  var eocd = newString(22)
  eocd[0] = char(EocdSig and 0xFF)
  eocd[1] = char((EocdSig shr 8) and 0xFF)
  eocd[2] = char((EocdSig shr 16) and 0xFF)
  eocd[3] = char((EocdSig shr 24) and 0xFF)
  var pos = 4
  eocd[pos .. pos + 1] = u16le(0'u16); inc pos, 2
  eocd[pos .. pos + 1] = u16le(0'u16); inc pos, 2
  eocd[pos .. pos + 1] = u16le(uint16(z.privateEntries.len)); inc pos, 2
  eocd[pos .. pos + 1] = u16le(uint16(z.privateEntries.len)); inc pos, 2
  eocd[pos .. pos + 3] = u32le(uint32(cd.len)); inc pos, 4
  eocd[pos .. pos + 3] = u32le(uint32(cdOffset)); inc pos, 4
  eocd[pos .. pos + 1] = u16le(0'u16)                                      # comment len
  z.privateFile.write(eocd)
  z.privateFile.close()

proc writeZip*(path: string, entries: openArray[tuple[name, content: string]]) =
  ## Convenience: writes all `entries` into a new zip archive at `path`.
  let z = newZipWriter(path)
  try:
    for (name, content) in entries:
      z.addEntry(name, content)
  finally:
    z.close()

# ---------------------------------------------------------------------------
# Reader
# ---------------------------------------------------------------------------

proc readZipEntries*(path: string): seq[ZipEntry] =
  ## Parses the central directory of the archive at `path`.
  if not fileExists(path):
    raise newException(ZipError, "zip archive not found: " & path)
  let f = open(path, fmRead)
  defer: f.close()
  let fileSize = int(getFileSize(path))
  if fileSize < 22:
    raise newException(ZipError, "not a valid zip archive (too small): " & path)

  # locate the end-of-central-directory record (scan backwards so that a
  # trailing archive comment is tolerated)
  const MaxComment = 65535
  let scanLen = min(fileSize, 22 + MaxComment)
  f.setFilePos(int64(fileSize - scanLen))
  var tail = newString(scanLen)
  discard f.readBuffer(addr tail[0], scanLen)
  var eocdPos = -1
  for i in countdown(scanLen - 22, 0):
    if rdU32(tail, i) == EocdSig:
      eocdPos = i
      break
  if eocdPos < 0:
    raise newException(ZipError, "not a valid zip archive (no EOCD): " & path)
  let commentLen = int(rdU16(tail, eocdPos + 20))
  if eocdPos + 22 + commentLen > scanLen:
    raise newException(ZipError, "not a valid zip archive (bad comment length): " & path)

  let entryCount = int(rdU16(tail, eocdPos + 10))
  let cdSize = rdU32(tail, eocdPos + 12)
  let cdOffset = rdU32(tail, eocdPos + 16)
  if int64(cdOffset) + int64(cdSize) > int64(fileSize):
    raise newException(ZipError, "not a valid zip archive (bad central directory): " & path)

  f.setFilePos(int64(cdOffset))
  var cd = newString(int(cdSize))
  if cd.len > 0:
    let n = f.readBuffer(addr cd[0], cd.len)
    if n != cd.len:
      raise newException(ZipError, "failed to read the central directory: " & path)

  var off = 0
  for i in 0 ..< entryCount:
    if off + 46 > cd.len or rdU32(cd, off) != CentralHeaderSig:
      raise newException(ZipError, "corrupted zip central directory: " & path)
    let meth = int(rdU16(cd, off + 10))
    let csize = uint64(rdU32(cd, off + 20))
    let usize = uint64(rdU32(cd, off + 24))
    let nameLen = int(rdU16(cd, off + 28))
    let extraLen = int(rdU16(cd, off + 30))
    let commentLen2 = int(rdU16(cd, off + 32))
    if off + 46 + nameLen + extraLen + commentLen2 > cd.len:
      raise newException(ZipError, "corrupted zip central directory: " & path)
    let name = cd.substr(off + 46, off + 46 + nameLen - 1)
    result.add ZipEntry(
      name: name,
      `method`: meth,
      crc32: rdU32(cd, off + 16),
      compressedSize: csize,
      uncompressedSize: usize,
      localHeaderOffset: uint64(rdU32(cd, off + 42)),
      modTime: rdU16(cd, off + 12),
      modDate: rdU16(cd, off + 14),
      isDir: name.endsWith("/"))
    off += 46 + nameLen + extraLen + commentLen2

proc readZipEntry*(f: File, e: ZipEntry,
                   maxUncompressedSize = MaxZipEntrySize): string =
  ## Reads and returns the content of `e` from the opened archive file `f`.
  ## Supports stored (0) and deflated (8) entries; encryption, zip64 and other
  ## compression methods raise `ZipError`. The uncompressed size is bounded by
  ## `maxUncompressedSize` (bomb guard) and the CRC-32 is verified.
  if e.`method` notin {ZipMethodStored, ZipMethodDeflate}:
    raise newException(ZipError,
      "zip entry uses unsupported compression method " & $e.`method` & ": " & e.name)
  if e.compressedSize > MaxUint32 or e.uncompressedSize > MaxUint32:
    raise newException(ZipError, "zip64 entries are not supported: " & e.name)
  if e.uncompressedSize > maxUncompressedSize:
    raise newException(ZipError,
      "zip entry uncompressed size exceeds the maximum allowed size (" &
      $maxUncompressedSize & " bytes): " & e.name)
  if e.`method` == ZipMethodStored and
      e.compressedSize != e.uncompressedSize:
    raise newException(ZipError,
      "corrupted stored zip entry (size mismatch): " & e.name)

  f.setFilePos(int64(e.localHeaderOffset))
  var header = newString(30)
  if f.readBuffer(addr header[0], 30) != 30:
    raise newException(ZipError, "corrupted zip entry header: " & e.name)
  if rdU32(header, 0) != LocalHeaderSig:
    raise newException(ZipError, "corrupted zip entry header: " & e.name)
  let flags = rdU16(header, 6)
  if (flags and 0x1'u16) != 0:
    raise newException(ZipError, "encrypted zip entries are not supported: " & e.name)
  let localMethod = int(rdU16(header, 8))
  if localMethod != e.`method`:
    raise newException(ZipError,
      "corrupted zip entry (header method mismatch): " & e.name)
  let nameLen = int(rdU16(header, 26))
  let extraLen = int(rdU16(header, 28))
  f.setFilePos(int64(e.localHeaderOffset) + 30 + int64(nameLen + extraLen))

  let size = int(e.compressedSize)
  var compressed = ""
  if size > 0:
    compressed = newString(size)
    if f.readBuffer(addr compressed[0], size) != size:
      raise newException(ZipError, "failed to read zip entry data: " & e.name)

  if e.`method` == ZipMethodStored:
    result = compressed
    if uint64(result.len) != e.uncompressedSize:
      raise newException(ZipError,
        "corrupted stored zip entry (size mismatch): " & e.name)
  else:
    let limit64 = min(e.uncompressedSize, maxUncompressedSize)
    let limit = int(limit64)
    try:
      result = inflateRaw(compressed, limit)
    except InflateError as ex:
      raise newException(ZipError,
        "failed to inflate zip entry " & e.name & ": " & ex.msg)
    if uint64(result.len) != e.uncompressedSize:
      raise newException(ZipError,
        "zip entry uncompressed size mismatch: " & e.name)
  if crc32(result) != e.crc32:
    raise newException(ZipError, "zip entry CRC-32 mismatch: " & e.name)

proc readZip*(path: string,
              maxUncompressedSize = MaxZipEntrySize): seq[tuple[name, content: string]] =
  ## Reads every entry of the archive into memory.
  let entries = readZipEntries(path)
  let f = open(path, fmRead)
  defer: f.close()
  for e in entries:
    result.add (e.name, readZipEntry(f, e, maxUncompressedSize))

proc extractZip*(zipPath, destDir: string,
                 maxUncompressedSize = MaxZipEntrySize) =
  ## Extracts the archive at `zipPath` into `destDir`.
  ##
  ## Entry names are sanitized with `zipSafePath` so that a malicious
  ## archive cannot write outside `destDir` (zip-slip protection). Each
  ## entry's uncompressed size is capped by `maxUncompressedSize`.
  let entries = readZipEntries(zipPath)
  createDir(destDir)
  let f = open(zipPath, fmRead)
  defer: f.close()
  for e in entries:
    let safe = zipSafePath(e.name)
    let target = destDir / safe
    if e.isDir:
      createDir(target)
      continue
    let parent = parentDir(target)
    if parent.len > 0:
      createDir(parent)
    let content = readZipEntry(f, e, maxUncompressedSize)
    writeFile(target, content)
