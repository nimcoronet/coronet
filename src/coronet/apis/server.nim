## HTTP server: adapts std/asynchttpserver requests to RequestEvents, runs the
## router middleware chain synchronously and writes the response (or hands the
## socket to a stream callback for SSE / large files).

import std/[asyncdispatch, asyncnet, json, strutils, uri, httpcore,
            algorithm, nativesockets]
import ../vendor/asynchttpserver except Request
import ../core/[types, request]
import ../tools/inflector

export request

const DefaultMaxBody* = 256 * 1024 * 1024   ## hard socket-level cap; per-route limits are enforced by middleware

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
    if not e.response.written:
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
  for (k, v) in headers: h[k] = v
  if body.len > 0 and not h.hasKey("Content-Type"):
    h["Content-Type"] = "application/json"
  let req = newRequest(httpMethod, url, body, h)
  let res = Response(headers: newHttpHeaders())
  let e = newRequestEventBase(app, req, res)
  app.dispatch(e)
  res

proc statusLine(status: int): string =
  "HTTP/1.1 " & $HttpCode(status)

proc writeStreamHeaders(sock: AsyncSocket, res: Response): Future[void] =
  var msg = statusLine(res.status) & "\c\L"
  for k, v in res.headers:
    msg.add(k & ": " & v & "\c\L")
  msg.add("\c\L")
  sock.send(msg)

proc handleHttp(app: App, req: asynchttpserver.Request) {.async.} =
  let r = newRequest($req.reqMethod, $req.url, req.body, req.headers, req.hostname)
  r.path = req.url.path
  r.rawQuery = req.url.query
  r.query = parseQueryString(req.url.query)
  let res = Response(headers: newHttpHeaders())
  let e = newRequestEventBase(app, r, res)
  {.cast(gcsafe).}:
    app.dispatch(e)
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

proc parseAddress*(address: string): (string, Port) =
  ## "127.0.0.1:8090", ":8090", "0.0.0.0:80"
  let idx = address.rfind(':')
  if idx < 0: return (address, Port(8090))
  let host = address[0 ..< idx]
  (host, Port(parseInt(address[idx + 1 .. ^1])))

proc listenAndServe*(app: App, address: string, maxBody = DefaultMaxBody) {.async.} =
  ## Serves until the process exits. Bootstrap must already have happened.
  let server = newAsyncHttpServer(reuseAddr = true, maxBody = maxBody)
  let (host, port) = parseAddress(address)
  server.listen(port, host)
  let cb = proc (req: asynchttpserver.Request): Future[void] {.closure, gcsafe.} =
    {.cast(gcsafe).}:
      result = handleHttp(app, req)
  while true:
    if server.shouldAcceptRequest():
      await server.acceptRequest(cb)
    else:
      await sleepAsync(50)
