## Global and route middlewares (port of PocketBase `apis/middlewares*.go`).

import std/[json, strutils, times, uri, algorithm]
import ../core/[types, request, tokens, collections_db]
import ../core/logs as coreLogs
import ../tools/inflector
import ./helpers

export types

# ---------------------------------------------------------------------------
# Middleware ids / priorities / store keys

const
  RequestEventKeyLogMeta* = "pbLogMeta"
  RequestEventKeyExecStart* = "__execStart"
  RequestEventKeySkipSuccessActivityLog* = "__skipSuccessActivityLogger"

  DefaultWWWRedirectMiddlewarePriority* = -99999
  DefaultWWWRedirectMiddlewareId* = "pbWWWRedirect"

  DefaultRateLimitMiddlewareId* = "pbRateLimit"
  DefaultRateLimitMiddlewarePriority* = -1000

  DefaultActivityLoggerMiddlewarePriority* =
    DefaultRateLimitMiddlewarePriority - 40
  DefaultActivityLoggerMiddlewareId* = "pbActivityLogger"
  DefaultSkipSuccessActivityLogMiddlewareId* = "pbSkipSuccessActivityLog"

  DefaultPanicRecoverMiddlewarePriority* =
    DefaultRateLimitMiddlewarePriority - 30
  DefaultPanicRecoverMiddlewareId* = "pbPanicRecover"

  DefaultLoadAuthTokenMiddlewarePriority* =
    DefaultRateLimitMiddlewarePriority - 20
  DefaultLoadAuthTokenMiddlewareId* = "pbLoadAuthToken"

  DefaultSuperuserIPsWhitelistMiddlewarePriority* =
    DefaultLoadAuthTokenMiddlewarePriority + 5
  DefaultSuperuserIPsWhitelistMiddlewareId* = "pbSuperuserIPsWhitelist"

  DefaultSecurityHeadersMiddlewarePriority* =
    DefaultRateLimitMiddlewarePriority - 10
  DefaultSecurityHeadersMiddlewareId* = "pbSecurityHeaders"

  DefaultRejectUnknownTokenMiddlewarePriority* = 9999
  DefaultRejectUnknownTokenMiddlewareId* = "pbRejectUnknownToken"

  DefaultCorsMiddlewareId* = "pbCors"
  DefaultCorsMiddlewarePriority* = DefaultActivityLoggerMiddlewarePriority - 1

  DefaultBodyLimitMiddlewareId* = "pbBodyLimit"
  DefaultBodyLimitMiddlewarePriority* = DefaultRateLimitMiddlewarePriority + 10

  DefaultRequireGuestOnlyMiddlewareId* = "pbRequireGuestOnly"
  DefaultRequireAuthMiddlewareId* = "pbRequireAuth"
  DefaultRequireSuperuserAuthMiddlewareId* = "pbRequireSuperuserAuth"
  DefaultRequireSuperuserOrOwnerAuthMiddlewareId* =
    "pbRequireSuperuserOrOwnerAuth"
  DefaultRequireSameCollectionContextAuthMiddlewareId* =
    "pbRequireSameCollectionContextAuth"

  DefaultMaxBodyLimit* = 32'i64 * 1024 * 1024
  RateLimitersStoreKey = "__pbRateLimiters__"

# ---------------------------------------------------------------------------
# Small JSON helpers

proc jsonStr(n: JsonNode, key: string, default = ""): string =
  if n.isNil or n.kind != JObject:
    return default
  let v = n.getOrDefault(key)
  if not v.isNil and v.kind == JString:
    v.str
  else:
    default

proc jsonBool(n: JsonNode, key: string, default = false): bool =
  if n.isNil or n.kind != JObject:
    return default
  let v = n.getOrDefault(key)
  if not v.isNil and v.kind == JBool:
    v.bval
  else:
    default

proc jsonInt(n: JsonNode, key: string, default = 0'i64): int64 =
  if n.isNil or n.kind != JObject:
    return default
  let v = n.getOrDefault(key)
  if v.isNil:
    return default
  case v.kind
  of JInt: v.getBiggestInt().int64
  of JFloat: int64(v.getFloat())
  else: default

proc settingObj(app: App, key: string): JsonNode =
  if app.isNil or app.settings.isNil or app.settings.kind != JObject:
    return nil
  let n = app.settings.getOrDefault(key)
  if not n.isNil and n.kind == JObject: n else: nil

proc headerValue(e: RequestEvent, name: string): string =
  if e.isNil or e.request.isNil or e.request.headers.isNil:
    return ""
  # all comma-split values, joined back (see request.header)
  seq[string](e.request.headers.getOrDefault(name)).join(", ")

proc settingsStringList(n: JsonNode, key: string): seq[string] =
  result = @[]
  if n.isNil or n.kind != JObject:
    return
  let arr = n.getOrDefault(key)
  if arr.isNil or arr.kind != JArray:
    return
  for item in arr:
    if not item.isNil and item.kind == JString:
      result.add item.str

# ---------------------------------------------------------------------------
# Authentication middleware chain

proc loadAuthToken*(): Middleware[RequestEvent] =
  Middleware[RequestEvent](
    id: DefaultLoadAuthTokenMiddlewareId,
    priority: DefaultLoadAuthTokenMiddlewarePriority,
    fn: proc (e: RequestEvent) =
      if e.auth.isNil:
        let token = e.bearerToken
        if token.len > 0:
          let record = findRecordByToken(e.app, token, TokenTypeAuth)
          if not record.isNil:
            e.auth = record
      e.next()
  )

proc rejectUnknownToken*(): Middleware[RequestEvent] =
  Middleware[RequestEvent](
    id: DefaultRejectUnknownTokenMiddlewareId,
    priority: DefaultRejectUnknownTokenMiddlewarePriority,
    fn: proc (e: RequestEvent) =
      if e.auth.isNil and e.bearerToken.len > 0:
        raise newApiError(401, "Missing or invalid authentication.")
      e.next()
  )

proc securityHeaders*(): Middleware[RequestEvent] =
  Middleware[RequestEvent](
    id: DefaultSecurityHeadersMiddlewareId,
    priority: DefaultSecurityHeadersMiddlewarePriority,
    fn: proc (e: RequestEvent) =
      if not e.response.isNil:
        if e.response.headers.isNil:
          e.response.headers = newHttpHeaders()
        e.response.headers["X-XSS-Protection"] = "1; mode=block"
        e.response.headers["X-Content-Type-Options"] = "nosniff"
        e.response.headers["X-Frame-Options"] = "SAMEORIGIN"
        e.response.headers["Cross-Origin-Opener-Policy"] = "same-origin"
      e.next()
  )

proc superuserIPsWhitelist*(): Middleware[RequestEvent] =
  Middleware[RequestEvent](
    id: DefaultSuperuserIPsWhitelistMiddlewareId,
    priority: DefaultSuperuserIPsWhitelistMiddlewarePriority,
    fn: proc (e: RequestEvent) =
      if e.isSuperuserAuth():
        var ips: seq[string] = @[]
        if not e.app.isNil and not e.app.settings.isNil and
           e.app.settings.kind == JObject:
          let arr = e.app.settings.getOrDefault("superuserIPs")
          if not arr.isNil and arr.kind == JArray:
            for item in arr:
              if not item.isNil and item.kind == JString:
                ips.add item.str
        if ips.len > 0 and not isIPInList(ips, realIp(e)):
          raise forbiddenError("You are not allowed to perform this request.")
      e.next()
  )

proc panicRecover*(): Middleware[RequestEvent] =
  Middleware[RequestEvent](
    id: DefaultPanicRecoverMiddlewareId,
    priority: DefaultPanicRecoverMiddlewarePriority,
    fn: proc (e: RequestEvent) =
      e.next()
  )

# ---------------------------------------------------------------------------
# CORS (port of echo middleware via PocketBase middlewares_cors.go)

proc exactWildcardMatch*(domain, pattern: string): bool =
  ## Compares domain with a `*` single-segment wildcard pattern.
  let didxScheme = domain.find(':')
  let pidxScheme = pattern.find(':')
  if didxScheme == -1 or pidxScheme == -1 or
     domain[0 ..< didxScheme] != pattern[0 ..< pidxScheme]:
    return false

  let didx = domain.find("://")
  let pidx = pattern.find("://")
  if didx == -1 or pidx == -1:
    return false

  let domAuth = domain[didx + 3 .. ^1]
  if domAuth.len > 253:
    return false
  let patAuth = pattern[pidx + 3 .. ^1]

  var domComp = domAuth.split('.')
  var patComp = patAuth.split('.')
  domComp.reverse()
  patComp.reverse()
  if domComp.len != patComp.len:
    return false
  for i, v in domComp:
    let p = patComp[i]
    if p == "*":
      continue
    if p != v:
      return false
  true

proc globMatch(text, pattern: string): bool =
  ## Matches `*` (any chars) and `?` (single char) patterns (PB regex fallback).
  var ti = 0
  var pi = 0
  var starIdx = -1
  var matchIdx = 0
  while ti < text.len:
    if pi < pattern.len and (pattern[pi] == '?' or pattern[pi] == text[ti]):
      inc ti
      inc pi
    elif pi < pattern.len and pattern[pi] == '*':
      starIdx = pi
      matchIdx = ti
      inc pi
    elif starIdx != -1:
      pi = starIdx + 1
      inc matchIdx
      ti = matchIdx
    else:
      return false
  while pi < pattern.len and pattern[pi] == '*':
    inc pi
  pi == pattern.len

proc cors*(allowOrigins: seq[string] = @["*"]): Middleware[RequestEvent] =
  let origins = if allowOrigins.len == 0: @["*"] else: allowOrigins
  const allowMethods = "GET,HEAD,PUT,PATCH,POST,DELETE"
  Middleware[RequestEvent](
    id: DefaultCorsMiddlewareId,
    priority: DefaultCorsMiddlewarePriority,
    fn: proc (e: RequestEvent) =
      let origin = headerValue(e, "Origin")
      if not e.response.isNil and e.response.headers.isNil:
        e.response.headers = newHttpHeaders()
      e.response.headers.add("Vary", "Origin")
      let preflight = e.request.httpMethod.toUpperAscii == "OPTIONS"

      if origin.len == 0:
        if preflight:
          e.noContent(204)
          return
        e.next()
        return

      var allowOrigin = ""
      for o in origins:
        if o == "*" or o == origin:
          allowOrigin = o
          break
        if exactWildcardMatch(origin, o):
          allowOrigin = origin
          break

      if allowOrigin.len == 0 and origin.len <= 261 and "://" in origin:
        for o in origins:
          if o == "*":
            continue
          if globMatch(origin, o):
            allowOrigin = origin
            break

      if allowOrigin.len == 0:
        if preflight:
          e.noContent(204)
          return
        e.next()
        return

      e.response.headers["Access-Control-Allow-Origin"] = allowOrigin

      if not preflight:
        e.next()
        return

      e.response.headers.add("Vary", "Access-Control-Request-Method")
      e.response.headers.add("Vary", "Access-Control-Request-Headers")
      e.response.headers["Access-Control-Allow-Methods"] = allowMethods
      let reqHeaders = headerValue(e, "Access-Control-Request-Headers")
      if reqHeaders.len > 0:
        e.response.headers["Access-Control-Allow-Headers"] = reqHeaders
      e.noContent(204)
  )

# ---------------------------------------------------------------------------
# Body limit

proc bodyLimit*(limitBytes: int64): Middleware[RequestEvent] =
  Middleware[RequestEvent](
    id: DefaultBodyLimitMiddlewareId,
    priority: DefaultBodyLimitMiddlewarePriority,
    fn: proc (e: RequestEvent) =
      if limitBytes > 0 and not e.request.isNil:
        if int64(e.request.body.len) > limitBytes:
          raise newApiError(413, "Request entity too large.")
      e.next()
  )

proc bodyLimit*(limitBytes: int): Middleware[RequestEvent] =
  bodyLimit(int64(limitBytes))

# ---------------------------------------------------------------------------
# Rate limit

proc rateLimitsConfig(e: RequestEvent): JsonNode =
  if e.app.isNil or e.app.settings.isNil or e.app.settings.kind != JObject:
    return newJObject()
  let cfg = e.app.settings.getOrDefault("rateLimits")
  if cfg.isNil or cfg.kind != JObject:
    newJObject()
  else:
    cfg

proc findRateLimitRule(cfg: JsonNode, searchLabels: seq[string],
                       audiences: seq[string]): tuple[rule: JsonNode, ok: bool] =
  var rules: seq[JsonNode] = @[]
  let rulesNode = cfg.getOrDefault("rules")
  if not rulesNode.isNil and rulesNode.kind == JArray:
    for item in rulesNode:
      if not item.isNil and item.kind == JObject:
        rules.add item

  var prefixRules: seq[int] = @[]
  for i, label in searchLabels:
    for j in 0 ..< rules.len:
      let r = rules[j]
      let rLabel = jsonStr(r, "label")
      let rAudience = jsonStr(r, "audience")
      if label == rLabel and
         (audiences.len == 0 or rAudience in audiences):
        return (r, true)
      if i == 0 and rLabel.endsWith("/"):
        prefixRules.add j
    if prefixRules.len > 0:
      for j in prefixRules:
        let r = rules[j]
        let rLabel = jsonStr(r, "label")
        let rAudience = jsonStr(r, "audience")
        if (label & "/").startsWith(rLabel) and
           (audiences.len == 0 or rAudience in audiences):
          return (r, true)
  (nil, false)

proc getRateLimitersRoot(e: RequestEvent): JsonNode =
  if e.app.store.hasKey(RateLimitersStoreKey):
    let v = e.app.store[RateLimitersStoreKey]
    if not v.isNil and v.kind == JObject:
      return v
  result = newJObject()
  e.app.store[RateLimitersStoreKey] = result

proc consumeRateLimit(e: RequestEvent, rtId: string, rule: JsonNode) =
  let audience = jsonStr(rule, "audience")
  if audience == "@guest" and not e.auth.isNil:
    return
  if audience == "@auth" and e.auth.isNil:
    return

  let ruleMax = int(jsonInt(rule, "maxRequests"))
  let ruleDuration = jsonInt(rule, "duration")
  let clientKey = realIp(e)
  if clientKey.len == 0:
    return

  let root = getRateLimitersRoot(e)
  var limiter = root.getOrDefault(rtId)
  if limiter.isNil or limiter.kind != JObject:
    limiter = newJObject()
    limiter["maxAllowed"] = %ruleMax
    limiter["interval"] = %ruleDuration
    limiter["clients"] = newJObject()
    root[rtId] = limiter

  var clients = limiter.getOrDefault("clients")
  if clients.isNil or clients.kind != JObject:
    clients = newJObject()
    limiter["clients"] = clients

  let maxAllowed = int(jsonInt(limiter, "maxAllowed", ruleMax.int64))
  let interval = jsonInt(limiter, "interval", ruleDuration)

  let nowUnix = getTime().toUnix()
  var client = clients.getOrDefault(clientKey)
  if client.isNil or client.kind != JObject:
    client = newJObject()
    client["available"] = %maxAllowed
    client["start"] = %nowUnix
    clients[clientKey] = client

  var available = int(jsonInt(client, "available", maxAllowed.int64))
  let start = jsonInt(client, "start", nowUnix)
  if nowUnix - start >= interval:
    available = maxAllowed
    client["start"] = %nowUnix

  var allowed = false
  if available > 0:
    dec available
    allowed = true
  client["available"] = %available

  if not allowed:
    raise newApiError(429, "Too Many Requests.")

proc rateLimit*(): Middleware[RequestEvent] =
  Middleware[RequestEvent](
    id: DefaultRateLimitMiddlewareId,
    priority: DefaultRateLimitMiddlewarePriority,
    fn: proc (e: RequestEvent) =
      let cfg = rateLimitsConfig(e)
      if jsonBool(cfg, "enabled") and not e.isSuperuserAuth():
        let ip = realIp(e)
        let excluded = settingsStringList(cfg, "excludedIPs")
        if not isIPInList(excluded, ip):
          let httpMethod = e.request.httpMethod.toUpperAscii
          let path = e.request.path
          let labels = @[httpMethod & " " & path, path]
          let audiences =
            if not e.auth.isNil: @["", "@auth"]
            else: @["", "@guest"]
          let found = findRateLimitRule(cfg, labels, audiences)
          if found.ok:
            let rtId = jsonStr(found.rule, "label") &
                       jsonStr(found.rule, "audience")
            consumeRateLimit(e, rtId, found.rule)
      e.next()
  )

# ---------------------------------------------------------------------------
# Activity logger

proc cutStr(s: string, maxLen: int): string =
  if s.len > maxLen:
    s[0 ..< maxLen] & "..."
  else:
    s

proc canBeIgnored(err: ref Exception): bool =
  if err.isNil:
    return true
  let msg = err.msg
  const benignErrors = [
    "http2: request body closed due to handler exiting",
    "http2: stream closed",
    "write: broken pipe",
    "write error: client disconnected"
  ]
  for benign in benignErrors:
    if benign in msg:
      return true
  false

proc logRequest(e: RequestEvent, err: ref Exception, started: float) =
  if e.app.isNil:
    return
  if e.app.settings.isNil or e.app.settings.kind != JObject:
    return
  let logsCfg = e.app.settings.getOrDefault("logs")
  let maxDays = jsonInt(logsCfg, "maxDays", 5)
  if maxDays == 0:
    return

  var status = if e.response.isNil: 0 else: e.response.status
  let isApiErr = err of ApiError
  if status == 0:
    if not err.isNil:
      if isApiErr:
        status = (ref ApiError)(err).status
      else:
        status = 500
    else:
      status = 200

  let isOKState = status < 400 and status > 199 and canBeIgnored(err)

  if isOKState and e.store.hasKey(RequestEventKeySkipSuccessActivityLog):
    return

  let httpMethod = cutStr(e.request.httpMethod.toUpperAscii, 50)
  var rawUri = e.request.path
  if e.request.rawQuery.len > 0:
    rawUri.add "?"
    rawUri.add e.request.rawQuery
  let requestUri = cutStr(rawUri, 3000)

  var data = newJObject()
  data["type"] = %"request"
  data["url"] = %requestUri
  data["method"] = %httpMethod
  data["referer"] = %cutStr(headerValue(e, "Referer"), 2000)
  data["userAgent"] = %cutStr(headerValue(e, "User-Agent"), 2000)

  if not err.isNil:
    # PocketBase ApiError messages are Sentenized when constructed.
    var errMsg = if isApiErr: sentenize(err.msg) else: err.msg
    if isOKState:
      errMsg.add " (often benign, see #8361)"
    data["error"] = %errMsg
    if isApiErr:
      let apiErr = (ref ApiError)(err)
      if apiErr.data.isNil or
         (apiErr.data.kind == JObject and apiErr.data.len == 0):
        data["details"] = newJNull()
      else:
        data["details"] = apiErr.data.copy()

  data["status"] = %status
  if started > 0:
    let execMs = (epochTime() - started) * 1000.0
    data["execTime"] = %execMs

  if e.store.hasKey(RequestEventKeyLogMeta):
    data["meta"] = e.store[RequestEventKeyLogMeta]

  if not e.auth.isNil:
    if not e.auth.collection.isNil:
      data["auth"] = %e.auth.collection.name
    else:
      data["auth"] = %""
    if jsonBool(logsCfg, "logAuthId"):
      data["authId"] = %e.auth.id
  else:
    data["auth"] = %""

  if jsonBool(logsCfg, "logIP", true):
    data["userIP"] = %realIp(e)
    data["remoteIP"] = %remoteIp(e)

  var message = httpMethod & " "
  try:
    message.add decodeUrl(requestUri, false)
  except CatchableError:
    message.add requestUri

  let level =
    if isOKState: coreLogs.LogLevelInfo
    else: coreLogs.LogLevelError
  coreLogs.log(e.app, level, message, data)

proc activityLogger*(): Middleware[RequestEvent] =
  Middleware[RequestEvent](
    id: DefaultActivityLoggerMiddlewareId,
    priority: DefaultActivityLoggerMiddlewarePriority,
    fn: proc (e: RequestEvent) =
      let started = epochTime()
      e.store[RequestEventKeyExecStart] = %started
      var err: ref Exception = nil
      try:
        e.next()
      except CatchableError as ex:
        err = ex
      except Defect as ex:
        err = ex
      if not err.isNil:
        logRequest(e, err, started)
        raise err
      logRequest(e, nil, started)
  )

proc skipSuccessActivityLog*(): Middleware[RequestEvent] =
  Middleware[RequestEvent](
    id: DefaultSkipSuccessActivityLogMiddlewareId,
    priority: 0,
    fn: proc (e: RequestEvent) =
      e.store[RequestEventKeySkipSuccessActivityLog] = %true
      e.next()
  )

proc SkipSuccessActivityLog*(): Middleware[RequestEvent] =
  skipSuccessActivityLog()

# ---------------------------------------------------------------------------
# Authorization middlewares

proc requireGuestOnly*(): Middleware[RequestEvent] =
  Middleware[RequestEvent](
    id: DefaultRequireGuestOnlyMiddlewareId,
    priority: 0,
    fn: proc (e: RequestEvent) =
      if not e.auth.isNil:
        raise badRequestError("The request can be accessed only by guests.")
      e.next()
  )

proc requireAuth*(collections: varargs[string]): Middleware[RequestEvent] =
  let allowed: seq[string] = @collections
  Middleware[RequestEvent](
    id: DefaultRequireAuthMiddlewareId,
    priority: 0,
    fn: proc (e: RequestEvent) =
      if e.auth.isNil:
        raise unauthorizedError(
          "The request requires valid record authorization token.")
      if allowed.len > 0:
        var ok = false
        if not e.auth.collection.isNil:
          for name in allowed:
            if name == e.auth.collection.name:
              ok = true
              break
        if not ok:
          raise forbiddenError(
            "The authorized record is not allowed to perform this action.")
      e.next()
  )

proc requireSuperuserAuth*(): Middleware[RequestEvent] =
  Middleware[RequestEvent](
    id: DefaultRequireSuperuserAuthMiddlewareId,
    priority: 0,
    fn: proc (e: RequestEvent) =
      if e.auth.isNil:
        raise unauthorizedError(
          "The request requires valid record authorization token.")
      if not e.auth.isSuperuser():
        raise forbiddenError(
          "The authorized record is not allowed to perform this action.")
      e.next()
  )

proc requireSuperuserOrOwnerAuth*(ownerIdPathParam = "id"):
    Middleware[RequestEvent] =
  Middleware[RequestEvent](
    id: DefaultRequireSuperuserOrOwnerAuthMiddlewareId,
    priority: 0,
    fn: proc (e: RequestEvent) =
      if e.auth.isNil:
        raise unauthorizedError(
          "The request requires superuser or record authorization token.")
      if e.auth.isSuperuser():
        e.next()
        return
      let param =
        if ownerIdPathParam.len == 0: "id" else: ownerIdPathParam
      let ownerId = e.pathParam(param)
      if e.auth.id != ownerId:
        raise forbiddenError("You are not allowed to perform this request.")
      e.next()
  )

proc requireSameCollectionContextAuth*(collectionPathParam = "collection"):
    Middleware[RequestEvent] =
  Middleware[RequestEvent](
    id: DefaultRequireSameCollectionContextAuthMiddlewareId,
    priority: 0,
    fn: proc (e: RequestEvent) =
      if e.auth.isNil:
        raise unauthorizedError(
          "The request requires valid record authorization token.")
      let param =
        if collectionPathParam.len == 0: "collection"
        else: collectionPathParam
      let collection = findCollection(e.app, e.pathParam(param))
      let authCollectionName =
        if not e.auth.collection.isNil: e.auth.collection.name else: ""
      if collection.isNil or e.auth.collection.isNil or
         e.auth.collection.id != collection.id:
        raise forbiddenError(
          "The request requires auth record from " & authCollectionName &
          " collection.")
      e.next()
  )
