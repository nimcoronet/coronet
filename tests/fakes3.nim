## A small in-process S3-compatible server for the tests and manual checks.
##
## It listens on 127.0.0.1 (auto-assigned port when 0), keeps the objects in
## memory and supports the operations needed by nimbase's S3 client:
## GetObject, HeadObject, PutObject (single and multipart upload),
## DeleteObject, CopyObject and ListObjectsV2 (prefix, delimiter,
## start-after, max-keys and continuation). Errors use the S3 XML error
## format.
##
## Path style addressing only ("http://127.0.0.1:<port>/<bucket>/<key>").
##
## Every request is verified against the SigV4 signature recomputed by
## `nimbase/tools/s3`'s own signer for the configured key pair; a mismatch
## answers 403 `SignatureDoesNotMatch` and bumps the `sigFailures` counter
## (see `f3SigFailures`).
##
## The server runs in a background thread; the object store lives inside
## that thread and is controlled through channels (`f3Put`, `f3Get`,
## `f3Keys`, ...), so no GC-allocated state is shared across threads.

import std/[algorithm, net, selectors, strutils, tables, times]
from std/typedthreads import Thread, createThread, joinThread

import nimbase/tools/s3

# ---------------------------------------------------------------------------
# control protocol (main thread <-> server thread)
# ---------------------------------------------------------------------------

type
  FakeS3Cmd* = enum
    fcReady       ## internal: the server reports the bound port
    fcPut         ## preload/replace an object
    fcGet         ## fetch an object's data
    fcExists      ## check a key
    fcDelete      ## remove a key
    fcKeys        ## all stored keys (sorted)
    fcClear       ## remove all objects and uploads
    fcSigFailures ## number of rejected signatures so far
    fcStop        ## stop the server

  FakeMsg* = object
    cmd*: FakeS3Cmd
    key*: string
    data*: string
    contentType*: string
    metadata*: seq[(string, string)]
    found*: bool
    keys*: seq[string]
    num*: int

  FakeS3* = ref object
    ## Handle to a running fake server; the state itself lives in the thread.
    port*: int
    accessKey*: string
    secretKey*: string
    region*: string
    thread*: Thread[FakeS3ThreadArg]

  FakeS3ThreadArg = object
    port*: int
    accessKey*: string
    secretKey*: string
    region*: string

var
  gFakeCmd: Channel[FakeMsg]
  gFakeReply: Channel[FakeMsg]
  gFakeChansOpen = false

proc ensureChannels() =
  if not gFakeChansOpen:
    gFakeCmd.open()
    gFakeReply.open()
    gFakeChansOpen = true

# ---------------------------------------------------------------------------
# server state (lives entirely inside the server thread)
# ---------------------------------------------------------------------------

type
  FakeObj = object
    data: string
    etag: string
    lastModified: Time
    contentType: string
    metadata: seq[(string, string)]

  FakeUpload = object
    key: string
    parts: Table[int, tuple[data: string, etag: string]]

  FakeResp = tuple[status: int, headers: seq[(string, string)], body: string]

const
  FakeS3RequestId = "fake-s3-request-id"
  XmlProlog = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"

proc md5Quoted(data: string): string =
  ## The quoted ETag for `data`. Real S3 uses MD5 here, but the value is
  ## opaque to the client, so a stable sha256 hex digest is good enough for
  ## the fake (and avoids the deprecated std/md5).
  "\"" & sha256Hex(data) & "\""

proc errorResp(status: int, code, message: string, resource = ""): FakeResp =
  var body = XmlProlog & "<Error><Code>" & xmlEscapeText(code) &
      "</Code><Message>" & xmlEscapeText(message) & "</Message><RequestId>" &
      FakeS3RequestId & "</RequestId>"
  if resource.len > 0:
    body.add "<Resource>" & xmlEscapeText(resource) & "</Resource>"
  body.add "</Error>"
  (status, @[("content-type", "application/xml")], body)

proc iso8601(t: Time): string =
  format(t.utc, "yyyy-MM-dd'T'HH:mm:ss'.'fff'Z'")

proc objectGetHeaders(obj: FakeObj): seq[(string, string)] =
  result = @[
    ("etag", obj.etag),
    ("last-modified", format(obj.lastModified.utc, Rfc1123Layout)),
    ("content-type", obj.contentType),
    ("content-length", $obj.data.len),
  ]
  for (k, v) in obj.metadata.items:
    result.add ("x-amz-meta-" & k, v)

# ---------------------------------------------------------------------------
# ListObjectsV2
# ---------------------------------------------------------------------------

type
  ListEntryKind = enum lekContent, lekPrefix
  ListEntry = object
    kind: ListEntryKind
    name: string          ## the key, or the common prefix
    obj: FakeObj          ## only for lekContent

proc buildListEntries(objects: Table[string, FakeObj], prefix, delimiter,
                      startAfter: string): seq[ListEntry] =
  ## The merged, sorted sequence of content entries and common prefixes for
  ## the given filters.
  var keys: seq[string] = @[]
  for k in objects.keys:
    keys.add k
  keys.sort do (a, b: string) -> int: system.cmp(a, b)

  var lastPrefix = ""
  for k in keys:
    if prefix.len > 0 and not k.startsWith(prefix):
      continue
    if startAfter.len > 0 and system.cmp(k, startAfter) <= 0:
      continue
    var grouped = false
    if delimiter.len > 0:
      let rest = k[prefix.len .. ^1]
      let di = rest.find(delimiter)
      if di >= 0:
        let commonPrefix = k[0 ..< prefix.len + di + delimiter.len]
        if commonPrefix != lastPrefix:
          result.add ListEntry(kind: lekPrefix, name: commonPrefix)
          lastPrefix = commonPrefix
        grouped = true
    if not grouped:
      result.add ListEntry(kind: lekContent, name: k, obj: objects[k])

proc listObjectsResp(bucket, prefix, delimiter, startAfter,
                     continuationToken: string, maxKeys: int,
                     entries: seq[ListEntry]): FakeResp =
  ## Applies the continuation token window and renders the XML response.
  ## The continuation token is the name of the last returned entry, which
  ## makes the pagination deterministic for a fixed key set.
  var visible: seq[ListEntry] = @[]
  for e in entries:
    if continuationToken.len > 0 and system.cmp(e.name, continuationToken) <= 0:
      continue
    visible.add e

  let limit = if maxKeys > 0: maxKeys else: 1000
  let take = min(visible.len, limit)
  let truncated = visible.len > take

  var body = XmlProlog &
      "<ListBucketResult xmlns=\"http://s3.amazonaws.com/doc/2006-03-01/\">" &
      "<Name>" & xmlEscapeText(bucket) & "</Name>" &
      "<Prefix>" & xmlEscapeText(prefix) & "</Prefix>" &
      "<KeyCount>" & $take & "</KeyCount>" &
      "<MaxKeys>" & $limit & "</MaxKeys>"
  if delimiter.len > 0:
    body.add "<Delimiter>" & xmlEscapeText(delimiter) & "</Delimiter>"
  if startAfter.len > 0:
    body.add "<StartAfter>" & xmlEscapeText(startAfter) & "</StartAfter>"
  body.add "<IsTruncated>" & (if truncated: "true" else: "false") &
      "</IsTruncated>"
  if truncated and take > 0:
    body.add "<NextContinuationToken>" & xmlEscapeText(visible[take - 1].name) &
        "</NextContinuationToken>"
  for e in visible[0 ..< take]:
    if e.kind == lekContent:
      body.add "<Contents><Key>" & xmlEscapeText(e.name) & "</Key>" &
          "<LastModified>" & iso8601(e.obj.lastModified) & "</LastModified>" &
          "<ETag>" & xmlEscapeText(e.obj.etag) & "</ETag>" &
          "<Size>" & $e.obj.data.len & "</Size>" &
          "<StorageClass>STANDARD</StorageClass></Contents>"
  for e in visible[0 ..< take]:
    if e.kind == lekPrefix:
      body.add "<CommonPrefixes><Prefix>" & xmlEscapeText(e.name) &
          "</Prefix></CommonPrefixes>"
  body.add "</ListBucketResult>"
  (200, @[("content-type", "application/xml")], body)

# ---------------------------------------------------------------------------
# request handling
# ---------------------------------------------------------------------------

proc queryValue(query: seq[(string, seq[string])], name: string): string =
  ## The first value of a query parameter ("" when absent).
  for (k, vals) in query.items:
    if k == name and vals.len > 0:
      return vals[0]
  ""

proc queryHas(query: seq[(string, seq[string])], name: string): bool =
  ## True when the parameter is present, even with an empty value
  ## (e.g. the bare "?uploads" of a multipart init request).
  for (k, vals) in query.items:
    if k == name and vals.len > 0:
      return true
  false

proc verifySignature(verifier: S3Client, meth, target: string,
                     headers: seq[(string, string)], body: string): bool =
  ## Recomputes the SigV4 signature of the received request with
  ## `tools/s3`'s own signer and compares it with the Authorization header.
  let host = getHeader(headers, "host")
  var req = S3Request(
    httpMethod: meth,
    url: "http://" & host & target,
    headers: headers,
    body: body,
  )
  verifier.sign(req, getTime())
  let expected = getHeader(req.headers, "authorization")
  let received = getHeader(headers, "authorization")
  result = received.len > 0 and received == expected

proc copySourceKey(copySource: string): string =
  ## Decodes an "x-amz-copy-source: <bucket>/<key>" header value and returns
  ## the key part.
  let (ok, decoded) = unescapeGo(copySource, gmPath)
  if not ok:
    return ""
  let trimmed = decoded.strip(true, false, {'/'})
  let si = trimmed.find('/')
  if si < 0:
    return ""
  trimmed[si + 1 .. ^1]

proc handleRequest(verifier: S3Client, meth, target: string,
                   headers: seq[(string, string)], body: string,
                   objects: var Table[string, FakeObj],
                   uploads: var Table[string, FakeUpload],
                   uploadCounter: var int,
                   sigFailures: var int): FakeResp =
  # verify the SigV4 signature of every request
  if not verifySignature(verifier, meth, target, headers, body):
    inc sigFailures
    return errorResp(403, "SignatureDoesNotMatch",
                     "The request signature we calculated does not match " &
                     "the signature you provided. Check your key and " &
                     "signing method.")

  # split the target into a decoded path and a parsed query
  var rawPath = target
  var rawQuery = ""
  let qi = target.find('?')
  if qi >= 0:
    rawPath = target[0 ..< qi]
    rawQuery = target[qi + 1 .. ^1]
  let (pathOk, decodedPath) = unescapeGo(rawPath, gmPath)
  if not pathOk:
    return errorResp(400, "InvalidRequest", "invalid URL escape in path")
  let query = parseGoQuery(rawQuery)

  # path style: /<bucket>/<key...>
  var bucket = ""
  var key = ""
  let trimmedPath = decodedPath.strip(true, false, {'/'})
  let bi = trimmedPath.find('/')
  if bi < 0:
    bucket = trimmedPath
  else:
    bucket = trimmedPath[0 ..< bi]
    key = trimmedPath[bi + 1 .. ^1]
  if bucket.len == 0:
    return errorResp(400, "InvalidRequest", "missing bucket name")

  let listType = queryValue(query, "list-type")
  let uploadId = queryValue(query, "uploadId")
  let partNumberStr = queryValue(query, "partNumber")
  let copySource = getHeader(headers, "x-amz-copy-source")

  # ---------------------------------------------------------------------
  if meth == "GET":
    if listType == "2":
      let prefix = queryValue(query, "prefix")
      let delimiter = queryValue(query, "delimiter")
      let startAfter = queryValue(query, "start-after")
      let token = queryValue(query, "continuation-token")
      var maxKeys = 1000
      let maxKeysStr = queryValue(query, "max-keys")
      if maxKeysStr.len > 0:
        try:
          maxKeys = maxKeysStr.parseInt
        except CatchableError:
          discard
      let entries = buildListEntries(objects, prefix, delimiter, startAfter)
      return listObjectsResp(bucket, prefix, delimiter, startAfter, token,
                             maxKeys, entries)
    if uploadId.len > 0:
      return errorResp(501, "NotImplemented", "ListParts is not supported")
    if not objects.hasKey(key):
      return errorResp(404, "NoSuchKey", "The specified key does not exist.",
                       "/" & bucket & "/" & key)
    return (200, objectGetHeaders(objects[key]), objects[key].data)

  # ---------------------------------------------------------------------
  if meth == "HEAD":
    if not objects.hasKey(key):
      return (404, @[], "")
    return (200, objectGetHeaders(objects[key]), "")

  # ---------------------------------------------------------------------
  if meth == "PUT":
    if uploadId.len > 0 and partNumberStr.len > 0:
      var partNumber = 0
      try:
        partNumber = partNumberStr.parseInt
      except CatchableError:
        return errorResp(400, "InvalidRequest", "invalid partNumber")
      if not uploads.hasKey(uploadId):
        return errorResp(404, "NoSuchUpload",
                         "The specified upload does not exist.")
      let etag = md5Quoted(body)
      uploads[uploadId].parts[partNumber] = (body, etag)
      return (200, @[("etag", etag)], "")
    if copySource.len > 0:
      let srcKey = copySourceKey(copySource)
      if srcKey.len == 0:
        return errorResp(400, "InvalidRequest", "invalid copy source")
      if not objects.hasKey(srcKey):
        return errorResp(404, "NoSuchKey",
                         "The specified key does not exist.",
                         "/" & bucket & "/" & srcKey)
      var obj = objects[srcKey]
      obj.etag = md5Quoted(obj.data)
      obj.lastModified = getTime()
      objects[key] = obj
      let copyBody = XmlProlog & "<CopyObjectResult><LastModified>" &
          iso8601(obj.lastModified) & "</LastModified><ETag>" &
          xmlEscapeText(obj.etag) & "</ETag></CopyObjectResult>"
      return (200, @[("content-type", "application/xml")], copyBody)
    # plain PutObject
    let obj = FakeObj(
      data: body,
      etag: md5Quoted(body),
      lastModified: getTime(),
      contentType: getHeader(headers, "content-type"),
      metadata: extractMetadata(headers),
    )
    objects[key] = obj
    return (200, @[("etag", obj.etag)], "")

  # ---------------------------------------------------------------------
  if meth == "POST":
    if queryHas(query, "uploads"):
      inc uploadCounter
      let newId = "fake-upload-" & $uploadCounter
      uploads[newId] = FakeUpload(key: key)
      let initBody = XmlProlog & "<InitiateMultipartUploadResult><Bucket>" &
          xmlEscapeText(bucket) & "</Bucket><Key>" & xmlEscapeText(key) &
          "</Key><UploadId>" & newId & "</UploadId>" &
          "</InitiateMultipartUploadResult>"
      return (200, @[("content-type", "application/xml")], initBody)
    if uploadId.len > 0:
      if not uploads.hasKey(uploadId):
        return errorResp(404, "NoSuchUpload",
                         "The specified upload does not exist.")
      # concatenate the parts in ascending part number order
      var nums: seq[int] = @[]
      for n in uploads[uploadId].parts.keys:
        nums.add n
      if nums.len == 0:
        return errorResp(400, "InvalidPart", "no parts were uploaded")
      nums.sort do (a, b: int) -> int: system.cmp(a, b)
      var data = ""
      for n in nums:
        data.add uploads[uploadId].parts[n].data
      let obj = FakeObj(
        data: data,
        etag: md5Quoted(data),
        lastModified: getTime(),
        contentType: "",
        metadata: @[],
      )
      objects[key] = obj
      uploads.del(uploadId)
      let doneBody = XmlProlog & "<CompleteMultipartUploadResult><Location>" &
          xmlEscapeText("http://localhost/" & bucket & "/" & key) &
          "</Location><Bucket>" & xmlEscapeText(bucket) & "</Bucket><Key>" &
          xmlEscapeText(key) & "</Key><ETag>" & xmlEscapeText(obj.etag) &
          "</ETag></CompleteMultipartUploadResult>"
      return (200, @[("content-type", "application/xml")], doneBody)
    return errorResp(400, "InvalidRequest", "unsupported POST request")

  # ---------------------------------------------------------------------
  if meth == "DELETE":
    if uploadId.len > 0:
      uploads.del(uploadId)
    else:
      objects.del(key)
    return (204, @[], "")

  errorResp(400, "InvalidRequest", "unsupported method " & meth)

# ---------------------------------------------------------------------------
# connection serving
# ---------------------------------------------------------------------------

proc recvExact(client: Socket, n: int): string =
  if n <= 0:
    return ""
  result = newString(n)
  var got = 0
  while got < n:
    let chunk = client.recv(n - got, timeout = 15_000)
    if chunk.len == 0:
      raise newException(OSError, "client disconnected mid-body")
    for i in 0 ..< chunk.len:
      result[got + i] = chunk[i]
    got += chunk.len

proc recvHeaderLine(client: Socket): tuple[line: string, alive: bool] =
  ## Reads one CRLF-terminated header line.
  ##
  ## NB: std/net's recvLine returns the bare "\r\n" itself for empty lines
  ## and "" when the socket is disconnected.
  var l = ""
  try:
    l = client.recvLine(timeout = 15_000)
  except CatchableError:
    return ("", false)
  if l.len == 0:
    return ("", false) # disconnected
  if l == "\r\n":
    return ("", true) # empty line: the header section terminator
  if l.endsWith("\r"):
    l.setLen(l.len - 1)
  (l, true)

proc statusReason(status: int): string =
  case status
  of 200: "OK"
  of 204: "No Content"
  of 400: "Bad Request"
  of 403: "Forbidden"
  of 404: "Not Found"
  of 501: "Not Implemented"
  else: "Status"

proc serveConnection(client: Socket, verifier: S3Client,
                     objects: var Table[string, FakeObj],
                     uploads: var Table[string, FakeUpload],
                     uploadCounter: var int,
                     sigFailures: var int) =
  defer: client.close()
  var keepAlive = true
  while keepAlive:
    let (statusLine, alive0) = recvHeaderLine(client)
    if not alive0:
      break
    if statusLine.len == 0: # stray empty line before the request
      continue
    let parts = statusLine.split(' ')
    if parts.len < 3:
      break
    let meth = parts[0]
    let target = parts[1]

    # headers
    var headers: seq[(string, string)] = @[]
    var headerEnd = false
    while not headerEnd:
      let (h, alive) = recvHeaderLine(client)
      if not alive:
        return
      if h.len == 0:
        headerEnd = true
        break
      let ci = h.find(':')
      if ci <= 0:
        continue
      headers.add (h[0 ..< ci].toLowerAscii, h[ci + 1 .. ^1].strip)

    # body
    var body = ""
    let lenStr = getHeader(headers, "content-length")
    if lenStr.len > 0:
      try:
        body = client.recvExact(lenStr.parseInt)
      except CatchableError:
        return

    let resp = handleRequest(verifier, meth, target, headers, body,
                             objects, uploads, uploadCounter, sigFailures)

    var outHeaders = resp.headers
    if meth != "HEAD":
      outHeaders.add ("content-length", $resp.body.len)
    elif getHeader(resp.headers, "content-length").len == 0:
      # keep the object's Content-Length; the body itself is not written
      outHeaders.add ("content-length", $resp.body.len)
    var outBuf = "HTTP/1.1 " & $resp.status & " " & statusReason(resp.status) &
        "\r\n"
    for (k, v) in outHeaders.items:
      outBuf.add k & ": " & v & "\r\n"
    outBuf.add "Connection: keep-alive\r\n\r\n"
    if meth != "HEAD":
      outBuf.add resp.body
    try:
      client.send(outBuf)
    except CatchableError:
      return

    keepAlive = getHeader(headers, "connection").toLowerAscii != "close"

# ---------------------------------------------------------------------------
# server thread
# ---------------------------------------------------------------------------

proc fakeS3ServerMain(arg: FakeS3ThreadArg) {.thread.} =
  var objects = initTable[string, FakeObj]()
  var uploads = initTable[string, FakeUpload]()
  var sigFailures = 0
  var uploadCounter = 0
  let verifier = newS3Client("unused", arg.region, "http://unused",
                             arg.accessKey, arg.secretKey, true)

  var listener: Socket = nil
  defer:
    if listener != nil:
      listener.close()
  listener = newSocket(buffered = true)
  listener.setSockOpt(OptReuseAddr, true)
  listener.bindAddr(Port(arg.port.uint16), "127.0.0.1")
  listener.listen()
  let (_, actualPort) = listener.getLocalAddr()
  gFakeReply.send(FakeMsg(cmd: fcReady, num: actualPort.int))

  var sel = newSelector[int]()
  sel.registerHandle(listener.getFd(), {Event.Read}, 0)
  let listenFd = listener.getFd().int

  var running = true
  while running:
    let events = sel.select(20)
    for ev in events.items:
      if ev.fd == listenFd:
        var client: Socket = nil
        try:
          listener.accept(client)
        except CatchableError:
          client = nil
        if client != nil:
          try:
            serveConnection(client, verifier, objects, uploads,
                            uploadCounter, sigFailures)
          except CatchableError:
            client.close()

    # process the control commands between connections
    #
    # NB: Channel.ready() only reports blocked receivers, so the non-blocking
    # drain has to go through tryRecv.
    while running:
      let (available, msg) = tryRecv(gFakeCmd)
      if not available:
        break
      var reply = FakeMsg(cmd: msg.cmd)
      case msg.cmd
      of fcReady:
        discard
      of fcPut:
        objects[msg.key] = FakeObj(
          data: msg.data,
          etag: md5Quoted(msg.data),
          lastModified: getTime(),
          contentType: msg.contentType,
          metadata: msg.metadata,
        )
        reply.found = true
      of fcGet:
        reply.found = objects.hasKey(msg.key)
        if reply.found:
          reply.data = objects[msg.key].data
          reply.contentType = objects[msg.key].contentType
      of fcExists:
        reply.found = objects.hasKey(msg.key)
      of fcDelete:
        objects.del(msg.key)
        reply.found = true
      of fcKeys:
        for k in objects.keys:
          reply.keys.add k
        reply.keys.sort do (a, b: string) -> int: system.cmp(a, b)
      of fcClear:
        objects.clear()
        uploads.clear()
        reply.found = true
      of fcSigFailures:
        reply.num = sigFailures
      of fcStop:
        running = false
      gFakeReply.send(reply)

# ---------------------------------------------------------------------------
# public control API (called from the main/test thread)
# ---------------------------------------------------------------------------

proc sendCmd(f: FakeS3, msg: FakeMsg): FakeMsg =
  ## Sends a control command and waits for the server's reply.
  while gFakeReply.tryRecv().dataAvailable:
    discard # drop stale replies
  gFakeCmd.send(msg)
  result = gFakeReply.recv()
  doAssert result.cmd == msg.cmd, "unexpected fakes3 reply for " & $msg.cmd

proc startFakeS3*(port = 0, accessKey = "test_access",
                 secretKey = "test_secret", region = "us-east-1"): FakeS3 =
  ## Starts the fake S3 server on 127.0.0.1; `port` 0 auto-assigns a free
  ## port (available as `result.port`).
  ensureChannels()
  while gFakeCmd.tryRecv().dataAvailable:
    discard # drop leftovers from earlier runs
  while gFakeReply.tryRecv().dataAvailable:
    discard

  result = FakeS3(
    port: port,
    accessKey: accessKey,
    secretKey: secretKey,
    region: region,
  )
  let arg = FakeS3ThreadArg(
    port: port,
    accessKey: accessKey,
    secretKey: secretKey,
    region: region,
  )
  createThread(result.thread, fakeS3ServerMain, arg)
  let ready = gFakeReply.recv()
  doAssert ready.cmd == fcReady, "unexpected fakes3 start reply"
  result.port = ready.num

proc stopFakeS3*(f: FakeS3) =
  ## Stops the server and joins its thread. No background work is left.
  if f.isNil:
    return
  discard sendCmd(f, FakeMsg(cmd: fcStop))
  joinThread(f.thread)

proc f3Put*(f: FakeS3, key, data: string, contentType = "",
            metadata: seq[(string, string)] = @[]) =
  ## Preloads (or replaces) an object in the server's store.
  discard sendCmd(f, FakeMsg(cmd: fcPut, key: key, data: data,
                             contentType: contentType, metadata: metadata))

proc f3Get*(f: FakeS3, key: string): tuple[found: bool, data,
    contentType: string] =
  ## Fetches an object from the server's store.
  let r = sendCmd(f, FakeMsg(cmd: fcGet, key: key))
  (r.found, r.data, r.contentType)

proc f3Exists*(f: FakeS3, key: string): bool =
  ## True when `key` is in the server's store.
  sendCmd(f, FakeMsg(cmd: fcExists, key: key)).found

proc f3Delete*(f: FakeS3, key: string) =
  discard sendCmd(f, FakeMsg(cmd: fcDelete, key: key))

proc f3Keys*(f: FakeS3): seq[string] =
  ## All stored keys, sorted.
  sendCmd(f, FakeMsg(cmd: fcKeys)).keys

proc f3Clear*(f: FakeS3) =
  discard sendCmd(f, FakeMsg(cmd: fcClear))

proc f3SigFailures*(f: FakeS3): int =
  ## The number of requests rejected with SignatureDoesNotMatch so far.
  sendCmd(f, FakeMsg(cmd: fcSigFailures)).num
