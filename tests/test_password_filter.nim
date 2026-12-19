## Password fields can't be filtered or sorted on by non-superusers (a
## deliberate Coronet divergence), and client filters on realtime
## subscriptions can't reference hidden or password fields.
import std/[unittest, os, json, strutils, uri, options]
import coronet/core/[types, app, collections, collections_db, records, tokens, resolver]
import coronet/apis/[server, middlewares, records_crud]

proc setup(dir: string): App =
  removeDir(dir)
  result = newApp(AppConfig(dataDir: dir))
  result.bootstrap()
  result.router.bindMw(loadAuthToken())
  result.bindRecordsApi(result.router.group("/api"))

proc superToken(app: App): string =
  let r = newRecord(app.findCollection(CollectionNameSuperusers))
  r.set("email", %"root@example.com")
  r.setPassword("1234567890")
  app.saveRecord(r)
  newAuthToken(app, r)

suite "password fields are not filterable by non-superusers":
  let app = setup("tmp/test_password_filter")
  let locks = collectionFromJson(%*{"name": "locks", "type": "base", "listRule": "",
    "viewRule": "", "fields": [
      {"name": "title", "type": "text"},
      {"name": "secret", "type": "text", "hidden": true},
      {"name": "pin", "type": "password", "min": 4, "cost": 4}]})
  app.saveCollection(locks)
  let doors = collectionFromJson(%*{"name": "doors", "type": "base", "listRule": "",
    "fields": [{"name": "lock", "type": "relation", "maxSelect": 1,
                "collectionId": app.findCollection("locks").id}]})
  app.saveCollection(doors)
  let lockRec = newRecord(app.findCollection("locks"))
  lockRec.set("title", %"front")
  lockRec.set("secret", %"s3")
  lockRec.set("pin", %"1234")
  app.saveRecord(lockRec)
  let door = newRecord(app.findCollection("doors"))
  door.set("lock", %lockRec.id)
  app.saveRecord(door)
  let su = superToken(app)

  proc get(url: string, token = ""): Response =
    var h: seq[(string, string)]
    if token.len > 0: h.add ("Authorization", token)
    app.testRequest("GET", url, headers = h)

  test "guest filter, sort and relation paths on a password field give 400":
    for q in ["filter=" & encodeUrl("pin~'$2a%'"), "sort=pin", "sort=-pin",
              "filter=" & encodeUrl("pin:length>0")]:
      check get("/api/collections/locks/records?" & q).status == 400
    check get("/api/collections/doors/records?filter=" &
              encodeUrl("lock.pin~'$2a%'")).status == 400

  test "other fields still filter normally":
    let res = get("/api/collections/locks/records?filter=" & encodeUrl("title='front'"))
    check res.status == 200
    check parseJson(res.body)["totalItems"].getInt == 1

  test "superusers can still filter and sort by it":
    check get("/api/collections/locks/records?sort=pin", su).status == 200
    let res = get("/api/collections/locks/records?filter=" & encodeUrl("pin~'$2a%'"), su)
    check res.status == 200
    check parseJson(res.body)["totalItems"].getInt == 1

  test "API rules may still reference password fields":
    var c = copyCollection(app.findCollection("locks"))
    c.listRule = some("pin != ''")
    app.saveCollection(c)
    let res = get("/api/collections/locks/records")
    check res.status == 200
    check parseJson(res.body)["totalItems"].getInt == 1

  test "client filters (realtime) can't use hidden or password fields":
    let c = app.findCollection("locks")
    let guest = RequestInfo()
    for f in ["secret='s3'", "pin!=''"]:
      expect CatchableError:
        discard recordMatchesRule(app, c, lockRec.id, f, guest, allowHiddenFields = false)
      check recordMatchesRule(app, c, lockRec.id, f, guest)   # rules: allowed
    check recordMatchesRule(app, c, lockRec.id, "title='front'", guest,
                            allowHiddenFields = false)

  app.close()
  removeDir("tmp/test_password_filter")
