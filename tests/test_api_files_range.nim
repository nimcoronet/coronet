import std/[unittest, os, json, strutils, asyncdispatch, asyncnet, base64,
            net, httpcore]
import std/httpclient except Response, Request, HttpHeaders
import coronet/core/[types, app, collections, collections_db, records, tokens,
                      fields, filesystem]
import coronet/apis/[server, files, middlewares]
import coronet/tools/[security, servecontent, s3]
import fakes3

proc newTestApp(dir: string): App =
  removeDir(dir)
  result = newApp(AppConfig(dataDir: dir))
  result.bootstrap()
  result.router.bindMw(loadAuthToken())
  result.router.bindMw(securityHeaders())
  let api = result.router.group("/api")
  result.bindFilesApi(api)

proc makeFileCollection(app: App, name: string, field = "doc",
                        thumbs: seq[string] = @[]): Collection =
  let c = newCollection(CollectionTypeBase, name)
  c.listRule = some("")
  c.viewRule = some("")
  var ff = FileField(id: "file_" & field & "_" & name, name: field,
                     maxSelect: 1, protected: false)
  ff.thumbs = thumbs
  c.fields.add ff
  saveCollection(app, c)
  c

proc uploadRecord(app: App, c: Collection, field, filename, content: string,
                  contentType = "text/plain"): tuple[rec: Record, stored: string] =
  let rec = newRecord(c)
  rec.addNewFiles(field, @[UploadedFile(fieldName: field, filename: filename,
                                        contentType: contentType,
                                        content: content)])
  saveRecord(app, rec)
  (rec, rec.getString(field))

proc request(app: App; httpMethod, url: string;
             headers: seq[(string, string)] = @[]): Response =
  testRequest(app, httpMethod, url, "", headers)

proc fileUrl(c: Collection, rec: Record, stored: string): string =
  "/api/files/" & c.name & "/" & rec.id & "/" & stored

proc hval(res: Response, key: string): string =
  if not res.headers.hasKey(key): ""
  else: res.headers.getOrDefault(key).toString

proc pngDimensions(data: string): (int, int) =
  if data.len < 24 or not data.startsWith("\x89PNG\r\n\x1a\n"):
    return (0, 0)
  proc be32(s: string, off: int): int =
    (ord(s[off]) shl 24) or (ord(s[off + 1]) shl 16) or
      (ord(s[off + 2]) shl 8) or ord(s[off + 3])
  (be32(data, 16), be32(data, 20))

const TestPngBase64 =
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="

suite "files API Range / conditional requests (local)":
  const dir = "tmp/test_api_files_range"
  var app: App
  var col: Collection
  var rec: Record
  var stored: string
  var url: string
  var lastModified: string
  const content = "abcdefghijklmnopqrstuvwxyz"

  setup:
    app = newTestApp(dir)
    col = makeFileCollection(app, "docs")
    (rec, stored) = uploadRecord(app, col, "doc", "hello.txt", content)
    url = fileUrl(col, rec, stored)
    let attrs = app.filesystem.attributes(col.id & "/" & rec.id & "/" & stored)
    lastModified = formatHttpTime(attrs.modTime)

  teardown:
    app.close()
    removeDir(dir)

  test "200 response headers and content sniffing":
    let res = request(app, "GET", url)
    check res.status == 200
    check res.body == content
    check hval(res, "Accept-Ranges") == "bytes"
    check hval(res, "Last-Modified") == lastModified
    check lastModified.endsWith(" GMT")
    check hval(res, "Content-Length") == $content.len
    check hval(res, "Content-Type") == "text/plain; charset=utf-8"
    check hval(res, "Content-Disposition") ==
      "attachment; filename=\"" & stored & "\""
    check hval(res, "Cache-Control") ==
      "max-age=2592000, stale-while-revalidate=86400"
    check hval(res, "Content-Security-Policy") ==
      "default-src 'none'; media-src 'self'; style-src 'unsafe-inline'; sandbox"
    check not res.headers.hasKey("X-Frame-Options")
    check not res.headers.hasKey("Content-Range")

  test "single byte ranges (closed, open, suffix, clamped)":
    var res = request(app, "GET", url, @[("Range", "bytes=0-4")])
    check res.status == 206
    check res.body == "abcde"
    check hval(res, "Content-Range") == "bytes 0-4/26"
    check hval(res, "Content-Length") == "5"
    check hval(res, "Accept-Ranges") == "bytes"
    check hval(res, "Content-Type") == "text/plain; charset=utf-8"
    check hval(res, "Last-Modified") == lastModified

    res = request(app, "HEAD", url, @[("Range", "bytes=0-4")])
    check res.status == 206
    check res.body == ""
    check hval(res, "Content-Length") == "5"
    check hval(res, "Content-Range") == "bytes 0-4/26"

    res = request(app, "GET", url, @[("Range", "bytes=20-")])
    check res.status == 206
    check res.body == "uvwxyz"
    check hval(res, "Content-Range") == "bytes 20-25/26"

    res = request(app, "GET", url, @[("Range", "bytes=20-100")])
    check res.status == 206
    check res.body == "uvwxyz"
    check hval(res, "Content-Range") == "bytes 20-25/26"

    res = request(app, "GET", url, @[("Range", "bytes=-5")])
    check res.status == 206
    check res.body == "vwxyz"
    check hval(res, "Content-Range") == "bytes 21-25/26"

    res = request(app, "GET", url, @[("Range", "bytes=-100")])
    check res.status == 206
    check res.body == content
    check hval(res, "Content-Range") == "bytes 0-25/26"

  test "multiple ranges -> multipart/byteranges":
    let res = request(app, "GET", url,
                      @[("Range", "bytes=0-1,4-6")])
    check res.status == 206
    let ct = hval(res, "Content-Type")
    check ct.startsWith("multipart/byteranges; boundary=")
    let boundary = ct.split("boundary=")[1]
    check boundary.len == 60
    check hval(res, "Content-Length") == $res.body.len
    check hval(res, "Accept-Ranges") == "bytes"
    check not res.headers.hasKey("Content-Range")
    let expected = buildMultipartBody(
      @[ByteRange(start: 0, length: 2), ByteRange(start: 4, length: 3)],
      26, "text/plain; charset=utf-8", boundary, content)
    check res.body == expected
    check "Content-Range: bytes 0-1/26\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nab" in res.body
    check "Content-Range: bytes 4-6/26\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nefg" in res.body

    # ranges whose total length exceeds the file are ignored -> full 200
    let ignored = request(app, "GET", url,
                          @[("Range", "bytes=0-20,10-25")])
    check ignored.status == 200
    check ignored.body == content
    check hval(ignored, "Content-Length") == "26"
    check not ignored.headers.hasKey("Content-Range")

  test "unsatisfiable and malformed ranges -> 416":
    var res = request(app, "GET", url, @[("Range", "bytes=100-200")])
    check res.status == 416
    check res.body == "invalid range: failed to overlap\n"
    check hval(res, "Content-Range") == "bytes */26"
    check hval(res, "Content-Type") == "text/plain; charset=utf-8"
    check hval(res, "Content-Length") == "33"
    check hval(res, "X-Content-Type-Options") == "nosniff"
    check hval(res, "Content-Disposition").startsWith("attachment; filename=")
    check hval(res, "Content-Security-Policy").len > 0
    check not res.headers.hasKey("Cache-Control")
    check not res.headers.hasKey("Last-Modified")
    check not res.headers.hasKey("Accept-Ranges")

    for h in ["bytes=abc", "items=0-5", "bytes=5-4", "bytes=0-1,abc"]:
      res = request(app, "GET", url, @[("Range", h)])
      check res.status == 416
      check res.body == "invalid range\n"
      check hval(res, "Content-Length") == "14"
      check not res.headers.hasKey("Content-Range")
      check not res.headers.hasKey("Cache-Control")
      check not res.headers.hasKey("Last-Modified")

  test "conditional requests: If-Modified-Since / If-Unmodified-Since":
    var res = request(app, "GET", url,
                      @[("If-Modified-Since", lastModified)])
    check res.status == 304
    check res.body == ""
    check not res.headers.hasKey("Content-Type")
    check not res.headers.hasKey("Content-Length")
    check not res.headers.hasKey("Accept-Ranges")
    check hval(res, "Last-Modified") == lastModified
    check hval(res, "Content-Disposition").len > 0
    check hval(res, "Cache-Control").len > 0
    check hval(res, "Content-Security-Policy").len > 0

    res = request(app, "GET", url,
                  @[("If-Modified-Since", "Thu, 01 Jan 1970 00:00:01 GMT")])
    check res.status == 200
    check res.body == content
    check hval(res, "Accept-Ranges") == "bytes"

    res = request(app, "GET", url,
                  @[("If-Unmodified-Since", "Thu, 01 Jan 1970 00:00:01 GMT")])
    check res.status == 412
    check res.body == ""
    check hval(res, "Content-Length") == "0"
    check hval(res, "Content-Type") == "text/plain; charset=utf-8"
    check hval(res, "Last-Modified") == lastModified
    check hval(res, "Cache-Control").len > 0
    check not res.headers.hasKey("Accept-Ranges")

    res = request(app, "GET", url,
                  @[("If-Unmodified-Since", lastModified)])
    check res.status == 200
    check res.body == content

  test "conditional requests: If-Match / If-None-Match":
    var res = request(app, "GET", url, @[("If-Match", "*")])
    check res.status == 200
    res = request(app, "GET", url, @[("If-Match", "\"abc\"")])
    check res.status == 412
    check res.body == ""

    res = request(app, "GET", url, @[("If-None-Match", "*")])
    check res.status == 304
    check res.body == ""
    check not res.headers.hasKey("Content-Type")
    check not res.headers.hasKey("Content-Length")
    res = request(app, "GET", url, @[("If-None-Match", "\"abc\"")])
    check res.status == 200
    check res.body == content

    # If-Match present overrides If-Unmodified-Since
    res = request(app, "GET", url, @[
      ("If-Match", "*"),
      ("If-Unmodified-Since", "Thu, 01 Jan 1970 00:00:01 GMT")])
    check res.status == 200

  test "If-Range":
    var res = request(app, "GET", url, @[
      ("Range", "bytes=0-4"), ("If-Range", lastModified)])
    check res.status == 206
    check res.body == "abcde"
    check hval(res, "Content-Range") == "bytes 0-4/26"

    res = request(app, "GET", url, @[
      ("Range", "bytes=0-4"),
      ("If-Range", "Thu, 01 Jan 1970 00:00:01 GMT")])
    check res.status == 200
    check res.body == content
    check hval(res, "Content-Length") == "26"
    check not res.headers.hasKey("Content-Range")

    res = request(app, "GET", url, @[
      ("Range", "bytes=0-4"), ("If-Range", "\"abc\"")])
    check res.status == 200
    check res.body == content

  test "thumbnails use the same range/conditional handling":
    let (prec, pstored) = uploadRecord(app, col, "doc", "pixel.png",
                                       decode(TestPngBase64), "image/png")
    let turl = fileUrl(col, prec, pstored) & "?thumb=100x100"
    var full = request(app, "GET", turl)
    check full.status == 200
    check full.headers["Content-Type"].toString == "image/png"
    check pngDimensions(full.body) == (100, 100)
    check hval(full, "Accept-Ranges") == "bytes"
    let lmod = hval(full, "Last-Modified")
    check lmod.len > 0
    let total = full.body.len

    var res = request(app, "GET", turl,
                      @[("Range", "bytes=0-7")])
    check res.status == 206
    check res.body == full.body[0 ..< 8]
    check res.body.startsWith("\x89PNG\r\n\x1a\n")
    check hval(res, "Content-Type") == "image/png"
    check hval(res, "Content-Range") == "bytes 0-7/" & $total
    check hval(res, "Content-Disposition") ==
      "inline; filename=\"100x100_" & pstored & "\""

    res = request(app, "GET", turl,
                  @[("If-Modified-Since", lmod)])
    check res.status == 304
    check not res.headers.hasKey("Content-Type")

suite "files API Range streaming over a real socket (local)":
  const dir = "tmp/test_api_files_range_stream"
  test "large range is streamed from disk in chunks":
    let app = newTestApp(dir)
    defer:
      app.close()
      removeDir(dir)
    let c = makeFileCollection(app, "big")
    var big = newString(1200 * 1024)
    for i in 0 ..< big.len:
      big[i] = char(ord('a') + (i mod 26))
    let (rec, stored) = uploadRecord(app, c, "doc", "big.txt", big)
    let url = fileUrl(c, rec, stored)

    # in-process: streaming responses have no body yet, headers are complete
    let rangeStart = 1000
    let rangeEnd = 1100999
    let rangeLen = rangeEnd - rangeStart + 1
    let res = request(app, "GET", url, @[
      ("Range", "bytes=" & $rangeStart & "-" & $rangeEnd)])
    check res.status == 206
    check res.stream != nil
    check res.body.len == 0
    check hval(res, "Content-Length") == $rangeLen
    check hval(res, "Content-Range") ==
      "bytes " & $rangeStart & "-" & $rangeEnd & "/" & $big.len
    check hval(res, "Accept-Ranges") == "bytes"
    check hval(res, "Content-Type") == "text/plain; charset=utf-8"

    let port = block:
      let tmpSock = newSocket()
      tmpSock.bindAddr(Port(0), "127.0.0.1")
      let (_, p) = tmpSock.getLocalAddr()
      tmpSock.close()
      int(p)

    proc runRangeSocketTest(): Future[void] {.async.} =
      asyncCheck listenAndServe(app, "127.0.0.1:" & $port)
      await sleepAsync(120)
      var sock = newAsyncSocket(buffered = false)
      await sock.connect("127.0.0.1", Port(port))
      await sock.send("GET " & url & " HTTP/1.1\r\nHost: 127.0.0.1\r\n" &
        "Range: bytes=" & $rangeStart & "-" & $rangeEnd &
        "\r\nConnection: close\r\n\r\n")
      var received = ""
      let watch = sleepAsync(5000)
      while not watch.finished:
        var fut = sock.recv(65536)
        let ok = await withTimeout(fut, 100)
        if not ok:
          continue
        var data = ""
        try:
          data = fut.read()
        except CatchableError:
          break
        if data.len == 0:
          break
        received.add data
        if "\r\n\r\n" in received:
          let sep = received.find("\r\n\r\n") + 4
          if received.len - sep >= rangeLen:
            break
      sock.close()
      let sep = received.find("\r\n\r\n")
      check sep >= 0
      let head = received[0 ..< sep]
      let body = received[sep + 4 .. ^1]
      check head.startsWith("HTTP/1.1 206")
      let lowerHead = head.toLowerAscii
      check "content-range: bytes " & $rangeStart & "-" & $rangeEnd & "/" &
        $big.len in lowerHead
      check "content-length: " & $rangeLen in lowerHead
      check body.len == rangeLen
      check body == big[rangeStart .. rangeEnd]

    waitFor runRangeSocketTest()

suite "files API Range with S3 storage":
  const dir = "tmp/test_api_files_range_s3"
  test "ranged request sends Range to S3 and serves 206":
    let fake = startFakeS3()
    defer: stopFakeS3(fake)
    let app = newTestApp(dir)
    defer:
      app.close()
      removeDir(dir)
    app.settings["s3"] = %*{
      "enabled": true,
      "bucket": "testbucket",
      "region": "us-east-1",
      "endpoint": "http://127.0.0.1:" & $fake.port,
      "accessKey": "test_access",
      "secret": "test_secret",
      "forcePathStyle": true
    }
    app.filesystem = newFilesystem(app)
    check app.filesystem of S3FileSystem
    let c = makeFileCollection(app, "s3docs")
    let data = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
    let (rec, stored) = uploadRecord(app, c, "doc", "data.txt", data)
    let url = fileUrl(c, rec, stored)

    # Wrap the S3 transport to record the Range headers sent to the fake S3.
    let client = S3FileSystem(app.filesystem).client
    var rangesSent: seq[string] = @[]
    client.transport = proc (req: S3Request): S3Response {.closure.} =
      let rng = getHeader(req.headers, "range")
      if rng.len > 0:
        rangesSent.add rng
      let http = newHttpClient(timeout = 5000)
      defer: http.close()
      var h = newHttpHeaders()
      for (k, v) in req.headers:
        h[k] = v
      let meth =
        case req.httpMethod
        of "GET": HttpGet
        of "HEAD": HttpHead
        of "PUT": HttpPut
        of "DELETE": HttpDelete
        of "POST": HttpPost
        else: HttpGet
      let resp = http.request(req.url, meth, req.body, h)
      result.status =
        try: resp.status[0 .. 2].parseInt
        except CatchableError: 0
      for (k, v) in resp.headers.pairs:
        result.headers.add (k.toLowerAscii, v)
      result.body = if meth == HttpHead: "" else: resp.body

    let res = request(app, "GET", url, @[("Range", "bytes=10-19")])
    check res.status == 206
    check res.body == data[10 .. 19]
    check hval(res, "Content-Range") == "bytes 10-19/" & $data.len
    check hval(res, "Content-Length") == "10"
    check hval(res, "Accept-Ranges") == "bytes"
    check hval(res, "Last-Modified").len > 0
    check "bytes=10-19" in rangesSent

    # conditional request against S3
    let lm = hval(res, "Last-Modified")
    let res304 = request(app, "GET", url,
                         @[("If-Modified-Since", lm)])
    check res304.status == 304
    check res304.body == ""
    check not res304.headers.hasKey("Content-Type")
