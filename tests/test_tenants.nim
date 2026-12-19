## Multi-tenancy tests: resolution (subdomain/prefix/both), tenant isolation,
## LRU + pinning, failure isolation, create/delete, restore/evict and the
## configure callback. Uses in-process requests through the tenant resolver.

import std/[unittest, os, json, strutils, tables, options, asyncdispatch,
            times]
import coronet/core/[types, app, records, tokens, collections, collections_db,
                      settings]
import coronet/apis/[realtime, server]
import coronet/tenants

# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------

type Counters = ref object
  configureRuns: int

proc makeHost(dir: string, mode = tmSubdomain, baseDomain = "example.com",
              prefix = "/t/", maxOpen = 50, idleTimeoutSec = 600,
              publicUrl = "", configure: TenantConfigure = nil): TenantHost =
  removeDir(dir)
  var cfg = defaultTenantHostConfig()
  cfg.rootDir = dir
  cfg.mode = mode
  cfg.baseDomain = baseDomain
  cfg.prefix = prefix
  cfg.maxOpen = maxOpen
  cfg.idleTimeoutSec = idleTimeoutSec
  cfg.publicUrl = publicUrl
  cfg.serve.showStartBanner = false
  newTenantHost(cfg, configure)

proc hreq(host: TenantHost, httpMethod, url, hostHeader: string, body = "",
          extra: seq[(string, string)] = @[]): Response =
  var hs = extra
  if hostHeader.len > 0: hs.add(("Host", hostHeader))
  testRequest(host, httpMethod, url, body, hs)

proc auth(token: string): seq[(string, string)] =
  @[("Authorization", "Bearer " & token)]

proc jbody(res: Response): JsonNode =
  if res.body.len == 0: return newJNull()
  parseJson(res.body)

proc makeSuperuser(app: App, email = "admin@example.com",
                   id = ""): Record =
  let c = app.findCollection(CollectionNameSuperusers)
  let r = newRecord(c)
  if id.len > 0: r.set(FieldNameId, newJString(id))
  r.set(FieldNameEmail, newJString(email))
  r.setPassword("1234567890")
  saveRecord(app, r)
  r

proc makeUser(app: App, email = "user@example.com", id = ""): Record =
  let c = app.findCollection("users")
  let r = newRecord(c)
  if id.len > 0: r.set(FieldNameId, newJString(id))
  r.set(FieldNameEmail, newJString(email))
  r.setPassword("1234567890")
  saveRecord(app, r)
  r

proc makePublicCollection(app: App, name: string): Collection =
  let c = newCollection(CollectionTypeBase, name)
  c.listRule = some("")
  c.viewRule = some("")
  c.createRule = some("")
  c.fields.add TextField(id: "text_title_" & name, name: "title")
  c.fields.add TextField(id: "text_viaHook_" & name, name: "viaHook")
  saveCollection(app, c)
  c

proc makeFileCollection(app: App, name = "docs"): Collection =
  let c = newCollection(CollectionTypeBase, name)
  c.listRule = some("")
  c.viewRule = some("@request.auth.id != \"\"")
  c.fields.add FileField(id: "file_doc_" & name, name: "doc",
                         maxSelect: 1, protected: true)
  saveCollection(app, c)
  c

proc uploadRecord(app: App, c: Collection, content: string): tuple[rec: Record, stored: string] =
  let rec = newRecord(c)
  rec.addNewFiles("doc", @[UploadedFile(fieldName: "doc", filename: "f.txt",
                                       contentType: "text/plain",
                                       content: content)])
  saveRecord(app, rec)
  (rec, rec.getString("doc"))

proc echoConfigure(counters: Counters): TenantConfigure =
  ## Per-tenant setup: a custom route registered via onServe, a record hook,
  ## and an open counter.
  result = proc (app: App) =
    inc counters.configureRuns
    app.onServe.bindFn(proc (e: ServeEvent) =
      discard e.router.get("/api/echo", proc (r: RequestEvent) =
        r.json(200, %*{"path": r.request.path,
                       "basePath": r.request.basePath,
                       "rawQuery": r.request.rawQuery,
                       "dataDir": r.app.config.dataDir}))
      e.next())
    app.onRecordCreate.tagged("posts").bindFn(proc (re: RecordEvent) =
      if re.record.getString("viaHook").len == 0:
        re.record.set("viaHook", newJString("configured"))
      re.next())

const NotFound404 = """{"data":{},"message":"The requested resource wasn't found.","status":404}"""
const Unavailable503 = """{"data":{},"message":"Tenant temporarily unavailable.","status":503}"""

# ---------------------------------------------------------------------------
# resolution
# ---------------------------------------------------------------------------

suite "tenant resolution (subdomain)":
  var host: TenantHost
  setup:
    host = makeHost("tmp/test_tenants_sub")
    discard createTenant(host, "acme")
  teardown:
    host.closeAll()
    removeDir("tmp/test_tenants_sub")

  test "subdomain matches, with port and upper case":
    for h in ["acme.example.com", "acme.example.com:8090", "ACME.EXAMPLE.COM",
              "Acme.Example.Com:443"]:
      let res = hreq(host, "GET", "/api/health", h)
      check res.status == 200

  test "bare base domain, unknown host, no Host header: PB 404 shape":
    for h in ["example.com", "example.com:8090", "nope.example.com", ""]:
      let res = hreq(host, "GET", "/api/health", h)
      check res.status == 404
      check res.body == NotFound404

  test "nested subdomain and invalid slugs rejected":
    for h in ["x.acme.example.com", "-acme.example.com", "acme-.example.com",
              "ac_me.example.com", "WWW.example.com", "t.example.com"]:
      let res = hreq(host, "GET", "/api/health", h)
      check res.status == 404
      check res.body == NotFound404

  test "resolveTenant pure mapping":
    check resolveTenant(host, "acme.example.com", "/api/health") ==
      ("acme", "/api/health", true)
    check resolveTenant(host, "acme.example.com:80", "/x") ==
      ("acme", "/x", true)
    check resolveTenant(host, "example.com", "/api/health").found == false
    check resolveTenant(host, "x.acme.example.com", "/api/health").found == false

  test "subdomain mode ignores path prefixes":
    let res = hreq(host, "GET", "/t/acme/api/health", "acme.example.com")
    check res.status == 404

suite "tenant resolution (prefix)":
  var host: TenantHost
  var counters: Counters
  setup:
    counters = Counters()
    host = makeHost("tmp/test_tenants_prefix", mode = tmPrefix,
                    configure = echoConfigure(counters))
    discard createTenant(host, "acme")
  teardown:
    host.closeAll()
    removeDir("tmp/test_tenants_prefix")

  test "prefix dispatch strips the prefix and keeps the query string":
    let res = hreq(host, "GET", "/t/acme/api/health", "example.com")
    check res.status == 200

  test "the tenant sees the stripped path, basePath and raw query":
    let res = hreq(host, "GET", "/t/acme/api/echo?a=1&b=two", "example.com")
    check res.status == 200
    let b = jbody(res)
    check b["path"].str == "/api/echo"
    check b["basePath"].str == "/t/acme"
    check b["rawQuery"].str == "a=1&b=two"
    check b["dataDir"].str.endsWith("/acme")

  test "/t/<slug> redirects 301 to /t/<slug>/ (query kept)":
    var res = hreq(host, "GET", "/t/acme", "example.com")
    check res.status == 301
    check res.headers["Location"] == "/t/acme/"
    res = hreq(host, "GET", "/t/acme?x=9&y=z", "example.com")
    check res.status == 301
    check res.headers["Location"] == "/t/acme/?x=9&y=z"

  test "invalid or unknown slug: 404":
    for p in ["/t/-bad/api/health", "/t/acme-/api/health", "/t/www/api/health",
              "/t/t/api/health", "/t/nope/api/health", "/t//api/health",
              "/api/health"]:
      let res = hreq(host, "GET", p, "example.com")
      check res.status == 404
      check res.body == NotFound404

  test "/t/<slug>/ with nothing after dispatches the tenant root":
    let res = hreq(host, "GET", "/t/acme/", "example.com")
    check res.status == 404   # tenant root has no route ("File not found.")

  test "admin UI under a prefix":
    var res = hreq(host, "GET", "/t/acme/_/", "example.com")
    check res.status == 200
    check res.headers["Content-Type"].startsWith("text/html")
    res = hreq(host, "GET", "/t/acme/_", "example.com")
    check res.status == 307
    check res.headers["Location"] == "_/"   # resolves to /t/acme/_/

  test "resolveTenant pure mapping (prefix)":
    var r = resolveTenant(host, "example.com", "/t/acme/api/health")
    check r.found and r.slug == "acme" and r.path == "/api/health"
    r = resolveTenant(host, "example.com", "/t/acme")
    check r.found == false   # redirect case is reported by resolveHit
    r = resolveTenant(host, "example.com", "/api/health")
    check r.found == false

suite "tenant resolution (both)":
  var host: TenantHost
  var counters: Counters
  setup:
    counters = Counters()
    host = makeHost("tmp/test_tenants_both", mode = tmBoth,
                    configure = echoConfigure(counters))
    discard createTenant(host, "a")
    discard createTenant(host, "b")
  teardown:
    host.closeAll()
    removeDir("tmp/test_tenants_both")

  test "subdomain and prefix both work":
    var res = hreq(host, "GET", "/api/echo", "a.example.com")
    check res.status == 200
    check jbody(res)["dataDir"].str.endsWith("/a")
    res = hreq(host, "GET", "/t/b/api/echo", "example.com")
    check res.status == 200
    check jbody(res)["dataDir"].str.endsWith("/b")

  test "subdomain wins over prefix when both match":
    # the prefix path is dispatched AS-IS inside tenant a (which has no such
    # route), not to tenant b: the 404 comes from a's static route, not the
    # resolver's no-tenant 404
    let res = hreq(host, "GET", "/t/b/api/echo", "a.example.com")
    check res.status == 404
    check jbody(res)["message"].str == "File not found."

# ---------------------------------------------------------------------------
# isolation
# ---------------------------------------------------------------------------

suite "tenant isolation":
  var host: TenantHost
  var appA, appB: App
  var suTokenA, suTokenB, userTokenA, userTokenB: string
  var uA, uB: Record
  # identical emails AND record ids across the tenants, so any token leak
  # could only be stopped by the per-database signing secrets
  const SuId = "fixedsuperuser1"
  const UserId = "fixeduser123456"

  setup:
    host = makeHost("tmp/test_tenants_iso")
    appA = createTenant(host, "a")
    appB = createTenant(host, "b")
    let suA = makeSuperuser(appA, id = SuId)
    let suB = makeSuperuser(appB, id = SuId)
    suTokenA = newAuthToken(appA, suA)
    suTokenB = newAuthToken(appB, suB)
    uA = makeUser(appA, id = UserId)
    uB = makeUser(appB, id = UserId)
    userTokenA = newAuthToken(appA, uA)
    userTokenB = newAuthToken(appB, uB)
  teardown:
    host.closeAll()
    removeDir("tmp/test_tenants_iso")

  test "superuser token from A is rejected by B (same record id, same email)":
    var res = hreq(host, "POST", "/api/collections/_superusers/auth-refresh",
      "b.example.com", "", auth(suTokenA))
    check res.status == 401
    check jbody(res)["status"].getInt == 401
    res = hreq(host, "POST", "/api/collections/_superusers/auth-refresh",
      "a.example.com", "", auth(suTokenB))
    check res.status == 401
    # each tenant's own token still works
    res = hreq(host, "POST", "/api/collections/_superusers/auth-refresh",
      "a.example.com", "", auth(suTokenA))
    check res.status == 200

  test "user auth token from A is rejected by B":
    var res = hreq(host, "POST", "/api/collections/users/auth-refresh",
      "b.example.com", "", auth(userTokenA))
    check res.status == 401
    res = hreq(host, "POST", "/api/collections/users/auth-refresh",
      "b.example.com", "", auth(userTokenB))
    check res.status == 200

  test "file token from A does not open B's protected file":
    let cA = makeFileCollection(appA)
    let cB = makeFileCollection(appB)
    let (recA, storedA) = uploadRecord(appA, cA, "secretA")
    let (recB, storedB) = uploadRecord(appB, cB, "secretB")
    let fileTokenA = newFileToken(appA, uA)
    let fileTokenB = newFileToken(appB, uB)
    let urlB = "/api/files/docs/" & recB.id & "/" & storedB & "?token="
    var res = hreq(host, "GET", urlB & fileTokenA, "b.example.com")
    check res.status == 404
    res = hreq(host, "GET", urlB & fileTokenB, "b.example.com")
    check res.status == 200
    check res.body == "secretB"
    let urlA = "/api/files/docs/" & recA.id & "/" & storedA & "?token="
    res = hreq(host, "GET", urlA & fileTokenA, "a.example.com")
    check res.status == 200
    check res.body == "secretA"

  test "records created in A are invisible in B":
    discard makePublicCollection(appA, "posts")
    discard makePublicCollection(appB, "posts")
    let res = hreq(host, "POST", "/api/collections/posts/records",
      "a.example.com", """{"title":"hello"}""")
    check res.status == 200
    let listB = hreq(host, "GET", "/api/collections/posts/records", "b.example.com")
    check listB.status == 200
    check jbody(listB)["totalItems"].getInt == 0
    let listA = hreq(host, "GET", "/api/collections/posts/records", "a.example.com")
    check jbody(listA)["totalItems"].getInt == 1

  test "settings changed in A stay unchanged in B":
    var s = appA.settings.copy()
    s["meta"]["appName"] = newJString("Tenant A")
    appA.saveSettings(s)
    let res = hreq(host, "GET", "/api/settings", "b.example.com", "", auth(suTokenB))
    check res.status == 200
    check jbody(res)["meta"]["appName"].str == "Acme"
    check appB.settings{"meta", "appName"}.getStr == "Acme"

  test "collections created in A are invisible in B":
    let c = newCollection(CollectionTypeBase, "widgets")
    c.listRule = some("")
    c.viewRule = some("")
    c.fields.add TextField(id: "text_x_widgets", name: "x")
    saveCollection(appA, c)
    check appB.findCollection("widgets").isNil
    let res = hreq(host, "GET", "/api/collections/widgets", "b.example.com", "",
      auth(suTokenB))
    check res.status == 404

  test "realtime subscriber in A gets no event from a create in B":
    discard makePublicCollection(appA, "posts")
    discard makePublicCollection(appB, "posts")
    let client = newRealtimeClient()
    client.id = "clA"
    subscribeRealtimeClient(client, @["posts"])
    registerRealtimeClient(appA, client)

    let recB = newRecord(appB.findCollection("posts"))
    recB.set("title", newJString("from B"))
    saveRecord(appB, recB)
    check client.pending.len == 0

    let recA = newRecord(appA.findCollection("posts"))
    recA.set("title", newJString("from A"))
    saveRecord(appA, recA)
    check client.pending.len == 1
    check "posts" in client.pending[0]

suite "tenant rate limits are independent":
  var host: TenantHost
  var appA, appB: App
  setup:
    host = makeHost("tmp/test_tenants_rl")
    appA = createTenant(host, "a")
    appB = createTenant(host, "b")
  teardown:
    host.closeAll()
    removeDir("tmp/test_tenants_rl")

  test "exhausting A's health limit does not affect B":
    var s = appA.settings.copy()
    s["rateLimits"]["enabled"] = newJBool(true)
    s["rateLimits"]["rules"] = %*[
      {"label": "/api/health", "audience": "", "duration": 60, "maxRequests": 1}]
    appA.saveSettings(s)
    var res = hreq(host, "GET", "/api/health", "a.example.com")
    check res.status == 200
    res = hreq(host, "GET", "/api/health", "a.example.com")
    check res.status == 429
    check jbody(res)["message"].str == "Too Many Requests."
    res = hreq(host, "GET", "/api/health", "b.example.com")
    check res.status == 200
    res = hreq(host, "GET", "/api/health", "b.example.com")
    check res.status == 200

# ---------------------------------------------------------------------------
# LRU, pinning, idle sweep
# ---------------------------------------------------------------------------

suite "tenant LRU and pinning":
  var host: TenantHost
  var counters: Counters

  setup:
    counters = Counters()
    host = makeHost("tmp/test_tenants_lru", maxOpen = 2,
                    configure = echoConfigure(counters))
  teardown:
    host.closeAll()
    removeDir("tmp/test_tenants_lru")

  test "opening a third tenant evicts the least recently used; no auto-create":
    discard createTenant(host, "a")       # opened at t1
    discard createTenant(host, "b")       # opened at t2 -> LRU is a
    check host.tenants.len == 2
    let res = hreq(host, "GET", "/api/health", "c.example.com")
    check res.status == 404                # unknown slug is never auto-created
    discard createTenant(host, "c")        # evicts a
    check not host.tenants.hasKey("a")
    check host.tenants.hasKey("b") and host.tenants.hasKey("c")

  test "data persists after eviction and reopen; hooks rerun per open":
    discard createTenant(host, "a")
    discard createTenant(host, "b")
    discard makePublicCollection(getOrOpen(host, "a"), "posts")
    let create = hreq(host, "POST", "/api/collections/posts/records",
      "a.example.com", """{"title":"persist"}""")
    check create.status == 200
    check jbody(create)["viaHook"].str == "configured"
    let opensBefore = counters.configureRuns
    evict(host, "a")
    check not host.tenants.hasKey("a")
    let list = hreq(host, "GET", "/api/collections/posts/records", "a.example.com")
    check list.status == 200
    check jbody(list)["totalItems"].getInt == 1
    check jbody(list)["items"][0]["title"].str == "persist"
    check jbody(list)["items"][0]["viaHook"].str == "configured"
    check host.tenants.hasKey("a")              # reopened
    check host.tenants.hasKey("b")             # untouched
    check counters.configureRuns > opensBefore   # configure ran again on reopen

  test "an open realtime (SSE) client pins its tenant":
    discard createTenant(host, "a")
    discard createTenant(host, "b")
    let appA = getOrOpen(host, "a")
    let client = newRealtimeClient()
    client.id = "sseA"
    subscribeRealtimeClient(client, @["posts"])
    registerRealtimeClient(appA, client)
    discard createTenant(host, "c")        # a is pinned, so b is evicted
    check host.tenants.hasKey("a")
    check not host.tenants.hasKey("b")

  test "requests in flight pin a tenant; all pinned answers 503":
    discard createTenant(host, "a")
    discard createTenant(host, "b")
    host.tenants["a"].inFlight = 1
    host.tenants["b"].inFlight = 1
    var raised = false
    try:
      discard createTenant(host, "c")     # both slots pinned
    except TenantTooManyActiveError:
      raised = true
    check raised
    check not host.tenants.hasKey("c")
    let res = hreq(host, "GET", "/api/health", "c.example.com")
    check res.status == 503
    check jbody(res)["message"].str == "Too many active tenants, try again later."
    host.tenants["b"].inFlight = 0        # release one slot
    let ok = hreq(host, "GET", "/api/health", "c.example.com")
    check ok.status == 200
    check host.tenants.hasKey("c")

  test "idle sweep closes idle tenants and keeps pinned ones":
    discard createTenant(host, "a")
    discard createTenant(host, "b")
    let client = newRealtimeClient()
    client.id = "sseA"
    subscribeRealtimeClient(client, @["posts"])
    registerRealtimeClient(getOrOpen(host, "a"), client)
    host.tenants["b"].lastUsed = epochTime() * 1000 - 1_000_000.0
    host.sweepIdle()
    check not host.tenants.hasKey("b")
    check host.tenants.hasKey("a")        # realtime client pins it

  test "idle sweep disabled with idleTimeoutSec <= 0":
    host.cfg.idleTimeoutSec = 0
    discard createTenant(host, "a")
    host.tenants["a"].lastUsed = epochTime() * 1000 - 100_000.0
    host.sweepIdle()
    check host.tenants.hasKey("a")

  test "closeAll closes every tenant":
    discard createTenant(host, "a")
    discard createTenant(host, "b")
    host.closeAll()
    check host.tenants.len == 0

# ---------------------------------------------------------------------------
# create / delete
# ---------------------------------------------------------------------------

suite "tenant create and delete":
  var host: TenantHost
  setup:
    host = makeHost("tmp/test_tenants_create",
                    publicUrl = "https://{slug}.example.com")
  teardown:
    host.closeAll()
    removeDir("tmp/test_tenants_create")

  test "createTenant validation":
    for slug in ["", "A", "-a", "a-", "a_b", "www", "api", "admin",
                 "control", "t", "_", "a".repeat(64)]:
      expect ValueError:
        discard createTenant(host, slug)
    discard createTenant(host, "a".repeat(63))   # 63 chars is the boundary

  test "appURL is set from publicUrl; existing slug rejected":
    let appA = createTenant(host, "acme")
    check appA.settings{"meta", "appURL"}.getStr == "https://acme.example.com"
    expect ValueError:
      discard createTenant(host, "acme")
    let appB = createTenant(host, "other")
    check appB.settings{"meta", "appURL"}.getStr == "https://other.example.com"

  test "collection secrets differ between created tenants (no template copy)":
    let appA = createTenant(host, "acme")
    let appB = createTenant(host, "other")
    for name in ["_superusers", "users"]:
      let secA = appA.findCollection(name).authOptions{"authToken", "secret"}.getStr
      let secB = appB.findCollection(name).authOptions{"authToken", "secret"}.getStr
      check secA.len > 0 and secB.len > 0
      check secA != secB

  test "tenantUrl and installerUrlFor":
    check tenantUrl(host, "acme") == "https://acme.example.com"
    check tenantUrl(host, "other") == "https://other.example.com"
    let appA = createTenant(host, "acme")
    check not appA.hasSuperuser()
    let url = installerUrlFor(host, "acme")
    check url.startsWith("https://acme.example.com/_/#/pbinstall/")
    check url.len > "https://acme.example.com/_/#/pbinstall/".len

  test "listTenants reports open state":
    discard createTenant(host, "acme")
    discard createTenant(host, "other")
    host.evict("other")
    let tenants = host.listTenants()
    check tenants.len == 2
    check tenants[0].slug == "acme" and tenants[0].isOpen
    check tenants[1].slug == "other" and not tenants[1].isOpen
    check tenants[1].dir == host.cfg.rootDir / "other"
    check tenants[1].lastUsed == 0.0

  test "deleteTenant evicts and removes the dir":
    discard createTenant(host, "acme")
    host.deleteTenant("acme")
    check not host.tenants.hasKey("acme")
    check not host.tenantExists("acme")
    check not dirExists(host.cfg.rootDir / "acme")
    check host.listTenants().len == 0
    expect ValueError:
      host.deleteTenant("acme")
    let res = hreq(host, "GET", "/api/health", "acme.example.com")
    check res.status == 404

  test "getOrOpen errors on unknown slug":
    expect TenantNotFoundError:
      discard getOrOpen(host, "ghost")

# ---------------------------------------------------------------------------
# failure isolation
# ---------------------------------------------------------------------------

suite "tenant failure isolation":
  var host: TenantHost
  setup:
    host = makeHost("tmp/test_tenants_fail")
    discard createTenant(host, "a")
    discard createTenant(host, "b")
  teardown:
    host.closeAll()
    removeDir("tmp/test_tenants_fail")

  test "corrupt data.db: 503 for that tenant, others fine, retry backoff":
    host.evict("a")
    let dbFile = host.cfg.rootDir / "a" / "data.db"
    for suffix in ["", "-wal", "-shm"]:
      removeFile(dbFile & suffix)
    writeFile(dbFile, "this is not a sqlite database")

    var res = hreq(host, "GET", "/api/health", "a.example.com")
    check res.status == 503
    check res.body == Unavailable503
    check host.failedOpens.hasKey("a")

    # within the 30 s backoff there is no new attempt
    res = hreq(host, "GET", "/api/health", "a.example.com")
    check res.status == 503

    # other tenants keep working
    res = hreq(host, "GET", "/api/health", "b.example.com")
    check res.status == 200

    # after the backoff the open is retried (and still fails)
    host.failedOpens.del("a")
    res = hreq(host, "GET", "/api/health", "a.example.com")
    check res.status == 503

# ---------------------------------------------------------------------------
# restore / restart behaviour
# ---------------------------------------------------------------------------

suite "tenant restore evicts only that tenant":
  var host: TenantHost
  var counters: Counters
  setup:
    counters = Counters()
    host = makeHost("tmp/test_tenants_restore",
                    configure = echoConfigure(counters))
    discard createTenant(host, "a")
    discard createTenant(host, "b")
  teardown:
    host.closeAll()
    removeDir("tmp/test_tenants_restore")

  test "restore closes and reopens only the restored tenant":
    let appA0 = getOrOpen(host, "a")
    let appB0 = getOrOpen(host, "b")
    let su = makeSuperuser(appA0)
    let token = newAuthToken(appA0, su)
    discard makePublicCollection(appA0, "posts")
    check hreq(host, "POST", "/api/collections/posts/records", "a.example.com",
      """{"title":"keep"}""", auth(token)).status == 200

    # snapshot, then a record that must disappear again
    check hreq(host, "POST", "/api/backups", "a.example.com",
      """{"name":"snap.zip"}""", auth(token)).status == 204
    check hreq(host, "POST", "/api/collections/posts/records", "a.example.com",
      """{"title":"drop"}""", auth(token)).status == 200

    let rr = hreq(host, "POST", "/api/backups/snap.zip/restore", "a.example.com",
      "", auth(token))
    check rr.status == 204
    # the restore terminated the app synchronously; the entry lingers closed
    check host.tenants.hasKey("a")
    check not host.tenants["a"].app.bootstrapped
    check not appA0.bootstrapped
    # b was not touched
    check host.tenants["b"].app == appB0 and appB0.bootstrapped

    # let the delayed eviction fire (poll in a loop: unrelated pending timers,
    # e.g. the cron minute tick, can make a single poll return early)
    var waited = 0
    while host.tenants.hasKey("a") and waited < 3000:
      poll(100)
      inc waited, 100
    check not host.tenants.hasKey("a")

    # b keeps serving without a reopen
    check hreq(host, "GET", "/api/health", "b.example.com").status == 200
    check host.tenants["b"].app == appB0
    let bOpens = counters.configureRuns

    # the next request to a reopens it and completes the restore
    let list = hreq(host, "GET", "/api/collections/posts/records", "a.example.com",
      "", auth(token))
    check list.status == 200
    let items = jbody(list)["items"]
    check items.len == 1
    check items[0]["title"].str == "keep"
    check host.tenants.hasKey("a")
    check host.tenants["a"].app != appA0            # a fresh App instance
    check host.tenants["b"].app == appB0           # b never reopened
    check counters.configureRuns > bOpens

# ---------------------------------------------------------------------------
# configure callback
# ---------------------------------------------------------------------------

suite "tenant configure callback":
  var host: TenantHost
  var counters: Counters
  setup:
    counters = Counters()
    host = makeHost("tmp/test_tenants_conf", configure = echoConfigure(counters))
  teardown:
    host.closeAll()
    removeDir("tmp/test_tenants_conf")

  test "configure runs once per open; routes and hooks work per tenant":
    discard createTenant(host, "a")
    check counters.configureRuns == 1
    check hreq(host, "GET", "/api/echo", "a.example.com").status == 200
    check counters.configureRuns == 1        # still open: no rerun
    discard makePublicCollection(getOrOpen(host, "a"), "posts")

    discard createTenant(host, "b")
    check counters.configureRuns == 2
    discard makePublicCollection(getOrOpen(host, "b"), "posts")

    # the record hook bound by configure works in every tenant
    for t in ["a", "b"]:
      let res = hreq(host, "POST", "/api/collections/posts/records",
        t & ".example.com", """{"title":"x"}""")
      check res.status == 200
      check jbody(res)["viaHook"].str == "configured"
