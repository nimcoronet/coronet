import std/[unittest, os, json, strutils, tables, sequtils, asyncdispatch,
            asyncnet, net, uri]
import coronet/core/[types, app, collections, collections_db, records, tokens,
                      fields]
import coronet/apis/[server, realtime, middlewares]

proc newTestApp(): App =
  let dir = "tmp/test_api_realtime"
  removeDir(dir)
  result = newApp(AppConfig(dataDir: dir))
  result.bootstrap()
  result.router.bindMw(loadAuthToken())
  let api = result.router.group("/api")
  result.bindRealtimeApi(api)

proc makeSuperuser(app: App, email = "admin@example.com"): Record =
  let c = app.findCollection(CollectionNameSuperusers)
  let r = newRecord(c)
  r.set(FieldNameEmail, newJString(email))
  r.setPassword("1234567890")
  saveRecord(app, r)
  r

proc makeUser(app: App, email = "user@example.com"): Record =
  let c = app.findCollection("users")
  let r = newRecord(c)
  r.set(FieldNameEmail, newJString(email))
  r.setPassword("1234567890")
  saveRecord(app, r)
  r

proc makePublicCollection(app: App, name: string): Collection =
  let c = newCollection(CollectionTypeBase, name)
  c.listRule = some("")
  c.viewRule = some("")
  c.fields.add TextField(id: "text_title_" & name, name: "title")
  saveCollection(app, c)
  c

proc request(app: App; httpMethod: string; url: string; token = "";
             body = ""; headers: seq[(string, string)] = @[]): Response =
  var hs = headers
  if token.len > 0:
    hs.add(("Authorization", "Bearer " & token))
  testRequest(app, httpMethod, url, body, hs)

proc parseBody(res: Response): JsonNode = parseJson(res.body)

proc optionSub(topic, optionsJson: string): string =
  topic & "?options=" & encodeUrl(optionsJson, false)

proc extractClientId(buf: string): string =
  let marker = "\"clientId\":\""
  let i = buf.find(marker)
  if i < 0: return ""
  let start = i + marker.len
  let j = buf.find('"', start)
  if j < 0: return ""
  buf[start ..< j]

type ReadState = ref object
  pending: Future[string]

proc readUntil(sock: AsyncSocket, marker: string,
               state: ReadState,
               timeoutMs = 2500): Future[string] {.async.} =
  var buf = ""
  let watch = sleepAsync(timeoutMs)
  while marker notin buf and not watch.finished:
    if state.pending.isNil:
      state.pending = sock.recv(4096)
    if state.pending.finished:
      var data = ""
      try:
        data = state.pending.read()
      except CatchableError:
        state.pending = nil
        break
      state.pending = nil
      if data.len == 0:
        break
      buf.add data
    else:
      await sleepAsync(10)
  result = buf

suite "realtime API":
  var app: App
  var su: Record
  var suToken: string
  var user1: Record
  var user2: Record
  var user1Token: string
  var user2Token: string

  setup:
    app = newTestApp()
    su = makeSuperuser(app)
    suToken = newAuthToken(app, su)
    user1 = makeUser(app, "user1@example.com")
    user2 = makeUser(app, "user2@example.com")
    user1Token = newAuthToken(app, user1)
    user2Token = newAuthToken(app, user2)

  teardown:
    app.close()
    removeDir("tmp/test_api_realtime")

  test "POST realtime validation and missing client":
    # missing client
    var res = request(app, "POST", "/api/realtime",
      body = """{"clientId":"missing","subscriptions":["test1"]}""")
    check res.status == 404
    var body = parseBody(res)
    check body["message"].str == "Missing or invalid client id."
    check body["data"].kind == JObject and body["data"].len == 0

    # empty data
    res = request(app, "POST", "/api/realtime", body = "{}")
    check res.status == 400
    body = parseBody(res)
    check body["message"].str ==
      "Something went wrong while processing your request."
    check body["data"]["clientId"]["code"].str == "validation_required"
    check not body["data"].hasKey("subscriptions")

    # invalid JSON
    res = request(app, "POST", "/api/realtime", body = "{bad")
    check res.status == 400
    check parseBody(res)["message"].str ==
      "Something went wrong while processing your request."

    # too many subscriptions
    let client = newRealtimeClient()
    registerRealtimeClient(app, client)
    var many: seq[string] = @[]
    for i in 0 ..< 1001:
      many.add $i
    res = request(app, "POST", "/api/realtime",
      body = $(%*{"clientId": client.id, "subscriptions": many}))
    check res.status == 400
    body = parseBody(res)
    check body["data"]["subscriptions"]["code"].str ==
      "validation_length_too_long"

    # too long topic
    res = request(app, "POST", "/api/realtime",
      body = $(%*{"clientId": client.id,
                  "subscriptions": ["abc", "a".repeat(2501)]}))
    check res.status == 400
    body = parseBody(res)
    check body["data"]["subscriptions"]["1"]["code"].str ==
      "validation_length_too_long"

    # exactly 1000 subscriptions accepted
    var exactly: seq[string] = @[]
    for i in 0 ..< 1000:
      exactly.add $i
    client.subscriptions["old"] = parseRealtimeSubscriptionOptions("old")
    res = request(app, "POST", "/api/realtime",
      body = $(%*{"clientId": client.id, "subscriptions": exactly}))
    check res.status == 204
    check res.body.len == 0
    check client.subscriptions.len == 1000
    check not client.subscriptions.hasKey("old")

    # empty subscriptions clears all
    res = request(app, "POST", "/api/realtime",
      body = $(%*{"clientId": client.id, "subscriptions": []}))
    check res.status == 204
    check client.subscriptions.len == 0

  test "POST realtime auth binding rules":
    let client = newRealtimeClient()
    registerRealtimeClient(app, client)

    # guest -> authenticated upgrade
    var res = request(app, "POST", "/api/realtime", user1Token,
      $(%*{"clientId": client.id, "subscriptions": ["test1", "test2"]}))
    check res.status == 204
    check not client.auth.isNil
    check client.auth.id == user1.id

    # same auth allowed
    res = request(app, "POST", "/api/realtime", user1Token,
      $(%*{"clientId": client.id, "subscriptions": ["test"]}))
    check res.status == 204
    check client.subscriptions.len == 1
    check client.subscriptions.hasKey("test")

    # different auth forbidden
    res = request(app, "POST", "/api/realtime", user2Token,
      $(%*{"clientId": client.id, "subscriptions": ["test2"]}))
    check res.status == 403
    check parseBody(res)["message"].str ==
      "The current and the previous request authorization don't match."
    check client.auth.id == user1.id

    # guest request on authenticated client forbidden
    res = request(app, "POST", "/api/realtime", body =
      $(%*{"clientId": client.id, "subscriptions": ["test2"]}))
    check res.status == 403
    check client.auth.id == user1.id

    # superuser on guest client allowed
    let client2 = newRealtimeClient()
    registerRealtimeClient(app, client2)
    res = request(app, "POST", "/api/realtime", suToken,
      $(%*{"clientId": client2.id, "subscriptions": ["test"]}))
    check res.status == 204
    check client2.auth.isSuperuser

    # subscribe hook fires and can override subscriptions
    var fired = 0
    app.onRealtimeSubscribeRequest.bindFn(proc (e: RealtimeSubscribeRequestEvent) =
      inc fired
      e.subscriptions = @["overridden"]
      e.next())
    res = request(app, "POST", "/api/realtime", suToken,
      $(%*{"clientId": client2.id, "subscriptions": ["a", "b"]}))
    check res.status == 204
    check fired == 1
    check client2.subscriptions.len == 1
    check client2.subscriptions.hasKey("overridden")

  test "subscription options parsing":
    let opts = parseRealtimeSubscriptionOptions(
      """posts/*?options={"query":{"filter":"title = 'a'","n":2,"b":true},"headers":{"X-Token":"abc","X-Custom-Header":"v"}}""")
    check opts["query"]["filter"].str == "title = 'a'"
    check opts["query"]["n"].str == "2"
    check opts["query"]["b"].str == "true"
    check opts["headers"]["x_token"].str == "abc"
    check opts["headers"]["x_custom_header"].str == "v"

    # no options / malformed options
    let empty = parseRealtimeSubscriptionOptions("posts/*")
    check empty["query"].len == 0 and empty["headers"].len == 0
    let bad = parseRealtimeSubscriptionOptions("posts/*?options={bad")
    check bad["query"].len == 0 and bad["headers"].len == 0

    let client = newRealtimeClient()
    registerRealtimeClient(app, client)
    let rawSub = optionSub("posts/*", """{"query":{"filter":"a = 1"},"headers":{"X-Token":"tok"}}""")
    let res = request(app, "POST", "/api/realtime",
      body = $(%*{"clientId": client.id, "subscriptions": [rawSub]}))
    check res.status == 204
    check client.subscriptions.hasKey(rawSub)
    check client.subscriptions[rawSub]["query"]["filter"].str == "a = 1"
    check client.subscriptions[rawSub]["headers"]["x_token"].str == "tok"

  test "record broadcast without sockets: matching, rules, hidden fields, hooks":
    let posts = makePublicCollection(app, "posts")
    posts.fields.add TextField(id: "text_secret_posts", name: "secret", hidden: true)
    saveCollection(app, posts)

    let guest = newRealtimeClient()
    let regular = newRealtimeClient()
    let admin = newRealtimeClient()
    regular.auth = user1
    admin.auth = su
    subscribeRealtimeClient(guest, @["posts/*"])
    subscribeRealtimeClient(regular, @["posts/*"])
    subscribeRealtimeClient(admin, @["posts/*"])
    registerRealtimeClient(app, guest)
    registerRealtimeClient(app, regular)
    registerRealtimeClient(app, admin)

    var enrichCalls = 0
    app.onRecordEnrich.bindFn(proc (e: RecordEnrichEvent) =
      inc enrichCalls
      e.next())

    let rec = newRecord(posts)
    rec.set("title", newJString("Hello"))
    rec.set("secret", newJString("top secret"))
    saveRecord(app, rec)

    check enrichCalls == 3
    check guest.pending.len == 1
    check regular.pending.len == 1
    check admin.pending.len == 1

    # verify SSE frame shape
    let frame = guest.pending[0]
    check frame.startsWith("id:" & guest.id & "\n")
    check "event:posts/*\n" in frame
    check "data:" in frame
    check frame.endsWith("\n\n")
    let dataLine = frame.split('\n').filterIt(it.startsWith("data:"))[0][5..^1]
    let data = parseJson(dataLine)
    check data["action"].str == "create"
    check data["record"]["id"].str == rec.id
    check data["record"]["title"].str == "Hello"
    check not data["record"].hasKey("secret")

    # superuser sees hidden fields
    let suLine = admin.pending[0].split('\n').filterIt(it.startsWith("data:"))[0][5..^1]
    let suData = parseJson(suLine)
    check suData["record"]["secret"].str == "top secret"

    # negative rule: listRule requires auth
    let privateColl = newCollection(CollectionTypeBase, "private_posts")
    privateColl.listRule = some("@request.auth.id != ''")
    privateColl.viewRule = some("@request.auth.id != ''")
    privateColl.fields.add TextField(id: "text_title_priv", name: "title")
    saveCollection(app, privateColl)

    let g2 = newRealtimeClient()
    let r2 = newRealtimeClient()
    r2.auth = user1
    subscribeRealtimeClient(g2, @["private_posts/*"])
    subscribeRealtimeClient(r2, @["private_posts/*"])
    registerRealtimeClient(app, g2)
    registerRealtimeClient(app, r2)

    let privRec = newRecord(privateColl)
    privRec.set("title", newJString("hidden"))
    saveRecord(app, privRec)
    check g2.pending.len == 0
    check r2.pending.len == 1

    # topic by collection id and record id, plus deprecated collection topic
    let byId = newRealtimeClient()
    let byRec = newRealtimeClient()
    let deprecated = newRealtimeClient()
    subscribeRealtimeClient(byId, @[posts.id & "/*"])
    subscribeRealtimeClient(byRec, @[posts.name & "/" & rec.id])
    subscribeRealtimeClient(deprecated, @[posts.name])
    registerRealtimeClient(app, byId)
    registerRealtimeClient(app, byRec)
    registerRealtimeClient(app, deprecated)

    rec.set("title", newJString("Updated"))
    saveRecord(app, rec)
    check byId.pending.len == 1
    check byRec.pending.len == 1
    check deprecated.pending.len == 1
    check ("event:" & posts.id & "/*\n") in byId.pending[0]
    check ("event:" & posts.name & "/" & rec.id & "\n") in byRec.pending[0]
    check parseJson(byRec.pending[0].split('\n').filterIt(
      it.startsWith("data:"))[0][5..^1])["action"].str == "update"

    deleteRecord(app, rec)
    check byId.pending.len == 2
    check byRec.pending.len == 2
    check deprecated.pending.len == 2
    check parseJson(byRec.pending[1].split('\n').filterIt(
      it.startsWith("data:"))[0][5..^1])["action"].str == "delete"

  test "subscription filter, fields, expand and message send hook":
    let authors = makePublicCollection(app, "authors")
    let posts = newCollection(CollectionTypeBase, "posts")
    posts.listRule = some("")
    posts.viewRule = some("")
    posts.fields.add TextField(id: "text_title_fts", name: "title")
    posts.fields.add TextField(id: "text_body_fts", name: "body")
    posts.fields.add RelationField(id: "rel_author_fts", name: "author",
                                   collectionId: authors.id)
    saveCollection(app, posts)

    let author = newRecord(authors)
    author.set("title", newJString("Jane"))
    saveRecord(app, author)

    # filter subscription
    let filtered = newRealtimeClient()
    subscribeRealtimeClient(filtered, @[
      optionSub("posts/*", """{"query":{"filter":"title = 'hello'"}}""")])
    registerRealtimeClient(app, filtered)

    let r1 = newRecord(posts)
    r1.set("title", newJString("other"))
    saveRecord(app, r1)
    check filtered.pending.len == 0

    let r2 = newRecord(posts)
    r2.set("title", newJString("hello"))
    saveRecord(app, r2)
    check filtered.pending.len == 1

    # fields picker
    let fieldsClient = newRealtimeClient()
    subscribeRealtimeClient(fieldsClient, @[
      optionSub("posts/*", """{"query":{"fields":"title"}}""")])
    registerRealtimeClient(app, fieldsClient)
    let r3 = newRecord(posts)
    r3.set("title", newJString("fields test"))
    r3.set("body", newJString("body test"))
    saveRecord(app, r3)
    check fieldsClient.pending.len == 1
    let fieldsData = parseJson(fieldsClient.pending[0].split('\n').filterIt(
      it.startsWith("data:"))[0][5..^1])
    check fieldsData["record"].hasKey("title")
    check not fieldsData["record"].hasKey("body")

    # expand option
    let expandClient = newRealtimeClient()
    subscribeRealtimeClient(expandClient, @[
      optionSub("posts/*", """{"query":{"expand":"author"}}""")])
    registerRealtimeClient(app, expandClient)
    let r4 = newRecord(posts)
    r4.set("title", newJString("with author"))
    r4.set("author", newJString(author.id))
    saveRecord(app, r4)
    check expandClient.pending.len == 1
    let expandData = parseJson(expandClient.pending[0].split('\n').filterIt(
      it.startsWith("data:"))[0][5..^1])
    check expandData["record"]["expand"]["author"]["id"].str == author.id
    check expandData["record"]["expand"]["author"]["title"].str == "Jane"

    # OnRecordEnrich modifies serialized record
    let enrichClient = newRealtimeClient()
    subscribeRealtimeClient(enrichClient, @["posts/*"])
    registerRealtimeClient(app, enrichClient)
    app.onRecordEnrich.bindFn(proc (e: RecordEnrichEvent) =
      let rec = e.record
      rec.set("title", newJString("enriched"))
      e.next())
    let r5 = newRecord(posts)
    r5.set("title", newJString("original"))
    saveRecord(app, r5)
    check enrichClient.pending.len == 1
    let enrichData = parseJson(enrichClient.pending[0].split('\n').filterIt(
      it.startsWith("data:"))[0][5..^1])
    check enrichData["record"]["title"].str == "enriched"

    # remove the earlier subscribers so only the hook client receives r6
    filtered.subscriptions.clear()
    fieldsClient.subscriptions.clear()
    expandClient.subscriptions.clear()
    enrichClient.subscriptions.clear()

    # OnRealtimeMessageSend can rewrite event name/data, or skip
    let hookClient = newRealtimeClient()
    subscribeRealtimeClient(hookClient, @["posts/*"])
    registerRealtimeClient(app, hookClient)
    var sendFired = 0
    app.onRealtimeMessageSend.bindFn(proc (e: RealtimeMessageEvent) =
      inc sendFired
      e.name = "custom"
      e.data = "{\"x\":1}"
      e.next())
    let r6 = newRecord(posts)
    r6.set("title", newJString("hook"))
    saveRecord(app, r6)
    check sendFired == 1
    check hookClient.pending.len == 1
    check "event:custom\n" in hookClient.pending[0]
    check "data:{\"x\":1}\n" in hookClient.pending[0]

    # error in message send hook drops delivery but does not break save
    let errClient = newRealtimeClient()
    subscribeRealtimeClient(errClient, @["posts/*"])
    registerRealtimeClient(app, errClient)
    app.onRealtimeMessageSend.bindFn(proc (e: RealtimeMessageEvent) =
      raise newException(ValueError, "send error"))
    let r7 = newRecord(posts)
    r7.set("title", newJString("err"))
    saveRecord(app, r7)
    check errClient.pending.len == 0

  test "auth maintenance on record update/delete and collection changes":
    let c1 = newRealtimeClient()
    c1.auth = user1
    registerRealtimeClient(app, c1)
    let cSu = newRealtimeClient()
    cSu.auth = su
    registerRealtimeClient(app, cSu)

    # update without token change -> client auth updated
    user1.set(FieldNameVerified, newJBool(true))
    saveRecord(app, user1)
    check not c1.auth.isNil
    check c1.auth.getBool(FieldNameVerified) == true

    # tokenKey refresh -> client auth unset
    let oldU2 = app.findRecordById("users", user2.id)
    let c2 = newRealtimeClient()
    c2.auth = oldU2
    registerRealtimeClient(app, c2)
    let u2 = app.findRecordById("users", user2.id)
    u2.refreshTokenKey()
    saveRecord(app, u2)
    check c2.auth.isNil

    # delete record -> client auth unset
    let u3 = makeUser(app, "user3@example.com")
    let c3 = newRealtimeClient()
    c3.auth = u3
    registerRealtimeClient(app, c3)
    deleteRecord(app, u3)
    check c3.auth.isNil

    # collection secret change -> clients of that collection unset
    let usersCached = app.findCollection("users")
    usersCached.authOptions["authToken"]["secret"] = newJString("a".repeat(30))
    saveCollection(app, usersCached)
    check c1.auth.isNil
    check not cSu.auth.isNil

    # collection delete -> clients unset
    let members = newCollection(CollectionTypeAuth, "members")
    saveCollection(app, members)
    let m = newRecord(members)
    m.set(FieldNameEmail, newJString("m@example.com"))
    m.setPassword("1234567890")
    saveRecord(app, m)
    let cm = newRealtimeClient()
    cm.auth = m
    registerRealtimeClient(app, cm)
    deleteCollection(app, app.findCollection("members"))
    check cm.auth.isNil

  test "delete events for non-superuser subscribers with non-empty viewRule/listRule":
    let coll = newCollection(CollectionTypeBase, "private_del")
    coll.listRule = some("@request.auth.id != ''")
    coll.viewRule = some("@request.auth.id != ''")
    coll.fields.add TextField(id: "text_title_private_del", name: "title")
    saveCollection(app, coll)

    let listClient = newRealtimeClient()
    let recordClient = newRealtimeClient()
    let filteredClient = newRealtimeClient()
    let guestClient = newRealtimeClient()
    listClient.auth = user1
    recordClient.auth = user1
    filteredClient.auth = user1
    subscribeRealtimeClient(listClient, @["private_del/*"])
    subscribeRealtimeClient(filteredClient, @[
      optionSub("private_del/*", """{"query":{"filter":"title = 'visible'"}}""")])
    subscribeRealtimeClient(guestClient, @["private_del/*"])
    registerRealtimeClient(app, listClient)
    registerRealtimeClient(app, filteredClient)
    registerRealtimeClient(app, guestClient)

    let rec = newRecord(coll)
    rec.set("title", newJString("visible"))
    saveRecord(app, rec)

    # isolate delete delivery
    listClient.pending.setLen(0)
    filteredClient.pending.setLen(0)
    guestClient.pending.setLen(0)

    subscribeRealtimeClient(recordClient, @["private_del/" & rec.id])
    registerRealtimeClient(app, recordClient)

    deleteRecord(app, rec)

    check listClient.pending.len == 1
    let listData = parseJson(listClient.pending[0].split('\n').filterIt(
      it.startsWith("data:"))[0][5..^1])
    check listData["action"].str == "delete"
    check listData["record"]["id"].str == rec.id

    check filteredClient.pending.len == 1
    let filteredData = parseJson(filteredClient.pending[0].split('\n').filterIt(
      it.startsWith("data:"))[0][5..^1])
    check filteredData["action"].str == "delete"

    check recordClient.pending.len == 1
    let recordData = parseJson(recordClient.pending[0].split('\n').filterIt(
      it.startsWith("data:"))[0][5..^1])
    check recordData["action"].str == "delete"

    check guestClient.pending.len == 0
    let cacheKey = "delete/private_del/" & rec.id
    check not listClient.context.hasKey(cacheKey)
    check not filteredClient.context.hasKey(cacheKey)
    check not recordClient.context.hasKey(cacheKey)

    # failed delete clears the dry cache and does not deliver a delete event
    let rec2 = newRecord(coll)
    rec2.set("title", newJString("visible"))
    saveRecord(app, rec2)
    let failClient = newRealtimeClient()
    failClient.auth = user1
    subscribeRealtimeClient(failClient, @["private_del/" & rec2.id])
    registerRealtimeClient(app, failClient)
    let rejectId = app.onRecordDeleteExecute.bindFn(proc (e: RecordEvent) =
      raise newException(ValueError, "delete rejected"))
    try:
      deleteRecord(app, rec2)
      check false
    except CatchableError:
      discard
    app.onRecordDeleteExecute.unbind(rejectId)
    check failClient.pending.len == 0
    check not failClient.context.hasKey("delete/private_del/" & rec2.id)

  test "GET realtime registers client, fires connect hooks and queues PB_CONNECT":
    var connectFired = 0
    var messageFired = 0
    var sawIp = ""
    app.onRealtimeConnectRequest.bindFn(proc (e: RealtimeConnectRequestEvent) =
      inc connectFired
      sawIp = e.client.context[RealtimeClientIPKey].getStr()
      e.next())
    app.onRealtimeMessageSend.bindFn(proc (e: RealtimeMessageEvent) =
      inc messageFired
      e.next())

    let res = request(app, "GET", "/api/realtime")
    check res.status == 200
    check res.headers["Content-Type"] == "text/event-stream"
    check res.headers["Cache-Control"] == "no-store"
    check res.headers["X-Accel-Buffering"] == "no"
    check res.stream != nil
    check connectFired == 1
    check messageFired == 1
    check sawIp == "127.0.0.1"
    check app.realtimeClients.len == 1
    var clientId = ""
    for c in app.realtimeClients.values:
      clientId = c.id
      check c.pending.len == 1
      let frame = c.pending[0]
      check frame.startsWith("id:" & c.id & "\n")
      check "event:PB_CONNECT\n" in frame
      check ("data:{\"clientId\":\"" & c.id & "\"}\n\n") in frame
      check c.context[RealtimeClientIPKey].kind == JString
    check clientId.len == 40
    var registered: seq[RealtimeClient] = @[]
    for c in app.realtimeClients.values:
      registered.add c
    for c in registered:
      unregisterRealtimeClient(app, c)
    check app.realtimeClients.len == 0

  test "GET realtime PB_CONNECT hook error closes connection":
    var messageFired = 0
    app.onRealtimeMessageSend.bindFn(proc (e: RealtimeMessageEvent) =
      inc messageFired
      raise newException(ValueError, "PB_CONNECT error"))
    let res = request(app, "GET", "/api/realtime")
    check res.status == 200
    check res.stream != nil
    check messageFired == 1
    check app.realtimeClients.len == 0

  test "GET realtime real socket SSE connect, subscribe, broadcast, disconnect":
    let posts = makePublicCollection(app, "live_posts")
    let port = block:
      let tmpSock = newSocket()
      tmpSock.bindAddr(Port(0), "127.0.0.1")
      let (_, p) = tmpSock.getLocalAddr()
      tmpSock.close()
      int(p)

    proc runSocketTest(): Future[void] {.async.} =
      asyncCheck listenAndServe(app, "127.0.0.1:" & $port)
      await sleepAsync(120)

      var sock = newAsyncSocket(buffered = false)
      await sock.connect("127.0.0.1", Port(port))
      # Register the read future before sending so the server response cannot
      # race the socket read registration.
      let state = ReadState(pending: sock.recv(4096))
      await sock.send("GET /api/realtime HTTP/1.1\r\n" &
                      "Host: 127.0.0.1\r\n" &
                      "Accept: text/event-stream\r\n\r\n")

      let connectBuf = await readUntil(sock, "\n\n", state)
      check "HTTP/1.1 200" in connectBuf
      let connectLower = connectBuf.toLowerAscii
      check "content-type: text/event-stream" in connectLower
      check "cache-control: no-store" in connectLower
      check "x-accel-buffering: no" in connectLower
      check "event:PB_CONNECT" in connectBuf
      let clientId = extractClientId(connectBuf)
      check clientId.len == 40
      check app.realtimeClients.hasKey(clientId)

      # subscribe via POST
      let subRes = request(app, "POST", "/api/realtime",
        body = $(%*{"clientId": clientId, "subscriptions": ["live_posts/*"]}))
      check subRes.status == 204

      # broadcast record create -> SSE frame
      state.pending = sock.recv(4096)
      let eventFuture = readUntil(sock, "event:live_posts/*\n", state)
      let rec = newRecord(posts)
      rec.set("title", newJString("live hello"))
      saveRecord(app, rec)

      let eventBuf = await eventFuture
      check "event:live_posts/*" in eventBuf
      check "\"action\":\"create\"" in eventBuf
      check "live hello" in eventBuf

      sock.close()
      var waited = 0
      while app.realtimeClients.len > 0 and waited < 100:
        await sleepAsync(20)
        inc waited
      check app.realtimeClients.len == 0

    waitFor runSocketTest()

  test "POST without Content-Length is handled (empty body), not 411":
    # stdlib asynchttpserver answers 411 before the handler runs; Coronet
    # vendors it with that check removed (PocketBase/Go accept such requests).
    let port = block:
      let tmpSock = newSocket()
      tmpSock.bindAddr(Port(0), "127.0.0.1")
      let (_, p) = tmpSock.getLocalAddr()
      tmpSock.close()
      int(p)

    proc runNoLengthTest(): Future[void] {.async.} =
      asyncCheck listenAndServe(app, "127.0.0.1:" & $port)
      await sleepAsync(120)
      var sock = newAsyncSocket(buffered = false)
      await sock.connect("127.0.0.1", Port(port))
      let state = ReadState(pending: sock.recv(4096))
      await sock.send("POST /api/realtime HTTP/1.1\r\n" &
                      "Host: 127.0.0.1\r\n" &
                      "Connection: close\r\n\r\n")
      let buf = await readUntil(sock, "}", state)
      check "HTTP/1.1 411" notin buf
      check "HTTP/1.1 400" in buf
      check "clientId" in buf
      sock.close()

    waitFor runNoLengthTest()
