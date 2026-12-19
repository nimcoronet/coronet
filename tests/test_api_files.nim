import std/[unittest, os, json, strutils, options, asyncdispatch,
            asyncnet, net, base64]
import coronet/core/[types, app, collections, collections_db, records, tokens,
                      fields, filesystem]
import coronet/apis/[server, files, middlewares]
import coronet/tools/security
import fakes3

proc newTestApp(): App =
  let dir = "tmp/test_api_files"
  removeDir(dir)
  result = newApp(AppConfig(dataDir: dir))
  result.bootstrap()
  result.router.bindMw(loadAuthToken())
  result.router.bindMw(securityHeaders())
  let api = result.router.group("/api")
  result.bindFilesApi(api)

proc makeSuperuser(app: App, email = "admin@example.com"): Record =
  let c = app.findCollection(CollectionNameSuperusers)
  let r = newRecord(c)
  r.set(FieldNameEmail, newJString(email))
  r.setPassword("1234567890")
  saveRecord(app, r)
  r

proc makeUser(app: App, email = "user@example.com"): Record =
  let c = app.findCollection("users")
  let r = newRecord(c)
  r.set(FieldNameEmail, newJString(email))
  r.setPassword("1234567890")
  saveRecord(app, r)
  r

proc makeFileCollection(app: App, name: string, field = "doc",
                        protected = false,
                        listRule = some(""), viewRule = some(""),
                        thumbs: seq[string] = @[]): Collection =
  let c = newCollection(CollectionTypeBase, name)
  c.listRule = listRule
  c.viewRule = viewRule
  var ff = FileField(id: "file_" & field & "_" & name, name: field,
                     maxSelect: 1, protected: protected)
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

proc request(app: App; httpMethod: string; url: string; token = "";
             body = ""; headers: seq[(string, string)] = @[]): Response =
  var hs = headers
  if token.len > 0:
    hs.add(("Authorization", "Bearer " & token))
  testRequest(app, httpMethod, url, body, hs)

proc parseBody(res: Response): JsonNode = parseJson(res.body)

proc fileUrl(c: Collection, rec: Record, stored: string): string =
  "/api/files/" & c.name & "/" & rec.id & "/" & stored

proc pngDimensions(data: string): (int, int) =
  if data.len < 24 or not data.startsWith("\x89PNG\r\n\x1a\n"):
    return (0, 0)
  proc be32(s: string, off: int): int =
    (ord(s[off]) shl 24) or (ord(s[off + 1]) shl 16) or
      (ord(s[off + 2]) shl 8) or ord(s[off + 3])
  (be32(data, 16), be32(data, 20))

const TestPngBase64 =
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="

suite "files API":
  var app: App
  var su: Record
  var suToken: string
  var user1: Record
  var user2: Record
  var user1Token: string

  setup:
    app = newTestApp()
    su = makeSuperuser(app)
    suToken = newAuthToken(app, su)
    user1 = makeUser(app, "user1@example.com")
    user2 = makeUser(app, "user2@example.com")
    user1Token = newAuthToken(app, user1)

  teardown:
    app.close()
    removeDir("tmp/test_api_files")

  test "POST /api/files/token auth and token shape":
    var res = request(app, "POST", "/api/files/token")
    check res.status == 401
    var body = parseBody(res)
    check body["message"].str ==
      "The request requires valid record authorization token."
    check body["data"].kind == JObject and body["data"].len == 0

    var fired = 0
    app.onFileDownloadRequest.bindFn(proc (e: FileDownloadRequestEvent) =
      inc fired
      e.next())

    res = request(app, "POST", "/api/files/token", user1Token)
    check res.status == 200
    check fired == 0
    body = parseBody(res)
    check body.hasKey("token")
    let token = body["token"].str
    check token.len > 20
    let claims = parseUnverifiedJwt(token)
    check claims["type"].str == "file"
    check claims["id"].str == user1.id
    check claims["collectionId"].str == user1.collection.id
    let tokenRec = findRecordByToken(app, token, TokenTypeFile)
    check not tokenRec.isNil
    check tokenRec.id == user1.id
    check findRecordByToken(app, token, TokenTypeAuth).isNil

    res = request(app, "POST", "/api/files/token", suToken)
    check res.status == 200
    let suClaims = parseUnverifiedJwt(parseBody(res)["token"].str)
    check suClaims["id"].str == su.id
    check suClaims["type"].str == "file"

  test "GET download: missing resources, bytes, headers, download param, hook":
    let c = makeFileCollection(app, "docs")
    let (rec, stored) = uploadRecord(app, c, "doc", "hello.txt", "hello world")

    var fired = 0
    var hookRecordId = ""
    var hookField = ""
    var hookServedPath = ""
    var hookServedName = ""
    var hookCollection = ""
    app.onFileDownloadRequest.bindFn(proc (e: FileDownloadRequestEvent) =
      inc fired
      hookCollection = e.collection.name
      hookRecordId = e.record.id
      hookField = e.fileField.name
      hookServedPath = e.servedPath
      hookServedName = e.servedName
      e.next())

    var res = request(app, "GET", "/api/files/missing/" & rec.id & "/" & stored)
    check res.status == 404
    check parseBody(res)["message"].str == "Missing or invalid collection context."
    check parseBody(res)["data"].kind == JObject and parseBody(res)["data"].len == 0

    res = request(app, "GET", "/api/files/docs/missing/" & stored)
    check res.status == 404

    res = request(app, "GET", "/api/files/docs/" & rec.id & "/missing.txt")
    check res.status == 404
    check fired == 0

    res = request(app, "GET", fileUrl(c, rec, stored))
    check res.status == 200
    check res.body == "hello world"
    check fired == 1
    check hookCollection == "docs"
    check hookRecordId == rec.id
    check hookField == "doc"
    check hookServedName == stored
    check hookServedPath == c.id & "/" & rec.id & "/" & stored
    check res.headers["Content-Type"] == "text/plain; charset=utf-8"
    check res.headers["Content-Disposition"] ==
      "attachment; filename=\"" & stored & "\""
    check res.headers["Cache-Control"] ==
      "max-age=2592000, stale-while-revalidate=86400"
    check res.headers["Content-Security-Policy"] ==
      "default-src 'none'; media-src 'self'; style-src 'unsafe-inline'; sandbox"
    check not res.headers.hasKey("X-Frame-Options")
    check res.headers["X-Content-Type-Options"] == "nosniff"

    # ?download truthy values force attachment
    for val in ["1", "true", "TRUE", "t"]:
      res = request(app, "GET", fileUrl(c, rec, stored) & "?download=" & val)
      check res.status == 200
      check res.body == "hello world"
      check res.headers["Content-Disposition"] ==
        "attachment; filename=\"" & stored & "\""

    # false/invalid download values stay attachment for text/plain
    for val in ["0", "false", "invalid"]:
      res = request(app, "GET", fileUrl(c, rec, stored) & "?download=" & val)
      check res.status == 200
      check res.headers["Content-Disposition"] ==
        "attachment; filename=\"" & stored & "\""

    # hook can override served name
    app.onFileDownloadRequest.bindFn(proc (e: FileDownloadRequestEvent) =
      e.servedName = "renamed.txt"
      e.next())
    res = request(app, "GET", fileUrl(c, rec, stored))
    check res.status == 200
    check res.headers["Content-Disposition"] ==
      "attachment; filename=\"renamed.txt\""

  test "download rate limit applies the <collection>:file and *:file labels":
    let c = makeFileCollection(app, "ratedocs")
    let (rec, stored) = uploadRecord(app, c, "doc", "a.txt", "aaa")
    let url = "/api/files/ratedocs/" & rec.id & "/" & stored
    let o = makeFileCollection(app, "otherdocs")
    let (orec, ostored) = uploadRecord(app, o, "doc", "b.txt", "bbb")
    let ourl = "/api/files/otherdocs/" & orec.id & "/" & ostored
    app.settings["rateLimits"]["enabled"] = %true
    app.settings["rateLimits"]["rules"] = %*[
      {"label": "*:file", "maxRequests": 2, "duration": 60, "audience": ""},
      {"label": "ratedocs:file", "maxRequests": 100, "duration": 60, "audience": ""}]
    # otherdocs has no specific rule: the *:file wildcard applies
    check request(app, "GET", ourl).status == 200
    check request(app, "GET", ourl).status == 200
    check request(app, "GET", ourl).status == 429
    # ratedocs:file wins over the wildcard
    for i in 0 ..< 4:
      check request(app, "GET", url).status == 200

  test "Content-Type sniffing/overrides and inline/attachment disposition":
    let c = makeFileCollection(app, "mimes")

    let (binRec, binName) = uploadRecord(app, c, "doc", "data.bin",
      "\x00\x01\x02binary\xff", "application/octet-stream")
    var res = request(app, "GET", fileUrl(c, binRec, binName))
    check res.status == 200
    check res.body == "\x00\x01\x02binary\xff"
    check res.headers["Content-Type"] == "application/octet-stream"
    check res.headers["Content-Disposition"].startsWith("attachment; filename=")

    let pngBytes = "\x89PNG\r\n\x1a\nrest-of-image"
    let (pngRec, pngName) = uploadRecord(app, c, "doc", "img.png", pngBytes,
                                         "image/png")
    res = request(app, "GET", fileUrl(c, pngRec, pngName))
    check res.status == 200
    check res.body == pngBytes
    check res.headers["Content-Type"] == "image/png"
    check res.headers["Content-Disposition"].startsWith("inline; filename=")

    let (svgRec, svgName) = uploadRecord(app, c, "doc", "pic.svg",
      "<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>", "image/svg+xml")
    res = request(app, "GET", fileUrl(c, svgRec, svgName))
    check res.headers["Content-Type"] == "image/svg+xml"

    let (jsRec, jsName) = uploadRecord(app, c, "doc", "app.js",
      "console.log(1)", "text/javascript")
    res = request(app, "GET", fileUrl(c, jsRec, jsName))
    check res.headers["Content-Type"] == "text/javascript"
    check res.headers["Content-Disposition"].startsWith("attachment; filename=")

    let xlsxBytes = "PK\x03\x04fake-office"
    let (xlsxRec, xlsxName) = uploadRecord(app, c, "doc", "sheet.xlsx",
      xlsxBytes, "application/zip")
    res = request(app, "GET", fileUrl(c, xlsxRec, xlsxName))
    check res.headers["Content-Type"] ==
      "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    check res.headers["Content-Disposition"].startsWith("attachment; filename=")

    # invalid image data -> thumb generation fails and original is served
    var thumbHookName = ""
    app.onFileDownloadRequest.bindFn(proc (e: FileDownloadRequestEvent) =
      thumbHookName = e.servedName
      e.next())
    res = request(app, "GET", fileUrl(c, pngRec, pngName) & "?thumb=100x100")
    check res.status == 200
    check res.body == pngBytes
    check res.headers["Content-Type"] == "image/png"
    check res.headers["Content-Disposition"].startsWith("inline; filename=")
    check thumbHookName == pngName

  test "thumbnails: generation, cache, fallback and non-image":
    let c = makeFileCollection(app, "pics", thumbs = @["50x50t"])
    let pngBytes = decode(TestPngBase64)
    let (rec, stored) = uploadRecord(app, c, "doc", "pixel.png", pngBytes,
                                     "image/png")
    let url = fileUrl(c, rec, stored)
    var hookName = ""
    var hookPath = ""
    app.onFileDownloadRequest.bindFn(proc (e: FileDownloadRequestEvent) =
      hookName = e.servedName
      hookPath = e.servedPath
      e.next())

    let expected100 = c.id & "/" & rec.id & "/thumbs_" & stored &
                      "/100x100_" & stored
    check not app.filesystem.exists(expected100)

    # default thumb size 100x100
    var res = request(app, "GET", url & "?thumb=100x100")
    check res.status == 200
    check res.headers["Content-Type"] == "image/png"
    check res.headers["Content-Disposition"] ==
      "inline; filename=\"100x100_" & stored & "\""
    check hookName == "100x100_" & stored
    check hookPath == expected100
    check pngDimensions(res.body) == (100, 100)
    check app.filesystem.exists(expected100)
    let cached = app.filesystem.read(expected100)
    check cached == res.body

    # second request is served from the cached thumb
    res = request(app, "GET", url & "?thumb=100x100")
    check res.status == 200
    check res.body == cached

    # field-configured thumb 50x50t
    let expected50 = c.id & "/" & rec.id & "/thumbs_" & stored &
                     "/50x50t_" & stored
    res = request(app, "GET", url & "?thumb=50x50t")
    check res.status == 200
    check res.headers["Content-Type"] == "image/png"
    check res.headers["Content-Disposition"] ==
      "inline; filename=\"50x50t_" & stored & "\""
    check hookName == "50x50t_" & stored
    check hookPath == expected50
    check pngDimensions(res.body) == (50, 50)
    check app.filesystem.exists(expected50)

    # unsupported/invalid thumb size -> original file and name
    res = request(app, "GET", url & "?thumb=999x999")
    check res.status == 200
    check res.body == pngBytes
    check hookName == stored
    check hookPath == c.id & "/" & rec.id & "/" & stored
    check res.headers["Content-Disposition"] ==
      "inline; filename=\"" & stored & "\""

    # non-image file with a valid thumb size -> original file
    let (txtRec, txtStored) = uploadRecord(app, c, "doc", "note.txt",
                                           "hello thumb")
    res = request(app, "GET", fileUrl(c, txtRec, txtStored) & "?thumb=100x100")
    check res.status == 200
    check res.body == "hello thumb"
    check hookName == txtStored
    check res.headers["Content-Type"] == "text/plain; charset=utf-8"
    check not app.filesystem.exists(c.id & "/" & txtRec.id & "/thumbs_" &
                                    txtStored & "/100x100_" & txtStored)

  test "large files are served through stream":
    let c = makeFileCollection(app, "big")
    let big = "A".repeat(1200 * 1024)
    let (rec, stored) = uploadRecord(app, c, "doc", "big.txt", big)
    var fired = 0
    app.onFileDownloadRequest.bindFn(proc (e: FileDownloadRequestEvent) =
      inc fired
      e.next())

    let res = request(app, "GET", fileUrl(c, rec, stored))
    check res.status == 200
    check res.stream != nil
    check res.body.len == 0
    check fired == 1
    check res.headers["Content-Type"] == "text/plain; charset=utf-8"
    check res.headers["Content-Length"] == $big.len
    check res.headers["Cache-Control"] ==
      "max-age=2592000, stale-while-revalidate=86400"
    check res.headers["Content-Security-Policy"] ==
      "default-src 'none'; media-src 'self'; style-src 'unsafe-inline'; sandbox"

    # verify the stream callback emits the complete body over a real socket
    let port = block:
      let tmpSock = newSocket()
      tmpSock.bindAddr(Port(0), "127.0.0.1")
      let (_, p) = tmpSock.getLocalAddr()
      tmpSock.close()
      int(p)

    proc runLargeFileSocketTest(): Future[void] {.async.} =
      asyncCheck listenAndServe(app, "127.0.0.1:" & $port)
      await sleepAsync(120)
      var sock = newAsyncSocket(buffered = false)
      await sock.connect("127.0.0.1", Port(port))
      await sock.send("GET " & fileUrl(c, rec, stored) &
        " HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n")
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
          if received.len - sep >= big.len:
            break
      sock.close()
      let sep = received.find("\r\n\r\n")
      check sep >= 0
      let body = received[sep + 4 .. ^1]
      check body.len == big.len
      check body == big

    waitFor runLargeFileSocketTest()

  test "protected files require file token and ViewRule":
    let c = makeFileCollection(app, "priv", protected = true,
                               viewRule = some("@request.auth.id != ''"))
    let (rec, stored) = uploadRecord(app, c, "doc", "secret.txt", "top secret")
    let url = fileUrl(c, rec, stored)

    var fired = 0
    app.onFileDownloadRequest.bindFn(proc (e: FileDownloadRequestEvent) =
      inc fired
      e.next())

    # guest without token denied
    var res = request(app, "GET", url)
    check res.status == 404
    check fired == 0

    # invalid token denied
    res = request(app, "GET", url & "?token=not-a-token")
    check res.status == 404
    check fired == 0

    # auth token used in token param is wrong type
    res = request(app, "GET", url & "?token=" & user1Token)
    check res.status == 404

    # Authorization header alone does not unlock protected file
    res = request(app, "GET", url, user1Token)
    check res.status == 404
    check fired == 0

    # valid regular auth file token
    let userFileToken = parseBody(request(app, "POST", "/api/files/token",
      user1Token))["token"].str
    res = request(app, "GET", url & "?token=" & userFileToken)
    check res.status == 200
    check res.body == "top secret"
    check fired == 1

    # token from another user still passes when ViewRule allows any auth
    let user2FileToken = parseBody(request(app, "POST", "/api/files/token",
      newAuthToken(app, user2)))["token"].str
    res = request(app, "GET", url & "?token=" & user2FileToken)
    check res.status == 200
    check fired == 2

    # superuser valid token
    let suFileToken = parseBody(request(app, "POST", "/api/files/token",
      suToken))["token"].str
    let suFileToken2 = parseBody(request(app, "POST", "/api/files/token",
      suToken))["token"].str
    res = request(app, "GET", url & "?token=" & suFileToken)
    check res.status == 200
    check fired == 3

    # guest with public viewRule (empty string)
    c.viewRule = some("")
    saveCollection(app, c)
    res = request(app, "GET", url)
    check res.status == 200
    check fired == 4

    # restricted ViewRule
    c.viewRule = some("@request.auth.verified = true")
    saveCollection(app, c)
    res = request(app, "GET", url & "?token=" & userFileToken)
    check res.status == 404
    user1.set(FieldNameVerified, newJBool(true))
    saveRecord(app, user1)
    # token still valid (tokenKey unchanged)
    res = request(app, "GET", url & "?token=" & userFileToken)
    check res.status == 200

    # superuser IP whitelist applies to file tokens
    c.viewRule = some("@request.auth.id != ''")
    saveCollection(app, c)
    app.settings["superuserIPs"] = %*["0.0.0.0"]
    res = request(app, "GET", url & "?token=" & suFileToken2)
    check res.status == 404
    app.settings["superuserIPs"] = %*["127.0.0.1"]
    res = request(app, "GET", url & "?token=" & suFileToken2)
    check res.status == 200

    # non-protected collection ignores token completely
    let pub = makeFileCollection(app, "pub", protected = false,
                                 viewRule = none(string))
    let (pubRec, pubName) = uploadRecord(app, pub, "doc", "public.txt", "pub")
    res = request(app, "GET", fileUrl(pub, pubRec, pubName))
    check res.status == 200
    check res.body == "pub"

suite "files API with S3 storage":
  var app: App
  var fake: FakeS3
  var su: Record
  var suToken: string

  setup:
    fake = startFakeS3()
    app = newTestApp()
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
    su = makeSuperuser(app)
    suToken = newAuthToken(app, su)

  teardown:
    stopFakeS3(fake)
    app.close()
    removeDir("tmp/test_api_files")

  test "upload, download, thumbs and delete go through S3 only":
    let c = makeFileCollection(app, "pics", thumbs = @["50x50t"])
    let pngBytes = decode(TestPngBase64)
    let (rec, stored) = uploadRecord(app, c, "doc", "pixel.png", pngBytes,
                                     "image/png")
    let key = c.id & "/" & rec.id & "/" & stored
    check fake.f3Exists(key)
    check fake.f3Get(key).data == pngBytes
    check not fileExists(app.dataPath("storage", key))
    for k in fake.f3Keys():
      check not k.startsWith("/")

    # download
    var res = request(app, "GET", fileUrl(c, rec, stored))
    check res.status == 200
    check res.body == pngBytes
    check res.headers["Content-Type"] == "image/png"
    check res.headers["Content-Disposition"].startsWith("inline; filename=")

    # thumbnail: generated, uploaded to S3 and served from there
    let thumbKey = c.id & "/" & rec.id & "/thumbs_" & stored &
                   "/100x100_" & stored
    check not fake.f3Exists(thumbKey)
    res = request(app, "GET", fileUrl(c, rec, stored) & "?thumb=100x100")
    check res.status == 200
    check res.headers["Content-Type"] == "image/png"
    check res.headers["Content-Disposition"] ==
      "inline; filename=\"100x100_" & stored & "\""
    check pngDimensions(res.body) == (100, 100)
    check fake.f3Exists(thumbKey)
    check fake.f3Get(thumbKey).data == res.body
    check not fileExists(app.dataPath("storage", thumbKey))

    # second request is served from the cached S3 thumb
    res = request(app, "GET", fileUrl(c, rec, stored) & "?thumb=100x100")
    check res.status == 200
    check pngDimensions(res.body) == (100, 100)

    # deleting the record removes the file and its thumbs prefix from S3
    deleteRecord(app, rec)
    check not fake.f3Exists(key)
    check not fake.f3Exists(thumbKey)
    for k in fake.f3Keys():
      check not k.startsWith(c.id & "/" & rec.id & "/")

  test "large record files are read from S3":
    let c = makeFileCollection(app, "bigs")
    let big = "B".repeat(1200 * 1024)
    let (rec, stored) = uploadRecord(app, c, "doc", "big.txt", big)
    let key = c.id & "/" & rec.id & "/" & stored
    check fake.f3Exists(key)
    check fake.f3Get(key).data.len == big.len
    let res = request(app, "GET", fileUrl(c, rec, stored))
    check res.status == 200
    check res.stream != nil
    check res.headers["Content-Length"] == $big.len
    check not fileExists(app.dataPath("storage", key))

suite "onFileTokenRequest hook":
  test "fires with the auth record and can replace the token":
    let dir = "tmp/test_file_token_hook"
    removeDir(dir)
    let app = newApp(AppConfig(dataDir: dir))
    app.bootstrap()
    app.router.bindMw(loadAuthToken())
    bindFilesApi(app, app.router.group("/api"))
    let su = newRecord(app.findCollection(CollectionNameSuperusers))
    su.set("email", %"tok@example.com")
    su.setPassword("1234567890")
    app.saveRecord(su)
    var seen = ""
    app.onFileTokenRequest.tagged(CollectionNameSuperusers).bindFn(proc (e: FileTokenRequestEvent) =
      seen = e.record.id & "|" & $(e.token.len > 0)
      e.token = "replaced"
      e.next())
    let res = app.testRequest("POST", "/api/files/token",
      headers = {"Authorization": newAuthToken(app, su)})
    check res.status == 200
    check parseJson(res.body)["token"].getStr == "replaced"
    check seen == su.id & "|true"
    # guests: 401 and the hook does not run
    seen = ""
    check app.testRequest("POST", "/api/files/token").status == 401
    check seen == ""
    app.close()
    removeDir(dir)
