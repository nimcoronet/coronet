## Files API (port of PocketBase `apis/file.go`).
##
## POST /api/files/token                              - issue a short-lived file token.
## GET  /api/files/{collection}/{recordId}/{filename} - download an uploaded file.
##
## Protected file fields require `?token=<fileToken>` and a passing ViewRule.
## Valid `?thumb=` requests generate/cache thumbnails under
## `<base>/thumbs_<filename>/<size>_<filename>` (like PocketBase).

import std/[json, strutils, os, asyncdispatch, asyncnet, unicode, tables,
            options]
import regex
import ../core/[types, request, collections_db, collections, fields, records,
                resolver, tokens, filesystem, logs]
import ../db/sqlite
import ../tools/[mime, thumbs, inflector, servecontent]
import ./helpers
import ./middlewares
from ./records_auth import collectionRateLimitMw

export types

const
  StreamThreshold* = 1024 * 1024   ## files larger than 1 MiB are streamed
  StreamChunkSize = 64 * 1024

const InlineServeContentTypes* = [
  # images
  "image/png", "image/jpg", "image/jpeg", "image/jxl", "image/gif",
  "image/webp", "image/x-icon", "image/bmp",
  # video
  "video/webm", "video/mp4", "video/3gpp", "video/quicktime",
  "video/x-ms-wmv",
  # audio
  "audio/basic", "audio/aiff", "audio/mpeg", "audio/midi", "audio/mp3",
  "audio/wave", "audio/wav", "audio/x-wav", "audio/x-mpeg", "audio/x-m4a",
  "audio/aac",
  # documents
  "application/pdf", "application/x-pdf",
]

const FileContentSecurityPolicy* =
  "default-src 'none'; media-src 'self'; style-src 'unsafe-inline'; sandbox"
const FileCacheControl* =
  "max-age=2592000, stale-while-revalidate=86400"

const DefaultThumbSizes* = ["100x100"]
const ImageContentTypes* = ["image/png", "image/jpg", "image/jpeg",
                            "image/gif", "image/webp"]

# ---------------------------------------------------------------------------
# Helpers

# ---------------------------------------------------------------------------
# View collection file resolution (port of PocketBase `FindRecordByViewFile`
# and the relevant parts of `core/view.go` / `core/collection_query.go`).

const
  ViewJoinReplaceRegex = r"(?im)\s+(full\s+outer\s+join|left\s+outer\s+join|right\s+outer\s+join|full\s+join|cross\s+join|inner\s+join|outer\s+join|left\s+join|right\s+join|join)\s+?"
  ViewDiscardReplaceRegex = r"(?im)\s+(where|group\s+by|having|order|limit|with)\s+?"
  ViewCastRegex = r"(?is)^cast\s*\(.*\s+as\s+(\w+)\s*\)$"

type
  ViewIdentifier = object
    original: string
    alias: string

proc viewIsSepChar(ch: char, seps: openArray[char]): bool {.inline.} =
  for s in seps:
    if ch == s: return true
  false

proc viewIsQuoteChar(ch: char): bool {.inline.} =
  ch == '\'' or ch == '"' or ch == '`'

proc viewTrimCutset(s: string, seps: openArray[char]): string =
  var cut = {'\t', '\n', '\v', '\f', '\r', ' '}
  for sp in seps: cut.excl sp
  var a = 0
  var b = s.len - 1
  while a <= b and s[a] in cut: inc a
  while b >= a and s[b] in cut: dec b
  if a > b: "" else: s[a .. b]

proc viewTokenizeAll(s: string, seps: openArray[char],
                     keepSeparator = false): seq[string] =
  result = @[]
  var i = 0
  while i < s.len:
    var buf = ""
    var paren = 0
    var quoteCh = '\0'
    var prev = '\0'
    var produced = false
    while i < s.len:
      let ch = s[i]
      inc i
      produced = true
      if prev != '\\':
        if ch == '(' and quoteCh == '\0':
          inc paren
        elif ch == ')' and paren > 0 and quoteCh == '\0':
          dec paren
        elif viewIsQuoteChar(ch):
          if quoteCh == ch: quoteCh = '\0'
          elif quoteCh == '\0': quoteCh = ch
      if viewIsSepChar(ch, seps) and paren == 0 and quoteCh == '\0':
        if keepSeparator: buf.add ch
        break
      prev = ch
      buf.add ch
    if paren > 0 or quoteCh != '\0':
      raise newException(ValueError,
        "unbalanced parenthesis or quoted expression: \"" & buf & "\"")
    if not produced and i >= s.len:
      break
    let tok = viewTrimCutset(buf, seps)
    if tok.len > 0:
      result.add tok

proc viewStripSqlComments(s: string): string =
  result = ""
  var i = 0
  while i < s.len:
    if i + 1 < s.len and s[i] == '/' and s[i + 1] == '*':
      let close = s.find("*/", i + 2)
      if close < 0:
        result.add s[i .. ^1]
        break
      result.add ' '
      i = close + 2
    elif i + 1 < s.len and s[i] == '-' and s[i + 1] == '-':
      result.add ' '
      while i < s.len and s[i] != '\n' and s[i] != '\r':
        inc i
    else:
      result.add s[i]
      inc i

proc viewTrimRawIdentifier(raw: string, extra: set[char] = {}): string =
  var trimChars = {'`', '"', '[', ']', ';'}
  trimChars = trimChars + extra
  let parts = raw.split('.')
  var outParts: seq[string]
  for p in parts:
    var a = 0
    var b = p.len - 1
    while a <= b and p[a] in trimChars: inc a
    while b >= a and p[b] in trimChars: dec b
    outParts.add(if a > b: "" else: p[a .. b])
  outParts.join(".")

proc viewIdentifierFromParts(parts: seq[string]): ViewIdentifier =
  case parts.len
  of 3:
    if parts[1].toLowerAscii != "as":
      raise newException(ValueError,
        "invalid identifier part - expected \"as\", got " & parts[1])
    result.original = parts[0]
    result.alias = parts[2]
  of 2:
    result.original = parts[0]
    result.alias = parts[1]
  of 1:
    let subParts = parts[0].split('.')
    result.original = parts[0]
    result.alias = subParts[^1]
  else:
    raise newException(ValueError,
      "invalid identifier parts [" & parts.join(" ") & "]")
  result.original = viewTrimRawIdentifier(result.original)
  result.alias = viewTrimRawIdentifier(result.alias, {'\''})

proc viewExtractIdentifiers(rawExpression: string): seq[ViewIdentifier] =
  result = @[]
  for rawIdentifier in viewTokenizeAll(rawExpression, [',']):
    let parts = viewTokenizeAll(rawIdentifier, [' ', '\n', '\t'])
    if parts.len == 0: continue
    result.add viewIdentifierFromParts(parts)

proc viewParseIdentifiers(selectQuery: string):
    tuple[columns, tables: seq[ViewIdentifier]] =
  var str = selectQuery.strip()
  while str.len > 0 and str[0] == ';': str = str[1 .. ^1]
  while str.len > 0 and str[^1] == ';': str = str[0 .. ^2]
  str = str.strip()
  str = viewStripSqlComments(str)
  str = str.replace(re2(ViewJoinReplaceRegex), " __pb_join__ ")
  str = str.replace(re2(ViewDiscardReplaceRegex), " __pb_discard__ ")
  let tokens = viewTokenizeAll(str, [',', ' ', '\n', '\t'], keepSeparator = true)

  type ActiveKind = enum akNone, akSelect, akFrom, akJoin
  var skip = false
  var partType = ""
  var active = akNone
  var selectParts = ""
  var fromParts = ""
  var joinParts = ""
  proc addActive(tok: string, kind: ActiveKind) =
    case kind
    of akSelect: selectParts.add " " & tok
    of akFrom: fromParts.add " " & tok
    of akJoin: joinParts.add " " & tok
    of akNone: discard

  for token in tokens:
    let trimmed = token.strip().toLowerAscii
    case trimmed
    of "select":
      skip = false
      partType = "select"
      active = akSelect
    of "distinct":
      continue
    of "from":
      skip = false
      partType = "from"
      active = akFrom
    of "__pb_join__":
      skip = false
      if partType == "join":
        joinParts.add ","
      partType = "join"
      active = akJoin
    of "__pb_discard__":
      skip = true
    else:
      let isJoin = partType == "join"
      if isJoin and trimmed == "on":
        skip = true
      if not skip and active != akNone:
        addActive(token, active)

  result.columns = viewExtractIdentifiers(selectParts)
  result.tables = viewExtractIdentifiers(fromParts)
  result.tables.add viewExtractIdentifiers(joinParts)

proc findViewSourceCollection(app: App, name: string): Collection =
  if app.isNil or name.len == 0: return nil
  if app.collectionsByName.hasKey(name.toLowerAscii):
    let c = app.collectionsByName[name.toLowerAscii]
    if not c.isNil and c.name == name:
      return c
  for c in app.collectionsById.values:
    if not c.isNil and c.name == name:
      return c
  nil

type
  ViewFileQueryField = object
    collection: Collection
    original: Field

proc parseViewFileField(app: App, selectQuery, fieldAlias: string):
    Option[ViewFileQueryField] =
  var parsed: tuple[columns, tables: seq[ViewIdentifier]]
  try:
    parsed = viewParseIdentifiers(selectQuery)
  except CatchableError:
    return none(ViewFileQueryField)

  var collections = initTable[string, Collection]()
  var found: seq[Collection] = @[]
  for t in parsed.tables:
    if '(' in t.alias:
      continue
    let c = findViewSourceCollection(app, t.original)
    if not c.isNil:
      var seen = false
      for existing in found:
        if existing.id == c.id:
          seen = true
          break
      if not seen:
        found.add c
  for t in parsed.tables:
    for c in found:
      if c.name == t.original:
        collections[t.alias] = c

  var mainTable = ViewIdentifier()
  if parsed.tables.len > 0:
    mainTable = parsed.tables[0]

  for col in parsed.columns:
    if col.alias != fieldAlias:
      continue
    if col.original.toLowerAscii == FieldNameId:
      continue
    let colLower = col.original.toLowerAscii
    if colLower.startsWith("count(") or colLower.startsWith("total("):
      continue
    var castMatch: RegexMatch2
    if colLower.find(re2(ViewCastRegex), castMatch):
      continue
    let parts = col.original.split('.')
    var fieldName = ""
    var collection: Collection = nil
    if parts.len == 2:
      fieldName = parts[1]
      if collections.hasKey(parts[0]):
        collection = collections[parts[0]]
    else:
      fieldName = parts[0]
      if collections.hasKey(mainTable.alias):
        collection = collections[mainTable.alias]
    if collection.isNil:
      continue
    var field: Field = nil
    for f in collection.fields:
      if not f.isNil and f.name.toLowerAscii == fieldName.toLowerAscii:
        field = f
        break
    if field.isNil:
      continue
    if fieldName.toLowerAscii == FieldNameId:
      continue
    return some(ViewFileQueryField(collection: collection, original: field))
  none(ViewFileQueryField)

proc findRecordByViewFile*(app: App, viewCollection: Collection,
                           fileFieldName, filename: string): Record =
  ## Returns the original non-view record that stores `filename` for the given
  ## view collection file field (following nested view collections up to 5
  ## levels, like PocketBase `FindRecordByViewFile`).
  if app.isNil or app.db.isNil or viewCollection.isNil:
    return nil
  if not viewCollection.isView():
    raise newException(ValueError, "not a view collection")
  var view = viewCollection
  var fieldName = fileFieldName
  var level = 1
  var resolvedCollection: Collection = nil
  var resolvedField: Field = nil
  while true:
    if level > 5:
      raise newException(ValueError,
        "reached the max recursion level of view collection file field queries")
    let qfOpt = parseViewFileField(app, view.viewQuery, fieldName)
    if qfOpt.isNone:
      raise newException(ValueError, "no query file field found")
    let qf = qfOpt.get
    if qf.collection.isView():
      view = qf.collection
      fieldName = qf.original.name
      inc level
    else:
      resolvedCollection = qf.collection
      resolvedField = qf.original
      break

  let column = resolvedField.name
  try:
    var rowOpt: Option[Row]
    if resolvedField.isMultiple():
      rowOpt = app.db.queryOne(
        "SELECT t.* FROM " & quoteIdent(resolvedCollection.name) & " AS t " &
        "INNER JOIN json_each(t." & quoteIdent(column) & ") AS _je_file " &
        "WHERE _je_file.value = ? LIMIT 1", dbValue(filename))
    else:
      rowOpt = app.db.queryOne(
        "SELECT * FROM " & quoteIdent(resolvedCollection.name) & " WHERE " &
        quoteIdent(column) & " = ? LIMIT 1", dbValue(filename))
    if rowOpt.isNone:
      return nil
    result = recordFromRow(resolvedCollection, rowOpt.get)
  except CatchableError:
    result = nil

proc findFileFieldByFile(record: Record, filename: string): FileField =
  if record.isNil or record.collection.isNil or filename.len == 0:
    return nil
  for f in record.collection.fields:
    if f.isNil or not (f of FileField):
      continue
    let ff = FileField(f)
    if filename in record.getStrings(ff.name):
      return ff
  nil

proc parseGoBool(raw: string): bool =
  ## Mirrors strconv.ParseBool (invalid values -> false).
  case raw
  of "1", "t", "T", "TRUE", "true", "True": true
  else: false

proc joinedHeader(e: RequestEvent, name: string): string =
  ## Returns all values of a request header joined with ", ".
  ##
  ## `vendor/asynchttpserver` splits header lines on commas (date and list
  ## headers like If-Modified-Since, Range or If-None-Match therefore arrive
  ## as several values); joining them restores the header line for HTTP
  ## precondition/range parsing.
  if e.request.isNil or e.request.headers.isNil:
    return ""
  seq[string](e.request.headers.getOrDefault(name)).join(", ")

proc goQuoted(s: string): string =
  ## Approximates Go `strconv.Quote` for Content-Disposition filenames.
  result = "\""
  for ch in s:
    case ch
    of '\\': result.add "\\\\"
    of '"': result.add "\\\""
    of '\n': result.add "\\n"
    of '\r': result.add "\\r"
    of '\t': result.add "\\t"
    else:
      let o = ord(ch)
      if o < 0x20 or o == 0x7F:
        result.add "\\x" & toHex(o, 2).toLowerAscii()
      else:
        result.add ch
  result.add "\""

proc contentTypeFor(filename, content: string): string =
  ## Stored blob content type approximated with magic bytes + extension,
  ## honoring PocketBase's per-extension manual overrides.
  let ext = splitFile(filename).ext.toLowerAscii
  case ext
  of ".svg": "image/svg+xml"
  of ".css": "text/css"
  of ".js", ".mjs": "text/javascript"
  of ".xlsx":
    "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
  of ".docx":
    "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
  of ".pptx":
    "application/vnd.openxmlformats-officedocument.presentationml.presentation"
  else:
    let detected = detectMime(content, filename)
    if detected.len == 0: "application/octet-stream"
    elif detected in ["text/plain", "text/html", "text/xml"] and
         validateUtf8(content) == -1:
      # like PocketBase's mimetype detector, which reports the text charset
      detected & "; charset=utf-8"
    else: detected

proc setHeaderIfMissing(headers: HttpHeaders, key, value: string) =
  if not headers.hasKey(key):
    headers[key] = value

proc removeHeader(headers: HttpHeaders, key: string) =
  try:
    if headers.hasKey(key):
      headers.del(key)
  except CatchableError:
    discard

proc settingsSuperuserIPs(app: App): seq[string] =
  result = @[]
  if app.isNil or app.settings.isNil or app.settings.kind != JObject:
    return
  let arr = app.settings.getOrDefault("superuserIPs")
  if arr.isNil or arr.kind != JArray:
    return
  for item in arr.elems:
    if not item.isNil and item.kind == JString:
      result.add item.str

proc sendFileChunks(sock: AsyncSocket, content: string): Future[void] {.async.} =
  var offset = 0
  while offset < content.len:
    let stop = min(offset + StreamChunkSize, content.len)
    await sock.send(content[offset ..< stop])
    offset = stop

proc noopStream(sock: AsyncSocket): Future[void] {.async.} =
  discard

proc sendFileChunks(sock: AsyncSocket, file: File, offset,
                    length: int64): Future[void] {.async.} =
  ## Sends `length` bytes of an already opened `file` starting at `offset`,
  ## reading at most `StreamChunkSize` bytes into memory at a time.
  if length <= 0:
    return
  setFilePos(file, offset)
  var remaining = length
  var chunk = newString(StreamChunkSize)
  while remaining > 0:
    let toRead = int(min(int64(StreamChunkSize), remaining))
    let n = readBuffer(file, addr chunk[0], toRead)
    if n <= 0:
      break
    await sock.send(chunk[0 ..< n])
    remaining -= int64(n)

type
  StreamPart = object
    header: string
    range: ByteRange

proc sendLocalParts(sock: AsyncSocket, path: string,
                    parts: seq[StreamPart], footer: string): Future[void]
                    {.async.} =
  var file: File
  if not open(file, path, fmRead):
    raise newException(IOError, "file not found: " & path)
  defer:
    close(file)
  for part in parts:
    if part.header.len > 0:
      await sock.send(part.header)
    if part.range.length > 0:
      await sendFileChunks(sock, file, part.range.start, part.range.length)
  if footer.len > 0:
    await sock.send(footer)

# ---------------------------------------------------------------------------
# Handlers

proc fileToken(e: RequestEvent) =
  if e.auth.isNil:
    raise unauthorizedError("Missing auth context.")

  var token = ""
  try:
    token = newFileToken(e.app, e.auth)
  except CatchableError:
    raise internalError("Failed to generate file token")

  let event = inherit(e, FileTokenRequestEvent(record: e.auth, token: token))
  e.app.onFileTokenRequest.trigger(event, proc (ev: FileTokenRequestEvent) =
    ev.json(200, %*{"token": ev.token}))

proc downloadFile(e: RequestEvent) =
  let collection = findCollection(e.app, e.pathParam("collection"))
  if collection.isNil:
    raise notFoundError("Missing or invalid collection context.")

  let recordId = e.pathParam("recordId")
  if recordId.len == 0:
    raise notFoundError()

  let record = findRecordById(e.app, collection.id, recordId)
  if record.isNil:
    raise notFoundError()

  let filename = e.pathParam("filename")
  let fileField = findFileFieldByFile(record, filename)
  if fileField.isNil:
    raise notFoundError()

  # Protected files: check the file token + collection ViewRule.
  if fileField.protected:
    let requestInfo = e.requestInfo()
    requestInfo.context = RequestContextProtectedFile

    let token = e.queryParam("token")
    var authRecord = findRecordByToken(e.app, token, TokenTypeFile)
    if not authRecord.isNil and authRecord.isSuperuser:
      let allowedIPs = settingsSuperuserIPs(e.app)
      if allowedIPs.len > 0 and not isIPInList(allowedIPs, realIp(e)):
        authRecord = nil
    requestInfo.auth = authRecord

    if not canAccessRecord(e.app, record, requestInfo, collection.viewRule):
      raise notFoundError()

  var baseFilesPath = collection.id & "/" & record.id
  if collection.isView():
    var fileRecord: Record
    try:
      fileRecord = findRecordByViewFile(e.app, collection, fileField.name,
                                        filename)
    except CatchableError:
      raise notFoundError()
    if fileRecord.isNil or fileRecord.collection.isNil:
      raise notFoundError()
    baseFilesPath = fileRecord.collection.id & "/" & fileRecord.id
  let originalPath = baseFilesPath & "/" & filename

  let event = inherit(e, FileDownloadRequestEvent(
    collection: collection,
    record: record,
    fileField: fileField,
    servedPath: originalPath,
    servedName: filename,
  ))

  # Thumbnail flow (port of PocketBase apis/file.go download).
  let thumbSize = e.queryParam("thumb")
  if thumbSize.len > 0 and
     (thumbSize in DefaultThumbSizes or thumbSize in fileField.thumbs):
    var originalContent = ""
    var originalExists = false
    if not e.app.filesystem.isNil:
      try:
        originalContent = e.app.filesystem.read(originalPath)
        originalExists = true
      except CatchableError:
        raise notFoundError()
    if not originalExists:
      raise notFoundError()

    let originalContentType = contentTypeFor(filename, originalContent)
    if originalContentType in ImageContentTypes:
      event.servedName = thumbSize & "_" & filename
      event.servedPath = baseFilesPath & "/thumbs_" & filename & "/" &
                         event.servedName

      var cached = false
      try:
        cached = e.app.filesystem.exists(event.servedPath)
      except CatchableError:
        cached = false

      if not cached:
        try:
          let thumb = createThumb(originalContent, thumbSize,
                                  originalContentType)
          e.app.filesystem.upload(thumb.data, event.servedPath)
        except CatchableError as err:
          e.app.logWarn(
            "Fallback to original - failed to create thumb " & event.servedName,
            %*{"error": err.msg, "original": originalPath,
               "thumb": event.servedPath})
          # fallback to the original
          event.servedName = filename
          event.servedPath = originalPath

  e.app.onFileDownloadRequest.trigger(event,
    proc (ev: FileDownloadRequestEvent) =
      # clickjacking protection is global; allow embedding uploaded files
      removeHeader(ev.response.headers, "X-Frame-Options")

      let servedPath = if ev.servedPath.len > 0: ev.servedPath else: originalPath
      let servedName = if ev.servedName.len > 0: ev.servedName else: filename
      let fs = ev.app.filesystem
      if fs.isNil:
        raise notFoundError()

      # Metadata + content sniffing: only the first 512 bytes are read here.
      var attrs: FileAttributes
      var sniff = ""
      try:
        attrs = fs.attributes(servedPath)
        sniff = fs.readRange(servedPath, 0, min[int64](attrs.size, 512))
      except ApiError:
        raise
      except CatchableError:
        raise notFoundError()

      let fileSize = attrs.size
      let modTime = attrs.modTime
      let contentType = contentTypeFor(servedName, sniff)
      let disposition =
        if parseGoBool(ev.queryParam("download")): "attachment"
        else: "inline"

      var realDisposition = disposition
      if realDisposition == "inline" and
         contentType notin InlineServeContentTypes:
        realDisposition = "attachment"

      let headers = ev.response.headers
      let reqMethod = ev.request.httpMethod

      proc applyBaseHeaders(withContentType: bool) =
        setHeaderIfMissing(headers, "Content-Disposition",
          realDisposition & "; filename=" & goQuoted(servedName))
        if withContentType:
          setHeaderIfMissing(headers, "Content-Type", contentType)
        setHeaderIfMissing(headers, "Content-Security-Policy",
          FileContentSecurityPolicy)
        setHeaderIfMissing(headers, "Cache-Control", FileCacheControl)
        if not isZeroTime(modTime):
          headers["Last-Modified"] = formatHttpTime(modTime)

      let decision = checkPreconditions(
        httpMethod = reqMethod,
        ifMatch = joinedHeader(ev, "If-Match"),
        ifUnmodifiedSince = joinedHeader(ev, "If-Unmodified-Since"),
        ifNoneMatch = joinedHeader(ev, "If-None-Match"),
        ifModifiedSince = joinedHeader(ev, "If-Modified-Since"),
        rangeHeader = joinedHeader(ev, "Range"),
        ifRange = joinedHeader(ev, "If-Range"),
        modTime = modTime)

      case decision.result
      of prNotModified:
        applyBaseHeaders(withContentType = true)
        # Go writeNotModified: drop representation headers, keep the rest
        # (Last-Modified stays because no ETag is emitted).
        removeHeader(headers, "Content-Type")
        removeHeader(headers, "Content-Length")
        removeHeader(headers, "Content-Encoding")
        if headers.getOrDefault("ETag").toString.len > 0:
          removeHeader(headers, "Last-Modified")
        ev.response.body = ""
        # A streamed empty response keeps the server from auto-adding
        # Content-Length: 0 to the 304.
        ev.stream(304, "", noopStream)
      of prPreconditionFailed:
        applyBaseHeaders(withContentType = true)
        headers["Content-Length"] = "0"
        ev.response.status = 412
        ev.response.body = ""
        ev.response.written = true
      of prProceed:
        let hookContentType = headers.getOrDefault("Content-Type").toString
        let partContentType =
          if hookContentType.len > 0: hookContentType else: contentType

        var ranges: seq[ByteRange] = @[]
        var rangeError = ""
        var noOverlap = false
        if decision.rangeHeader.len > 0:
          let parsed = parseRange(decision.rangeHeader, fileSize)
          case parsed.status
          of rpsOk:
            ranges = parsed.ranges
          of rpsNoOverlap:
            if fileSize == 0:
              # Go ignores Range for empty files and serves 200.
              ranges = @[]
            else:
              noOverlap = true
              rangeError = "invalid range: failed to overlap"
          of rpsInvalid:
            rangeError = "invalid range"

        if rangeError.len > 0:
          applyBaseHeaders(withContentType = true)
          if noOverlap:
            headers["Content-Range"] = "bytes */" & $fileSize
          # Go serveError deletes these headers before http.Error.
          removeHeader(headers, "Cache-Control")
          removeHeader(headers, "Content-Encoding")
          removeHeader(headers, "ETag")
          removeHeader(headers, "Last-Modified")
          headers["Content-Type"] = "text/plain; charset=utf-8"
          headers["X-Content-Type-Options"] = "nosniff"
          let errBody = rangeError & "\n"
          headers["Content-Length"] = $errBody.len
          if reqMethod == "HEAD":
            ev.response.body = ""
            ev.stream(416, "", noopStream)
          else:
            ev.response.status = 416
            ev.response.body = errBody
            ev.response.written = true
        else:
          if sumRangesSize(ranges) > fileSize:
            # Go ignores multi-range requests whose total length exceeds the
            # file size and serves the whole file.
            ranges = @[]

          var status = 200
          var sendSize = fileSize
          var finalContentType = contentType
          var boundary = ""
          var multipart = false
          var singleRange = ByteRange()
          if ranges.len == 1:
            singleRange = ranges[0]
            status = 206
            sendSize = singleRange.length
          elif ranges.len > 1:
            multipart = true
            boundary = newMultipartBoundary()
            status = 206
            finalContentType = "multipart/byteranges; boundary=" & boundary
            sendSize = multipartBodyLength(ranges, fileSize, partContentType,
                                           boundary)

          let needsStream = sendSize > int64(StreamThreshold)
          var localPath = ""
          if reqMethod != "HEAD":
            try:
              localPath = fs.localPath(servedPath)
            except CatchableError:
              raise notFoundError()
          var bodyPayload = ""
          var memoryPayload = ""
          var streamFromFile = false
          var useMemoryStream = false
          var localParts: seq[StreamPart] = @[]
          var footer = ""

          proc buildLocalBody(): string =
            result = newStringOfCap(int(sendSize))
            for i, r in ranges:
              result.add multipartPartHeader(boundary, partContentType, r,
                                             fileSize, i == 0)
              if r.length > 0:
                result.add fs.readRange(servedPath, r.start, r.length)
            result.add multipartClose(boundary)

          proc readRangeData(start, length: int64): string =
            if length <= 0: "" else: fs.readRange(servedPath, start, length)

          if reqMethod != "HEAD":
            try:
              if multipart:
                if needsStream and localPath.len > 0:
                  for i, r in ranges:
                    localParts.add StreamPart(
                      header: multipartPartHeader(boundary, partContentType,
                                                  r, fileSize, i == 0),
                      range: r)
                  footer = multipartClose(boundary)
                  streamFromFile = true
                elif localPath.len > 0:
                  bodyPayload = buildLocalBody()
                else:
                  var built = newStringOfCap(int(sendSize))
                  for i, r in ranges:
                    built.add multipartPartHeader(boundary, partContentType,
                                                  r, fileSize, i == 0)
                    if r.length > 0:
                      built.add readRangeData(r.start, r.length)
                  built.add multipartClose(boundary)
                  if needsStream:
                    memoryPayload = built
                    useMemoryStream = true
                  else:
                    bodyPayload = built
              elif status == 206:
                if needsStream and localPath.len > 0:
                  localParts.add StreamPart(header: "", range: singleRange)
                  streamFromFile = true
                else:
                  let data = readRangeData(singleRange.start,
                                           singleRange.length)
                  if needsStream:
                    memoryPayload = data
                    useMemoryStream = true
                  else:
                    bodyPayload = data
              else:
                if needsStream and localPath.len > 0:
                  localParts.add StreamPart(
                    header: "",
                    range: ByteRange(start: 0'i64, length: fileSize))
                  streamFromFile = true
                else:
                  let data = fs.read(servedPath)
                  if needsStream:
                    memoryPayload = data
                    useMemoryStream = true
                  else:
                    bodyPayload = data
            except ApiError:
              raise
            except CatchableError:
              raise notFoundError()

          applyBaseHeaders(withContentType = not multipart)
          if multipart:
            headers["Content-Type"] = finalContentType
          headers["Accept-Ranges"] = "bytes"
          headers["Content-Length"] = $sendSize
          if status == 206 and not multipart:
            headers["Content-Range"] = contentRange(singleRange, fileSize)

          ev.response.status = status
          if reqMethod == "HEAD":
            ev.response.body = ""
            ev.stream(status, "", noopStream)
          elif streamFromFile:
            let path = localPath
            let parts = localParts
            let foot = footer
            ev.stream(status, "", proc (sock: AsyncSocket): Future[void]
                                            {.closure, gcsafe.} =
              result = sendLocalParts(sock, path, parts, foot))
          elif useMemoryStream:
            let payload = memoryPayload
            ev.stream(status, "", proc (sock: AsyncSocket): Future[void]
                                            {.closure, gcsafe.} =
              result = sendFileChunks(sock, payload))
          else:
            ev.response.body = bodyPayload
            ev.response.written = true
  )

# ---------------------------------------------------------------------------
# Registration

proc bindFilesApi*(app: App, api: RouterGroup[RequestEvent]) =
  ## Registers the `/api/files` routes on the `/api` group.
  let sub = api.group("/files")
  let tokenRoute = sub.post("/token", fileToken)
  tokenRoute.bindMw(requireAuth())
  # PocketBase binds collectionPathRateLimit("", "file") here, so the
  # `<collection>:file` and `*:file` rate-limit labels apply to downloads.
  discard sub.get("/{collection}/{recordId}/{filename}", downloadFile).bindMw(
    collectionRateLimitMw(@["file"], "/files/{collection}/{recordId}/{filename}"))

proc bindFileApi*(app: App, api: RouterGroup[RequestEvent]) =
  ## Alias matching PocketBase's `bindFileApi` name.
  bindFilesApi(app, api)
