## Multi-tenancy: one process, many tenants, one SQLite data dir per tenant.
##
## A `TenantHost` maps incoming requests (subdomain or path prefix) to a
## per-tenant `App` that behaves, to an SDK, exactly like a complete standalone
## PocketBase server: own superusers, settings, collections, records, files,
## logs, realtime and cron jobs. Each tenant's data lives in its own normal
## Coronet data directory (`rootDir/<slug>/`), so file and token isolation
## come for free (collection token secrets are random per database).
##
## Resolution happens BEFORE a `RequestEvent` exists and uses operator
## configuration only (never a tenant's `trustedProxy` settings). Requests
## for an unknown host/slug get PocketBase's 404 JSON; a tenant that fails to
## open answers 503 and the process keeps serving the other tenants.
##
## Single-tenant `serve()` is untouched; nothing in this module runs unless a
## library user or a future CLI asks for it.

import std/[algorithm, asyncdispatch, httpcore, json, os, strutils, tables, times]
import core/[types, app, settings, logs]
import apis/[server, base]
import apis/records_anonymous
import apis/backups   # only for ActiveBackupStoreKey
import tools/cron
from vendor/asynchttpserver import splitHeaderLine

# ---------------------------------------------------------------------------
# Types and errors
# ---------------------------------------------------------------------------

type
  TenantMode* = enum
    tmSubdomain   ## `acme.example.com` -> tenant `acme`
    tmPrefix      ## `example.com/t/acme/api/...` -> tenant `acme`
    tmBoth        ## subdomain first, then prefix

  TenantHostConfig* = object
    rootDir*: string          ## each tenant is a normal Coronet data dir: rootDir/<slug>/
    baseDomain*: string       ## subdomain mode: "<slug>.<baseDomain>" (e.g. "example.com", "localhost")
    mode*: TenantMode         ## default tmSubdomain
    prefix*: string           ## prefix mode, default "/t/"
    publicUrl*: string        ## template with {slug}, e.g. "https://{slug}.example.com" or
                              ## "https://example.com/t/{slug}"; used for appURL on create and installer URLs
    maxOpen*: int             ## default 50
    idleTimeoutSec*: int      ## default 600; <= 0 disables the idle close
    queryTimeoutMs*: int      ## per-tenant AppConfig.queryTimeoutMs, default 5000
    sqliteCacheKb*: int       ## per-connection SQLite page cache, default 8000 (single-tenant default stays 32000)
    isDev*: bool
    encryptionEnv*: string
    serve*: ServeConfig       ## route registration options passed to registerApiRoutes for every tenant
    maintenanceIntervalSec*: int
      ## closed-tenant maintenance interval, default 3600; <= 0 disables it

  TenantConfigure* = proc (app: App) {.closure.}
    ## Runs for every tenant App right after `newApp` and before `bootstrap`:
    ## bind hooks, routes (via `onServe`) and DSL typed hooks here, exactly as
    ## you would on a single app.

  TenantInfo* = object
    slug*: string
    isOpen*: bool
    lastUsed*: float64        ## epoch ms; 0 when the tenant is not open
    dir*: string
    suspended*: bool          ## `.suspended` marker present

  TenantEntry* = ref object
    app*: App                 ## never nil (entries exist only while open)
    lastUsed*: float64        ## epoch ms of the last request that used it
    inFlight*: int            ## requests being dispatched (incl. open streams)

  TenantHost* = ref object
    ## All state lives here: several hosts can coexist in one process.
    cfg*: TenantHostConfig
    configure*: TenantConfigure
    tenants*: Table[string, TenantEntry]
    failedOpens*: Table[string, float64]   ## slug -> epoch ms of the last failed open

  TenantNotFoundError* = object of CatchableError
  TenantUnavailableError* = object of CatchableError
    ## The tenant exists but its data failed to open (corrupt db, failing
    ## migration, DSL type conflict). Retry happens at most every 30 s.
  TenantTooManyActiveError* = object of CatchableError
    ## maxOpen tenants are open and all of them are pinned.

const
  ReservedTenantSlugs* = ["www", "api", "admin", "control", "t", "_"]
  FailedOpenRetryMs* = 30_000.0   ## retry a failed tenant open at most every 30 s
  SweepIntervalMs* = 30_000       ## idle-close loop interval
  SlugMaxLen = 63

proc defaultTenantHostConfig*(): TenantHostConfig =
  TenantHostConfig(
    rootDir: "tenants",
    baseDomain: "localhost",
    mode: tmSubdomain,
    prefix: "/t/",
    maxOpen: 50,
    idleTimeoutSec: 600,
    queryTimeoutMs: 5000,
    sqliteCacheKb: 8000,
    serve: defaultServeConfig(),
    maintenanceIntervalSec: 3600)

proc newTenantHost*(cfg: TenantHostConfig,
                    configure: TenantConfigure = nil): TenantHost =
  ## Creates a tenant host from operator config. `configure(app)` runs for
  ## every tenant App right after `newApp` and before `bootstrap`: bind hooks,
  ## routes (via `onServe`) and DSL typed hooks there, exactly as you would on
  ## a single app. Several hosts can coexist in one process.
  TenantHost(cfg: cfg, configure: configure,
             tenants: initTable[string, TenantEntry](),
             failedOpens: initTable[string, float64]())

# ---------------------------------------------------------------------------
# Slug helpers
# ---------------------------------------------------------------------------

proc isValidTenantSlug*(slug: string): bool =
  ## ^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$ and not reserved
  ## ("www", "api", "admin", "control", "t", "_").
  if slug.len == 0 or slug.len > SlugMaxLen: return false
  if slug in ReservedTenantSlugs: return false
  const allowed = {'a'..'z', '0'..'9'}
  if slug[0] notin allowed or slug[^1] notin allowed: return false
  for ch in slug:
    if ch notin allowed and ch != '-': return false
  true

# ---------------------------------------------------------------------------
# Resolution (operator config only, before any RequestEvent exists)
# ---------------------------------------------------------------------------

proc stripHostPort*(host: string): string =
  ## Lower-cases the Host header and drops the `:port` (IPv6 keeps brackets).
  result = host.toLowerAscii().strip()
  if result.startsWith("["):
    let i = result.find(']')
    if i >= 0: return result[0 .. i]
    return result
  let i = result.rfind(':')
  if i >= 0: result = result[0 ..< i]

proc normalizedPrefix*(cfg: TenantHostConfig): string =
  ## The configured prefix normalized to `/name/` form.
  result = cfg.prefix
  if result.len == 0: return "/t/"
  if result[0] != '/': result = "/" & result
  if result[^1] != '/': result.add '/'

type
  TenantHitKind* = enum
    thNone      ## no tenant in this request
    thTenant    ## dispatch `slug` at `path` (prefix already stripped)
    thRedirect  ## `/t/<slug>` without trailing slash: 301 to `path`

  TenantHit* = object
    kind*: TenantHitKind
    slug*: string
    path*: string     ## dispatch path for thTenant; redirect target for thRedirect
    basePath*: string ## the stripped prefix ("/t/acme") or ""

proc matchSubdomain(host: TenantHost, hostHeader: string): tuple[slug: string, matched: bool] =
  let base = host.cfg.baseDomain.toLowerAscii().strip()
  if base.len == 0:
    return ("", false)
  let h = stripHostPort(hostHeader)
  if h.len == 0 or h == base:
    return ("", false)
  let suffix = "." & base
  if not h.endsWith(suffix):
    return ("", false)
  let slug = h[0 ..< h.len - suffix.len]
  # exactly one label for the slug; nested subdomains are rejected
  if not isValidTenantSlug(slug):
    return ("", false)
  (slug, true)

proc matchPrefix(host: TenantHost, path: string): TenantHit =
  let prefix = normalizedPrefix(host.cfg)
  if not path.startsWith(prefix):
    return TenantHit(kind: thNone)
  let rest0 = path[prefix.len .. ^1]
  let slash = rest0.find('/')
  if slash < 0:
    # `/t/<slug>` (nothing after it): redirect to `/t/<slug>/`
    if not isValidTenantSlug(rest0):
      return TenantHit(kind: thNone)
    return TenantHit(kind: thRedirect, slug: rest0, path: path & "/")
  let slug = rest0[0 ..< slash]
  if not isValidTenantSlug(slug):
    return TenantHit(kind: thNone)
  let rest = rest0[slash .. ^1]           # starts with '/' or is just "/"
  TenantHit(kind: thTenant, slug: slug, path: rest,
            basePath: path[0 ..< path.len - rest.len])

proc resolveHit*(host: TenantHost, hostHeader, path: string): TenantHit =
  ## Full mapping used by the request resolver, including the
  ## prefix-without-slash redirect (which `resolveTenant` reports as
  ## not found, since it has no dispatch path).
  case host.cfg.mode
  of tmSubdomain, tmBoth:
    let (slug, matched) = matchSubdomain(host, hostHeader)
    if matched:
      return TenantHit(kind: thTenant, slug: slug, path: path, basePath: "")
    if host.cfg.mode == tmSubdomain:
      return TenantHit(kind: thNone)
  of tmPrefix:
    discard
  matchPrefix(host, path)

proc resolveTenant*(host: TenantHost, hostHeader, path: string): tuple[slug, path: string, found: bool] =
  ## Pure subdomain/prefix mapping from operator config. `found` is true only
  ## when a valid tenant slug was resolved; the path is the dispatch path
  ## (prefix stripped, query string kept separately by the caller).
  let hit = resolveHit(host, hostHeader, path)
  if hit.kind == thTenant:
    return (hit.slug, hit.path, true)
  ("", path, false)

# ---------------------------------------------------------------------------
# Host state helpers
# ---------------------------------------------------------------------------

proc nowMs(): float64 = epochTime() * 1000.0

proc tenantDir*(host: TenantHost, slug: string): string =
  host.cfg.rootDir / slug

const
  SuspendedMarker* = ".suspended"
  MaintenanceMarker* = ".maintenance"

proc isTenantSuspended*(host: TenantHost, slug: string): bool =
  ## True when the tenant's `.suspended` marker file exists.
  if host.isNil or not isValidTenantSlug(slug): return false
  fileExists(tenantDir(host, slug) / SuspendedMarker)

proc tenantExists*(host: TenantHost, slug: string): bool =
  dirExists(tenantDir(host, slug))

proc isTenantPinned*(entry: TenantEntry): bool =
  ## Pinned = realtime clients connected, requests in flight (streams count
  ## until the stream finishes) or a backup/restore in progress.
  if entry.isNil: return false
  if entry.inFlight > 0: return true
  let app = entry.app
  if app.isNil: return false
  app.realtimeClients.len > 0 or app.store.hasKey(ActiveBackupStoreKey)

proc closeTenantApp(app: App) =
  ## Closes an open tenant App by running its onTerminate hooks first (so
  ## per-app resources such as the JS VM are freed) and then closing the DB.
  ## Apps that were already terminated by a restore are just closed again.
  if app.isNil: return
  if app.bootstrapped:
    try:
      app.terminate()
    except CatchableError:
      discard
  try:
    app.close()
  except CatchableError:
    discard

proc evictApp*(host: TenantHost, app: App) =
  ## Removes and closes the entry that still holds `app` (no-op when the
  ## entry was replaced or removed in the meantime). Used by the delayed
  ## post-restore eviction so a freshly reopened tenant is never closed.
  if app.isNil: return
  var slug: string
  var found = false
  for k, entry in host.tenants.pairs:
    if entry.app == app:
      slug = k
      found = true
      break
  if found:
    host.tenants.del(slug)
  closeTenantApp(app)

proc evict*(host: TenantHost, slug: string) =
  ## Closes the tenant `slug` if open; no-op otherwise.
  let entry = host.tenants.getOrDefault(slug)
  if entry.isNil: return
  host.tenants.del(slug)
  if not entry.app.isNil:
    closeTenantApp(entry.app)

proc closeAll*(host: TenantHost) =
  ## Closes every open tenant.
  var slugs: seq[string] = @[]
  for slug in host.tenants.keys: slugs.add slug
  for slug in slugs: evict(host, slug)

proc suspendTenant*(host: TenantHost, slug: string) =
  ## Evicts the tenant and persists the `.suspended` marker so it answers 503
  ## on its public URLs (including after a restart) until resumed.
  if not isValidTenantSlug(slug) or not tenantExists(host, slug):
    raise newException(ValueError, "tenant \"" & slug & "\" does not exist")
  evict(host, slug)
  writeFile(tenantDir(host, slug) / SuspendedMarker, "1")

proc resumeTenant*(host: TenantHost, slug: string) =
  ## Removes the `.suspended` marker (idempotent). Does not open the tenant.
  if not isValidTenantSlug(slug) or not tenantExists(host, slug):
    raise newException(ValueError, "tenant \"" & slug & "\" does not exist")
  let marker = tenantDir(host, slug) / SuspendedMarker
  if fileExists(marker):
    removeFile(marker)

proc lruUnpinnedSlug(host: TenantHost): string =
  result = ""
  var best = 0.0
  var first = true
  for slug, entry in host.tenants.pairs:
    if entry.isTenantPinned(): continue
    if first or entry.lastUsed < best:
      best = entry.lastUsed
      result = slug
      first = false

proc sweepIdle*(host: TenantHost) =
  ## One idle-close pass: closes tenants idle longer than `idleTimeoutSec`
  ## that are not pinned. `serveTenants` runs this every 30 s; tests can call
  ## it directly. `idleTimeoutSec <= 0` disables it.
  if host.cfg.idleTimeoutSec <= 0: return
  let cutoff = nowMs() - float64(host.cfg.idleTimeoutSec) * 1000.0
  var slugs: seq[string] = @[]
  for slug, entry in host.tenants.pairs:
    if entry.lastUsed < cutoff and not entry.isTenantPinned():
      slugs.add slug
  for slug in slugs:
    evict(host, slug)

# ---------------------------------------------------------------------------
# Opening / creating / deleting tenants
# ---------------------------------------------------------------------------

proc openTenant(host: TenantHost, slug: string): App =
  ## Creates and fully opens the tenant App. Raises on any failure (closing
  ## the partially opened app so no DB handles leak).
  let cfg = AppConfig(
    dataDir: tenantDir(host, slug),
    queryTimeoutMs: host.cfg.queryTimeoutMs,
    isDev: host.cfg.isDev,
    encryptionEnv: host.cfg.encryptionEnv,
    hideStartBanner: true,
    sqliteCacheKb: host.cfg.sqliteCacheKb)
  let app = newApp(cfg)
  try:
    if not host.configure.isNil:
      host.configure(app)
    app.bootstrap()                     # fresh random collection secrets
    registerApiRoutes(app, host.cfg.serve)
    # trigger onServe so routes registered in onServe hooks exist, exactly
    # like single-tenant serve() does
    app.onServe.trigger(ServeEvent(app: app, router: app.router,
                                   address: host.cfg.serve.httpAddr), nil)
    app.cron.start()
  except CatchableError:
    try:
      app.terminate()
    except CatchableError:
      discard
    try:
      app.close()
    except CatchableError:
      discard
    raise
  # In tenant mode a restart request (restore swapped the data dir) must
  # never execv the process: evict just this tenant ~500 ms later (after the
  # in-flight response is delivered) so the next request reopens it.
  let closedApp = app
  let h = host
  app.onTerminate.bindFn(proc (e: TerminateEvent) =
    e.next()
    # A normal eviction has already removed the entry before terminating the
    # app; only a restore leaves it registered for delayed eviction.
    var stillRegistered = false
    for entry in h.tenants.values:
      if entry.app == closedApp:
        stillRegistered = true
        break
    if stillRegistered:
      proc evictLater() {.async.} =
        await sleepAsync(500)
        {.cast(gcsafe).}:
          evictApp(h, closedApp)
      asyncCheck evictLater())
  app

proc getOrOpen*(host: TenantHost, slug: string): App =
  ## Returns the open App for tenant `slug`, opening it if needed (LRU).
  ## Raises `TenantNotFoundError` (unknown slug), `TenantUnavailableError`
  ## (open failed; retried at most every 30 s) or `TenantTooManyActiveError`
  ## (maxOpen tenants open, all pinned).
  if not tenantExists(host, slug):
    raise newException(TenantNotFoundError,
      "tenant \"" & slug & "\" does not exist")
  var entry = host.tenants.getOrDefault(slug)
  if not entry.isNil:
    if entry.app.isNil or not entry.app.bootstrapped:
      # closed underneath us (e.g. a restore terminate): drop and reopen
      host.tenants.del(slug)
    else:
      entry.lastUsed = nowMs()
      return entry.app
  if host.failedOpens.hasKey(slug):
    if nowMs() - host.failedOpens[slug] < FailedOpenRetryMs:
      raise newException(TenantUnavailableError,
        "tenant \"" & slug & "\" failed to open recently")
    host.failedOpens.del(slug)
  # make room: evict the least recently used unpinned tenant first
  if host.cfg.maxOpen > 0:
    while host.tenants.len >= host.cfg.maxOpen:
      let victim = lruUnpinnedSlug(host)
      if victim.len == 0:
        raise newException(TenantTooManyActiveError,
          "too many active tenants")
      evict(host, victim)
  var app: App
  try:
    app = openTenant(host, slug)
  except CatchableError as err:
    host.failedOpens[slug] = nowMs()
    stderr.writeLine("[coronet] failed to open tenant \"", slug,
      "\": ", err.msg)
    raise newException(TenantUnavailableError,
      "failed to open tenant \"" & slug & "\": " & err.msg)
  host.tenants[slug] = TenantEntry(app: app, lastUsed: nowMs())
  app

proc tenantUrl*(host: TenantHost, slug: string): string =
  ## `publicUrl` with `{slug}` substituted; "" when no publicUrl is set.
  if host.cfg.publicUrl.len == 0: return ""
  host.cfg.publicUrl.replace("{slug}", slug)

proc fallbackTenantBase(host: TenantHost, slug: string): string =
  ## Best-effort public base URL when publicUrl is not configured: built
  ## from the serve address in the tenant's own mode shape.
  var listenAddr = host.cfg.serve.httpAddr
  if listenAddr.startsWith(":"): listenAddr = "127.0.0.1" & listenAddr
  var hostPart = listenAddr
  let i = listenAddr.rfind(':')
  if i >= 0: hostPart = listenAddr[0 ..< i]
  case host.cfg.mode
  of tmPrefix:
    "http://" & listenAddr & normalizedPrefix(host.cfg) & slug
  of tmSubdomain, tmBoth:
    let dom = if host.cfg.baseDomain.len > 0: host.cfg.baseDomain else: hostPart
    "http://" & slug & "." & dom

proc tenantPublicUrl*(host: TenantHost, slug: string): string =
  ## `publicUrl` with `{slug}` substituted when configured, else the
  ## best-effort base derived from the serve address (same fallback as
  ## `installerUrlFor`).
  result = tenantUrl(host, slug)
  if result.len == 0:
    result = fallbackTenantBase(host, slug)

proc createTenant*(host: TenantHost, slug: string): App =
  ## Creates and opens the tenant `slug` (mkdir rootDir/<slug>, bootstrap with
  ## fresh random collection secrets — a template data.db is NEVER copied,
  ## because its tokens would be valid across tenants). Sets
  ## `settings.meta.appURL` from `publicUrl` when non-empty and saves the
  ## settings. Raises `ValueError` on an invalid or existing slug.
  if not isValidTenantSlug(slug):
    raise newException(ValueError, "invalid tenant slug \"" & slug & "\"")
  if tenantExists(host, slug):
    raise newException(ValueError, "tenant \"" & slug & "\" already exists")
  createDir(tenantDir(host, slug))
  let app = getOrOpen(host, slug)
  let url = tenantUrl(host, slug)
  if url.len > 0:
    var s = app.settings.copy()
    var meta = s.getOrDefault("meta")
    if meta.isNil or meta.kind != JObject:
      meta = newJObject()
      s["meta"] = meta
    meta["appURL"] = newJString(url)
    app.saveSettings(s)
  app

proc deleteTenant*(host: TenantHost, slug: string) =
  ## Evicts the tenant (if open) and removes its data directory.
  if not isValidTenantSlug(slug):
    raise newException(ValueError, "invalid tenant slug \"" & slug & "\"")
  if not tenantExists(host, slug):
    raise newException(ValueError, "tenant \"" & slug & "\" does not exist")
  evict(host, slug)
  removeDir(tenantDir(host, slug))
  host.failedOpens.del(slug)

proc listTenants*(host: TenantHost): seq[TenantInfo] =
  ## Every tenant directory under rootDir, with open state and last use.
  if dirExists(host.cfg.rootDir):
    for kind, name in walkDir(host.cfg.rootDir, relative = true):
      if kind != pcDir or not isValidTenantSlug(name): continue
      var info = TenantInfo(slug: name, isOpen: false, dir: tenantDir(host, name),
                            suspended: isTenantSuspended(host, name))
      let entry = host.tenants.getOrDefault(name)
      if not entry.isNil and not entry.app.isNil and entry.app.bootstrapped:
        info.isOpen = true
        info.lastUsed = entry.lastUsed
      result.add info
  result.sort(proc (a, b: TenantInfo): int = cmp(a.slug, b.slug))

proc installerUrlFor*(host: TenantHost, slug: string): string =
  ## The admin UI installer link (temporary installer superuser + 30 min
  ## token) for a tenant, opening it if needed. The link is built from
  ## `publicUrl` when configured, else from the serve address.
  let app = getOrOpen(host, slug)
  var base = tenantUrl(host, slug)
  if base.len == 0:
    base = fallbackTenantBase(host, slug)
  app.installerUrl(base)

proc migrateAllTenants*(host: TenantHost): tuple[ok: seq[string],
    failed: seq[tuple[slug, error: string]]] =
  ## Opens every tenant once (running pending migrations in bootstrap), then
  ## closes the ones that were closed before, reporting per-tenant failures.
  result = (ok: @[], failed: @[])
  for info in host.listTenants():
    let slug = info.slug
    var wasOpen = false
    let existing = host.tenants.getOrDefault(slug)
    if not existing.isNil and not existing.app.isNil and existing.app.bootstrapped:
      wasOpen = true
    host.failedOpens.del(slug)
    try:
      discard getOrOpen(host, slug)
      result.ok.add slug
    except CatchableError as e:
      result.failed.add((slug, e.msg))
    finally:
      if not wasOpen:
        evict(host, slug)

proc runClosedMaintenance(app: App, lastUnix, nowUnix: int64) =
  cleanupExpiredMFA(app)
  cleanupExpiredOTP(app)
  try:
    app.logsCleanup()
  except CatchableError as e:
    app.logWarn("Failed to clean logs", %*{"error": e.msg})
  try:
    runAnonymousCleanup(app)
  except CatchableError as e:
    app.logWarn("anonymous auth cleanup failed", %*{"error": e.msg})
  if autoBackupDueSince(app, lastUnix, nowUnix):
    runAutoBackup(app)

proc maintenancePass*(host: TenantHost, nowUnix: int64 = -1) {.async.} =
  ## One closed-tenant maintenance pass: opens each closed, non-suspended
  ## tenant whose last maintenance is older than `maintenanceIntervalSec` (one
  ## at a time, only while fewer than `maxOpen` tenants are open), runs the
  ## system cleanup jobs (and the auto-backup job when its cron was due since
  ## the last maintenance), records the time in `.maintenance` and closes it.
  ## Yields to the event loop between tenants.
  if host.isNil or host.cfg.maintenanceIntervalSec <= 0:
    return
  let nowSec = if nowUnix >= 0: nowUnix else: int64(epochTime())
  let interval = int64(host.cfg.maintenanceIntervalSec)
  for info in host.listTenants():
    if host.cfg.maxOpen > 0 and host.tenants.len >= host.cfg.maxOpen:
      break
    let slug = info.slug
    if info.suspended or isTenantSuspended(host, slug):
      continue
    let existing = host.tenants.getOrDefault(slug)
    if not existing.isNil and not existing.app.isNil and existing.app.bootstrapped:
      continue                     # already open: its own cron jobs run
    let marker = tenantDir(host, slug) / MaintenanceMarker
    var last = 0'i64
    if fileExists(marker):
      try:
        last = parseBiggestInt(readFile(marker).strip())
      except CatchableError:
        last = 0
    if last > 0 and nowSec - last < interval:
      continue
    var app: App
    try:
      app = getOrOpen(host, slug)
    except CatchableError as e:
      stderr.writeLine("[coronet] maintenance: failed to open tenant \"",
        slug, "\": ", e.msg)
      continue
    try:
      try:
        runClosedMaintenance(app, last, nowSec)
      except CatchableError as e:
        app.logWarn("maintenance cleanup failed", %*{"error": e.msg})
      try:
        writeFile(marker, $nowSec)
      except CatchableError as e:
        stderr.writeLine("[coronet] maintenance: failed to write marker for \"",
          slug, "\": ", e.msg)
    finally:
      evict(host, slug)
    await sleepAsync(0)

proc maintenanceLoop(host: TenantHost) {.async.} =
  let interval = host.cfg.maintenanceIntervalSec
  if interval <= 0:
    return
  let checkSec = if interval < 60: interval else: 60
  while true:
    await sleepAsync(checkSec * 1000)
    var fut: Future[void]
    {.cast(gcsafe).}:
      fut = host.maintenancePass()
    await fut

# ---------------------------------------------------------------------------
# Request resolver
# ---------------------------------------------------------------------------

proc resolveTenantRequest(h: TenantHost, httpMethod, hostHeader, path,
                          rawQuery: string): ResolvedRequest =
  ## Body of `tenantResolver`, kept out of the closure so it does not need to
  ## be gcsafe itself (the event loop is single threaded; the cast below only
  ## satisfies the resolver's proc type).
  let hit = resolveHit(h, hostHeader, path)
  case hit.kind
  of thNone:
    return ResolvedRequest(outcome: roNotFound)
  of thRedirect:
    var loc = hit.path
    if rawQuery.len > 0: loc.add("?" & rawQuery)
    return ResolvedRequest(outcome: roRedirect, location: loc)
  of thTenant:
    if not tenantExists(h, hit.slug):
      return ResolvedRequest(outcome: roNotFound)
    if isTenantSuspended(h, hit.slug):
      return ResolvedRequest(outcome: roSuspended)
    var app: App
    try:
      app = getOrOpen(h, hit.slug)
    except TenantNotFoundError:
      return ResolvedRequest(outcome: roNotFound)
    except TenantUnavailableError:
      return ResolvedRequest(outcome: roUnavailable)
    except TenantTooManyActiveError:
      return ResolvedRequest(outcome: roTooMany)
    let slug = hit.slug
    let entry = h.tenants.getOrDefault(slug)
    if entry.isNil:
      return ResolvedRequest(outcome: roUnavailable)
    inc entry.inFlight
    let finishProc: proc () {.closure, gcsafe.} = proc () =
      let e2 = h.tenants.getOrDefault(slug)
      if not e2.isNil and e2.inFlight > 0:
        dec e2.inFlight
    result = ResolvedRequest(
      outcome: roApp,
      app: app,
      path: hit.path,
      basePath: hit.basePath,
      finish: finishProc)

proc tenantResolver*(host: TenantHost): RequestResolver =
  ## The `RequestResolver` that maps requests to tenant apps: resolution,
  ## LRU open, failure 503s and the 301 prefix redirect. Requests resolved to
  ## a tenant are counted as in flight until the response (including its
  ## stream) is fully written.
  let h = host
  result = proc (httpMethod, hostHeader, path, rawQuery: string): ResolvedRequest {.closure, gcsafe.} =
    {.cast(gcsafe).}:
      resolveTenantRequest(h, httpMethod, hostHeader, path, rawQuery)

proc testRequest*(host: TenantHost, httpMethod, url: string, body = "",
                  headers: openArray[(string, string)] = []): Response =
  ## In-process request through the tenant resolver (Host header and/or
  ## prefix), like `server.testRequest`. Stream responses are not run.
  var h = newHttpHeaders()
  for (k, v) in headers:
    # store values exactly like the socket server's header parser
    for (hk, hv) in splitHeaderLine(k & ": " & v): h.add(hk, hv)
  if body.len > 0 and not h.hasKey("Content-Type"):
    h["Content-Type"] = "application/json"
  let req = newRequest(httpMethod, url, body, h)
  let resolver = tenantResolver(host)
  var resolved: ResolvedRequest
  try:
    resolved = resolver(req.httpMethod, req.host, req.path, req.rawQuery)
  except CatchableError:
    return resolverOutcomeResponse(roNotFound)
  case resolved.outcome
  of roNotFound, roUnavailable, roTooMany, roSuspended:
    result = resolverOutcomeResponse(resolved.outcome)
  of roRedirect:
    result = Response(headers: newHttpHeaders())
    result.status = 301
    result.headers["Location"] = resolved.location
    result.written = true
  of roApp:
    req.path = resolved.path
    req.basePath = resolved.basePath
    let res = Response(headers: newHttpHeaders())
    let e = newRequestEventBase(resolved.app, req, res)
    resolved.app.dispatch(e)
    if not resolved.finish.isNil:
      {.cast(gcsafe).}:
        resolved.finish()
    result = res

# ---------------------------------------------------------------------------
# Serving
# ---------------------------------------------------------------------------

proc startTenants*(host: TenantHost, address: string) =
  ## Starts a host's background loops (log flush, idle sweep, maintenance)
  ## and its HTTP listener, returning immediately (the caller runs the event
  ## loop). Used by `serveTenants` and by the CLI when a control listener is
  ## also started.
  let resolver = tenantResolver(host)
  let h = host
  proc flushLoop() {.async.} =
    while true:
      await sleepAsync(2000)
      {.cast(gcsafe).}:
        for entry in h.tenants.values:
          if not entry.app.isNil:
            entry.app.flushLogs()
  proc sweepLoop() {.async.} =
    while true:
      await sleepAsync(SweepIntervalMs)
      {.cast(gcsafe).}:
        h.sweepIdle()
  asyncCheck flushLoop()
  asyncCheck sweepLoop()
  if host.cfg.maintenanceIntervalSec > 0:
    asyncCheck maintenanceLoop(h)
  asyncCheck listenAndServeResolved(resolver, address)

proc serveTenants*(host: TenantHost, address: string) =
  ## Serves all tenants on `address` until the process exits, like `serve()`.
  ## One log-flush loop and one idle-sweep loop (every 30 s) run for the
  ## whole host; each open tenant's cron jobs run while it stays open.
  let base = "http://" & (if address.startsWith(":"): "127.0.0.1" & address else: address)
  if host.cfg.serve.showStartBanner:
    echo "Coronet multi-tenant server started at ", base
    echo "├─ Mode:      ", $host.cfg.mode,
      (if host.cfg.mode != tmPrefix: " (base domain \"" & host.cfg.baseDomain & "\")" else: "")
    echo "├─ Prefix:    ", normalizedPrefix(host.cfg)
    echo "├─ Root:      ", host.cfg.rootDir
    echo "├─ Tenants:   ", host.cfg.rootDir, "/<slug>/ (max open: ", host.cfg.maxOpen, ")"
    echo "└─ Example:   ", tenantPublicUrl(host, "acme")
  startTenants(host, address)
  runForever()
