## Operator control plane for multi-tenancy — a small HTTP JSON API on its
## own listener, separate from the tenant-facing host/prefix URLs.
##
## Authentication is `Authorization: Bearer <token>` where the token comes
## from the `CORONET_CONTROL_TOKEN` environment variable (required; compared
## in constant time). `GET /health` is the only unauthenticated endpoint.
##
## Endpoints:
##   GET    /health                     -> {"status":"ok","open":N,"total":M}
##   GET    /tenants                    -> {"items":[{slug,open,lastUsed,url,suspended}]}
##   POST   /tenants                    {slug,superuserEmail?,superuserPassword?}
##                                      -> 201 {slug,url,installerUrl?}
##   GET    /tenants/{slug}             -> one item
##   DELETE /tenants/{slug}             -> 204 (evict + remove dir)
##   POST   /tenants/{slug}/suspend     -> 204 (persists `.suspended`, evicts)
##   POST   /tenants/{slug}/resume      -> 204
##   POST   /migrate                    -> {"ok":[...],"failed":[{slug,error}]}
##
## Errors use PocketBase's JSON error shape `{data,message,status}`. The
## control listener must stay private (loopback/VPN); never expose it through
## the public reverse proxy.

import std/[asyncdispatch, json, os, strutils]
import ./tenants
import ./core/[types, request, app, records, collections_db]
import ./apis/[server, base]
import ./tools/[security, router]

const ControlTokenEnv* = "CORONET_CONTROL_TOKEN"

proc controlTokenFromEnv*(): string =
  ## The configured control token, or "" when the env var is unset/empty.
  getEnv(ControlTokenEnv)

proc requireControlToken(e: RequestEvent, token: string) =
  if token.len == 0:
    raise newApiError(401, "Missing or invalid control token.")
  let raw = e.header("Authorization")
  if not raw.startsWith("Bearer "):
    raise newApiError(401, "Missing or invalid control token.")
  let provided = raw[7 .. ^1]
  if not equal(provided, token):
    raise newApiError(401, "Missing or invalid control token.")

proc jsonBody(e: RequestEvent): JsonNode =
  if e.request.isNil or e.request.body.len == 0 or e.request.body.strip.len == 0:
    return newJObject()
  try:
    result = parseJson(e.request.body)
  except CatchableError:
    raise newApiError(400, "Invalid JSON body.")
  if result.isNil or result.kind != JObject:
    raise newApiError(400, "Invalid JSON body.")

proc bodyStr(node: JsonNode, key: string): string =
  if node.isNil or node.kind != JObject: return ""
  let v = node.getOrDefault(key)
  if v.isNil or v.kind != JString: return ""
  v.str

proc tenantItem(host: TenantHost, info: TenantInfo): JsonNode =
  result = newJObject()
  result["slug"] = %info.slug
  result["open"] = %info.isOpen
  result["lastUsed"] = %info.lastUsed
  result["url"] = %tenantPublicUrl(host, info.slug)
  result["suspended"] = %info.suspended

proc tenantInfoOr404(host: TenantHost, slug: string): TenantInfo =
  if not isValidTenantSlug(slug) or not tenantExists(host, slug):
    raise notFoundError()
  for info in listTenants(host):
    if info.slug == slug:
      return info
  raise notFoundError()

proc handleHealth(host: TenantHost, e: RequestEvent) =
  let items = listTenants(host)
  var openCount = 0
  for info in items:
    if info.isOpen:
      inc openCount
  let node = newJObject()
  node["status"] = %"ok"
  node["open"] = %openCount
  node["total"] = %items.len
  e.json(200, node)

proc handleList(host: TenantHost, token: string, e: RequestEvent) =
  requireControlToken(e, token)
  var arr = newJArray()
  for info in listTenants(host):
    arr.add tenantItem(host, info)
  let node = newJObject()
  node["items"] = arr
  e.json(200, node)

proc handleGet(host: TenantHost, token: string, e: RequestEvent) =
  requireControlToken(e, token)
  let info = tenantInfoOr404(host, e.pathParam("slug"))
  e.json(200, tenantItem(host, info))

proc handleCreate(host: TenantHost, token: string, e: RequestEvent) =
  requireControlToken(e, token)
  let body = jsonBody(e)
  let slug = bodyStr(body, "slug")
  let email = bodyStr(body, "superuserEmail")
  let password = bodyStr(body, "superuserPassword")
  if slug.len == 0:
    raise badRequestError("Missing tenant slug.")
  if not isValidTenantSlug(slug):
    raise badRequestError("Invalid tenant slug \"" & slug & "\".")
  if tenantExists(host, slug):
    raise badRequestError("Tenant \"" & slug & "\" already exists.")
  if email.len > 0 and password.len == 0:
    raise badRequestError("Superuser password is required.")
  if password.len > 0 and email.len == 0:
    raise badRequestError("Superuser email is required.")
  var app: App
  try:
    app = createTenant(host, slug)
  except ValueError as err:
    raise badRequestError(err.msg)
  except TenantTooManyActiveError:
    raise newApiError(503, "Too many active tenants, try again later.")
  except TenantUnavailableError:
    raise newApiError(503, "Tenant temporarily unavailable.")
  let node = newJObject()
  node["slug"] = %slug
  node["url"] = %tenantPublicUrl(host, slug)
  if email.len > 0:
    let col = app.findCollection(CollectionNameSuperusers)
    let rec = newRecord(col)
    rec.set("email", %email)
    rec.setPassword(password)
    try:
      saveRecord(app, rec)
    except ValidationError as err:
      try:
        deleteTenant(host, slug)
      except CatchableError:
        discard
      raise newApiError(400, "Failed to create superuser.", err.errors)
  else:
    node["installerUrl"] = %installerUrlFor(host, slug)
  e.json(201, node)

proc handleDelete(host: TenantHost, token: string, e: RequestEvent) =
  requireControlToken(e, token)
  let slug = e.pathParam("slug")
  discard tenantInfoOr404(host, slug)
  try:
    deleteTenant(host, slug)
  except ValueError as err:
    raise badRequestError(err.msg)
  e.noContent()

proc handleSuspend(host: TenantHost, token: string, e: RequestEvent) =
  requireControlToken(e, token)
  let slug = e.pathParam("slug")
  discard tenantInfoOr404(host, slug)
  try:
    suspendTenant(host, slug)
  except ValueError:
    raise notFoundError()
  e.noContent()

proc handleResume(host: TenantHost, token: string, e: RequestEvent) =
  requireControlToken(e, token)
  let slug = e.pathParam("slug")
  discard tenantInfoOr404(host, slug)
  try:
    resumeTenant(host, slug)
  except ValueError:
    raise notFoundError()
  e.noContent()

proc handleMigrate(host: TenantHost, token: string, e: RequestEvent) =
  requireControlToken(e, token)
  let res = migrateAllTenants(host)
  var ok = newJArray()
  for slug in res.ok:
    ok.add %slug
  var failed = newJArray()
  for item in res.failed:
    let o = newJObject()
    o["slug"] = %item.slug
    o["error"] = %item.error
    failed.add o
  let node = newJObject()
  node["ok"] = ok
  node["failed"] = failed
  e.json(200, node)

proc newControlApp*(host: TenantHost, token: string): App =
  ## Builds the control-plane dispatcher App (routes only; no bootstrap/I/O).
  ## Raises `ValueError` when the host or token is missing.
  if host.isNil:
    raise newException(ValueError, "control plane requires a TenantHost")
  if token.len == 0:
    raise newException(ValueError,
      "control plane requires the " & ControlTokenEnv & " environment variable")
  result = newApp(AppConfig(dataDir: host.cfg.rootDir / ".control",
                            hideStartBanner: true))
  let r = result.router
  let h = host
  let tok = token
  discard r.get("/health", proc (e: RequestEvent) =
    handleHealth(h, e))
  discard r.get("/tenants", proc (e: RequestEvent) =
    handleList(h, tok, e))
  discard r.post("/tenants", proc (e: RequestEvent) =
    handleCreate(h, tok, e))
  discard r.get("/tenants/{slug}", proc (e: RequestEvent) =
    handleGet(h, tok, e))
  discard r.delete("/tenants/{slug}", proc (e: RequestEvent) =
    handleDelete(h, tok, e))
  discard r.post("/tenants/{slug}/suspend", proc (e: RequestEvent) =
    handleSuspend(h, tok, e))
  discard r.post("/tenants/{slug}/resume", proc (e: RequestEvent) =
    handleResume(h, tok, e))
  discard r.post("/migrate", proc (e: RequestEvent) =
    handleMigrate(h, tok, e))

proc startControlPlane*(host: TenantHost, address, token: string) {.async.} =
  ## Serves the control API on `address` (separate listener) until exit.
  let app = newControlApp(host, token)
  await listenAndServeResolved(singleAppResolver(app), address)
