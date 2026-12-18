## Files API (port of PocketBase `apis/file.go`).
##
## POST /api/files/token                              - issue a short-lived file token.
## GET  /api/files/{collection}/{recordId}/{filename} - download an uploaded file.
##
## Protected file fields require `?token=<fileToken>` and a passing ViewRule.
## Valid `?thumb=` requests generate/cache thumbnails under
## `<base>/thumbs_<filename>/<size>_<filename>` (like PocketBase).

import std/[json, strutils, os, asyncdispatch, asyncnet, unicode]
import ../core/[types, request, collections_db, collections, fields, records,
                resolver, tokens, filesystem, logs]
import ../tools/[mime, thumbs]
import ./helpers
import ./middlewares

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

  e.json(200, %*{"token": token})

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

  let originalPath = recordFileKey(record, filename)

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
      let baseFilesPath = collection.id & "/" & record.id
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

      var content: string
      try:
        if ev.app.filesystem.isNil:
          raise notFoundError()
        content = ev.app.filesystem.read(servedPath)
      except ApiError:
        raise
      except CatchableError:
        raise notFoundError()

      let contentType = contentTypeFor(servedName, content)
      let disposition =
        if parseGoBool(ev.queryParam("download")): "attachment"
        else: "inline"

      var realDisposition = disposition
      if realDisposition == "inline" and contentType notin InlineServeContentTypes:
        realDisposition = "attachment"

      let headers = ev.response.headers
      setHeaderIfMissing(headers, "Content-Disposition",
        realDisposition & "; filename=" & goQuoted(servedName))
      setHeaderIfMissing(headers, "Content-Type", contentType)
      setHeaderIfMissing(headers, "Content-Security-Policy",
        FileContentSecurityPolicy)
      setHeaderIfMissing(headers, "Cache-Control", FileCacheControl)

      if content.len > StreamThreshold:
        headers["Content-Length"] = $content.len
        let payload = content
        ev.stream(200, contentType, proc (sock: AsyncSocket): Future[void]
                                        {.closure, gcsafe.} =
          result = sendFileChunks(sock, payload))
      else:
        ev.response.status = 200
        ev.response.body = content
        ev.response.written = true
  )

# ---------------------------------------------------------------------------
# Registration

proc bindFilesApi*(app: App, api: RouterGroup[RequestEvent]) =
  ## Registers the `/api/files` routes on the `/api` group.
  let sub = api.group("/files")
  let tokenRoute = sub.post("/token", fileToken)
  tokenRoute.bindMw(requireAuth())
  sub.get("/{collection}/{recordId}/{filename}", downloadFile)

proc bindFileApi*(app: App, api: RouterGroup[RequestEvent]) =
  ## Alias matching PocketBase's `bindFileApi` name.
  bindFilesApi(app, api)
