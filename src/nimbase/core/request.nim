## RequestEvent helpers: response writers, body parsing, request info.

import std/[json, strutils, uri, httpcore]
import types
import ../tools/[multipart, picker]

export types

# ---------------------------------------------------------------- response writers

proc setHeader*(e: RequestEvent, key, value: string) =
  e.response.headers[key] = value

proc queryParam*(e: RequestEvent, name: string): string

proc isSearchResult(data: JsonNode): bool =
  ## The JSON shape of a paginated search result (records, collections, logs
  ## lists). PocketBase detects these by Go type (search.Result).
  if data.kind != JObject or data.len != 5: return false
  for k in ["page", "perPage", "totalItems", "totalPages"]:
    if not data.hasKey(k) or data[k].kind != JInt: return false
  data.hasKey("items") and data["items"].kind == JArray

proc json*(e: RequestEvent, status: int, data: JsonNode) =
  ## Writes a JSON response. Like PocketBase, a `?fields=` query param picks
  ## the returned fields of every successful (2xx) JSON response.
  var data = data
  let rawFields = e.queryParam("fields")
  if rawFields.len > 0 and status >= 200 and status <= 299 and not data.isNil:
    if isSearchResult(data):
      # like PocketBase: paginated results keep their envelope, only the
      # items are picked
      data = data.copy
      data["items"] = pickFields(data["items"], rawFields)
    else:
      data = pickFields(data, rawFields)
  e.response.status = status
  e.response.headers["Content-Type"] = "application/json"
  e.response.body = if data.isNil: "null" else: $data
  e.response.written = true

proc str*(e: RequestEvent, status: int, data: string) =
  e.response.status = status
  if not e.response.headers.hasKey("Content-Type"):
    e.response.headers["Content-Type"] = "text/plain; charset=utf-8"
  e.response.body = data
  e.response.written = true

proc html*(e: RequestEvent, status: int, data: string) =
  e.response.headers["Content-Type"] = "text/html; charset=utf-8"
  e.str(status, data)

proc blob*(e: RequestEvent, status: int, contentType: string, data: string) =
  e.response.headers["Content-Type"] = contentType
  e.str(status, data)

proc noContent*(e: RequestEvent, status = 204) =
  e.response.status = status
  e.response.body = ""
  e.response.written = true

proc redirect*(e: RequestEvent, status: int, url: string) =
  e.response.status = status
  e.response.headers["Location"] = url
  e.response.body = ""
  e.response.written = true

proc stream*(e: RequestEvent, status: int, contentType: string, fn: StreamProc) =
  ## The server sends status + headers and then awaits `fn(sock)`.
  e.response.status = status
  if contentType.len > 0: e.response.headers["Content-Type"] = contentType
  e.response.stream = fn
  e.response.written = true

# ---------------------------------------------------------------- request accessors

proc pathParam*(e: RequestEvent, name: string): string =
  for (k, v) in e.request.pathParams:
    if k == name: return v

proc queryParam*(e: RequestEvent, name: string): string =
  ## First value of the query param (decoded) or "".
  for (k, v) in e.request.query:
    if k == name: return v

proc hasQueryParam*(e: RequestEvent, name: string): bool =
  for (k, _) in e.request.query:
    if k == name: return true

proc header*(e: RequestEvent, name: string): string =
  if e.request.headers.isNil: return ""
  e.request.headers.getOrDefault(name).toString

proc contentType*(e: RequestEvent): string =
  e.header("Content-Type").split(';')[0].strip.toLowerAscii

proc isSuperuserAuth*(e: RequestEvent): bool = e.auth.isSuperuser

proc parseQueryString*(q: string): seq[(string, string)] =
  for (k, v) in decodeQuery(q):
    result.add((k, v))

# ---------------------------------------------------------------- body parsing

proc addFormValue(obj: JsonNode, key, value: string) =
  ## Repeated keys become arrays (like PocketBase's form handling).
  if obj.hasKey(key):
    let existing = obj[key]
    if existing.kind == JArray:
      existing.add(%value)
    else:
      obj[key] = %*[existing, value]
  else:
    obj[key] = %value

proc parseBody*(e: RequestEvent) =
  ## Lazily parses the request body into e.bodyData (JObject) and e.bodyFiles.
  ## JSON bodies must be objects; multipart/urlencoded values are strings
  ## (repeated keys -> arrays). A multipart "@jsonPayload" value is parsed as JSON
  ## and merged into the data (PocketBase compatible).
  if e.parsedBodyFlag: return
  e.parsedBodyFlag = true
  e.bodyData = newJObject()
  let body = e.request.body
  if body.len == 0: return
  let ct = e.contentType
  if ct == "application/json" or (ct == "" and body.len > 0 and body[0] in {'{', '['}):
    var node: JsonNode
    try:
      node = parseJson(body)
    except CatchableError:
      raise badRequestError("Failed to load the submitted data due to invalid formatting.")
    if node.kind != JObject:
      raise badRequestError("Failed to load the submitted data due to invalid formatting.")
    e.bodyData = node
  elif ct == "multipart/form-data":
    let boundary = boundaryFromContentType(e.header("Content-Type"))
    var form: FormData
    try:
      form = parseMultipart(body, boundary)
    except CatchableError:
      raise badRequestError("Failed to load the submitted data due to invalid formatting.")
    for (k, v) in form.values:
      if k == "@jsonPayload":
        try:
          let payload = parseJson(v)
          if payload.kind == JObject:
            for pk, pv in payload: e.bodyData[pk] = pv
        except CatchableError:
          raise badRequestError("Failed to load the submitted data due to invalid formatting.")
      else:
        e.bodyData.addFormValue(k, v)
    e.bodyFiles = form.files
  elif ct == "application/x-www-form-urlencoded":
    for (k, v) in parseUrlEncoded(body):
      e.bodyData.addFormValue(k, v)

proc body*(e: RequestEvent): JsonNode =
  e.parseBody()
  e.bodyData

proc files*(e: RequestEvent): seq[UploadedFile] =
  e.parseBody()
  e.bodyFiles

proc filesFor*(e: RequestEvent, fieldName: string): seq[UploadedFile] =
  for f in e.files:
    if f.fieldName == fieldName: result.add f

# ---------------------------------------------------------------- request info

proc normalizeHeaderKey(k: string): string =
  k.toLowerAscii.replace('-', '_')

proc requestInfo*(e: RequestEvent): RequestInfo =
  ## Data used by API rules (@request.*). Built fresh on each call
  ## (cheap; the body is parsed only once).
  var info = RequestInfo(
    httpMethod: e.request.httpMethod,
    context: RequestContextDefault,
    query: newJObject(),
    headers: newJObject(),
    body: newJObject(),
    auth: e.auth,
  )
  for (k, v) in e.request.query:
    if not info.query.hasKey(k): info.query[k] = %v
  if not e.request.headers.isNil:
    for k, v in e.request.headers:
      let nk = normalizeHeaderKey(k)
      if not info.headers.hasKey(nk): info.headers[nk] = %v
  try:
    let b = e.body
    for k, v in b: info.body[k] = v
  except ApiError:
    discard
  for f in e.bodyFiles:
    info.body.addFormValue(f.fieldName, f.filename)
  info

proc bearerToken*(e: RequestEvent): string =
  ## Authorization header value with an optional "Bearer " prefix stripped.
  result = e.header("Authorization").strip
  if result.len > 7 and result[0 .. 6].toLowerAscii == "bearer ":
    result = result[7 .. ^1].strip
