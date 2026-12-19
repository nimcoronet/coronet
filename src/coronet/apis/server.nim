## HTTP server: adapts std/asynchttpserver requests to RequestEvents, runs the
## router middleware chain synchronously and writes the response (or hands the
## socket to a stream callback for SSE / large files).

import std/[asyncdispatch, asyncnet, json, strutils, uri, httpcore,
            algorithm, nativesockets, tables]
import ../vendor/asynchttpserver except Request
import ../core/[types, request]
import ../tools/inflector

export request

const DefaultMaxBody* = 256 * 1024 * 1024   ## hard socket-level cap; per-route limits are enforced by middleware

# ---------------------------------------------------------------------------
# Optional deferred response support (async JS routes). Keyed by the live
# RequestEvent while it is being handled; empty in the normal synchronous path.

var pendingFutures = initTable[pointer, Future[void]]()

proc setPendingFuture*(e: RequestEvent, fut: Future[void]) =
  ## Registers a future the socket server/test helper awaits after dispatch
  ## returns before writing the response.
  if e.isNil or fut.isNil: return
  pendingFutures[cast[pointer](e)] = fut

proc hasPendingFuture*(e: RequestEvent): bool =
  if e.isNil: return false
  pendingFutures.hasKey(cast[pointer](e))

proc takePendingFuture*(e: RequestEvent): Future[void] =
  if e.isNil: return nil
  let key = cast[pointer](e)
  if pendingFutures.hasKey(key):
    result = pendingFutures[key]
    pendingFutures.del(key)

proc sentenizeErrorData(node: JsonNode): JsonNode =
  ## PocketBase Sentenizes every serialized validation error leaf message.
  if node.isNil:
    return nil
  case node.kind
  of JObject:
    result = newJObject()
    for k, v in node.pairs:
      if k == "message" and not v.isNil and v.kind == JString:
        result[k] = newJString(sentenize(v.str))
      else:
        result[k] = sentenizeErrorData(v)
  of JArray:
    result = newJArray()
    for item in node.elems:
      result.add sentenizeErrorData(item)
  else:
    result = node

proc errorJson*(status: int, message: string, data: JsonNode): JsonNode =
  %*{"data": sentenizeErrorData(if data.isNil: newJObject() else: data),
     "message": sentenize(message), "status": status}

proc writeError*(e: RequestEvent, status: int, message: string, data: JsonNode = nil) =
  e.response.stream = nil
  e.json(status, errorJson(status, message, data))

proc authPreservesUnsupported(path: string): bool =
  ## Auth handlers wrapping BindBody with firstApiError return PB's
  ## ErrUnsupportedContentType ApiError directly (unlike the two handlers
  ## that explicitly replace its message).
  const suffixes = [
    "/request-otp", "/request-verification", "/request-password-reset",
    "/request-email-change", "/confirm-verification", "/confirm-email-change",
    "/auth-with-password", "/auth-with-otp", "/auth-with-oauth2"
  ]
  for suffix in suffixes:
    if path.endsWith(suffix):
      return true
  false

proc handleException*(e: RequestEvent, err: ref Exception) =
  ## Converts any exception into the PocketBase error JSON response.
  if err of ApiError:
    let a = (ref ApiError)(err)
    var msg = a.msg
    var data = a.data
    if not e.isNil and e.store.hasKey("__pbUnsupportedContentType") and
       not e.request.isNil and authPreservesUnsupported(e.request.path):
      msg = "Unsupported Content-Type."
      data = newJObject()
    e.writeError(a.status, msg, data)
  elif err of ValidationError:
    let v = (ref ValidationError)(err)
    e.writeError(400, "An error occurred while validating the submitted data.", v.errors)
  else:
    if e.app != nil and e.app.config.isDev:
      stderr.writeLine("[coronet] unhandled error: ", err.msg, "\n", err.getStackTrace())
    e.writeError(500, "Something went wrong while processing your request.")

proc sortedRootMiddlewares(app: App): seq[Middleware[RequestEvent]] =
  result = app.router.middlewares
  result.sort(proc (a, b: Middleware[RequestEvent]): int = cmp(a.priority, b.priority), SortOrder.Ascending)

proc dispatch*(app: App, e: RequestEvent) =
  ## Routes and runs the request synchronously. Never raises.
  try:
    let m = app.router.match(e.request.httpMethod, e.request.path)
    if m.found:
      e.request.pathParams = m.params
      runChain(e, m.middlewares, m.route.action)
    else:
      let mismatch = m.methodMismatch
      runChain(e, app.sortedRootMiddlewares, proc (ev: RequestEvent) =
        if mismatch: raise newApiError(405, "Method Not Allowed.")
        raise notFoundError())
    if not e.response.written and not hasPendingFuture(e):
      e.response.status = 204
  except CatchableError as err:
    e.handleException(err)
  except Defect as err:
    stderr.writeLine("[coronet] defect while handling request: ", err.msg, "\n", err.getStackTrace())
    e.handleException(err)

proc newRequest*(httpMethod, url: string, body = "", headers: HttpHeaders = nil,
                 remoteIp = "127.0.0.1"): Request =
  let u = parseUri(url)
  result = Request(
    httpMethod: httpMethod.toUpperAscii,
    path: (if u.path.len == 0: "/" else: u.path),
    rawQuery: u.query,
    query: parseQueryString(u.query),
    headers: (if headers.isNil: newHttpHeaders() else: headers),
    body: body,
    remoteIp: remoteIp,
    realIp: remoteIp,
    scheme: "http",
  )
  result.host = result.headers.getOrDefault("Host").toString

proc testRequest*(app: App, httpMethod, url: string, body = "",
                  headers: openArray[(string, string)] = []): Response =
  ## In-process request without sockets (for tests). Stream responses are not run.
  var h = newHttpHeaders()
  for (k, v) in headers:
    # store values exactly like the socket server's header parser
    for (hk, hv) in splitHeaderLine(k & ": " & v): h.add(hk, hv)
  if body.len > 0 and not h.hasKey("Content-Type"):
    h["Content-Type"] = "application/json"
  let req = newRequest(httpMethod, url, body, h)
  let res = Response(headers: newHttpHeaders())
  let e = newRequestEventBase(app, req, res)
  app.dispatch(e)
  let pending = takePendingFuture(e)
  if not pending.isNil:
    waitFor pending
    if res.status == 0:
      res.status = 204
  res

proc statusLine(status: int): string =
  "HTTP/1.1 " & $HttpCode(status)

proc writeStreamHeaders(sock: AsyncSocket, res: Response): Future[void] =
  var msg = statusLine(res.status) & "\c\L"
  for k, v in res.headers:
    msg.add(k & ": " & v & "\c\L")
  msg.add("\c\L")
  sock.send(msg)

type
  ResolverOutcome* = enum
    roApp          ## dispatch `app` with the (possibly rewritten) `path`
    roRedirect     ## 301 to the absolute-or-relative `location`
    roNotFound     ## PocketBase-shaped 404 JSON
    roUnavailable  ## 503 "Tenant temporarily unavailable."
    roTooMany      ## 503 "Too many active tenants, try again later."
    roSuspended    ## 503 "Tenant suspended."

  ResolvedRequest* = object
    outcome*: ResolverOutcome
    app*: App                 ## roApp: the app that should handle the request
    path*: string             ## roApp: dispatch path (tenant prefix stripped)
    basePath*: string         ## roApp: stripped prefix ("/t/acme") or ""
    location*: string         ## roRedirect: Location header value
    finish*: proc () {.closure, gcsafe.}
      ## roApp: called exactly once after the response has been fully
      ## written (a stream response counts once the stream finished); nil
      ## when there is nothing to release.

  RequestResolver* = proc (httpMethod, hostHeader, path,
                           rawQuery: string): ResolvedRequest {.closure, gcsafe.}
    ## Maps an incoming request to the App that should serve it, before any
    ## RequestEvent exists. Must not leak exceptions for expected cases;
    ## unexpected ones become a 500.

proc resolverOutcomeResponse*(outcome: ResolverOutcome): Response =
  ## The Response for a resolver-level failure (no tenant matched, tenant
  ## failed to open, or every tenant slot is pinned) in PocketBase's JSON
  ## error shape.
  result = Response(headers: newHttpHeaders())
  var status = 404
  var message = "The requested resource wasn't found."
  case outcome
  of roApp, roRedirect:
    discard
  of roNotFound:
    discard
  of roUnavailable:
    status = 503
    message = "Tenant temporarily unavailable."
  of roTooMany:
    status = 503
    message = "Too many active tenants, try again later."
  of roSuspended:
    status = 503
    message = "Tenant suspended."
  result.status = status
  result.headers["Content-Type"] = "application/json"
  result.body = $errorJson(status, message, nil)
  result.written = true

proc writeResponseTo(req: asynchttpserver.Request, r: Request,
                     res: Response): Future[void] {.async.} =
  ## Sends a completed Response (or hands the socket to its stream callback).
  if res.status == 0: res.status = 200
  if res.stream != nil:
    if not res.headers.hasKey("Connection"): res.headers["Connection"] = "close"
    try:
      await writeStreamHeaders(req.client, res)
      await res.stream(req.client)
    except CatchableError:
      discard
    if not req.client.isClosed: req.client.close()
  else:
    let isHead = r.httpMethod == "HEAD"
    if isHead:
      res.headers["Content-Length"] = $res.body.len
      await req.client.send(statusLine(res.status) & "\c\L" &
        (block:
          var s = ""
          for k, v in res.headers: s.add(k & ": " & v & "\c\L")
          s) & "\c\L")
    else:
      await req.respond(HttpCode(res.status), res.body, res.headers)

proc handleHttpResolved(resolver: RequestResolver,
                        req: asynchttpserver.Request) {.async.} =
  ## Entry point used by `listenAndServeResolved`: every accepted request is
  ## first mapped to an App (and possibly rewritten path) by `resolver`, then
  ## dispatched through that app's router exactly like in single-tenant mode.
  let r = newRequest($req.reqMethod, $req.url, req.body, req.headers, req.hostname)
  r.path = req.url.path
  r.rawQuery = req.url.query
  r.query = parseQueryString(req.url.query)
  var finish: proc () {.closure, gcsafe.} = nil
  try:
    var resolved: ResolvedRequest
    var resolveFailed = false
    try:
      {.cast(gcsafe).}:
        resolved = resolver(r.httpMethod, r.host, req.url.path, req.url.query)
    except CatchableError as err:
      stderr.writeLine("[coronet] request resolver failed: ", err.msg)
      resolveFailed = true
    if resolveFailed:
      let res = resolverOutcomeResponse(roNotFound)
      # an unexpected resolver error is a server-side problem, not a 404;
      # answer the generic 500 like an unhandled handler error
      res.status = 500
      res.body = $errorJson(500, "Something went wrong while processing your request.", nil)
      await writeResponseTo(req, r, res)
      return
    case resolved.outcome
    of roApp:
      r.path = resolved.path
      r.basePath = resolved.basePath
      finish = resolved.finish
      let res = Response(headers: newHttpHeaders())
      let e = newRequestEventBase(resolved.app, r, res)
      {.cast(gcsafe).}:
        resolved.app.dispatch(e)
      let pending = takePendingFuture(e)
      if not pending.isNil:
        await pending
        if res.status == 0:
          res.status = 204
      await writeResponseTo(req, r, res)
    of roRedirect:
      let res = Response(headers: newHttpHeaders())
      res.status = 301
      res.headers["Location"] = resolved.location
      res.body = ""
      res.written = true
      await writeResponseTo(req, r, res)
    of roNotFound, roUnavailable, roTooMany, roSuspended:
      let res = resolverOutcomeResponse(resolved.outcome)
      await writeResponseTo(req, r, res)
  finally:
    if not finish.isNil:
      {.cast(gcsafe).}:
        finish()

proc singleAppResolver*(app: App): RequestResolver =
  ## The resolver used by `listenAndServe(app, ...)`: every request goes to
  ## `app`, paths unchanged.
  result = proc (httpMethod, hostHeader, path, rawQuery: string): ResolvedRequest {.closure, gcsafe.} =
    ResolvedRequest(outcome: roApp, app: app, path: path)

proc parseAddress*(address: string): (string, Port) =
  ## "127.0.0.1:8090", ":8090", "0.0.0.0:80"
  let idx = address.rfind(':')
  if idx < 0: return (address, Port(8090))
  let host = address[0 ..< idx]
  (host, Port(parseInt(address[idx + 1 .. ^1])))

proc listenAndServeResolved*(resolver: RequestResolver, address: string,
                             maxBody = DefaultMaxBody) {.async.} =
  ## Serves until the process exits, dispatching every request through
  ## `resolver` (which decides which App handles it and at which path).
  let server = newAsyncHttpServer(reuseAddr = true, maxBody = maxBody)
  let (host, port) = parseAddress(address)
  server.listen(port, host)
  let cb = proc (req: asynchttpserver.Request): Future[void] {.closure, gcsafe.} =
    {.cast(gcsafe).}:
      result = handleHttpResolved(resolver, req)
  while true:
    if server.shouldAcceptRequest():
      await server.acceptRequest(cb)
    else:
      await sleepAsync(50)

proc listenAndServe*(app: App, address: string, maxBody = DefaultMaxBody) {.async.} =
  ## Serves until the process exits. Bootstrap must already have happened.
  await listenAndServeResolved(singleAppResolver(app), address, maxBody)
