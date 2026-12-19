## jsvm phase D: generated types.d.ts content, writer and TypeScript check.

import std/[unittest, os, osproc, strutils]
import coronet/jsvm/typesdts
import coronet/jsvm/hooks_binds

const TscPath = "/home/naman/Coding/Set1/coronet-js-sdk/node_modules/.bin/tsc"

const SampleHooksTs = """/// <reference path="types.d.ts" />

const hooksDir: string = __hooks;
const rawConfig = { name: "posts" };

routerUse(new Middleware((e) => {
  if (e.request.url.path === "/ordered") {
    console.log("global", e.request.header.get("X-Test"));
  }
  e.next();
}, -50, "global-mw"));

routerAdd("GET", "/hello/{id}", (e) => {
  const id: string = e.request.pathValue("id");
  const info = e.requestInfo();
  const query = e.request.url.query();
  const auth = e.auth;
  if (auth !== null) {
    console.log(auth.email(), auth.tableName(), auth.getString("name"));
  }
  e.bindBody(rawConfig);
  const coll = $app.findCollectionByNameOrId("posts");
  const rec = new Record(coll);
  rec.set("title", "Hello " + id + " " + query.get("q"));
  rec.set("count", 2);
  rec.set("published", true);
  rec.load({ title: rec.getString("title") });
  const title: string = rec.getString("title");
  const n: number = rec.getInt("count");
  const f: number = rec.getFloat("count");
  const b: boolean = rec.getBool("published");
  const tags: string[] = rec.getStringSlice("tags");
  const created: string = rec.getDateTime("created");
  const orig = rec.original();
  if (orig !== null) console.log(orig.id);
  rec.setEmail("a@example.com");
  const email: string = rec.email();
  rec.setVerified(true);
  if (!rec.verified()) console.log("unexpected");
  rec.setPassword("12345678");
  const valid: boolean = rec.validatePassword("12345678");
  rec.setEmailVisibility(true);
  if (!rec.emailVisibility()) console.log("unexpected");
  const key = rec.tokenKey();
  rec.refreshTokenKey();
  rec.setTokenKey(key);
  if (!rec.isNew() && !rec.isSuperuser()) console.log(rec.expand());
  rec.setExpand({ author: { id: "1" } });
  const one = rec.expandedOne("author");
  if (one !== null) console.log(one.id);
  const all = rec.expandedAll("authors");
  console.log(all.length, rec.publicExport(), rec.toJSON(), rec.get("title"));
  $app.save(rec);
  $app.saveNoValidate(rec);
  const found = $app.findRecordById("posts", rec.id);
  const foundByIds = $app.findRecordsByIds(coll, [rec.id]);
  const firstByData = $app.findFirstRecordByData("posts", "title", title);
  const first = $app.findFirstRecordByFilter(coll, "title = {:title}", { title: title });
  const rows = $app.findRecordsByFilter("posts", "title != ''", "-created", 10, 0, { title: title });
  const count = $app.countRecords("posts", "id != ''");
  const countAll = $app.countRecords("posts");
  const byEmail = $app.findAuthRecordByEmail("users", "a@example.com");
  const byToken = $app.findAuthRecordByToken("token", "auth");
  const settings = $app.settings();
  $app.logger().info("created", "id", found.id);
  $app.logger().debug("debug");
  $app.logger().warn("warn");
  $app.logger().error("error");
  if ($app.isDev() && !$app.isBootstrapped()) console.log($app.dataDir(), settings);
  $app.delete(found);
  const c2 = new Collection({ name: "notes", type: "base", fields: [{ name: "text", type: "text" }] });
  c2.name = "notes2";
  c2.listRule = "";
  c2.viewRule = null;
  c2.fields = [{ name: "text", type: "text" }];
  c2.indexes = ["CREATE INDEX idx ON notes2 (text)"];
  if (c2.isBase() && !c2.isAuth() && !c2.isView()) console.log(c2.tableName(), c2.string(), c2.toJSON());
  const copy = new Collection(c2);
  $app.save(copy);

  const jwt = $security.createJWT({ sub: found.id }, "secret", 3600);
  const claims = $security.parseJWT(jwt, "secret");
  const unverified = $security.parseUnverifiedJWT(jwt);
  const hashes = [
    $security.md5("x"), $security.sha256("x"), $security.sha512("x"),
    $security.hs256("x", "key"), $security.hs512("x", "key"),
  ];
  if ($security.equal(hashes[0], $security.md5("x"))) console.log(hashes.length);
  console.log($security.randomString(8), $security.randomStringWithAlphabet(8, "abc"));
  console.log($security.randomStringByRegex("abc"), $security.pseudorandomString(8));
  console.log($security.pseudorandomStringWithAlphabet(8, "ab"));
  console.log($security.encrypt("data", "abcdabcdabcdabcdabcdabcdabcdabcd"));
  console.log($security.decrypt("data", "abcdabcdabcdabcdabcdabcdabcdabcd"));
  console.log($security.parseJWT(jwt, "secret").sub, unverified.sub, claims.sub);

  const env = $os.getenv("HOME");
  const pending = $http.send({ url: "http://127.0.0.1:1", method: "GET", timeout: 5 });
  pending.then((res) => {
    console.log(res.statusCode, res.headers["Content-Type"][0], res.cookies["sid"].value);
    console.log(res.raw, toString(res.body), res.json);
  });
  const syncRes = $http.sendSync({
    url: "http://127.0.0.1:1",
    method: "POST",
    body: "x",
    data: { a: 1 },
    headers: { "Content-Type": "application/json", "X-Multi": ["a", "b"] },
    timeout: 1,
  });
  console.log(syncRes.statusCode, syncRes.headers, syncRes.cookies, syncRes.raw,
              syncRes.body, syncRes.json, env);
  console.log(toString(syncRes.body), toBytes("hi"), syncRes.json);
  sleep(1);

  const lib = require("./lib.js");
  console.log(lib.name, lib.dir, module.exports, exports);

  cronAdd("job1", "*/5 * * * *", () => {
    console.log("tick");
  });
  cronRemove("job1");

  const enriched = $apis.enrichRecord(e, rec, "author");
  console.log(enriched);
  e.json(200, {
    id, info, title, n, f, b, tags, created, email, valid, foundByIds, firstByData,
    first, rows, count, countAll, byEmail, byToken, settings, c2, jwt, claims, syncRes,
  });
  e.next();
}, $apis.requireAuth("users"), new Middleware((e) => e.next()));

routerAdd("GET", "/guest", (e) => {
  e.string(200, "ok");
}, $apis.requireGuestOnly(), $apis.requireSuperuserAuth(),
   new Middleware((e) => e.next(), 10));

routerAdd("GET", "/redirect", (e) => {
  e.redirect(302, "/");
});
routerAdd("GET", "/html", (e) => { e.html(200, "<p>hi</p>"); });
routerAdd("GET", "/empty", (e) => { e.noContent(); });
routerAdd("GET", "/owner/{id}", (e) => {
  const info = e.requestInfo();
  console.log(info.clone().method, info.hasSuperuserAuth(), info.context);
  e.json(200, { realIP: e.realIP(), remoteIP: e.remoteIP(), tls: e.isTLS() });
}, $apis.requireSuperuserOrOwnerAuth("id"), $apis.requireSameCollectionContextAuth("collection"),
   $apis.bodyLimit(1024), $apis.skipSuccessActivityLog());

routerAdd("GET", "/async", async (e) => {
  const res = await $http.send({ url: "http://127.0.0.1:1", timeout: 30 });
  e.json(200, { status: res.statusCode });
});

onBootstrap((e) => {
  const app: App = e.app;
  console.log(app.dataDir());
  e.next();
});
onServe((e) => { console.log(e.address); e.next(); });
onTerminate((e) => { console.log(e.isRestart); e.next(); });
onSettingsReload((e) => { e.next(); });
onBackupCreate((e) => { e.name = "backup.zip"; e.exclude.push("tmp"); e.next(); });
onBackupRestore((e) => { console.log(e.name, e.exclude); e.next(); });

onModelValidate((e) => { console.log(e.model, e.tags()); e.next(); });
onModelCreate((e) => { e.next(); });
onModelCreateExecute((e) => { e.next(); });
onModelAfterCreateSuccess((e) => { e.next(); });
onModelAfterCreateError((e) => { console.log(e.error.message); e.next(); });
onModelUpdate((e) => { e.next(); });
onModelUpdateExecute((e) => { e.next(); });
onModelAfterUpdateSuccess((e) => { e.next(); });
onModelAfterUpdateError((e) => { e.next(); });
onModelDelete((e) => { e.next(); });
onModelDeleteExecute((e) => { e.next(); });
onModelAfterDeleteSuccess((e) => { e.next(); });
onModelAfterDeleteError((e) => { e.next(); });

onRecordEnrich((e) => {
  if (e.record !== null) {
    e.record.set("enriched", true);
    console.log(e.record.expand(), e.requestInfo);
  }
  e.next();
});
onRecordValidate((e) => {
  if (e.record) e.record.set("title", e.record.getString("title").trim());
  e.next();
}, "posts");
onRecordCreate((e) => {
  if (!e.record) { e.next(); return; }
  e.record.set("slug", e.record.getString("title"));
  e.next();
}, "posts", "posts_id");
onRecordCreateExecute((e) => { e.next(); }, "posts");
onRecordAfterCreateSuccess((e) => { console.log(e.record?.id, e.tags()); e.next(); }, "posts");
onRecordAfterCreateError((e) => { console.log(e.error.message, e.record?.id); e.next(); }, "posts");
onRecordUpdate((e) => { e.next(); });
onRecordUpdateExecute((e) => { e.next(); });
onRecordAfterUpdateSuccess((e) => { e.next(); });
onRecordAfterUpdateError((e) => { e.next(); });
onRecordDelete((e) => { e.next(); });
onRecordDeleteExecute((e) => { e.next(); });
onRecordAfterDeleteSuccess((e) => { e.next(); });
onRecordAfterDeleteError((e) => { e.next(); });

onCollectionValidate((e) => { console.log(e.collection?.name, e.tags()); e.next(); });
onCollectionCreate((e) => { e.next(); });
onCollectionAfterCreateSuccess((e) => { e.next(); });
onCollectionUpdate((e) => { e.next(); });
onCollectionAfterUpdateSuccess((e) => { e.next(); });
onCollectionDelete((e) => { e.next(); });
onCollectionAfterDeleteSuccess((e) => { e.next(); });

onMailerSend((e) => {
  e.message.subject = "[App] " + e.message.subject;
  console.log(e.message.from.address, e.message.to, e.message.subject, e.message.headers);
  e.next();
});
onMailerRecordAuthAlertSend((e) => { console.log(e.record, e.meta); e.next(); });
onMailerRecordPasswordResetSend((e) => { e.next(); });
onMailerRecordVerificationSend((e) => { e.next(); });
onMailerRecordEmailChangeSend((e) => { e.next(); });
onMailerRecordOTPSend((e) => { e.next(); });

onRealtimeConnectRequest((e) => {
  e.idleTimeoutMs = 60000;
  e.idleTimeout = 60000;
  console.log(e.client?.id, e.client?.auth, e.client?.closed);
  e.next();
});
onRealtimeSubscribeRequest((e) => { e.subscriptions.push("posts"); e.next(); });
onRealtimeMessageSend((e) => { console.log(e.name, e.data, e.client); e.next(); });

onRecordsListRequest((e) => {
  e.records = e.records.filter((r) => r.id !== "");
  e.result.totalItems = e.records.length;
  console.log(e.collection, e.tags());
  e.next();
});
onRecordViewRequest((e) => { console.log(e.record?.id, e.collection?.id); e.next(); });
onRecordCreateRequest((e) => { e.next(); });
onRecordUpdateRequest((e) => { e.next(); });
onRecordDeleteRequest((e) => { e.next(); });
onRecordAuthRequest((e) => {
  console.log(e.token, e.authMethod, e.meta, e.record, e.collection);
  e.next();
});
onRecordAuthWithPasswordRequest((e) => { console.log(e.data, e.record); e.next(); });
onRecordAuthWithOAuth2Request((e) => { e.next(); });
onRecordAuthWithOTPRequest((e) => { e.next(); });
onRecordAuthRefreshRequest((e) => { e.next(); });
onRecordRequestOTPRequest((e) => { e.next(); });
onRecordRequestPasswordResetRequest((e) => { e.next(); });
onRecordConfirmPasswordResetRequest((e) => { e.next(); });
onRecordRequestVerificationRequest((e) => { e.next(); });
onRecordConfirmVerificationRequest((e) => { e.next(); });
onRecordRequestEmailChangeRequest((e) => { e.next(); });
onRecordConfirmEmailChangeRequest((e) => { e.next(); });

onCollectionsListRequest((e) => {
  e.collections = e.collections.filter((c) => c.id !== "");
  e.result.totalItems = e.collections.length;
  e.next();
});
onCollectionViewRequest((e) => { console.log(e.collection?.name); e.next(); });
onCollectionCreateRequest((e) => { e.next(); });
onCollectionUpdateRequest((e) => { e.next(); });
onCollectionDeleteRequest((e) => { e.next(); });

onSettingsListRequest((e) => {
  e.oldSettings = e.newSettings;
  e.next();
});
onSettingsUpdateRequest((e) => { console.log(e.oldSettings, e.newSettings); e.next(); });

onFileDownloadRequest((e) => {
  e.servedPath = "new/path";
  e.servedName = "file.txt";
  console.log(e.fileField, e.collection?.id, e.record?.id);
  e.next();
});
onFileTokenRequest((e) => { e.token = "replacement"; console.log(e.record?.id); e.next(); });
onBatchRequest((e) => { console.log(e.batch, e.requestInfo()); e.next(); });

try {
  throw new BadRequestError("bad", { field: "invalid" });
} catch (err) {
  if (err instanceof ApiError) {
    console.log(err.status, err.message, err.data, err.name, err.stack);
  }
  if (err instanceof NotFoundError || err instanceof ForbiddenError ||
      err instanceof UnauthorizedError || err instanceof TooManyRequestsError ||
      err instanceof InternalServerError) {
    console.log(err.status);
  }
}

const recRef: core.Record = new Record("posts");
const collRef: Collection = new Collection();
void hooksDir;
void recRef;
void collRef;
"""

proc newTempDir(name: string): string =
  result = "tmp/test_jsvm_types/" & name
  removeDir(result)
  createDir("tmp/test_jsvm_types")
  createDir(result)

suite "jsvm types.d.ts":
  test "declarations cover the implemented globals and hook table":
    for name in ["__hooks", "routerAdd", "routerUse", "Middleware", "cronAdd",
                 "cronRemove", "require", "sleep", "toString", "toBytes",
                 "$app", "$apis", "$security", "$os", "$http", "sendSync",
                 "send(", "Record", "Collection", "ApiError",
                 "BadRequestError", "NotFoundError", "ForbiddenError",
                 "UnauthorizedError", "TooManyRequestsError",
                 "InternalServerError", "console"]:
      check CoronetTypesDts.contains(name)
    for ident in ["findRecordById", "findRecordsByIds",
                  "findFirstRecordByData", "findFirstRecordByFilter",
                  "findRecordsByFilter", "countRecords",
                  "findAuthRecordByEmail", "findAuthRecordByToken",
                  "findCollectionByNameOrId", "save", "saveNoValidate",
                  "delete", "settings", "logger", "isDev", "dataDir",
                  "isBootstrapped"]:
      check CoronetTypesDts.contains(ident)
    for ident in ["getString", "getInt", "getFloat", "getBool",
                  "getStringSlice", "getDateTime", "publicExport", "toJSON",
                  "expandedOne", "expandedAll", "original", "setPassword",
                  "validatePassword", "setEmail", "setVerified", "tokenKey",
                  "refreshTokenKey", "setTokenKey", "isNew", "isSuperuser"]:
      check CoronetTypesDts.contains(ident)
    for ident in ["requireGuestOnly", "requireSuperuserAuth", "requireAuth",
                  "requireSuperuserOrOwnerAuth",
                  "requireSameCollectionContextAuth", "bodyLimit",
                  "skipSuccessActivityLog", "enrichRecord"]:
      check CoronetTypesDts.contains(ident)
    for ident in ["md5", "sha256", "sha512", "hs256", "hs512", "equal",
                  "randomString", "randomStringWithAlphabet",
                  "randomStringByRegex", "pseudorandomString",
                  "pseudorandomStringWithAlphabet", "parseUnverifiedJWT",
                  "parseJWT", "createJWT", "encrypt", "decrypt"]:
      check CoronetTypesDts.contains(ident)
    # Every JS hook global from the runtime table has the right event type.
    for entry in HookTable:
      let expected = "declare function " & entry[0] &
                     "(handler: HookHandler<" & entry[2] & ">"
      check CoronetTypesDts.contains(expected)
    # Event fields/methods used by the runtime.
    for name in ["RequestEvent", "BootstrapEvent", "ServeEvent",
                 "TerminateEvent", "SettingsReloadEvent", "BackupEvent",
                 "ModelEvent", "ModelErrorEvent", "RecordEvent",
                 "RecordErrorEvent", "RecordEnrichEvent", "CollectionEvent",
                 "CollectionErrorEvent", "MailerEvent", "MailerRecordEvent",
                 "RecordRequestEvent", "RecordsListRequestEvent",
                 "RecordAuthRequestEvent", "RecordAuthFlowRequestEvent",
                 "CollectionRequestEvent", "CollectionsListRequestEvent",
                 "SettingsRequestEvent", "FileTokenRequestEvent",
                 "FileDownloadRequestEvent", "RealtimeConnectRequestEvent",
                 "RealtimeSubscribeRequestEvent", "RealtimeMessageEvent",
                 "BatchRequestEvent"]:
      check CoronetTypesDts.contains("interface " & name)

  test "writeTypesDts writes, skips unchanged and refreshes changed files":
    let dir = newTempDir("writer")
    defer: removeDir("tmp/test_jsvm_types")
    let path = dir / "types.d.ts"
    writeTypesDts(dir)
    check fileExists(path)
    check readFile(path) == CoronetTypesDts

    # Existing different content is replaced.
    writeFile(path, "// stale")
    writeTypesDts(dir)
    check readFile(path) == CoronetTypesDts

    # Empty dataDir is a no-op.
    writeTypesDts("")

  test "types.d.ts type-checks with tsc when available":
    if not fileExists(TscPath):
      echo "SKIP: tsc not found at ", TscPath
    else:
      let dir = newTempDir("tsc")
      try:
        writeFile(dir / "types.d.ts", CoronetTypesDts)
        writeFile(dir / "sample.ts", SampleHooksTs)
        let cmd = TscPath & " --noEmit --strict --target ES2020 --lib ES2020 " &
                  dir / "types.d.ts " & dir / "sample.ts"
        let (output, code) = execCmdEx(cmd)
        if code != 0:
          echo output
        check code == 0
      finally:
        removeDir("tmp/test_jsvm_types")
