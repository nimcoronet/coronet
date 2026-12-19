## Opt-in integration test against a real S3-compatible bucket (e.g. R2).
##
## Everything is driven through the HTTP API against a fresh app. The bucket
## is assumed to be shared, so every object created lives under a random
## collection/record namespace or a random backup name and is removed at the
## end; the test fails if any object it created is still listed.
##
## Required env:
##   CORONET_TEST_S3_ENDPOINT  CORONET_TEST_S3_BUCKET
##   CORONET_TEST_S3_ACCESS_KEY  CORONET_TEST_S3_SECRET
## Optional env:
##   CORONET_TEST_S3_REGION (default "auto")
##   CORONET_TEST_S3_FORCE_PATH_STYLE (default "true")
##
## Credentials are never printed.

import std/[unittest, os, json, strutils, base64, asyncdispatch,
            asyncnet, net]
import coronet/core/[types, app, records, collections, collections_db,
                    tokens, filesystem]
import coronet/apis/base
import coronet/tools/security

const
  EndpointEnv = "CORONET_TEST_S3_ENDPOINT"
  BucketEnv = "CORONET_TEST_S3_BUCKET"
  AccessKeyEnv = "CORONET_TEST_S3_ACCESS_KEY"
  SecretEnv = "CORONET_TEST_S3_SECRET"
  RegionEnv = "CORONET_TEST_S3_REGION"
  ForcePathStyleEnv = "CORONET_TEST_S3_FORCE_PATH_STYLE"

  TestPngBase64 =
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
  MpBoundary = "----CoronetRealS3Boundary7f3a9c"
  MpHeader = "multipart/form-data; boundary=" & MpBoundary

let endpoint = getEnv(EndpointEnv)
let bucket = getEnv(BucketEnv)
let accessKey = getEnv(AccessKeyEnv)
let secret = getEnv(SecretEnv)

if endpoint.len == 0 or bucket.len == 0 or accessKey.len == 0 or
   secret.len == 0:
  echo "SKIP: real S3 env not set"
  quit(0)

let regionRaw = getEnv(RegionEnv)
let region = if regionRaw.len > 0: regionRaw else: "auto"

proc parseForcePathStyle(raw: string): bool =
  let v = raw.strip().toLowerAscii
  if v.len == 0:
    return true
  v notin ["0", "false", "no", "off"]

let forcePathStyle = parseForcePathStyle(getEnv(ForcePathStyleEnv))

type
  StepFailure = object of CatchableError
  UploadPart = object
    fieldName, filename, contentType, content: string
  FetchedResponse = object
    status: int
    headers: seq[(string, string)]
    body: string

proc failStep(step, detail: string) {.noreturn.} =
  raise newException(StepFailure, step & ": " & detail)

proc expectStatus(step: string, res: Response, want: int) =
  if res.status != want:
    var detail = "expected HTTP " & $want & ", got " & $res.status
    if res.body.len > 0:
      var b = res.body
      if b.len > 4000:
        b = b[0 ..< 4000] & "..."
      detail.add "; body: " & b
    failStep(step, detail)

proc bodyJson(step: string, res: Response): JsonNode =
  try:
    result = parseJson(res.body)
  except CatchableError:
    failStep(step, "response is not valid JSON: " & res.body)

proc hval(res: Response, key: string): string =
  if res.headers.isNil or not res.headers.hasKey(key):
    return ""
  res.headers.getOrDefault(key).toString

proc api(app: App, httpMethod = "", url = "", token = "", body = "",
         headers: seq[(string, string)] = @[]): Response =
  var hs = headers
  if token.len > 0:
    hs.add(("Authorization", "Bearer " & token))
  testRequest(app, httpMethod, url, body, hs)

proc pctEncode(s: string): string =
  ## Percent-encodes a single URL path segment or query value.
  const hex = "0123456789ABCDEF"
  for ch in s:
    let c = ord(ch)
    if (c >= ord('A') and c <= ord('Z')) or
       (c >= ord('a') and c <= ord('z')) or
       (c >= ord('0') and c <= ord('9')) or c in [ord('-'), ord('_'), ord('.'), ord('~')]:
      result.add ch
    else:
      result.add '%'
      result.add hex[(c shr 4) and 0xF]
      result.add hex[c and 0xF]

proc multipartBody(files: seq[UploadPart]): string =
  for f in files:
    result.add "--" & MpBoundary & "\r\n"
    result.add "Content-Disposition: form-data; name=\"" & f.fieldName &
      "\"; filename=\"" & f.filename & "\"\r\n"
    result.add "Content-Type: " & f.contentType & "\r\n\r\n"
    result.add f.content
    result.add "\r\n"
  result.add "--" & MpBoundary & "--\r\n"

proc makeSuperuser(app: App): Record =
  let c = app.findCollection(CollectionNameSuperusers)
  result = newRecord(c)
  result.set(FieldNameEmail, newJString("reals3-admin@example.com"))
  result.setPassword("1234567890")
  saveRecord(app, result)

proc filePath(collectionName, recordId, stored: string): string =
  "/api/files/" & pctEncode(collectionName) & "/" & pctEncode(recordId) &
    "/" & pctEncode(stored)

proc uploadRecord(step: string, app: App, collectionName, fieldName,
                  filename, contentType, content, suToken: string):
                  tuple[recordId, stored: string] =
  let body = multipartBody(@[UploadPart(fieldName: fieldName,
    filename: filename, contentType: contentType, content: content)])
  let res = api(app, "POST", "/api/collections/" & pctEncode(collectionName) &
    "/records", suToken, body, @[("Content-Type", MpHeader)])
  expectStatus(step, res, 200)
  let js = bodyJson(step, res)
  let recordId = if js.kind == JObject and js.hasKey("id"): js["id"].str else: ""
  let stored = if js.kind == JObject and js.hasKey(fieldName):
      js[fieldName].str else: ""
  if recordId.len == 0 or stored.len == 0:
    failStep(step, "record response is missing id or stored filename: " & res.body)
  (recordId, stored)

proc pngDimensions(data: string): (int, int) =
  if data.len < 24 or not data.startsWith("\x89PNG\r\n\x1a\n"):
    return (0, 0)
  proc be32(s: string, off: int): int =
    (ord(s[off]) shl 24) or (ord(s[off + 1]) shl 16) or
      (ord(s[off + 2]) shl 8) or ord(s[off + 3])
  (be32(data, 16), be32(data, 20))

proc fetchViaLocalSocket(app: App, urlPath: string): FetchedResponse =
  ## Serves the app on an ephemeral 127.0.0.1 port and fetches `urlPath`
  ## over a real socket. Needed for >1 MiB downloads because `testRequest`
  ## does not run stream callbacks.
  let probe = newSocket()
  probe.setSockOpt(OptReuseAddr, true)
  probe.bindAddr(Port(0), "127.0.0.1")
  let (_, p) = probe.getLocalAddr()
  probe.close()
  let port = int(p)

  proc runFetch(): Future[FetchedResponse] {.async.} =
    asyncCheck listenAndServe(app, "127.0.0.1:" & $port)
    await sleepAsync(200)
    var sock = newAsyncSocket(buffered = false)
    await sock.connect("127.0.0.1", Port(port))
    await sock.send("GET " & urlPath & " HTTP/1.1\r\nHost: 127.0.0.1:" &
      $port & "\r\nConnection: close\r\n\r\n")
    var raw = ""
    while true:
      let fut = sock.recv(65536)
      let ok = await withTimeout(fut, 30_000)
      if not ok:
        sock.close()
        raise newException(IOError, "timed out reading the response")
      let chunk = fut.read()
      if chunk.len == 0:
        break
      raw.add chunk
    sock.close()
    let sep = raw.find("\r\n\r\n")
    if sep < 0:
      raise newException(IOError, "malformed HTTP response from local server")
    let head = raw[0 ..< sep]
    let lines = head.split("\r\n")
    let parts = if lines.len > 0: lines[0].split(' ') else: @[]
    if parts.len < 2:
      raise newException(IOError, "invalid HTTP status line")
    try:
      result.status = parseInt(parts[1])
    except CatchableError:
      raise newException(IOError, "invalid HTTP status code")
    for i in 1 ..< lines.len:
      let ci = lines[i].find(':')
      if ci > 0:
        result.headers.add (lines[i][0 ..< ci].toLowerAscii,
          lines[i][ci + 1 .. ^1].strip())
    result.body = raw[sep + 4 .. ^1]

  waitFor runFetch()

proc cleanupBucket(app: App, collectionId, backupPrefix: string) =
  var problems: seq[string] = @[]

  proc deleteAndVerify(fs: FileSystem, prefix, label: string) =
    var keys: seq[string] = @[]
    try:
      keys = fs.list(prefix)
    except CatchableError as e:
      problems.add label & " list failed: " & e.msg
      return
    for key in keys:
      try:
        fs.delete(key)
      except CatchableError as e:
        problems.add label & " delete \"" & key & "\" failed: " & e.msg
    var remaining: seq[string] = @[]
    for attempt in 0 ..< 10:
      try:
        remaining = fs.list(prefix)
      except CatchableError as e:
        problems.add label & " verify list failed: " & e.msg
        return
      if remaining.len == 0:
        break
      if attempt < 9:
        sleep(100)
    if remaining.len > 0:
      problems.add label & " leftover keys: " & remaining.join(", ")

  if collectionId.len > 0:
    let fs = app.filesystem
    if fs.isNil:
      problems.add "app.filesystem is nil"
    else:
      deleteAndVerify(fs, collectionId & "/", "record storage")

  if backupPrefix.len > 0:
    try:
      let bfs = app.newBackupsFilesystem()
      if bfs.isNil:
        problems.add "backups filesystem is nil"
      else:
        deleteAndVerify(bfs, backupPrefix, "backups")
    except CatchableError as e:
      problems.add "backups filesystem error: " & e.msg

  if problems.len > 0:
    failStep("7: cleanup", problems.join("; "))

suite "real S3 integration":
  test "records, files, thumbnails and backups against the configured bucket":
    let runId = randomStringWithAlphabet(8,
      "abcdefghijklmnopqrstuvwxyz0123456789")
    let dataDir = "tmp/test_real_s3_" & runId
    let collectionName = "reals3docs"
    let backupPrefix = "reals3_" & runId
    let backupName = backupPrefix & ".zip"

    removeDir(dataDir)
    var app = newApp(AppConfig(dataDir: dataDir))
    var collectionId = ""
    var failure = ""
    var currentStep = "setup"

    try:
      app.bootstrap()
      app.registerApiRoutes()
      let su = makeSuperuser(app)
      let suToken = newAuthToken(app, su)

      # ------------------------------------------------------------------
      currentStep = "setup: PATCH /api/settings"
      let s3Config = %*{
        "enabled": true,
        "bucket": bucket,
        "region": region,
        "endpoint": endpoint,
        "accessKey": accessKey,
        "secret": secret,
        "forcePathStyle": forcePathStyle
      }
      let settingsBody = %*{"s3": s3Config, "backups": {"s3": s3Config}}
      let patchRes = api(app, "PATCH", "/api/settings", suToken, $settingsBody)
      expectStatus(currentStep, patchRes, 200)

      # ------------------------------------------------------------------
      currentStep = "1: POST /api/settings/test/s3"
      for fsName in ["storage", "backups"]:
        let step = currentStep & " (" & fsName & ")"
        let res = api(app, "POST", "/api/settings/test/s3", suToken,
          $(%*{"filesystem": fsName}))
        expectStatus(step, res, 204)

      # ------------------------------------------------------------------
      currentStep = "2: create collection"
      let colPayload = %*{
        "name": collectionName,
        "type": "base",
        "listRule": "",
        "viewRule": "@request.auth.id != ''",
        "createRule": "",
        "updateRule": "",
        "deleteRule": "",
        "fields": [
          {"name": "doc", "type": "file", "maxSelect": 1,
           "maxSize": 20 * 1024 * 1024, "thumbs": ["10x10"]},
          {"name": "secret", "type": "file", "maxSelect": 1,
           "maxSize": 1024 * 1024, "protected": true}
        ]
      }
      let colRes = api(app, "POST", "/api/collections", suToken, $colPayload)
      expectStatus(currentStep, colRes, 200)
      let colJson = bodyJson(currentStep, colRes)
      collectionId = colJson["id"].str
      if collectionId.len == 0:
        failStep(currentStep, "collection response has no id: " & colRes.body)

      # ------------------------------------------------------------------
      # Small text upload/download + Range + If-Modified-Since
      let smallText = "0123456789abcdefghijklmnopqrstuvwxyz"
      currentStep = "2: upload/download small text"
      let (smallRecId, smallStored) = uploadRecord(currentStep, app,
        collectionName, "doc", "small.txt", "text/plain", smallText, suToken)
      let smallKey = collectionId & "/" & smallRecId & "/" & smallStored
      if not app.filesystem.exists(smallKey):
        failStep(currentStep, "uploaded object not found in bucket: " & smallKey)
      let smallUrl = filePath(collectionName, smallRecId, smallStored)

      var res = api(app, "GET", smallUrl)
      expectStatus("2: download small text", res, 200)
      if res.body != smallText:
        failStep("2: download small text", "downloaded bytes differ (" &
          $res.body.len & " bytes)")
      let lastModified = hval(res, "Last-Modified")
      if lastModified.len == 0:
        failStep("2: download small text", "missing Last-Modified header")

      currentStep = "2: Range bytes=10-19"
      res = api(app, "GET", smallUrl, headers = @[("Range", "bytes=10-19")])
      expectStatus(currentStep, res, 206)
      if res.body != smallText[10 .. 19]:
        failStep(currentStep, "range body mismatch: got \"" & res.body & "\"")
      if hval(res, "Content-Range") != "bytes 10-19/" & $smallText.len:
        failStep(currentStep, "unexpected Content-Range: \"" &
          hval(res, "Content-Range") & "\"")

      currentStep = "2: If-Modified-Since -> 304"
      res = api(app, "GET", smallUrl,
        headers = @[("If-Modified-Since", lastModified)])
      expectStatus(currentStep, res, 304)
      if res.body.len != 0:
        failStep(currentStep, "304 response has a body")

      # PNG upload/download + thumbnail
      currentStep = "2: upload/download PNG"
      let pngBytes = decode(TestPngBase64)
      let (pngRecId, pngStored) = uploadRecord(currentStep, app,
        collectionName, "doc", "pixel.png", "image/png", pngBytes, suToken)
      let pngKey = collectionId & "/" & pngRecId & "/" & pngStored
      if not app.filesystem.exists(pngKey):
        failStep(currentStep, "uploaded PNG not found in bucket: " & pngKey)
      let pngUrl = filePath(collectionName, pngRecId, pngStored)
      res = api(app, "GET", pngUrl)
      expectStatus("2: download PNG", res, 200)
      if res.body != pngBytes:
        failStep("2: download PNG", "downloaded PNG bytes differ")

      currentStep = "2: PNG thumbnail ?thumb=10x10"
      res = api(app, "GET", pngUrl & "?thumb=10x10")
      expectStatus(currentStep, res, 200)
      if hval(res, "Content-Type") != "image/png":
        failStep(currentStep, "unexpected thumbnail Content-Type: \"" &
          hval(res, "Content-Type") & "\"")
      if not res.body.startsWith("\x89PNG\r\n\x1a\n"):
        failStep(currentStep, "thumbnail is not a PNG")
      if pngDimensions(res.body) != (10, 10):
        failStep(currentStep, "thumbnail dimensions are " &
          $pngDimensions(res.body) & ", expected (10, 10)")
      let thumbKey = collectionId & "/" & pngRecId & "/thumbs_" & pngStored &
        "/10x10_" & pngStored
      if not app.filesystem.exists(thumbKey):
        failStep(currentStep, "generated thumbnail not found in bucket: " & thumbKey)

      # ~6 MiB binary upload/download (multipart upload on S3)
      currentStep = "2: upload/download ~6 MiB binary"
      const BigSize = 6 * 1024 * 1024
      var blockBytes = newString(251)
      for i in 0 ..< blockBytes.len:
        blockBytes[i] = char(i)
      let bigData = blockBytes.repeat(BigSize div blockBytes.len) &
        blockBytes[0 ..< (BigSize mod blockBytes.len)]
      let (bigRecId, bigStored) = uploadRecord(currentStep, app,
        collectionName, "doc", "large.bin", "application/octet-stream",
        bigData, suToken)
      let bigKey = collectionId & "/" & bigRecId & "/" & bigStored
      if not app.filesystem.exists(bigKey):
        failStep(currentStep, "uploaded big file not found in bucket: " & bigKey)
      let bigUrl = filePath(collectionName, bigRecId, bigStored)
      let bigFetched = fetchViaLocalSocket(app, bigUrl)
      if bigFetched.status != 200:
        failStep(currentStep, "expected HTTP 200, got " & $bigFetched.status)
      if bigFetched.body.len != bigData.len:
        failStep(currentStep, "downloaded length " & $bigFetched.body.len &
          " != uploaded length " & $bigData.len)
      if bigFetched.body != bigData:
        failStep(currentStep, "downloaded big file bytes differ")

      # Protected file with a file token
      currentStep = "2: protected file with file token"
      let secretContent = "protected s3 payload"
      let (secretRecId, secretStored) = uploadRecord(currentStep, app,
        collectionName, "secret", "secret.txt", "text/plain", secretContent,
        suToken)
      let secretKey = collectionId & "/" & secretRecId & "/" & secretStored
      if not app.filesystem.exists(secretKey):
        failStep(currentStep, "uploaded protected file not found: " & secretKey)
      let secretUrl = filePath(collectionName, secretRecId, secretStored)
      res = api(app, "GET", secretUrl)
      if res.status != 404:
        expectStatus("2: protected file without token", res, 404)
      let tokRes = api(app, "POST", "/api/files/token", suToken)
      expectStatus("2: protected file token", tokRes, 200)
      let fileToken = bodyJson("2: protected file token", tokRes)["token"].str
      if fileToken.len == 0:
        failStep("2: protected file token", "empty file token")
      res = api(app, "GET", secretUrl & "?token=" & pctEncode(fileToken))
      expectStatus("2: protected file with token", res, 200)
      if res.body != secretContent:
        failStep("2: protected file with token", "downloaded bytes differ")

      # ------------------------------------------------------------------
      currentStep = "3: space/unicode filename round trip"
      let unicodeFilename = "naïve file (1).txt"
      let unicodeContent = "space and unicode filename content\n"
      let (uniRecId, uniStored) = uploadRecord(currentStep, app,
        collectionName, "doc", unicodeFilename, "text/plain", unicodeContent,
        suToken)
      let uniKey = collectionId & "/" & uniRecId & "/" & uniStored
      if not app.filesystem.exists(uniKey):
        failStep(currentStep, "uploaded unicode-named file not found: " & uniKey)
      res = api(app, "GET", filePath(collectionName, uniRecId, uniStored))
      expectStatus(currentStep, res, 200)
      if res.body != unicodeContent:
        failStep(currentStep, "downloaded unicode filename content differs")

      # ------------------------------------------------------------------
      currentStep = "4: update record replacing a file"
      let replacement = "replacement file contents 1234567890"
      let updateBody = multipartBody(@[UploadPart(fieldName: "doc",
        filename: "replacement.txt", contentType: "text/plain",
        content: replacement)])
      res = api(app, "PATCH", "/api/collections/" & pctEncode(collectionName) &
        "/records/" & pctEncode(smallRecId), suToken, updateBody,
        @[("Content-Type", MpHeader)])
      expectStatus(currentStep, res, 200)
      let updated = bodyJson(currentStep, res)
      let newStored = if updated.kind == JObject and updated.hasKey("doc"):
          updated["doc"].str else: ""
      if newStored.len == 0 or newStored == smallStored:
        failStep(currentStep, "record was not updated with a new file: " &
          res.body)
      let newKey = collectionId & "/" & smallRecId & "/" & newStored
      if app.filesystem.exists(smallKey):
        failStep(currentStep, "old object still exists in bucket: " & smallKey)
      if not app.filesystem.exists(newKey):
        failStep(currentStep, "new object missing from bucket: " & newKey)
      res = api(app, "GET", filePath(collectionName, smallRecId, newStored))
      expectStatus(currentStep, res, 200)
      if res.body != replacement:
        failStep(currentStep, "downloaded replacement bytes differ")

      # ------------------------------------------------------------------
      currentStep = "5: delete record removes its objects"
      res = api(app, "DELETE", "/api/collections/" & pctEncode(collectionName) &
        "/records/" & pctEncode(pngRecId), suToken)
      expectStatus(currentStep, res, 204)
      if app.filesystem.exists(pngKey):
        failStep(currentStep, "deleted record object still exists: " & pngKey)
      if app.filesystem.exists(thumbKey):
        failStep(currentStep, "deleted record thumbnail still exists: " & thumbKey)
      let recPrefix = collectionId & "/" & pngRecId & "/"
      let leftover = app.filesystem.list(recPrefix)
      if leftover.len > 0:
        failStep(currentStep, "objects left under record prefix: " &
          leftover.join(", "))

      # ------------------------------------------------------------------
      currentStep = "6: backups with backups.s3"
      res = api(app, "POST", "/api/backups", suToken,
        $(%*{"name": backupName}))
      expectStatus("6: create backup", res, 204)
      if not app.newBackupsFilesystem().exists(backupName):
        failStep("6: create backup", "backup object missing from bucket")
      res = api(app, "GET", "/api/backups", suToken)
      expectStatus("6: list backups", res, 200)
      let listed = bodyJson("6: list backups", res)
      if listed.kind != JArray:
        failStep("6: list backups", "list response is not an array: " & res.body)
      var foundBackup = false
      var backupSize = 0
      for item in listed.elems:
        if item.kind == JObject and item.hasKey("key") and
           item["key"].kind == JString and item["key"].str == backupName:
          foundBackup = true
          if item.hasKey("size"):
            backupSize = item["size"].getInt
      if not foundBackup:
        failStep("6: list backups", "created backup not listed: " & res.body)
      if backupSize <= 0:
        failStep("6: list backups", "listed backup size is not positive")

      let backupTokRes = api(app, "POST", "/api/files/token", suToken)
      expectStatus("6: backup file token", backupTokRes, 200)
      let backupFileToken = bodyJson("6: backup file token", backupTokRes)["token"].str
      if backupFileToken.len == 0:
        failStep("6: backup file token", "empty file token")
      res = api(app, "GET", "/api/backups/" & pctEncode(backupName) &
        "?token=" & pctEncode(backupFileToken))
      expectStatus("6: download backup", res, 200)
      if not res.body.startsWith("PK"):
        failStep("6: download backup", "backup is not a zip (starts with \"" &
          res.body[0 ..< min(4, res.body.len)] & "\")")
      if res.body.len <= 4:
        failStep("6: download backup", "backup is too small (" &
          $res.body.len & " bytes)")

      res = api(app, "DELETE", "/api/backups/" & pctEncode(backupName), suToken)
      expectStatus("6: delete backup", res, 204)
      if app.newBackupsFilesystem().exists(backupName):
        failStep("6: delete backup", "backup object still exists after delete")
      res = api(app, "GET", "/api/backups", suToken)
      expectStatus("6: list backups after delete", res, 200)
      let listedAfter = bodyJson("6: list backups after delete", res)
      if listedAfter.kind == JArray:
        for item in listedAfter.elems:
          if item.kind == JObject and item.hasKey("key") and
             item["key"].kind == JString and item["key"].str == backupName:
            failStep("6: list backups after delete",
              "deleted backup still appears in list")

      # ------------------------------------------------------------------
      currentStep = "7: cleanup"
      cleanupBucket(app, collectionId, backupPrefix)

    except StepFailure as e:
      failure = e.msg
    except CatchableError as e:
      if failure.len == 0:
        failure = currentStep & ": unexpected error: " & e.msg
    finally:
      # Safety cleanup even after an earlier failure; on success this just
      # re-lists both namespaces and confirms they are empty.
      try:
        if not app.isNil and not app.db.isNil:
          cleanupBucket(app, collectionId, backupPrefix)
      except CatchableError as e:
        if failure.len == 0:
          failure = "7: cleanup: " & e.msg
        else:
          failure.add "; cleanup also failed: " & e.msg
      if not app.isNil:
        app.close()
      removeDir(dataDir)

    if failure.len > 0:
      echo "REAL S3 TEST FAILED: ", failure
      check false
