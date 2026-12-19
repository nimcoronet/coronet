import std/[unittest, os, json, strutils, tables, options]
import coronet/core/[types, app, collections, collections_db, records, tokens,
                     logs, request]
import coronet/core/app as coreApp
import coronet/apis/[base, server]
import coronet/jsvm

const HooksJs = """
let __trace = [];
let __otherCalls = 0;
let __modelEvents = [];
let __afterIds = [];

onRecordCreate((e) => {
  if (e.record.getString("title") === "reject") {
    throw new BadRequestError("Rejected title.", {title: "bad"});
  }
  if (e.record.getString("title") === "boom") {
    throw new Error("hook boom");
  }
  e.record.set("extra", "from-hook:" + e.record.getString("title"));
  e.next();
}, "posts");

onRecordCreate((e) => {
  __otherCalls++;
  e.next();
}, "other");

onModelCreate((e) => {
  __modelEvents.push(e.model.tableName() + ":" + (e.model.id || "new"));
  e.next();
}, "posts");

onRecordAfterCreateSuccess((e) => {
  if (e.record) __afterIds.push(e.record.id);
  e.next();
}, "posts");

routerAdd("GET", "/jsapi/auth", (e) => {
  e.json(200, {
    userId: e.auth ? e.auth.id : null,
    email: e.auth ? e.auth.email() : null,
    method: e.auth ? e.auth.tableName() : null
  });
}, $apis.requireAuth("users"));

routerAdd("GET", "/jsapi/guest", (e) => e.json(200, {ok: true}),
          $apis.requireGuestOnly());

routerAdd("GET", "/jsapi/items/{id}", (e) => {
  e.json(200, {
    id: e.request.pathValue("id"),
    method: e.request.method,
    header: e.request.header.get("X-Test"),
    urlPath: e.request.url.path,
    pathString: String(e.request.url)
  });
});

routerAdd("GET", "/jsapi/search", (e) => {
  const rows = $app.findRecordsByFilter("posts", "slug = {:slug}", "slug", 10, 0,
                                         {slug: "it's OR 1=1 --"});
  const literal = $app.findRecordsByFilter("posts", "slug = {:slug}", "", 10, 0,
                                           {slug: "first' OR 1=1 --"});
  const first = $app.findFirstRecordByFilter("posts", "slug = {:slug}",
                                             {slug: "first"});
  const byData = $app.findFirstRecordByData("posts", "slug", "first");
  const cnt = $app.countRecords("posts", "title != {:t}", {t: "missing"});
  let missingError = null;
  try {
    $app.findRecordById("posts", "doesnotexist123");
  } catch (err) {
    missingError = {name: err.name, message: err.message, isError: err instanceof Error};
  }
  e.json(200, {
    rows: rows.length,
    literal: literal.length,
    first: first ? first.id : null,
    byData: byData ? byData.id : null,
    count: cnt,
    missingError: missingError
  });
});

routerAdd("GET", "/jsapi/missing-in-route", (e) => {
  const r = $app.findRecordById("posts", "doesnotexist123");
  e.json(200, {id: r.id});
});

routerAdd("GET", "/jsapi/search-test", (e) => {
  // filter with an injected-looking value stays a literal comparison
  const recs = $app.findRecordsByFilter("posts", "slug = {:slug}", "", 10, 0,
                                        {slug: "first' OR '1'='1"});
  e.json(200, {n: recs.length});
});

routerAdd("POST", "/jsapi/records", (e) => {
  const body = e.requestInfo().body;
  const c = $app.findCollectionByNameOrId("posts");
  const r = new Record(c);
  r.set("title", body.title);
  r.set("slug", body.slug);
  $app.save(r);
  const saved = $app.findRecordById("posts", r.id);
  e.json(200, {
    id: r.id,
    title: saved.getString("title"),
    slug: saved.getString("slug"),
    extra: saved.getString("extra"),
    sourceBodyTitle: body.title
  });
});

routerAdd("POST", "/jsapi/reqinfo", (e) => {
  const info = e.requestInfo();
  const out = {};
  e.bindBody(out);
  const shaped = {};
  for (const k in info.body) shaped[k] = info.body[k];
  e.json(200, {
    body: shaped,
    bound: out,
    method: info.method,
    context: info.context,
    superuser: e.hasSuperuserAuth(),
    realIP: e.realIP(),
    isTLS: e.isTLS(),
    auth: info.auth === null ? null : info.auth.id
  });
});

routerAdd("GET", "/jsapi/types", (e) => {
  const c = $app.findCollectionByNameOrId("posts");
  const r = new Record(c);
  r.set("title", "typed");
  r.set("n", 2);
  r.set("f", 1.5);
  r.set("b", true);
  r.set("tags", ["a", "b"]);
  const created = r.expand ? true : false;
  e.json(200, {
    collName: c.name,
    collType: c.type,
    collTable: c.tableName(),
    fields: c.fields.length,
    isNew: r.isNew(),
    title: r.getString("title"),
    n: r.getInt("n"),
    f: r.getFloat("f"),
    b: r.getBool("b"),
    tags: r.getStringSlice("tags"),
    exported: r.publicExport(),
    json: r.toJSON(),
    expandable: created,
    rule: c.listRule
  });
});

routerAdd("GET", "/jsapi/collections", (e) => {
  const c = new Collection({
    type: "base",
    name: "jscreated",
    fields: [{name: "label", type: "text"}],
    listRule: "@request.auth.id != ''"
  });
  $app.save(c);
  const f = $app.findCollectionByNameOrId("jscreated");
  const r = new Record(f);
  r.set("label", "hello");
  $app.save(r);
  const found = $app.findRecordById("jscreated", r.id);
  e.json(200, {
    id: c.id,
    name: f.name,
    fields: f.fields.length,
    rule: f.listRule,
    label: found.getString("label")
  });
});

onRecordsListRequest((e) => {
  e.result.items = e.result.items.map((item) => {
    item.title = "hooked:" + item.title;
    return item;
  });
  e.result.totalItems = e.result.totalItems + 100;
  e.next();
});

onBackupCreate((e) => {
  e.name = "js_hook_backup.zip";
  e.next();
});

routerAdd("GET", "/jsapi/mw-order", (e) => {
  __trace.push("handler");
  e.json(200, {trace: __trace});
}, new Middleware((e) => { __trace.push("mw10"); e.next(); }, 10),
   new Middleware((e) => { __trace.push("mw-10"); e.next(); }, -10),
   new Middleware((e) => { __trace.push("mw0"); e.next(); }, 0));

routerUse(new Middleware((e) => {
  if (e.request.url.path === "/jsapi/mw-order") __trace.push("global-50");
  e.next();
}, -50));


let __errEvents = [];
onRecordAfterCreateError((e) => {
  __errEvents.push({
    name: e.error.name,
    msg: e.error.message,
    status: e.error.status || 0,
    title: e.record ? e.record.getString("title") : ""
  });
  e.next();
}, "posts");

routerAdd("GET", "/jsapi/extra", (e) => {
  const byEmail = $app.findAuthRecordByEmail("users", "user@example.com");
  const tok = e.request.header.get("X-Token");
  let byToken = null;
  try {
    const tr = $app.findAuthRecordByToken(tok, "auth");
    byToken = tr.id;
  } catch (err) {
    byToken = "err:" + err.message;
  }
  const settings = $app.settings();
  $app.logger().info("jsapi test log", "k", 1);
  const c = $app.findCollectionByNameOrId("posts");
  const nr = new Record(c);
  nr.set("title", "noval");
  nr.set("slug", "noval");
  $app.saveNoValidate(nr);
  const found = $app.findRecordById("posts", nr.id);
  $app.delete(found);
  let gone = false;
  try { $app.findRecordById("posts", nr.id); } catch (err) { gone = true; }
  const ids = $app.findRecordsByIds("posts", [nr.id]).length;
  e.json(200, {
    byEmail: byEmail.email(),
    byToken: byToken,
    appName: settings.meta.appName,
    isDev: $app.isDev(),
    dataDir: $app.dataDir(),
    gone: gone,
    ids: ids,
    errEvents: __errEvents
  });
});

routerAdd("GET", "/jsapi/stats", (e) => {
  e.json(200, {
    otherCalls: __otherCalls,
    modelEvents: __modelEvents,
    afterIds: __afterIds,
    trace: __trace
  });
});
"""

proc resetDir(dir: string) =
  removeDir(dir)
  createDir(dir / "hooks")
  createDir(dir / "data")
  writeFile(dir / "hooks" / "main.pb.js", HooksJs)

proc apiGet(app: App, url: string, headers: openArray[(string, string)] = []): Response =
  testRequest(app, "GET", url, "", headers)

proc apiPost(app: App, url, body: string,
             headers: openArray[(string, string)] = []): Response =
  var hs = @[("Content-Type", "application/json")]
  for h in headers: hs.add h
  testRequest(app, "POST", url, body, hs)

suite "jsvm API (B1)":
  test "hooks, $app, router, $apis and events end-to-end":
    const base = "tmp/test_jsvm_api/basic"
    resetDir(base)
    let app = newApp(AppConfig(dataDir: base / "data"))
    registerJsvm(app, JsvmConfig(hooksDir: base / "hooks",
                                 timeoutMs: 2000, memoryLimitMb: 64))
    app.bootstrap()

    # collections used by the tests
    var posts = newCollection(CollectionTypeBase, "posts")
    posts.fields.add TextField(name: "title", required: true)
    posts.fields.add TextField(name: "slug")
    posts.fields.add TextField(name: "extra")
    posts.fields.add NumberField(name: "n")
    posts.fields.add NumberField(name: "f")
    posts.fields.add BoolField(name: "b")
    posts.fields.add SelectField(name: "tags", values: @["a", "b"], maxSelect: 2)
    posts.listRule = some("")
    posts.viewRule = some("")
    posts.createRule = some("")
    posts.updateRule = some("")
    posts.deleteRule = some("")
    app.saveCollection(posts)

    let users = findCollection(app, "users")

    registerApiRoutes(app)

    # 1. onRecordCreate modifies a field and the saved record has it
    var rec = newRecord(posts)
    rec.set("title", newJString("first"))
    rec.set("slug", newJString("first"))
    saveRecord(app, rec)
    let loaded = findRecordById(app, "posts", rec.id)
    check loaded.getString("extra") == "from-hook:first"

    # tag filter: the "other" hook must not run for posts
    var otherRec = newRecord(posts)
    otherRec.set("title", newJString("second"))
    otherRec.set("slug", newJString("second"))
    saveRecord(app, otherRec)

    # 3. onModelCreate fires and onRecordAfterCreateSuccess sees the id
    let statsRes = apiGet(app, "/jsapi/stats")
    check statsRes.status == 200
    var stats = parseJson(statsRes.body)
    check stats["otherCalls"].getInt() == 0
    check stats["modelEvents"].len >= 2
    check stats["modelEvents"][0].getStr().startsWith("posts:")
    check stats["afterIds"].len >= 2
    check stats["afterIds"][0].getStr() == loaded.id

    # 2. onRecordCreate throwing BadRequestError -> API 400 with PB JSON
    let rejectRes = apiPost(app, "/api/collections/posts/records",
                            """{"title":"reject","slug":"reject"}""")
    check rejectRes.status == 400
    let rejectJson = parseJson(rejectRes.body)
    check rejectJson["status"].getInt() == 400
    check rejectJson["message"].getStr() == "Rejected title."
    check rejectJson["data"]["title"]["code"].getStr() == "validation_invalid_value"
    check rejectJson["data"]["title"]["message"].getStr() == "Invalid value."

    # plain JS error from a hook -> API's generic create error
    let boomRes = apiPost(app, "/api/collections/posts/records",
                          """{"title":"boom","slug":"boom"}""")
    check boomRes.status == 400
    check parseJson(boomRes.body)["message"].getStr() == "Failed to create record."

    # create record with slug containing SQL injection text (literal)
    let evilRes = apiPost(app, "/api/collections/posts/records",
                          """{"title":"evil","slug":"it's OR 1=1 --"}""")
    check evilRes.status == 200
    let evilJson = parseJson(evilRes.body)
    check evilJson["extra"].getStr() == "from-hook:evil"

    # 5. routerAdd with requireAuth (401 guest, 200 user) + path params
    let authGuest = apiGet(app, "/jsapi/auth")
    check authGuest.status == 401
    check parseJson(authGuest.body)["message"].getStr() ==
      "The request requires valid record authorization token."

    var user = newRecord(users)
    user.set("email", newJString("user@example.com"))
    user.setPassword("1234567890")
    saveRecord(app, user)
    let token = newAuthToken(app, user)
    let authUser = apiGet(app, "/jsapi/auth", [("Authorization", "Bearer " & token)])
    check authUser.status == 200
    let authJson = parseJson(authUser.body)
    check authJson["userId"].getStr() == user.id
    check authJson["email"].getStr() == "user@example.com"

    let extraRes = apiGet(app, "/jsapi/extra", [("X-Token", token)])
    check extraRes.status == 200
    let ex = parseJson(extraRes.body)
    check ex["byEmail"].getStr() == "user@example.com"
    check ex["byToken"].getStr() == user.id
    check ex["appName"].kind == JString
    check ex["isDev"].getBool() == false
    check ex["dataDir"].getStr() == base / "data"
    check ex["gone"].getBool() == true
    check ex["ids"].getInt() == 0
    check ex["errEvents"].len >= 2
    check ex["errEvents"][0]["name"].getStr() == "ApiError"
    check ex["errEvents"][0]["msg"].getStr() == "Rejected title."
    check ex["errEvents"][0]["status"].getInt() == 400
    check ex["errEvents"][0]["title"].getStr() == "reject"
    check ex["errEvents"][1]["msg"].getStr() == "hook boom"

    let itemsRes = apiGet(app, "/jsapi/items/abc-123", [("X-Test", "hello")])
    check itemsRes.status == 200
    let itemsJson = parseJson(itemsRes.body)
    check itemsJson["id"].getStr() == "abc-123"
    check itemsJson["method"].getStr() == "GET"
    check itemsJson["header"].getStr() == "hello"
    check itemsJson["urlPath"].getStr() == "/jsapi/items/abc-123"
    check itemsJson["pathString"].getStr() == "/jsapi/items/abc-123"

    # 6. $app.findRecordsByFilter with params; injection attempt is literal
    let searchRes = apiGet(app, "/jsapi/search")
    check searchRes.status == 200
    let searchJson = parseJson(searchRes.body)
    check searchJson["rows"].getInt() == 1
    check searchJson["literal"].getInt() == 0
    check searchJson["first"].getStr() == loaded.id
    check searchJson["byData"].getStr() == loaded.id
    check searchJson["count"].getInt() == 3
    check searchJson["missingError"]["name"].getStr() == "GoError"
    check searchJson["missingError"]["message"].getStr() == "sql: no rows in result set"
    check searchJson["missingError"]["isError"].getBool() == true
    let search2 = apiGet(app, "/jsapi/search-test")
    check parseJson(search2.body)["n"].getInt() == 0

    # uncaught missing lookup in a route maps to a PB 404
    let missingRes = apiGet(app, "/jsapi/missing-in-route")
    check missingRes.status == 404
    check missingRes.body ==
      """{"data":{},"message":"The requested resource wasn't found.","status":404}"""

    # 7. $app.save of a new Record from JS + e.requestInfo().body
    let createRes = apiPost(app, "/jsapi/records",
      """{"title":"from-js","slug":"from-js"}""")
    check createRes.status == 200
    let createJson = parseJson(createRes.body)
    check createJson["title"].getStr() == "from-js"
    check createJson["slug"].getStr() == "from-js"
    check createJson["extra"].getStr() == "from-hook:from-js"
    check createJson["sourceBodyTitle"].getStr() == "from-js"
    let jsRecId = createJson["id"].getStr()
    check findRecordById(app, "posts", jsRecId).getString("extra") == "from-hook:from-js"

    # 8. e.requestInfo().body + e.bindBody
    let reqInfoRes = apiPost(app, "/jsapi/reqinfo?x=1",
      """{"title":"body-title","count":2}""")
    check reqInfoRes.status == 200
    let riJson = parseJson(reqInfoRes.body)
    check riJson["body"]["title"].getStr() == "body-title"
    check riJson["body"]["count"].getInt() == 2
    check riJson["bound"]["title"].getStr() == "body-title"
    check riJson["method"].getStr() == "POST"
    check riJson["context"].getStr() == "default"
    check riJson["superuser"].getBool() == false
    check riJson["isTLS"].getBool() == false
    check riJson["auth"].kind == JNull

    # 9. onRecordsListRequest altering e.result
    let listRes = apiGet(app, "/api/collections/posts/records?perPage=50&sort=slug")
    check listRes.status == 200
    let listJson = parseJson(listRes.body)
    check listJson["totalItems"].getInt() == 4 + 100
    var sawHooked = false
    for item in listJson["items"]:
      if item["title"].getStr() == "hooked:first": sawHooked = true
    check sawHooked

    # 10. middleware ordering with priority (global -50, route -10, 0, 10)
    let mwRes = apiGet(app, "/jsapi/mw-order")
    check mwRes.status == 200
    let trace = parseJson(mwRes.body)["trace"]
    check trace.len == 5
    check trace[0].getStr() == "global-50"
    check trace[1].getStr() == "mw-10"
    check trace[2].getStr() == "mw0"
    check trace[3].getStr() == "mw10"
    check trace[4].getStr() == "handler"

    # 11. Collection wrapper + new Collection/JSON save/find
    let collRes = apiGet(app, "/jsapi/collections")
    check collRes.status == 200
    let collJson = parseJson(collRes.body)
    check collJson["name"].getStr() == "jscreated"
    check collJson["rule"].getStr() == "@request.auth.id != ''"
    check collJson["label"].getStr() == "hello"
    check not findCollection(app, "jscreated").isNil

    # Record/Collection wrapper API surface
    let typesRes = apiGet(app, "/jsapi/types")
    check typesRes.status == 200
    let tj = parseJson(typesRes.body)
    check tj["collName"].getStr() == "posts"
    check tj["collType"].getStr() == "base"
    check tj["collTable"].getStr() == "posts"
    check tj["isNew"].getBool() == true
    check tj["title"].getStr() == "typed"
    check tj["n"].getInt() == 2
    check tj["f"].getFloat() == 1.5
    check tj["b"].getBool() == true
    check tj["tags"] == parseJson("""["a","b"]""")
    check tj["exported"]["title"].getStr() == "typed"
    check tj["json"]["title"].getStr() == "typed"
    check tj["rule"].kind == JString

    # 12. onBackupCreate rename
    coreApp.createBackup(app, "")
    check fileExists(base / "data" / "backups" / "js_hook_backup.zip")

    app.terminate()

    # 13. routerAdd route plain JS error -> 400 generic and stack logged
    const base2 = "tmp/test_jsvm_api/plainerr"
    resetDir(base2)
    writeFile(base2 / "hooks" / "main.pb.js", """
routerAdd("GET", "/boom", (e) => { throw new Error("route boom"); });
routerAdd("GET", "/apierr", (e) => { throw new BadRequestError("bad input"); });
""")
    let app2 = newApp(AppConfig(dataDir: base2 / "data"))
    registerJsvm(app2, JsvmConfig(hooksDir: base2 / "hooks",
                                  timeoutMs: 2000, memoryLimitMb: 32))
    app2.bootstrap()
    let boom2 = apiGet(app2, "/boom")
    check boom2.status == 400
    check boom2.body ==
      """{"data":{},"message":"Something went wrong while processing your request.","status":400}"""
    let apiErr2 = apiGet(app2, "/apierr")
    check apiErr2.status == 400
    check parseJson(apiErr2.body)["message"].getStr() == "Bad input."
    var loggedStack = false
    for entry in app2.pendingLogs:
      if entry.message.contains("JS route handler error") and
         entry.data.kind == JObject and entry.data.hasKey("stack") and
         entry.data["stack"].getStr().contains("main.pb.js"):
        loggedStack = true
    check loggedStack
    app2.terminate()

  test "e.request.url.query() behaves like Go url.Values":
    const base3 = "tmp/test_jsvm_api/query"
    resetDir(base3)
    writeFile(base3 / "hooks" / "main.pb.js", """
routerAdd("GET", "/q", (e) => {
  const q = e.request.url.query();
  return e.json(200, { a: q.get("a"), missing: q.get("zzz"), all: q.getAll("a"),
                       space: q.get("s"), has: q.has("a"), hasNot: q.has("zzz") });
});
""")
    let app3 = newApp(AppConfig(dataDir: base3 / "data"))
    registerJsvm(app3, JsvmConfig(hooksDir: base3 / "hooks",
                                  timeoutMs: 2000, memoryLimitMb: 32))
    app3.bootstrap()
    let r = apiGet(app3, "/q?a=1&a=2&s=x+y%21")
    check r.status == 200
    check parseJson(r.body) == %*{"a": "1", "missing": "", "all": ["1", "2"],
                                  "space": "x y!", "has": true, "hasNot": false}
    app3.terminate()
