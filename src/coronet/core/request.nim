## RequestEvent helpers: response writers, body parsing, request info.

import std/[json, strutils, uri, httpcore, tables]
{.push warning[Deprecated]: off.}
import std/xmlparser
import std/xmltree
{.pop.}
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
    try:
      if isSearchResult(data):
        # like PocketBase: paginated results keep their envelope, only the
        # items are picked
        data = data.copy
        data["items"] = pickFields(data["items"], rawFields)
      else:
        data = pickFields(data, rawFields)
    except CatchableError:
      # PocketBase's Event.JSON returns picker errors and the router maps
      # them to the default 400 response.
      raise badRequestError()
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
  ## The request header value. The HTTP parser splits header lines on commas
  ## (`Accept-Language: en, de` arrives as two values), so the values are
  ## joined back with ", " to give the whole line, like Go's `Header.Get`.
  if e.request.headers.isNil: return ""
  seq[string](e.request.headers.getOrDefault(name)).join(", ")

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

proc xmlFieldKey(name: string): string =
  ## Approximates Go's encoding/xml field matching for PocketBase's form
  ## structs (exported Go field names map to their lower-camel form keys).
  if name.len == 0:
    return ""
  if name == "mfaId":
    return "mfaId"
  if name[0] notin {'A'..'Z'}:
    return ""
  if name == "OTPId":
    return "otpId"
  result = name
  result[0] = toLowerAscii(result[0])

proc xmlNodeValue(node: XmlNode): JsonNode

proc xmlChildrenObject(node: XmlNode): JsonNode =
  result = newJObject()
  if node.isNil:
    return
  for child in node:
    if child.kind != xnElement:
      continue
    let key = xmlFieldKey(child.tag)
    if key.len == 0:
      continue
    let val = xmlNodeValue(child)
    if result.hasKey(key):
      let existing = result[key]
      if existing.kind == JArray:
        existing.add val
      else:
        result[key] = %*[existing, val]
    else:
      result[key] = val

proc xmlNodeValue(node: XmlNode): JsonNode =
  if node.isNil:
    return newJNull()
  var hasElementChild = false
  for child in node:
    if child.kind == xnElement:
      hasElementChild = true
      break
  if hasElementChild:
    return xmlChildrenObject(node)
  result = newJString(node.innerText)

proc parseXmlBody(body: string): JsonNode =
  let root = parseXml(body)
  if root.isNil or root.kind != xnElement:
    raise newException(ValueError, "invalid xml body")
  result = xmlChildrenObject(root)

proc parseBody*(e: RequestEvent) =
  ## Lazily parses the request body into e.bodyData (JObject) and e.bodyFiles.
  ## Mirrors PocketBase's router.Event.BindBody content-type handling:
  ## JSON objects, multipart/urlencoded forms and XML (for struct endpoints).
  ## Unsupported content types raise PB's 400 "Unsupported Content-Type.".
  if e.parsedBodyFlag: return
  e.parsedBodyFlag = true
  e.bodyData = newJObject()
  let body = e.request.body
  if body.len == 0: return
  let rawCt = e.header("Content-Type")
  if rawCt.startsWith("application/json"):
    var node: JsonNode
    try:
      node = parseJson(body)
    except CatchableError:
      raise badRequestError("Failed to load the submitted data due to invalid formatting.")
    if node.kind != JObject:
      raise badRequestError("Failed to load the submitted data due to invalid formatting.")
    e.bodyData = node
  elif rawCt.startsWith("multipart/form-data"):
    let boundary = boundaryFromContentType(rawCt)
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
  elif rawCt.startsWith("application/x-www-form-urlencoded"):
    for (k, v) in parseUrlEncoded(body):
      e.bodyData.addFormValue(k, v)
  elif rawCt.startsWith("text/xml") or rawCt.startsWith("application/xml"):
    try:
      e.bodyData = parseXmlBody(body)
    except CatchableError:
      raise badRequestError("Failed to load the submitted data due to invalid formatting.")
    if e.request.httpMethod.toUpperAscii == "POST" and
       e.request.path == "/api/collections":
      # PocketBase's collectionCreate calls BindBody twice; its XML decoder
      # stops before EOF so the rereadable body isn't reset and the second
      # bind into the Collection model fails. Make collectionFromJson reject
      # the body so the handler reports the same second-bind error.
      e.bodyData = %*{"fields": "invalid xml collection binding"}
  else:
    e.store["__pbUnsupportedContentType"] = %true
    raise badRequestError("Unsupported Content-Type.")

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
  if not e.request.isNil and e.request.body.len > 0:
    let rawCt = e.header("Content-Type")
    if rawCt.startsWith("text/xml") or rawCt.startsWith("application/xml"):
      # Go's xml decoder cannot unmarshal into RequestInfo.Body map[string]any.
      raise badRequestError()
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
    for k, v in e.request.headers.table:
      # comma-split values joined back into the whole header line
      let nk = normalizeHeaderKey(k)
      if not info.headers.hasKey(nk): info.headers[nk] = %v.join(", ")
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
