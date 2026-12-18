import std/[unittest, os, strutils, osproc, sequtils]
import nimbase/tools/zip
import nimbase/tools/inflate

proc clean(path: string) =
  if fileExists(path): removeFile(path)
  if dirExists(path): removeDir(path)

## Handcrafts a zip archive from raw (name, content) pairs WITHOUT the
## writer's name validation, so that malformed/malicious archives can be
## tested (used only for the reader/extract guards below).
proc craftZip(path: string, entries: seq[tuple[name, content: string]],
              corruptCrc = false, forceMethod = -1) =
  var body = ""
  var cd = ""
  var offset = 0
  for (name, content) in entries:
    let crc = crc32(content)
    let meth = if forceMethod >= 0: forceMethod else: 0
    body.add "\x50\x4b\x03\x04"
    body.add chr(20) & chr(0)              # version needed
    body.add chr(0) & chr(0)               # flags
    body.add chr(meth) & chr(0)            # method
    body.add chr(0) & chr(0)               # time
    body.add chr(0) & chr(0)               # date
    let crcVal = if corruptCrc: crc xor 1'u32 else: crc
    for i in 0 ..< 4:
      body.add chr(int((crcVal shr uint32(8 * i)) and 0xFF))
    for v in [content.len, content.len]:
      for i in 0 ..< 4:
        body.add chr(int((uint32(v) shr uint32(8 * i)) and 0xFF))
    for v in [name.len, 0]:
      body.add chr(v and 0xFF) & chr((v shr 8) and 0xFF)
    body.add name
    body.add content

    cd.add "\x50\x4b\x01\x02"
    cd.add chr(20) & chr(0)                # version made by
    cd.add chr(20) & chr(0)                # version needed
    cd.add chr(0) & chr(0)                 # flags
    cd.add chr(meth) & chr(0)              # method
    cd.add chr(0) & chr(0)                 # time
    cd.add chr(0) & chr(0)                 # date
    for i in 0 ..< 4:
      cd.add chr(int((crcVal shr uint32(8 * i)) and 0xFF))
    for v in [content.len, content.len]:
      for i in 0 ..< 4:
        cd.add chr(int((uint32(v) shr uint32(8 * i)) and 0xFF))
    for v in [name.len, 0, 0, 0, 0]:
      cd.add chr(v and 0xFF) & chr((v shr 8) and 0xFF)
    cd.add chr(0) & chr(0) & chr(0) & chr(0)             # external attrs
    for i in 0 ..< 4:
      cd.add chr(int((uint32(offset) shr uint32(8 * i)) and 0xFF))
    cd.add name

    offset += 30 + name.len + content.len

  let cdOffset = body.len
  body.add cd
  body.add "\x50\x4b\x05\x06" & chr(0) & chr(0) & chr(0) & chr(0)
  body.add chr(entries.len and 0xFF) & chr((entries.len shr 8) and 0xFF)
  body.add chr(entries.len and 0xFF) & chr((entries.len shr 8) and 0xFF)
  for v in [cd.len, cdOffset]:
    for i in 0 ..< 4:
      body.add chr(int((uint32(v) shr uint32(8 * i)) and 0xFF))
  body.add chr(0) & chr(0)                 # comment length
  writeFile(path, body)

suite "zip":
  test "crc32 matches the reference CRC-32 values":
    check crc32("") == 0'u32
    check crc32("123456789") == 0xCBF43926'u32
    check crc32("hello") == 0x3610A686'u32
    check crc32("The quick brown fox jumps over the lazy dog") == 0x414FA339'u32
    let uni = "héllo 世界 🚀\n"
    check crc32(uni) == crc32(uni) # stable
    check crc32("a") != crc32("b")

  test "writer/reader round trip":
    let path = "tmp/test_zip_round.zip"
    clean(path)
    let entries = @[
      ("data.db", "fake sqlite contents"),
      ("", "empty name is invalid"), # replaced below
    ][0 .. 0] & @[
      ("storage/coll1/rec1/file_a.txt", "AAA"),
      ("storage/coll1/rec1/file_b.bin", "\0\1\2\xff" & repeat("x", 1000)),
      ("empty.txt", ""),
      ("deep/nested/dir/file.txt", "nested"),
    ]
    writeZip(path, entries)
    check fileExists(path)

    let readBack = readZip(path)
    check readBack.len == entries.len
    for i, (name, content) in entries:
      check readBack[i].name == name
      check readBack[i].content == content

    let meta = readZipEntries(path)
    check meta.len == entries.len
    check meta[0].name == "data.db"
    check meta[0].method == 0
    check meta[0].uncompressedSize == uint64("fake sqlite contents".len)
    check meta[0].compressedSize == meta[0].uncompressedSize
    check meta[0].crc32 == crc32("fake sqlite contents")
    check meta[0].localHeaderOffset == 0'u64
    check meta[1].localHeaderOffset > meta[0].localHeaderOffset
    clean(path)

  test "empty archive":
    let path = "tmp/test_zip_empty.zip"
    clean(path)
    var z = newZipWriter(path)
    z.close()
    z.close() # idempotent
    check readZip(path).len == 0
    let dest = "tmp/test_zip_empty_dest"
    clean(dest)
    extractZip(path, dest)
    check dirExists(dest)
    clean(path)
    clean(dest)

  test "addEntry after close raises and invalid names are rejected":
    let path = "tmp/test_zip_invalid.zip"
    clean(path)
    var z = newZipWriter(path)
    z.addEntry("ok.txt", "ok")
    z.close()
    expect ZipError:
      z.addEntry("late.txt", "x")
    z.close()
    clean(path)

    var z2 = newZipWriter(path)
    for bad in ["", "/abs.txt", "../up.txt", "a/../b.txt", "c:\\x.txt", "nul\0name"]:
      expect ZipError:
        z2.addEntry(bad, "x")
    z2.close()
    clean(path)

  test "extraction creates the directory tree":
    let path = "tmp/test_zip_extract.zip"
    let dest = "tmp/test_zip_extract_dest"
    clean(path)
    clean(dest)
    writeZip(path, @[
      ("docs/readme.md", "# hi"),
      ("docs/sub/deep.txt", "deep"),
      ("root.txt", "root"),
      ("docs/onlydir/", ""),
    ])
    extractZip(path, dest)
    check readFile(dest / "docs/readme.md") == "# hi"
    check readFile(dest / "docs/sub/deep.txt") == "deep"
    check readFile(dest / "root.txt") == "root"
    check dirExists(dest / "docs/onlydir")
    clean(path)
    clean(dest)

  test "zip-slip traversal entries are rejected":
    let path = "tmp/test_zip_slip.zip"
    let dest = "tmp/test_zip_slip_dest"
    clean(path)
    clean(dest)
    craftZip(path, @[("../evil.txt", "evil")])
    expect ZipError:
      extractZip(path, dest)
    check not fileExists("tmp/evil.txt")
    check not fileExists(dest / "../evil.txt")

    craftZip(path, @[("/etc/absolute.txt", "x")])
    expect ZipError:
      extractZip(path, dest)

    craftZip(path, @[("c:/windows.txt", "x")])
    expect ZipError:
      extractZip(path, dest)

    craftZip(path, @[("ok.txt", "ok"), ("a/../../up.txt", "x")])
    expect ZipError:
      extractZip(path, dest)
    check not fileExists("tmp/up.txt")
    clean(path)
    clean(dest)

  test "unsupported compression method and invalid deflate are rejected":
    let path = "tmp/test_zip_unsupported.zip"
    clean(path)
    craftZip(path, @[("file.txt", "compressed")], forceMethod = 99)
    let entries = readZipEntries(path)
    check entries.len == 1
    check entries[0].method == 99
    expect ZipError:
      discard readZip(path)
    var msg = ""
    try:
      discard readZip(path)
    except ZipError as e:
      msg = e.msg
    check msg.contains("unsupported compression method")
    clean(path)

    # method 8 with a bogus payload raises an inflate error (not "unsupported")
    craftZip(path, @[("file.txt", "not actually deflate")], forceMethod = 8)
    var dmsg = ""
    try:
      discard readZip(path)
    except ZipError as e:
      dmsg = e.msg
    check dmsg.contains("failed to inflate")
    clean(path)

  test "deflated zips produced by python3 zipfile are read and extracted":
    let path = "tmp/test_zip_py_deflate.zip"
    let expectedDir = "tmp/test_zip_py_expected"
    let dest = "tmp/test_zip_py_dest"
    clean(path)
    clean(dest)
    removeDir(expectedDir)
    createDir(expectedDir)
    createDir("tmp")
    let py = """
import os, random, sys, zipfile
out, exp = sys.argv[1], sys.argv[2]
rng = random.Random(12345)
random_data = bytes(rng.getrandbits(8) for _ in range(180000))
items = [
    ("empty.txt", b""),
    ("small.txt", b"hello deflated world"),
    ("repeat.txt", b"A" * 220000),
    ("random.bin", random_data),
    ("mixed.txt", (b"The quick brown fox jumps over the lazy dog\n" * 4000)),
    ("nested/dir/unicode.txt", "h\u00e9llo \u4e16\u754c".encode("utf-8")),
]
with zipfile.ZipFile(out, "w", compression=zipfile.ZIP_DEFLATED) as z:
    for name, data in items:
        z.writestr(name, data)
        target = os.path.join(exp, name)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        with open(target, "wb") as f:
            f.write(data)
"""
    let res = execCmdEx("python3 -c " & quoteShell(py) & " " &
      quoteShell(path) & " " & quoteShell(expectedDir))
    check res.exitCode == 0
    let entries = readZipEntries(path)
    check entries.len == 6
    var sawDeflated = false
    for e in entries:
      if e.method == 8:
        sawDeflated = true
    check sawDeflated

    let contents = readZip(path)
    check contents.len == 6
    for (name, content) in contents:
      check content == readFile(expectedDir / name)

    extractZip(path, dest)
    for (name, content) in contents:
      check readFile(dest / name) == content

    # CRC mismatch is detected on the deflated path too
    var raw = readFile(path)
    let cd = raw.find("PK\x01\x02")
    check cd >= 0
    raw[cd + 16] = char(ord(raw[cd + 16]) xor 1)
    let badPath = "tmp/test_zip_py_deflate_badcrc.zip"
    writeFile(badPath, raw)
    expect ZipError:
      discard readZip(badPath)
    clean(badPath)

    # bomb guard: entry metadata larger than the allowed limit is rejected
    let entries2 = readZipEntries(path)
    let bigEntry = entries2.filterIt(it.name == "repeat.txt")[0]
    let f = open(path, fmRead)
    defer: f.close()
    expect ZipError:
      discard readZipEntry(f, bigEntry, maxUncompressedSize = 1000)
    var fakeEntry = bigEntry
    fakeEntry.uncompressedSize = MaxZipEntrySize + 1
    expect ZipError:
      discard readZipEntry(f, fakeEntry)

    clean(path)
    clean(dest)
    removeDir(expectedDir)

  test "inflateRaw decodes stored, fixed and dynamic blocks and enforces limit":
    let dir = "tmp/test_zip_raw_inflate"
    removeDir(dir)
    createDir(dir)
    let py = """
import os, sys, zlib
d = sys.argv[1]
def raw(data, level=9, strategy=zlib.Z_DEFAULT_STRATEGY):
    c = zlib.compressobj(level, zlib.DEFLATED, -15, 8, strategy)
    return c.compress(data) + c.flush()
cases = {
    "stored": (b"stored block data " * 100, 0, zlib.Z_DEFAULT_STRATEGY),
    "fixed": (b"hello fixed huffman " * 50, 9, zlib.Z_FIXED),
    "dynamic": ((b"dynamic huffman block data " * 3000) + b"tail" * 50, 9, zlib.Z_DEFAULT_STRATEGY),
}
for name, (data, level, strategy) in cases.items():
    with open(os.path.join(d, name + ".raw"), "wb") as f:
        f.write(raw(data, level, strategy))
    with open(os.path.join(d, name + ".expected"), "wb") as f:
        f.write(data)
"""
    let res = execCmdEx("python3 -c " & quoteShell(py) & " " & quoteShell(dir))
    check res.exitCode == 0
    for name in ["stored", "fixed", "dynamic"]:
      let compressed = readFile(dir / name & ".raw")
      let expected = readFile(dir / name & ".expected")
      check inflateRaw(compressed) == expected
      expect InflateError:
        discard inflateRaw(compressed, maxOutputSize = 10)
    expect InflateError:
      discard inflateRaw("not deflate")
    removeDir(dir)

  test "CRC mismatch is detected":
    let path = "tmp/test_zip_crc.zip"
    clean(path)
    craftZip(path, @[("file.txt", "content")], corruptCrc = true)
    expect ZipError:
      discard readZip(path)
    clean(path)

  test "corrupted and missing archives raise":
    let path = "tmp/test_zip_corrupt.bin"
    clean(path)
    expect ZipError:
      discard readZipEntries("tmp/test_zip_missing_archive.zip")
    writeFile(path, "this is not a zip file at all........")
    expect ZipError:
      discard readZipEntries(path)
    clean(path)

  test "zipSafePath normalizes and validates":
    check zipSafePath("a/b/c.txt") == "a/b/c.txt"
    check zipSafePath("./a//b/") == "a/b"
    check zipSafePath("a\\b.txt") == "a/b.txt"
    for bad in ["", "..", "../x", "a/../..", "/x", "c:/x", "\0"]:
      expect ZipError:
        discard zipSafePath(bad)
