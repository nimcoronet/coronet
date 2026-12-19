import std/[unittest, os, json, strutils, options, tables, times]
import coronet/core/[types, app, collections, collections_db, records,
                    request, tokens, fields, filesystem]
import coronet/apis/[server, middlewares, records_crud, batch]

proc newTestApp(): App =
  let dir = "tmp/test_api_batch"
  removeDir(dir)
  result = newApp(AppConfig(dataDir: dir))
  result.bootstrap()
  result.router.bindMw(loadAuthToken())
  let api = result.router.group("/api")
  result.bindRecordsApi(api)
  result.bindBatchApi(api)
  result.settings["batch"] = %*{"enabled": true, "maxRequests": 50,
                               "timeout": 30, "maxBodySize": 0}

proc makeSuperuser(app: App, email = "admin@example.com"): Record =
  let c = app.findCollection(CollectionNameSuperusers)
  result = newRecord(c)
  result.set(FieldNameEmail, newJString(email))
  result.setPassword("1234567890")
  saveRecord(app, result)

proc makeMember(app: App, email, password: string): Record =
  let c = app.findCollection("users")
  result = newRecord(c)
  result.set(FieldNameEmail, newJString(email))
  result.setPassword(password)
  saveRecord(app, result)

proc request(app: App, httpMethod: string, url: string, token = "", body = "",
             headers: seq[(string, string)] = @[]): Response =
  var hs = headers
  if token.len > 0:
    hs.add(("Authorization", "Bearer " & token))
  testRequest(app, httpMethod, url, body, hs)

proc bodyJson(res: Response): JsonNode =
  if res.body.len == 0: return newJNull()
  parseJson(res.body)

# Public base collection with a required title and a multi-file field.
proc newPostsCollection(): Collection =
  result = newCollection(CollectionTypeBase, "posts")
  result.fields.add TextField(id: "text_title", name: "title", required: true)
  result.fields.add FileField(id: "file_files", name: "files", maxSelect: 5)
  result.listRule = some("")
  result.viewRule = some("")
  result.createRule = some("")
  result.updateRule = some("")
  result.deleteRule = some("")

# Locked collection (nil rules -> superuser only).
proc newLockedCollection(): Collection =
  result = newCollection(CollectionTypeBase, "locked")
  result.fields.add TextField(id: "text_title", name: "title", required: true)

proc multipartBody(boundary: string,
                   fields: seq[(string, string)],
                   files: seq[tuple[name, filename, contentType, content: string]]): string =
  result = ""
  for (k, v) in fields:
    result.add "--" & boundary & "\r\n"
    result.add "Content-Disposition: form-data; name=\"" & k & "\"\r\n\r\n"
    result.add v
    result.add "\r\n"
  for f in files:
    result.add "--" & boundary & "\r\n"
    result.add "Content-Disposition: form-data; name=\"" & f.name &
      "\"; filename=\"" & f.filename & "\"\r\n"
    result.add "Content-Type: " & f.contentType & "\r\n\r\n"
    result.add f.content
    result.add "\r\n"
  result.add "--" & boundary & "--\r\n"

const MpHeader = "multipart/form-data; boundary=coronetboundary"

proc countPosts(app: App): int =
  int(app.db.scalar("SELECT COUNT(*) FROM \"posts\"").getInt)

proc findPostByTitle(app: App, title: string): Record =
  findFirstRecordByData(app, "posts", "title", %title)

suite "batch API":
  var app: App
  var su: Record
  var suToken: string
  var user: Record
  var userToken: string
  var batchHookCalls: int

  setup:
    batchHookCalls = 0
    app = newTestApp()
    su = makeSuperuser(app)
    suToken = newAuthToken(app, su)
    user = makeMember(app, "user@example.com", "1234567890")
    userToken = newAuthToken(app, user)
    saveCollection(app, newPostsCollection())
    saveCollection(app, newLockedCollection())
    discard app.onBatchRequest.bindFn(proc (e: BatchRequestEvent) =
      inc batchHookCalls
      e.next())

  teardown:
    app.close()
    removeDir("tmp/test_api_batch")

  test "disabled batch requests are forbidden":
    app.settings["batch"]["enabled"] = %false
    let res = request(app, "POST", "/api/batch", suToken,
      """{"requests":[{"method":"POST","url":"/api/collections/posts/records","body":{"title":"x"}}]}""")
    check res.status == 403
    let b = bodyJson(res)
    check b["message"].str == "Batch requests are not allowed."
    check b["data"].len == 0
    check b["status"].getInt == 403
    check batchHookCalls == 0

  test "max request limit reached":
    app.settings["batch"]["maxRequests"] = %2
    let res = request(app, "POST", "/api/batch", suToken,
      """{"requests":[
        {"method":"GET","url":"/t1"},
        {"method":"GET","url":"/t2"},
        {"method":"GET","url":"/t3"}]}""")
    check res.status == 400
    let b = bodyJson(res)
    check b["message"].str == "Invalid batch request data."
    let rq = b["data"]["requests"]
    check rq["code"].str == "validation_length_too_long"
    check rq["message"].str == "The length must be no more than 2."
    check rq["params"]["max"].getInt == 2
    check rq["params"]["min"].getInt == 0
    check batchHookCalls == 0

  test "empty requests array is required":
    let res = request(app, "POST", "/api/batch", suToken,
      """{"requests":[]}""")
    check res.status == 400
    let b = bodyJson(res)
    check b["message"].str == "Invalid batch request data."
    check b["data"]["requests"]["code"].str == "validation_required"
    check b["data"]["requests"]["message"].str == "Cannot be blank."

    let res2 = request(app, "POST", "/api/batch", suToken, "{}")
    check res2.status == 400
    check bodyJson(res2)["data"]["requests"]["code"].str == "validation_required"

  test "malformed submitted data":
    for raw in ["not json", """{"requests":"nope"}""", """{"requests":[[]]}""",
                """{"requests":[{"method":123,"url":"/x"}]}""",
                """{"requests":[{"method":"GET","url":"/x","headers":{"x":5}}]}""",
                """{"requests":[{"method":"GET","url":"/x","body":"str"}]}"""]:
      let res = request(app, "POST", "/api/batch", suToken, raw)
      check res.status == 400
      let b = bodyJson(res)
      check b["message"].str == "Failed to read the submitted batch data."
      check b["data"].len == 0

  test "per-request validations":
    let longUrl = "/x" & repeat("a", 2000)
    let raw = """{"requests":[{}, """ &
      """{"method":"GET","url":"/valid"}, """ &
      """{"method":"invalid","url":"/valid"}, """ &
      """{"method":"GET","url":"LONGURL_PLACEHOLDER"}]}""".replace(
        "LONGURL_PLACEHOLDER", longUrl)
    let res = request(app, "POST", "/api/batch", suToken, raw)
    check res.status == 400
    let b = bodyJson(res)
    check b["message"].str == "Invalid batch request data."
    let rq = b["data"]["requests"]
    check rq.len == 3
    # item 0: both method and url are required (alphabetical key order)
    check rq["0"]["method"]["code"].str == "validation_required"
    check rq["0"]["method"]["message"].str == "Cannot be blank."
    check rq["0"]["url"]["code"].str == "validation_required"
    # valid item 1 is not present
    check not rq.hasKey("1")
    check rq["2"]["method"]["code"].str == "validation_in_invalid"
    check rq["2"]["method"]["message"].str == "Must be a valid value."
    check rq["3"]["url"]["code"].str == "validation_length_too_long"
    check rq["3"]["url"]["message"].str == "The length must be no more than 2000."
    check rq["3"]["url"]["params"]["max"].getInt == 2000
    check batchHookCalls == 0
    # lowercase method is not allowed (case sensitive like PocketBase)
    let res2 = request(app, "POST", "/api/batch", suToken,
      """{"requests":[{"method":"post","url":"/api/collections/posts/records"}]}""")
    check res2.status == 400
    check bodyJson(res2)["data"]["requests"]["0"]["method"]["code"].str ==
      "validation_in_invalid"

  test "unknown batch request action":
    let res = request(app, "POST", "/api/batch", suToken,
      """{"requests":[{"method":"GET","url":"/api/health"}]}""")
    check res.status == 400
    let b = bodyJson(res)
    check b["message"].str == "Batch transaction failed."
    check b["status"].getInt == 400
    let item = b["data"]["requests"]["0"]
    check item["code"].str == "batch_request_failed"
    check item["message"].str == "Batch request failed."
    check item["response"]["status"].getInt == 400
    check item["response"]["message"].str ==
      "Something went wrong while processing your request."
    check item["response"]["data"].len == 0
    check batchHookCalls == 1

  test "two successful and one failed request rolls back everything":
    var createErrHooks = 0
    discard app.onRecordAfterCreateError.bindFn(proc (e: RecordErrorEvent) =
      inc createErrHooks
      e.next())
    var createHooks = 0
    discard app.onRecordCreate.bindFn(proc (e: RecordEvent) =
      inc createHooks
      e.next())

    let res = request(app, "POST", "/api/batch", "",
      """{"requests":[
        {"method":"POST","url":"/api/collections/posts/records","body":{"title":"batch1"}},
        {"method":"POST","url":"/api/collections/posts/records","body":{"title":"batch2"}},
        {"method":"POST","url":"/api/collections/posts/records","body":{"title":""}}]}""")
    check res.status == 400
    let b = bodyJson(res)
    check b["message"].str == "Batch transaction failed."
    let rq = b["data"]["requests"]
    check rq.len == 1
    check rq.hasKey("2")
    let item = rq["2"]
    check item["code"].str == "batch_request_failed"
    check item["response"]["data"]["title"]["code"].str == "validation_required"
    check item["response"]["message"].str == "Failed to create record."
    check item["response"]["status"].getInt == 400
    # nothing persisted
    check countPosts(app) == 0
    check findPostByTitle(app, "batch1").isNil
    # 3 creates attempted; the third failed immediately, the first two were
    # rolled back -> all three fired after-create-error
    check createHooks == 3
    check createErrHooks == 3
    check batchHookCalls == 1

  test "four successful requests incl. PUT upsert":
    let target = newRecord(app.findCollection("posts"))
    target.set("title", %"preexisting")
    saveRecord(app, target)
    let targetId = target.id

    let batchBody = $ %*{"requests": [
      {"method": "POST", "url": "/api/collections/posts/records",
       "body": {"title": "batch1"}},
      {"method": "POST", "url": "/api/collections/posts/records",
       "body": {"title": "batch2"}},
      {"method": "PUT", "url": "/api/collections/posts/records",
       "body": {"title": "batch3"}},
      {"method": "PUT", "url": "/api/collections/posts/records?fields=id,title",
       "body": {"id": targetId, "title": "batch4"}},
    ]}
    let res = request(app, "POST", "/api/batch", suToken, batchBody)
    check res.status == 200
    let arr = bodyJson(res)
    check arr.kind == JArray
    check arr.elems.len == 4
    for item in arr.elems:
      check item["status"].getInt == 200
      check item["body"].kind == JObject
    check arr[0]["body"]["title"].str == "batch1"
    check arr[3]["body"]["title"].str == "batch4"
    check arr[3]["body"].hasKey("id")
    check not arr[3]["body"].hasKey("files")
    # upsert with unknown id created a new record; upsert with existing id
    # updated it in place
    check countPosts(app) == 4
    check findPostByTitle(app, "batch4").id == targetId
    check findPostByTitle(app, "batch3") != nil
    check batchHookCalls == 1

  test "mixed create/delete/update with rule failure rolls back all":
    let victim = newRecord(app.findCollection("posts"))
    victim.set("title", %"victim")
    saveRecord(app, victim)
    let victimId = victim.id
    let lockedRec = newRecord(app.findCollection("locked"))
    lockedRec.set("title", %"locked")
    saveRecord(app, lockedRec)
    let lockedId = lockedRec.id

    # as a regular user: the locked collection update must fail with 403
    let mixedBody = $ %*{"requests": [
      {"method": "POST", "url": "/api/collections/posts/records",
       "body": {"title": "batch_create"}},
      {"method": "DELETE",
       "url": "/api/collections/posts/records/" & victimId},
      {"method": "PATCH", "url": "/api/collections/locked/records/" & lockedId,
       "body": {"title": "batch_update"},
       "headers": {"Authorization": "ignored"}},
    ]}
    let res = request(app, "POST", "/api/batch", userToken, mixedBody)
    check res.status == 400
    let b = bodyJson(res)
    let rq = b["data"]["requests"]
    check rq.len == 1
    check rq.hasKey("2")
    check rq["2"]["code"].str == "batch_request_failed"
    check rq["2"]["response"]["status"].getInt == 403
    # everything rolled back
    check findPostByTitle(app, "batch_create").isNil
    check findRecordById(app, "posts", victimId) != nil
    check findRecordById(app, "locked", lockedId).getString("title") == "locked"

    # the same batch as a superuser succeeds
    let mixedBody2 = $ %*{"requests": [
      {"method": "POST", "url": "/api/collections/posts/records",
       "body": {"title": "batch_create"}},
      {"method": "DELETE",
       "url": "/api/collections/posts/records/" & victimId},
      {"method": "PATCH", "url": "/api/collections/locked/records/" & lockedId,
       "body": {"title": "batch_update"}},
    ]}
    let res2 = request(app, "POST", "/api/batch", suToken, mixedBody2)
    check res2.status == 200
    let arr2 = bodyJson(res2)
    check arr2.elems.len == 3
    check arr2[0]["status"].getInt == 200
    check arr2[1]["status"].getInt == 204
    check arr2[1]["body"].kind == JNull
    check arr2[2]["status"].getInt == 200
    check findPostByTitle(app, "batch_create") != nil
    check findRecordById(app, "posts", victimId).isNil
    check findRecordById(app, "locked", lockedId).getString("title") == "batch_update"

  test "multipart/form-data with @jsonPayload and requests.N.field file keys":
    # a record with one already uploaded file, removed via the batch PATCH
    let withFile = newRecord(app.findCollection("posts"))
    withFile.set("title", %"withfile")
    withFile.addNewFiles("files", @[UploadedFile(fieldName: "files",
      filename: "old.txt", content: "OLD")])
    saveRecord(app, withFile)
    let oldStored = withFile.getStrings("files")[0]
    let withFileId = withFile.id
    check app.filesystem.exists(app.findCollection("posts").id & "/" & withFileId & "/" & oldStored)

    let payload = $ %*{"requests": [
      {"method": "POST", "url": "/api/collections/posts/records",
       "body": {"title": "batch1"}},
      {"method": "POST", "url": "/api/collections/posts/records",
       "body": {"title": "batch2"}},
      {"method": "POST", "url": "/api/collections/posts/records",
       "body": {"title": "batch3"}},
      {"method": "PATCH", "url": "/api/collections/posts/records/" & withFileId,
       "body": {"files-": oldStored}},
    ]}
    let mp = multipartBody("coronetboundary",
      @[("@jsonPayload", payload)],
      @[
        ("requests.0.files", "one.png", "image/png", "FILE1"),
        ("requests.0.files", "two.png", "image/png", "FILE2"),
        ("requests.0.files", "three.png", "image/png", "FILE3"),
        ("requests[2].files", "four.txt", "text/plain", "FILE4"),
      ])

    let res = request(app, "POST", "/api/batch", suToken, mp,
      @[("Content-Type", MpHeader)])
    check res.status == 200
    let arr = bodyJson(res)
    check arr.elems.len == 4
    for item in arr.elems:
      check item["status"].getInt == 200

    # request 0 got all 3 files, request 1 none, request 2 one,
    # request 3 removed the old file
    let b1 = findPostByTitle(app, "batch1")
    check b1.getStrings("files").len == 3
    let b2 = findPostByTitle(app, "batch2")
    check b2.getStrings("files").len == 0
    let b3 = findPostByTitle(app, "batch3")
    check b3.getStrings("files").len == 1
    let updated = findRecordById(app, "posts", withFileId)
    check updated.getStrings("files").len == 0
    check not app.filesystem.exists(app.findCollection("posts").id & "/" & withFileId & "/" & oldStored)

  test "batch transaction timeout rolls back":
    app.settings["batch"]["timeout"] = %1
    discard app.onRecordCreateRequest.bindFn(proc (e: RecordRequestEvent) =
      sleep(600)
      e.next())
    let res = request(app, "POST", "/api/batch", suToken,
      """{"requests":[
        {"method":"POST","url":"/api/collections/posts/records","body":{"title":"batch1"}},
        {"method":"POST","url":"/api/collections/posts/records","body":{"title":"batch2"}}]}""")
    check res.status == 400
    let b = bodyJson(res)
    check b["message"].str == "Batch transaction failed."
    check b["data"].len == 0
    check countPosts(app) == 0

  test "inline batch body limit":
    app.settings["batch"]["maxBodySize"] = %10
    let res = request(app, "POST", "/api/batch", suToken,
      """{"requests":[{"method":"GET","url":"/t1"}]}""")
    check res.status == 413
    check bodyJson(res)["message"].str == "Request entity too large."

  test "sub-request auth is inherited from the parent request":
    # guest batch: create on a public collection works without a token,
    # but only the parent auth state counts (per-request Authorization
    # headers are ignored)
    let res = request(app, "POST", "/api/batch", "",
      """{"requests":[
        {"method":"POST","url":"/api/collections/posts/records",
         "body":{"title":"guest_batch"},
         "headers":{"Authorization":"Bearer invalid"}}]}""")
    check res.status == 200
    check findPostByTitle(app, "guest_batch") != nil

    # a superuser batch whose sub-request carries a user token header:
    # the sub-request still runs as superuser (locked collection is writable)
    let lockedRec = findFirstRecordByData(app, "locked", "title", %"locked")
    if lockedRec.isNil:
      let lr = newRecord(app.findCollection("locked"))
      lr.set("title", %"locked")
      saveRecord(app, lr)
    let anyLocked = findFirstRecordByData(app, "locked", "title", %"locked")
    let authIgnoreBody = $ %*{"requests": [
      {"method": "PATCH", "url": "/api/collections/locked/records/" & anyLocked.id,
       "body": {"title": "super_ok"},
       "headers": {"Authorization": "Bearer " & userToken}},
    ]}
    let res2 = request(app, "POST", "/api/batch", suToken, authIgnoreBody)
    check res2.status == 200
    check findRecordById(app, "locked", anyLocked.id).getString("title") == "super_ok"
