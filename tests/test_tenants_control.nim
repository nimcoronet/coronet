## Control plane tests: auth, health, tenant CRUD, suspend/resume (incl.
## persistence and the public 503) and migrate reporting. Uses in-process
## requests against `newControlApp` (the same app the control listener serves).

import std/[unittest, os, json, strutils, tables, options]
import coronet/core/[types, app, records, collections_db]
import coronet/apis/server
import coronet/tenants
import coronet/tenants_control

const Token = "s3cret-control-token"
const Suspended503 =
  """{"data":{},"message":"Tenant suspended.","status":503}"""

proc makeHost(root: string, publicUrl = "https://{slug}.example.com"): TenantHost =
  var cfg = defaultTenantHostConfig()
  cfg.rootDir = root
  cfg.baseDomain = "example.com"
  cfg.publicUrl = publicUrl
  cfg.serve.showStartBanner = false
  newTenantHost(cfg)

proc creq(app: App, httpMethod, path: string, body = "",
          token = Token): Response =
  var headers: seq[(string, string)] = @[]
  if token.len > 0:
    headers.add(("Authorization", "Bearer " & token))
  testRequest(app, httpMethod, path, body, headers)

proc jbody(res: Response): JsonNode =
  if res.body.len == 0: return newJNull()
  parseJson(res.body)

proc pubReq(host: TenantHost, httpMethod, url, hostHeader: string): Response =
  testRequest(host, httpMethod, url, "", @[("Host", hostHeader)])

proc findItem(items: JsonNode, slug: string): JsonNode =
  for item in items:
    if item["slug"].str == slug: return item
  nil

suite "control plane auth and health":
  var root: string
  var host: TenantHost
  var ctl: App
  setup:
    root = "tmp/test_tenants_control_auth"
    removeDir(root)
    host = makeHost(root)
    discard createTenant(host, "a")
    ctl = newControlApp(host, Token)
  teardown:
    host.closeAll()
    removeDir(root)

  test "missing and wrong tokens answer 401 in PB error shape":
    for tok in ["", "wrong", Token & "x"]:
      let res = creq(ctl, "GET", "/tenants", token = tok)
      check res.status == 401
      let b = jbody(res)
      check b["status"].getInt == 401
      check b["data"].kind == JObject
      check b["message"].str.len > 0
      # wrong scheme also rejected
      let res2 = testRequest(ctl, "GET", "/tenants", "",
        @[("Authorization", "Basic " & Token)])
      check res2.status == 401

  test "empty token refuses to build the control app":
    expect ValueError:
      discard newControlApp(host, "")

  test "health needs no auth and reports open/total":
    discard getOrOpen(host, "a")
    let res = creq(ctl, "GET", "/health", token = "")
    check res.status == 200
    let b = jbody(res)
    check b["status"].str == "ok"
    check b["open"].getInt == 1
    check b["total"].getInt == 1
    host.evict("a")
    let res2 = creq(ctl, "GET", "/health", token = "")
    check jbody(res2)["open"].getInt == 0
    check jbody(res2)["total"].getInt == 1

  test "unknown paths use the PB error shape":
    let res = creq(ctl, "GET", "/nope")
    check res.status == 404
    let b = jbody(res)
    check b["status"].getInt == 404
    check b["data"].kind == JObject
    check b.hasKey("message")

suite "control plane tenant CRUD":
  var root: string
  var host: TenantHost
  var ctl: App
  setup:
    root = "tmp/test_tenants_control_crud"
    removeDir(root)
    host = makeHost(root)
    ctl = newControlApp(host, Token)
  teardown:
    host.closeAll()
    removeDir(root)

  test "GET /tenants lists every tenant with the item shape":
    discard createTenant(host, "a")
    discard createTenant(host, "b")
    host.evict("b")
    let res = creq(ctl, "GET", "/tenants")
    check res.status == 200
    let items = jbody(res)["items"]
    check items.len == 2
    check items[0]["slug"].str == "a"
    check items[0]["open"].bval == true
    check items[0]["url"].str == "https://a.example.com"
    check items[0]["suspended"].bval == false
    check items[0].hasKey("lastUsed")
    check items[1]["slug"].str == "b"
    check items[1]["open"].bval == false
    check items[1]["lastUsed"].getFloat == 0.0

  test "POST /tenants creates with installer URL or superuser":
    let res = creq(ctl, "POST", "/tenants", """{"slug":"acme"}""")
    check res.status == 201
    let b = jbody(res)
    check b["slug"].str == "acme"
    check b["url"].str == "https://acme.example.com"
    check b["installerUrl"].str.contains("/_/#/pbinstall/")
    check dirExists(root / "acme")

    let res2 = creq(ctl, "POST", "/tenants",
      """{"slug":"beta","superuserEmail":"admin@example.com","superuserPassword":"1234567890"}""")
    check res2.status == 201
    let b2 = jbody(res2)
    check b2["slug"].str == "beta"
    check b2["url"].str == "https://beta.example.com"
    check not b2.hasKey("installerUrl")
    let app = getOrOpen(host, "beta")
    check not findAuthRecordByEmail(app, CollectionNameSuperusers,
      "admin@example.com").isNil

  test "POST /tenants rejects invalid/existing/missing and bad superuser":
    discard createTenant(host, "taken")
    for body in ["""{"slug":"taken"}""", """{"slug":"www"}""",
                 """{"slug":"-bad"}""", """{"slug":""}""", """{}""",
                 """not json"""]:
      let res = creq(ctl, "POST", "/tenants", body)
      check res.status == 400
      let b = jbody(res)
      check b["status"].getInt == 400
      check b["data"].kind == JObject
      check b["message"].str.len > 0
    # password without email / email without password
    check creq(ctl, "POST", "/tenants",
      """{"slug":"x","superuserPassword":"1234567890"}""").status == 400
    check creq(ctl, "POST", "/tenants",
      """{"slug":"x","superuserEmail":"a@b.co"}""").status == 400
    # invalid superuser validation error is reported and rolls the tenant back
    let bad = creq(ctl, "POST", "/tenants",
      """{"slug":"y","superuserEmail":"admin@example.com","superuserPassword":"short"}""")
    check bad.status == 400
    check jbody(bad)["data"].kind == JObject
    check not dirExists(root / "y")

  test "GET /tenants/{slug} returns one item or 404":
    discard createTenant(host, "acme")
    let res = creq(ctl, "GET", "/tenants/acme")
    check res.status == 200
    let b = jbody(res)
    check b["slug"].str == "acme"
    check b["open"].bval == true
    check b["suspended"].bval == false
    check b["url"].str == "https://acme.example.com"
    for slug in ["nope", "www", "-bad"]:
      let r = creq(ctl, "GET", "/tenants/" & slug)
      check r.status == 404
      check jbody(r)["status"].getInt == 404

  test "DELETE /tenants/{slug} evicts, removes the dir, 404 when missing":
    discard createTenant(host, "acme")
    check host.tenants.hasKey("acme")
    let res = creq(ctl, "DELETE", "/tenants/acme")
    check res.status == 204
    check not host.tenants.hasKey("acme")
    check not dirExists(root / "acme")
    check creq(ctl, "DELETE", "/tenants/acme").status == 404
    check creq(ctl, "GET", "/tenants/acme").status == 404

suite "control plane suspend and resume":
  var root: string
  var host: TenantHost
  var ctl: App
  setup:
    root = "tmp/test_tenants_control_suspend"
    removeDir(root)
    host = makeHost(root)
    discard createTenant(host, "a")
    discard createTenant(host, "b")
    ctl = newControlApp(host, Token)
  teardown:
    host.closeAll()
    removeDir(root)

  test "suspend evicts and persists; public answers 503; resume restores":
    check pubReq(host, "GET", "/api/health", "a.example.com").status == 200
    let res = creq(ctl, "POST", "/tenants/a/suspend")
    check res.status == 204
    check fileExists(root / "a" / ".suspended")
    check not host.tenants.hasKey("a")
    let blocked = pubReq(host, "GET", "/api/health", "a.example.com")
    check blocked.status == 503
    check blocked.body == Suspended503
    # other tenants keep serving
    check pubReq(host, "GET", "/api/health", "b.example.com").status == 200
    # flagged in listings
    let items = jbody(creq(ctl, "GET", "/tenants"))["items"]
    check findItem(items, "a")["suspended"].bval == true
    check findItem(items, "b")["suspended"].bval == false

    # survives a restart (fresh host on the same root)
    host.closeAll()
    host = makeHost(root)
    ctl = newControlApp(host, Token)
    let persisted = pubReq(host, "GET", "/api/health", "a.example.com")
    check persisted.status == 503
    check persisted.body == Suspended503

    let resumed = creq(ctl, "POST", "/tenants/a/resume")
    check resumed.status == 204
    check not fileExists(root / "a" / ".suspended")
    check pubReq(host, "GET", "/api/health", "a.example.com").status == 200
    # idempotent resume
    check creq(ctl, "POST", "/tenants/a/resume").status == 204

  test "suspend/resume on a missing tenant is 404":
    check creq(ctl, "POST", "/tenants/nope/suspend").status == 404
    check creq(ctl, "POST", "/tenants/nope/resume").status == 404
    check creq(ctl, "POST", "/tenants/www/suspend").status == 404

suite "control plane migrate":
  var root: string
  var host: TenantHost
  var ctl: App
  setup:
    root = "tmp/test_tenants_control_migrate"
    removeDir(root)
    host = makeHost(root)
    discard createTenant(host, "a")
    discard createTenant(host, "b")
    host.closeAll()
    ctl = newControlApp(host, Token)
  teardown:
    host.closeAll()
    removeDir(root)

  test "POST /migrate opens every tenant once and reports ok":
    let res = creq(ctl, "POST", "/migrate")
    check res.status == 200
    let b = jbody(res)
    check b["ok"] == %*["a", "b"]
    check b["failed"].len == 0
    # tenants that were closed before the migrate pass are closed again
    check not host.tenants.hasKey("a")
    check not host.tenants.hasKey("b")

  test "POST /migrate reports failures and keeps going":
    let dbFile = root / "b" / "data.db"
    for suffix in ["", "-wal", "-shm"]:
      if fileExists(dbFile & suffix): removeFile(dbFile & suffix)
    writeFile(dbFile, "this is not a sqlite database")
    let res = creq(ctl, "POST", "/migrate")
    check res.status == 200
    let b = jbody(res)
    check b["ok"] == %*["a"]
    check b["failed"].len == 1
    check b["failed"][0]["slug"].str == "b"
    check b["failed"][0]["error"].str.len > 0
    check not host.tenants.hasKey("a")
