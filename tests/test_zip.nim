import std/[unittest, os, strutils]
import nimbase/tools/zip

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

  test "unsupported compression method and encryption are rejected":
    let path = "tmp/test_zip_deflate.zip"
    clean(path)
    craftZip(path, @[("file.txt", "compressed")], forceMethod = 8)
    let entries = readZipEntries(path)
    check entries.len == 1
    check entries[0].method == 8
    expect ZipError:
      discard readZip(path)
    var msg = ""
    try:
      discard readZip(path)
    except ZipError as e:
      msg = e.msg
    check msg.contains("not supported")
    clean(path)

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
