import std/[unittest, os, json, times, tables, sequtils, strutils]
import nimbase/core/[types, filesystem]
import nimbase/tools/s3
import fakes3

const TestRoot = "tmp/test_filesystem_root"

proc cleanRoot() =
  if dirExists(TestRoot):
    removeDir(TestRoot)

suite "filesystem: local storage":
  setup:
    cleanRoot()
  teardown:
    cleanRoot()

  test "newLocalFileSystem creates root directory":
    let fs = newLocalFileSystem(TestRoot)
    check dirExists(TestRoot)
    check fs.root == TestRoot

  test "upload, read, exists, size, overwrite, delete":
    let fs = newLocalFileSystem(TestRoot)
    check not fs.exists("col/rec/file.txt")

    fs.upload("hello world", "col/rec/file.txt")
    check fs.exists("col/rec/file.txt")
    check fs.read("col/rec/file.txt") == "hello world"
    check fs.size("col/rec/file.txt") == 11
    check fileExists(TestRoot / "col" / "rec" / "file.txt")

    # overwrite
    fs.upload("bye", "col/rec/file.txt")
    check fs.read("col/rec/file.txt") == "bye"
    check fs.size("col/rec/file.txt") == 3

    # binary content including NUL byte
    let binary = "a\x00b\xffc"
    fs.upload(binary, "bin/data.bin")
    check fs.read("bin/data.bin") == binary
    check fs.size("bin/data.bin") == binary.len

    # delete existing and missing (no error)
    fs.delete("col/rec/file.txt")
    check not fs.exists("col/rec/file.txt")
    fs.delete("col/rec/file.txt")
    fs.delete("does/not/exist.bin")

    expect IOError:
      discard fs.read("col/rec/file.txt")
    expect IOError:
      discard fs.size("col/rec/file.txt")

  test "list returns sorted relative keys filtered by prefix":
    let fs = newLocalFileSystem(TestRoot)
    fs.upload("1", "b.txt")
    fs.upload("2", "a/2.txt")
    fs.upload("3", "a/1.txt")
    fs.upload("4", "a/sub/3.txt")
    fs.upload("5", "other/x.txt")

    check fs.list("") == @["a/1.txt", "a/2.txt", "a/sub/3.txt", "b.txt", "other/x.txt"]
    check fs.list("a/") == @["a/1.txt", "a/2.txt", "a/sub/3.txt"]
    check fs.list("a/sub/") == @["a/sub/3.txt"]
    check fs.list("b") == @["b.txt"]
    check fs.list("missing/") == newSeq[string]()

  test "deletePrefix removes directories and filename prefixes":
    let fs = newLocalFileSystem(TestRoot)
    fs.upload("a", "col/rec/a.txt")
    fs.upload("b", "col/rec/b.txt")
    fs.upload("c", "col/rec2/c.txt")
    fs.upload("d", "other/d.txt")

    fs.deletePrefix("col/rec/")
    check not fs.exists("col/rec/a.txt")
    check not fs.exists("col/rec/b.txt")
    check fs.exists("col/rec2/c.txt")
    check fs.exists("other/d.txt")
    check not dirExists(TestRoot / "col" / "rec")

    fs.deletePrefix("other/")
    check fs.list("other/").len == 0
    check not dirExists(TestRoot / "other")

    # filename prefix without trailing slash
    fs.upload("x", "pre/file_one.txt")
    fs.upload("y", "pre/file_two.txt")
    fs.upload("z", "pre/other.txt")
    fs.deletePrefix("pre/file_")
    check fs.list("pre/") == @["pre/other.txt"]

    # missing prefix is a no-op; empty prefix is rejected
    fs.deletePrefix("missing/")
    expect ValueError:
      fs.deletePrefix("")

  test "deleteFileWithThumbs removes file and sibling thumbs directory":
    let fs = newLocalFileSystem(TestRoot)
    fs.upload("data", "col/rec/pic.png")
    fs.upload("thumb1", "col/rec/thumbs_pic.png/100x100_pic.png")
    fs.upload("thumb2", "col/rec/thumbs_pic.png/50x50t_pic.png")
    fs.upload("keep", "col/rec/other.png")
    fs.deleteFileWithThumbs("col/rec/pic.png")
    check not fs.exists("col/rec/pic.png")
    check not fs.exists("col/rec/thumbs_pic.png/100x100_pic.png")
    check not fs.exists("col/rec/thumbs_pic.png/50x50t_pic.png")
    check not dirExists(TestRoot / "col" / "rec" / "thumbs_pic.png")
    check fs.exists("col/rec/other.png")

    # missing file / empty path are safe no-ops
    fs.deleteFileWithThumbs("col/rec/missing.png")
    fs.deleteFileWithThumbs("")
    let nilFs: FileSystem = nil
    nilFs.deleteFileWithThumbs("x/y.png")

  test "localPath and base FileSystem defaults":
    let fs = newLocalFileSystem(TestRoot)
    check fs.localPath("col/rec/file.txt") == TestRoot / "col" / "rec" / "file.txt"

    let base: FileSystem = fs
    check base.localPath("col/rec/file.txt") == TestRoot / "col" / "rec" / "file.txt"
    check base.exists("col/rec/file.txt") == false
    check base.list("") == newSeq[string]()
    expect IOError:
      discard base.size("x")

    let plain = FileSystem()
    check plain.localPath("x") == ""
    check plain.exists("x") == false
    check plain.list("") == newSeq[string]()
    check plain.size("x") == 0
    plain.delete("x")
    plain.deletePrefix("x/")
    expect ValueError:
      plain.upload("x", "y")
    expect ValueError:
      discard plain.read("y")

  test "invalid keys are rejected (path traversal)":
    let fs = newLocalFileSystem(TestRoot)
    expect ValueError:
      fs.upload("x", "../evil.txt")
    expect ValueError:
      fs.upload("x", "/absolute.txt")
    expect ValueError:
      fs.upload("x", "")
    expect ValueError:
      discard fs.read("a/../../evil.txt")
    expect ValueError:
      discard fs.localPath("../evil.txt")
    expect ValueError:
      discard fs.list("../")

  test "recordFileKey formats collection/record/filename":
    let c = Collection(id: "col1234567890ab", name: "posts")
    let r = Record(collection: c, data: %*{"id": "rec1234567890ab"})
    check recordFileKey(r, "photo_abc.png") == "col1234567890ab/rec1234567890ab/photo_abc.png"
    let nilRecord: Record = nil
    check recordFileKey(nilRecord, "x") == ""

suite "filesystem: S3 escaping":
  test "escapeKey / unescapeKey mirror s3blob":
    check escapeKey("a\x01b") == "a__0x1__b"
    check escapeKey("../prefix") == "..__0x2f__prefix"
    check escapeKey("prefixA/../escape.txt") ==
      "prefixA/..__0x2f__escape.txt"
    check escapeKey("plain/key.txt") == "plain/key.txt"
    check unescapeKey("..__0x2f__prefixB/test") == "../prefixB/test"
    let raw = "a\x01/../b\x1f/c"
    check unescapeKey(escapeKey(raw)) == raw

  test "metadata keys and values mirror s3blob":
    check escapeMetadataKey("@test_meta_a") == "__0x40__test_meta_a"
    check escapeMetadataKey("a:b") == "a__0x3a__b"
    check escapeMetadataKey("a=b") == "a__0x3d__b"
    check escapeMetadataKey("a b/c") == "a%20b%2Fc"
    check escapeMetadataValue("@test") == "@test"
    check escapeMetadataValue("a b/c") == "a%20b%2Fc"
    check unescapeMetadataKey("__0x40__test_meta_a") == "@test_meta_a"
    check unescapeMetadataValue("a%20b%2Fc") == "a b/c"
    check unescapeMetadataKey(escapeMetadataKey("@:=")) == "@:="

suite "filesystem: S3 storage":
  var fake: FakeS3
  var fs: S3FileSystem

  setup:
    fake = startFakeS3()
    fs = newS3FileSystem("testbucket", "us-east-1",
      "http://127.0.0.1:" & $fake.port, "test_access", "test_secret", true)

  teardown:
    stopFakeS3(fake)

  test "upload, read, exists, size, attributes, overwrite, delete":
    check not fs.exists("col/rec/file.txt")
    fs.upload("hello world", "col/rec/file.txt")
    check fs.exists("col/rec/file.txt")
    check fs.read("col/rec/file.txt") == "hello world"
    check fs.size("col/rec/file.txt") == 11
    check fs.localPath("col/rec/file.txt") == ""
    let keys = fake.f3Keys()
    check keys == @["col/rec/file.txt"]
    check not keys.anyIt(it.startsWith("/"))
    let stored = fake.f3Get("col/rec/file.txt")
    check stored.found
    check stored.data == "hello world"
    check stored.contentType.startsWith("text/plain")

    let attrs = fs.attributes("col/rec/file.txt")
    check attrs.size == 11
    check attrs.modTime != default(Time)
    check attrs.contentType.startsWith("text/plain")

    # overwrite
    fs.upload("bye", "col/rec/file.txt")
    check fs.read("col/rec/file.txt") == "bye"
    check fs.size("col/rec/file.txt") == 3

    # binary content including NUL byte and high bytes
    let binary = "a\x00b\xffc"
    fs.upload(binary, "bin/data.bin")
    check fs.read("bin/data.bin") == binary
    check fs.size("bin/data.bin") == binary.len
    check fake.f3Get("bin/data.bin").data == binary

    # delete existing and missing (no error)
    fs.delete("col/rec/file.txt")
    check not fs.exists("col/rec/file.txt")
    fs.delete("col/rec/file.txt")
    fs.delete("does/not/exist.bin")

    expect IOError:
      discard fs.read("col/rec/file.txt")
    expect IOError:
      discard fs.size("col/rec/file.txt")
    expect IOError:
      discard fs.attributes("col/rec/file.txt")

  test "upload escapes keys and metadata":
    fs.upload("x", "weird/../name.txt")
    let keys = fake.f3Keys()
    check "weird/..__0x2f__name.txt" in keys
    check fs.exists("weird/../name.txt")
    check fs.read("weird/../name.txt") == "x"

    fs.putObjectWithMetadata("meta/file.txt", "data", "text/custom",
      @[("author", "a b"), ("@tag", "x:y")])
    let head = fs.client.headObject(escapeKey("meta/file.txt"))
    check head.contentType == "text/custom"
    var meta = initTable[string, string]()
    for (k, v) in head.metadata:
      meta[k] = v
    check meta["author"] == "a%20b"
    check meta["__0x40__tag"] == "x:y"

  test "list returns sorted relative keys filtered by prefix":
    fs.upload("1", "b.txt")
    fs.upload("2", "a/2.txt")
    fs.upload("3", "a/1.txt")
    fs.upload("4", "a/sub/3.txt")
    fs.upload("5", "other/x.txt")

    check fs.list("") == @["a/1.txt", "a/2.txt", "a/sub/3.txt", "b.txt",
                          "other/x.txt"]
    check fs.list("a/") == @["a/1.txt", "a/2.txt", "a/sub/3.txt"]
    check fs.list("a/sub/") == @["a/sub/3.txt"]
    check fs.list("b") == @["b.txt"]
    check fs.list("missing/") == newSeq[string]()

  test "deletePrefix removes matching objects":
    fs.upload("a", "col/rec/a.txt")
    fs.upload("b", "col/rec/b.txt")
    fs.upload("c", "col/rec2/c.txt")
    fs.upload("d", "other/d.txt")

    fs.deletePrefix("col/rec/")
    check not fs.exists("col/rec/a.txt")
    check not fs.exists("col/rec/b.txt")
    check fs.exists("col/rec2/c.txt")
    check fs.exists("other/d.txt")

    fs.deletePrefix("other/")
    check fs.list("other/").len == 0

    fs.upload("x", "pre/file_one.txt")
    fs.upload("y", "pre/file_two.txt")
    fs.upload("z", "pre/other.txt")
    fs.deletePrefix("pre/file_")
    check fs.list("pre/") == @["pre/other.txt"]

    fs.deletePrefix("missing/")
    expect ValueError:
      fs.deletePrefix("")

  test "deleteFileWithThumbs removes object and thumbs prefix":
    fs.upload("data", "col/rec/pic.png")
    fs.upload("thumb1", "col/rec/thumbs_pic.png/100x100_pic.png")
    fs.upload("thumb2", "col/rec/thumbs_pic.png/50x50t_pic.png")
    fs.upload("keep", "col/rec/other.png")
    fs.deleteFileWithThumbs("col/rec/pic.png")
    check not fs.exists("col/rec/pic.png")
    check not fs.exists("col/rec/thumbs_pic.png/100x100_pic.png")
    check not fs.exists("col/rec/thumbs_pic.png/50x50t_pic.png")
    check fs.exists("col/rec/other.png")

  test "leading slashes are stripped and empty keys are rejected":
    fs.upload("lead", "/col/rec/lead.txt")
    check fake.f3Keys() == @["col/rec/lead.txt"]
    check fs.read("/col/rec/lead.txt") == "lead"
    check fs.list("/col/") == @["col/rec/lead.txt"]
    expect ValueError:
      fs.upload("x", "")
    expect ValueError:
      discard fs.read("")
    expect ValueError:
      discard fs.list("/")
    expect ValueError:
      fs.deletePrefix("")
