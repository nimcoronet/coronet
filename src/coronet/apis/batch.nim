## Batch API — `POST /api/batch` (port of PocketBase `apis/batch.go`).
##
## Runs several record create/update/upsert/delete requests inside ONE
## database transaction: any sub-request failure rolls back all changes and
## returns `400 {"message":"Batch transaction failed.","data":{...}}`.
##
## The request format mirrors PocketBase:
##
## ```json
## {"requests": [{"method": "POST", "url": "/api/collections/x/records",
##                "headers": {"X": "y"}, "body": {"title": "batch1"}}]}
## ```
##
## Submitted as multipart/form-data the regular fields must be serialized in
## the `@jsonPayload` form value and files under `requests.<N>.<field>` or
## `requests[<N>].<field>` keys.
##
## Each sub-request is dispatched through the router with a fresh
## RequestEvent sharing the parent's auth state (per-request `Authorization`
## headers are ignored, exactly like PocketBase). Note that, unlike Go
## PocketBase which calls the record handlers directly, the sub-requests
## here also re-run the router middlewares.
##
## Transaction timeout: PocketBase aborts the batch from a goroutine after
## `settings.batch.timeout` seconds. Coronet is single threaded, so the
## deadline is enforced around each sub-request (before starting it and
## after it completes); a batch that exceeds it is rolled back the same way.

import std/[json, strutils, times, algorithm, tables, sequtils]
import ../core/[types, request, records]
import ./[server, helpers, middlewares]

# ---------------------------------------------------------------------------
# Settings / helpers
# ---------------------------------------------------------------------------

proc batchConfig(app: App): JsonNode =
  if app.isNil or app.settings.isNil or app.settings.kind != JObject:
    return newJObject()
  let cfg = app.settings.getOrDefault("batch")
  if cfg.isNil or cfg.kind != JObject:
    newJObject()
  else:
    cfg

proc nodeStr(v: JsonNode): string =
  ## PocketBase-style `cast.ToString` for simple JSON values.
  if v.isNil:
    return ""
  case v.kind
  of JString: v.str
  of JInt: $v.getBiggestInt()
  of JFloat: $v.getFloat()
  of JBool: (if v.bval: "true" else: "false")
  else: ""

proc unknownActionResponse(): JsonNode =
  ## `router.ToApiError(errors.New("unknown batch request action"))` shape.
  errorJson(400, "Something went wrong while processing your request.",
    newJObject())

proc extractBatchFiles(e: RequestEvent, index: int): seq[UploadedFile] =
  ## Files under `requests.<N>.<field>` / `requests[<N>].<field>` keys are
  ## re-assigned to sub-request `index` under `<field>`.
  let p1 = "requests." & $index & "."
  let p2 = "requests[" & $index & "]."
  for f in e.files:
    var u = f
    if u.fieldName.startsWith(p1):
      u.fieldName = u.fieldName[p1.len .. ^1]
      result.add u
    elif u.fieldName.startsWith(p2):
      u.fieldName = u.fieldName[p2.len .. ^1]
      result.add u

# ---------------------------------------------------------------------------
# Batch action resolution (ValidBatchActions in batch.go)
# ---------------------------------------------------------------------------

type
  BatchAction = enum
    baUnknown
    baCreate
    baUpdate
    baDelete
    baUpsert

  BatchRoute = tuple[action: BatchAction, meth, url: string]

proc matchBatchRoute(meth, rawUrl: string): BatchRoute =
  ## Matches `<METHOD> <url>` against the allowed record CRUD routes
  ## (`ValidBatchActions` in batch.go). `rawUrl` keeps its query string.
  result = (baUnknown, meth.toUpperAscii, rawUrl)
  if rawUrl.len == 0 or rawUrl[0] != '/':
    return
  let qIdx = rawUrl.find('?')
  let path = if qIdx >= 0: rawUrl[0 ..< qIdx] else: rawUrl
  let segs = path.split('/')
  if segs.len == 5 and segs[1] == "api" and segs[2] == "collections" and
     segs[3].len > 0 and segs[4] == "records":
    case result.meth
    of "POST": result.action = baCreate
    of "PUT": result.action = baUpsert
    else: result.action = baUnknown
  elif segs.len == 6 and segs[1] == "api" and segs[2] == "collections" and
       segs[3].len > 0 and segs[4] == "records" and segs[5].len > 0:
    case result.meth
    of "PATCH": result.action = baUpdate
    of "DELETE": result.action = baDelete
    else: result.action = baUnknown

proc rewriteUpsert(app: App, body: JsonNode, collection, query: string):
    tuple[meth: string, url: string] =
  let id = nodeStr(body.getOrDefault("id"))
  if id.len > 0 and findRecordById(app, collection, id) != nil:
    result.meth = "PATCH"
    result.url = "/api/collections/" & collection & "/records/" & id & query
  else:
    result.meth = "POST"
    result.url = "/api/collections/" & collection & "/records" & query

# ---------------------------------------------------------------------------
# Sub-request processing
# ---------------------------------------------------------------------------

proc processInternalRequest(app: App, base: RequestEvent, meth, rawUrl: string,
                            irHeaders, irBody: JsonNode,
                            files: seq[UploadedFile]):
    tuple[status: int, body: JsonNode] =
  ## Dispatches one sub-request through the router and returns its status
  ## and parsed response body (null when empty).
  let route = matchBatchRoute(meth, rawUrl)
  if route.action == baUnknown:
    return (400, unknownActionResponse())

  var subMeth = route.meth
  var subUrl = route.url
  if route.action == baUpsert:
    let qIdx = rawUrl.find('?')
    let query = if qIdx >= 0: rawUrl[qIdx .. ^1] else: ""
    let collection = rawUrl.split('/')[3]
    let rewritten = rewriteUpsert(app, irBody, collection, query)
    subMeth = rewritten.meth
    subUrl = rewritten.url

  # clone the parent headers, applying the per-request overrides
  # (individual Authorization headers have no effect - the auth state is
  # inherited from the base event)
  var subHeaders = newHttpHeaders()
  if not base.request.headers.isNil:
    for k, v in base.request.headers:
      subHeaders[k] = v
  if not irHeaders.isNil and irHeaders.kind == JObject:
    for k, v in irHeaders.pairs:
      if k.toLowerAscii == "authorization":
        continue
      subHeaders[k] = v.str
  # PocketBase serializes every sub-request body as multipart (regular
  # fields under @jsonPayload + the files as parts); the records handlers
  # require this content type for the file upload flow, so mirror it.
  subHeaders["Content-Type"] = "multipart/form-data; boundary=coronetbatch"

  let subReq = newRequest(subMeth, subUrl, "", subHeaders,
                          base.request.remoteIp)
  subReq.host = base.request.host
  subReq.scheme = base.request.scheme

  let subRes = Response(headers: newHttpHeaders())
  let sub = newRequestEventBase(app, subReq, subRes)
  sub.auth = base.auth
  sub.store = base.store
  sub.store["infoContext"] = %"batch"
  sub.bodyData = if irBody.isNil or irBody.kind != JObject: newJObject() else: irBody
  sub.bodyFiles = files
  sub.parsedBodyFlag = true

  app.dispatch(sub)

  let status = if subRes.status == 0: 204 else: subRes.status
  var bodyNode: JsonNode = newJNull()
  if subRes.body.len > 0:
    try:
      bodyNode = parseJson(subRes.body)
    except CatchableError:
      bodyNode = newJNull()
  (status, bodyNode)

# ---------------------------------------------------------------------------
# Request validation (batchRequestsForm + InternalRequest.Validate)
# ---------------------------------------------------------------------------

const BatchMethods = ["GET", "POST", "PUT", "PATCH", "DELETE"]

proc validationErrorItem(code, message: string, params: JsonNode = nil): JsonNode =
  result = newJObject()
  result["code"] = %code
  result["message"] = %message
  if not params.isNil:
    result["params"] = params

proc validateBatchRequests(requests: JsonNode, maxRequests: int): JsonNode =
  ## Returns the `data` object for a 400 "Invalid batch request data."
  ## response, or nil when the batch form is valid.
  if requests.isNil or requests.kind == JNull or requests.elems.len == 0:
    return %*{"requests":
        validationErrorItem("validation_required", "Cannot be blank.")}

  if requests.elems.len > maxRequests:
    return %*{"requests": validationErrorItem("validation_length_too_long",
        "The length must be no more than " & $maxRequests & ".",
        %*{"max": maxRequests, "min": 0})}

  var itemErrors: seq[tuple[idx: int, errors: JsonNode]]
  for i, ir in requests.elems:
    var errs = newJObject()
    let meth = ir.getOrDefault("method")
    let url = ir.getOrDefault("url")
    if meth.isNil or meth.kind != JString or meth.str.len == 0:
      errs["method"] = validationErrorItem("validation_required", "Cannot be blank.")
    elif meth.str notin BatchMethods:
      errs["method"] = validationErrorItem("validation_in_invalid", "Must be a valid value.")
    if url.isNil or url.kind != JString or url.str.len == 0:
      errs["url"] = validationErrorItem("validation_required", "Cannot be blank.")
    elif url.str.len > 2000:
      errs["url"] = validationErrorItem("validation_length_too_long",
        "The length must be no more than 2000.",
        %*{"max": 2000, "min": 0})
    if errs.len > 0:
      itemErrors.add (i, errs)

  if itemErrors.len == 0:
    return nil

  # ozzo-validation serializes nested errors with alphabetically sorted keys
  itemErrors.sort(proc (a, b: tuple[idx: int, errors: JsonNode]): int =
    cmp($a.idx, $b.idx))
  let requestsErrors = newJObject()
  for (idx, errs) in itemErrors:
    var sortedErrs = newJObject()
    for k in toSeq(errs.keys).sorted(system.cmp[string]):
      sortedErrs[k] = errs[k]
    requestsErrors[$idx] = sortedErrs
  result = newJObject()
  result["requests"] = requestsErrors

proc readBatchForm(e: RequestEvent): JsonNode =
  ## Loads and structurally validates the submitted `requests` array.
  ## Raises the bind/ApiError responses like PocketBase's BindBody.
  var data: JsonNode = nil
  try:
    data = e.body
  except ApiError:
    raise badRequestError("Failed to read the submitted batch data.")
  if data.isNil or data.kind != JObject:
    raise badRequestError("Failed to read the submitted batch data.")

  let requests = data.getOrDefault("requests")
  if requests.isNil or requests.kind == JNull:
    return nil
  if requests.kind != JArray:
    raise badRequestError("Failed to read the submitted batch data.")
  for ir in requests.elems:
    if ir.isNil or ir.kind != JObject:
      raise badRequestError("Failed to read the submitted batch data.")
    # "method"/"url" must be strings (Go's json unmarshal into the
    # InternalRequest struct fails for anything else)
    for key in ["method", "url"]:
      let n = ir.getOrDefault(key)
      if not n.isNil and n.kind != JString and n.kind != JNull:
        raise badRequestError("Failed to read the submitted batch data.")
    # "headers" must be an object of strings; "body" an object
    let headers = ir.getOrDefault("headers")
    if not headers.isNil and headers.kind == JObject:
      for k, v in headers.pairs:
        if v.isNil or v.kind != JString:
          raise badRequestError("Failed to read the submitted batch data.")
    elif not headers.isNil and headers.kind != JNull:
      raise badRequestError("Failed to read the submitted batch data.")
    let bodyNode = ir.getOrDefault("body")
    if not bodyNode.isNil and bodyNode.kind != JObject and bodyNode.kind != JNull:
      raise badRequestError("Failed to read the submitted batch data.")
  requests

# ---------------------------------------------------------------------------
# Batch transaction
# ---------------------------------------------------------------------------

type
  BatchOutcome = enum boCommitted, boRequestFailed, boTimedOut

proc runBatchTransaction(app: App, base: RequestEvent, requests: JsonNode,
                         timeoutMs: int64):
    tuple[outcome: BatchOutcome, results: seq[JsonNode],
          failedIndex: int, failedResponse: JsonNode] =
  var failedIndex = -1
  var failedResponse: JsonNode = nil
  var timedOut = false
  var results: seq[JsonNode] = @[]
  let started = epochTime()

  proc elapsedMs(): int64 =
    int64((epochTime() - started) * 1000.0)

  try:
    app.db.transaction(proc () =
      for i, ir in requests.elems:
        if elapsedMs() >= timeoutMs:
          timedOut = true
          raise newException(ValueError, "batch transaction timeout")
        let meth = ir.getOrDefault("method").getStr("")
        let url = ir.getOrDefault("url").getStr("")
        let irHeaders = ir.getOrDefault("headers")
        let irBody = ir.getOrDefault("body")
        let files = extractBatchFiles(base, i)
        let sub = processInternalRequest(app, base, meth, url, irHeaders,
                                         irBody, files)
        if sub.status >= 400:
          failedIndex = i
          failedResponse = sub.body
          raise newException(ValueError, "batch request failed")
        results.add %*{"body": sub.body, "status": sub.status}
        if elapsedMs() >= timeoutMs:
          timedOut = true
          raise newException(ValueError, "batch transaction timeout")
    )
    result = (boCommitted, results, -1, nil)
  except CatchableError:
    if timedOut:
      result = (boTimedOut, @[], -1, nil)
    elif failedIndex >= 0:
      if failedResponse.isNil or failedResponse.kind != JObject:
        failedResponse = unknownActionResponse()
      result = (boRequestFailed, @[], failedIndex, failedResponse)
    else:
      # unexpected internal error (e.g. failed BEGIN) - fail the whole batch
      result = (boRequestFailed, @[], 0, unknownActionResponse())

proc batchTransaction(e: RequestEvent) =
  let app = e.app
  let cfg = app.batchConfig()

  let enabled = cfg.getOrDefault("enabled").getBool(false)
  let maxRequests = int(cfg.getOrDefault("maxRequests").getBiggestInt(0))
  if not enabled or maxRequests <= 0:
    raise forbiddenError("Batch requests are not allowed.")

  var timeoutSecs = cfg.getOrDefault("timeout").getBiggestInt(0)
  if timeoutSecs <= 0:
    timeoutSecs = 3
  let timeoutMs = timeoutSecs * 1000

  var maxBodySize = cfg.getOrDefault("maxBodySize").getBiggestInt(0)
  if maxBodySize <= 0:
    maxBodySize = 128'i64 * 1024 * 1024
  if int64(e.request.body.len) > maxBodySize:
    raise newApiError(413, "Request entity too large.")

  # load the base requests data (json body or multipart @jsonPayload)
  let requests = e.readBatchForm()

  # validate the batch request form
  let invalid = validateBatchRequests(requests, maxRequests)
  if not invalid.isNil:
    raise badRequestError("Invalid batch request data.", invalid)

  let ev = inherit(e, BatchRequestEvent(batch: requests))
  app.onBatchRequest.trigger(ev, proc (be: BatchRequestEvent) =
    let batch = if not be.batch.isNil and be.batch.kind == JArray: be.batch
                else: newJArray()
    let run = app.runBatchTransaction(be, batch, timeoutMs)
    case run.outcome
    of boCommitted:
      be.json(200, %run.results)
    of boTimedOut:
      # note: no 408 response because some browsers perform automatic retry
      raise badRequestError("Batch transaction failed.")
    of boRequestFailed:
      let item = newJObject()
      item["code"] = %"batch_request_failed"
      item["message"] = %"Batch request failed."
      item["response"] = run.failedResponse
      let requestsErrors = newJObject()
      requestsErrors[$run.failedIndex] = item
      raise badRequestError("Batch transaction failed.",
        %*{"requests": requestsErrors}))

# ---------------------------------------------------------------------------
# Routes
# ---------------------------------------------------------------------------

proc bindBatchApi*(app: App, api: RouterGroup[RequestEvent]) =
  ## Registers the batch API routes on the "/api" router group.
  let sub = api.group("/batch")
  discard sub.post("", batchTransaction)
    .unbindMw(DefaultBodyLimitMiddlewareId) # the body limit is inlined
