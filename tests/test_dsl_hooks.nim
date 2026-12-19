import std/[unittest, os, json, options, strutils, osproc]
import coronet, coronet/dsl
import coronet/apis/[server, middlewares, records_crud, records_auth]

# ---------------------------------------------------------------------------
# Collections used by the hook tests

collection hook_articles, base, HookArticle:
  title: text
  slug: text
  body: text
  views: number
  tags: select(["a", "b", "c"], maxSelect = 3)
  meta: json
  location: geoPoint
  secret: password(min = 4, cost = 4)
  listRule = ""
  viewRule = ""
  createRule = ""
  updateRule = ""
  deleteRule = ""
  indexes = ["CREATE UNIQUE INDEX `idx_hook_articles_slug` ON `hook_articles` (`slug`)"]

collection hook_notes, base, HookNote:
  title: text
  body: text
  listRule = ""
  viewRule = ""
  createRule = ""
  updateRule = ""
  deleteRule = ""

collection hook_users, auth, HookUser:
  name: text
  listRule = ""
  viewRule = ""
  createRule = ""
  updateRule = ""
  deleteRule = ""
  authRule = ""

# ---------------------------------------------------------------------------
# Helpers

proc newHooksTestApp(dir: string): App =
  removeDir(dir)
  result = newApp(AppConfig(dataDir: dir))
  result.bootstrap()
  result.router.bindMw(loadAuthToken())
  let api = result.router.group("/api")
  result.bindRecordsApi(api)
  result.bindRecordsAuthApi(api)

proc request(app: App, httpMethod, url: string, token = "", body = "",
             headers: seq[(string, string)] = @[]): Response =
  var hs = headers
  if token.len > 0:
    hs.add(("Authorization", "Bearer " & token))
  testRequest(app, httpMethod, url, body, hs)

proc bodyJson(res: Response): JsonNode =
  if res.body.len == 0: return newJNull()
  parseJson(res.body)

# ---------------------------------------------------------------------------
# Lifecycle: every generated binder exists and fires for its event

suite "dsl typed hooks: binders and lifecycle":
  const dir = "tmp/test_dsl_hooks_lifecycle"
  var app: App

  setup:
    app = newHooksTestApp(dir)

  teardown:
    app.close()
    removeDir(dir)

  test "all generated binders exist and fire for their events":
    var cValidate, cCreate, cCreateExec, cAfterCreateOk, cAfterCreateErr = 0
    var cUpdate, cUpdateExec, cAfterUpdateOk, cAfterUpdateErr = 0
    var cDelete, cDeleteExec, cAfterDeleteOk, cAfterDeleteErr = 0
    var cEnrich, cViewReq, cCreateReq, cUpdateReq, cDeleteReq = 0
    var createErrMsg, updateErrMsg, deleteErrMsg = ""

    discard app.onHookArticleValidate(proc (e: HookArticleEvent) =
      inc cValidate
      check e.base of RecordEvent
      check e.auth.isNil
      e.next())

    discard app.onHookArticleCreate(proc (e: HookArticleEvent) =
      inc cCreate
      e.next())

    discard app.onHookArticleCreateExecute(proc (e: HookArticleEvent) =
      inc cCreateExec
      if e.hookArticle.title == "DUP_CREATE":
        e.hookArticle.slug = "normal1"
      e.next())

    discard app.onHookArticleAfterCreateSuccess(proc (e: HookArticleEvent) =
      inc cAfterCreateOk
      check e.base of RecordEvent
      check e.auth.isNil
      e.next())

    discard app.onHookArticleAfterCreateError(proc (e: HookArticleErrorEvent) =
      inc cAfterCreateErr
      check not e.error.isNil
      check e.base of RecordErrorEvent
      check e.auth.isNil
      if not e.error.isNil: createErrMsg = e.error.msg
      e.next())

    discard app.onHookArticleUpdate(proc (e: HookArticleEvent) =
      inc cUpdate
      e.next())

    discard app.onHookArticleUpdateExecute(proc (e: HookArticleEvent) =
      inc cUpdateExec
      if e.hookArticle.title == "DUP_UPDATE":
        e.hookArticle.slug = "normal1"
      e.next())

    discard app.onHookArticleAfterUpdateSuccess(proc (e: HookArticleEvent) =
      inc cAfterUpdateOk
      e.next())

    discard app.onHookArticleAfterUpdateError(proc (e: HookArticleErrorEvent) =
      inc cAfterUpdateErr
      check not e.error.isNil
      check e.base of RecordErrorEvent
      if not e.error.isNil: updateErrMsg = e.error.msg
      e.next())

    discard app.onHookArticleDelete(proc (e: HookArticleEvent) =
      inc cDelete
      e.next())

    discard app.onHookArticleDeleteExecute(proc (e: HookArticleEvent) =
      inc cDeleteExec
      if e.hookArticle.title == "NO_DELETE":
        raise newException(ValueError, "delete boom")
      e.next())

    discard app.onHookArticleAfterDeleteSuccess(proc (e: HookArticleEvent) =
      inc cAfterDeleteOk
      e.next())

    discard app.onHookArticleAfterDeleteError(proc (e: HookArticleErrorEvent) =
      inc cAfterDeleteErr
      check not e.error.isNil
      check e.base of RecordErrorEvent
      if not e.error.isNil: deleteErrMsg = e.error.msg
      e.next())

    discard app.onHookArticleEnrich(proc (e: HookArticleEnrichEvent) =
      inc cEnrich
      check e.base of RecordEnrichEvent
      check e.hookArticle.id.len > 0
      e.next())

    discard app.onHookArticleViewRequest(proc (e: HookArticleRequestEvent) =
      inc cViewReq
      check e.base of RecordRequestEvent
      check e.auth.isNil
      e.next())

    discard app.onHookArticleCreateRequest(proc (e: HookArticleRequestEvent) =
      inc cCreateReq
      check e.base of RecordRequestEvent
      check e.auth.isNil
      e.next())

    discard app.onHookArticleUpdateRequest(proc (e: HookArticleRequestEvent) =
      inc cUpdateReq
      check e.base of RecordRequestEvent
      check e.auth.isNil
      e.next())

    discard app.onHookArticleDeleteRequest(proc (e: HookArticleRequestEvent) =
      inc cDeleteReq
      check e.base of RecordRequestEvent
      check e.auth.isNil
      e.next())

    # normal create -> Validate, Create, CreateExecute, AfterCreateSuccess
    var a = HookArticle(title: "Normal", slug: "normal1", secret: "pw-initial")
    app.save(a)
    check a.id.len > 0
    check cValidate == 1
    check cCreate == 1
    check cCreateExec == 1
    check cAfterCreateOk == 1
    check cAfterCreateErr == 0
    check app.findHookArticles().len == 1

    # unique index violation triggered from CreateExecute -> AfterCreateError
    var dup = HookArticle(title: "DUP_CREATE", slug: "other")
    expect ValidationError:
      app.save(dup)
    check cAfterCreateErr == 1
    check createErrMsg.len > 0
    check cAfterCreateOk == 1
    check app.findHookArticles().len == 1

    # GET via API -> ViewRequest + Enrich
    var res = request(app, "GET", "/api/collections/hook_articles/records/" & a.id)
    check res.status == 200
    check bodyJson(res)["id"].getStr == a.id
    check cViewReq == 1
    check cEnrich == 1

    # POST via API -> Validate/Create/CreateExecute/AfterCreateSuccess, CreateRequest, Enrich
    res = request(app, "POST", "/api/collections/hook_articles/records", "",
      """{"title":"ViaApi","slug":"api1"}""")
    check res.status == 200
    let apiId = bodyJson(res)["id"].getStr
    check apiId.len > 0
    check cCreateReq == 1
    check cEnrich == 2

    # PATCH via API -> Update/UpdateExecute/AfterUpdateSuccess, UpdateRequest, Enrich
    res = request(app, "PATCH", "/api/collections/hook_articles/records/" & apiId, "",
      """{"title":"Patched"}""")
    check res.status == 200
    check bodyJson(res)["title"].getStr == "Patched"
    check cUpdateReq == 1
    check cAfterUpdateOk == 1
    check cAfterUpdateErr == 0

    # failed update due to a unique index violation in UpdateExecute -> AfterUpdateError
    var loaded = app.findHookArticle(apiId).get()
    loaded.title = "DUP_UPDATE"
    expect ValidationError:
      app.save(loaded)
    check cAfterUpdateErr == 1
    check updateErrMsg.len > 0
    let afterFailed = app.findHookArticle(apiId).get()
    check afterFailed.title == "Patched"
    check afterFailed.slug == "api1"

    # DELETE via API -> Delete/DeleteExecute/AfterDeleteSuccess, DeleteRequest
    res = request(app, "DELETE", "/api/collections/hook_articles/records/" & apiId)
    check res.status == 204
    check cDeleteReq == 1
    check cAfterDeleteOk == 1
    check app.findHookArticle(apiId).isNone

    # failed delete in DeleteExecute -> AfterDeleteError, record kept
    var noDel = HookArticle(title: "NO_DELETE", slug: "nodelete1")
    app.save(noDel)
    let rawNoDel = app.findRecordById("hook_articles", noDel.id)
    var deleteRaised = false
    try:
      deleteRecord(app, rawNoDel)
    except ValueError as err:
      deleteRaised = true
      check err.msg == "delete boom"
    check deleteRaised
    check cAfterDeleteErr == 1
    check deleteErrMsg == "delete boom"
    check not app.findRecordById("hook_articles", noDel.id).isNil

    check cValidate > 0
    check cCreate > 0
    check cCreateExec > 0
    check cAfterCreateOk > 0
    check cAfterCreateErr > 0
    check cUpdate > 0
    check cUpdateExec > 0
    check cAfterUpdateOk > 0
    check cAfterUpdateErr > 0
    check cDelete > 0
    check cDeleteExec > 0
    check cAfterDeleteOk > 0
    check cAfterDeleteErr > 0
    check cEnrich > 0
    check cViewReq > 0
    check cCreateReq > 0
    check cUpdateReq > 0
    check cDeleteReq > 0

# ---------------------------------------------------------------------------
# Semantics: tagging, ordering, write-back, read-only after hooks

suite "dsl typed hooks: semantics":
  const dir = "tmp/test_dsl_hooks_semantics"
  var app: App

  setup:
    app = newHooksTestApp(dir)

  teardown:
    app.close()
    removeDir(dir)

  test "tagging: typed hooks are per collection and untyped tagged hooks coexist":
    var typedArticle, typedNote = 0
    var rawArticle, rawNote, rawAll = 0

    discard app.onHookArticleCreate(proc (e: HookArticleEvent) =
      inc typedArticle
      e.next())
    discard app.onHookNoteCreate(proc (e: HookNoteEvent) =
      inc typedNote
      e.next())
    discard app.onRecordCreate.tagged("hook_notes").bindFn(proc (e: RecordEvent) =
      inc rawNote
      e.next())
    discard app.onRecordCreate.tagged("hook_articles").bindFn(proc (e: RecordEvent) =
      inc rawArticle
      e.next())
    discard app.onRecordCreate.bindFn(proc (e: RecordEvent) =
      inc rawAll
      e.next())

    var n = HookNote(title: "N1", body: "note body")
    app.save(n)
    check typedNote == 1
    check typedArticle == 0
    check rawNote == 1
    check rawArticle == 0
    check rawAll == 1

    var a = HookArticle(title: "A1", slug: "tag1")
    app.save(a)
    check typedArticle == 1
    check typedNote == 1
    check rawArticle == 1
    check rawNote == 1
    check rawAll == 2

  test "write-back ordering typed -> untyped -> typed and e.post re-read after next":
    var order: seq[string] = @[]
    var untypedSawTitle = ""
    var afterNextId, afterNextTitle, afterNextBody, afterNextSlug = ""
    var afterNextCreatedSet, afterNextUpdatedSet = false

    # Registered deliberately out of priority order.
    discard app.onHookArticleCreate(proc (e: HookArticleEvent) =
      order.add "typed2"
      check e.hookArticle.title == "typed-first"
      check e.hookArticle.body == "untyped-body"
      e.hookArticle.slug = "typed-last"
      e.hookArticle.views = 9
      e.next(),
      priority = 20)

    discard app.onRecordCreate.tagged("hook_articles").bind(
      HookHandler[RecordEvent](
        id: "", priority: 10,
        fn: proc (e: RecordEvent) =
          order.add "untyped"
          untypedSawTitle = e.record.getString("title")
          e.record.set("body", %"untyped-body")
          e.next()))

    discard app.onHookArticleCreate(proc (e: HookArticleEvent) =
      order.add "typed1"
      e.hookArticle.title = "typed-first"
      e.next()
      afterNextId = e.hookArticle.id
      afterNextTitle = e.hookArticle.title
      afterNextBody = e.hookArticle.body
      afterNextSlug = e.hookArticle.slug
      afterNextCreatedSet = e.hookArticle.created.isSet
      afterNextUpdatedSet = e.hookArticle.updated.isSet,
      priority = 0)

    var a = HookArticle(title: "orig", slug: "orig-slug")
    app.save(a)

    check order == @["typed1", "untyped", "typed2"]
    check untypedSawTitle == "typed-first"
    check afterNextId == a.id
    check afterNextTitle == "typed-first"
    check afterNextBody == "untyped-body"
    check afterNextSlug == "typed-last"
    check afterNextCreatedSet
    check afterNextUpdatedSet

    let stored = app.findHookArticle(a.id).get()
    check stored.title == "typed-first"
    check stored.body == "untyped-body"
    check stored.slug == "typed-last"
    check stored.views == 9.0

  test "typed changes without next() are not written":
    var created = HookArticle(title: "Original", slug: "nonext1")
    app.save(created)

    var called = false
    discard app.onHookArticleUpdate(proc (e: HookArticleEvent) =
      called = true
      e.hookArticle.title = "NOT_WRITTEN"
      # deliberately no e.next(): the chain stops and nothing is written back
    )

    var loaded = app.findHookArticle(created.id).get()
    app.save(loaded)
    check called
    check loaded.title == "Original"
    check app.findHookArticle(created.id).get().title == "Original"
    check app.findRecordById("hook_articles", created.id).getString("title") == "Original"

  test "after hooks are read-only: direct ValueError and deferred save unchanged":
    var existing = HookArticle(title: "Saved", slug: "ro1")
    app.save(existing)
    let rec = app.findRecordById("hook_articles", existing.id)

    # Direct trigger: changing e.post and calling next raises ValueError.
    var mutableRan = false
    let mutableId = app.onHookArticleAfterUpdateSuccess(proc (e: HookArticleEvent) =
      mutableRan = true
      e.hookArticle.title = "MUTATED"
      e.next())
    var raisedValueError = false
    try:
      app.onRecordAfterUpdateSuccess.trigger(RecordEvent(app: app, record: rec))
    except ValueError:
      raisedValueError = true
    check raisedValueError
    check mutableRan
    check rec.getString("title") == "Saved"

    # Not changing e.post is fine.
    app.onRecordAfterUpdateSuccess.unbind(mutableId)
    var cleanRan = false
    discard app.onHookArticleAfterUpdateSuccess(proc (e: HookArticleEvent) =
      check e.hookArticle.id == rec.id
      check e.hookArticle.title == "Saved"
      cleanRan = true
      e.next())
    app.onRecordAfterUpdateSuccess.trigger(RecordEvent(app: app, record: rec))
    check cleanRan

    # Deferred after-success: the ValueError is caught/logged by the
    # transaction completion layer; the save still succeeds and the record is
    # saved unchanged.
    var deferredRan = false
    discard app.onHookArticleAfterCreateSuccess(proc (e: HookArticleEvent) =
      deferredRan = true
      e.hookArticle.title = "MUTATED_DEFERRED"
      e.next())
    var deferred = HookArticle(title: "Kept", slug: "ro2")
    app.save(deferred)
    check deferredRan
    let saved = app.findHookArticle(deferred.id)
    check saved.isSome
    check saved.get().title == "Kept"
    check not app.findHookArticle(deferred.id).isNone

  test "password write-back: set in hook validates, untouched stays unchanged":
    var a = HookArticle(title: "Pw", slug: "pw1", secret: "initial123")
    app.save(a)
    var raw = app.findRecordById("hook_articles", a.id)
    check raw.validatePassword("initial123")
    check not raw.validatePassword("wrong")
    let initialHash = raw.getString("secret")

    var setRan = false
    let setPwId = app.onHookArticleUpdate(proc (e: HookArticleEvent) =
      setRan = true
      e.hookArticle.secret = "changed456"
      e.hookArticle.title = "Pw2"
      e.next())
    var loaded = app.findHookArticle(a.id).get()
    check loaded.secret == ""  # write-only
    app.save(loaded)
    check setRan
    raw = app.findRecordById("hook_articles", a.id)
    check raw.validatePassword("changed456")
    check not raw.validatePassword("initial123")
    check raw.getString("title") == "Pw2"
    let changedHash = raw.getString("secret")
    check changedHash != initialHash

    # Untouched password: changing another field keeps the same hash.
    app.onRecordUpdate.unbind(setPwId)
    var keepRan = false
    discard app.onHookArticleUpdate(proc (e: HookArticleEvent) =
      keepRan = true
      e.hookArticle.title = "Pw3"
      e.next())
    loaded = app.findHookArticle(a.id).get()
    check loaded.secret == ""
    app.save(loaded)
    check keepRan
    raw = app.findRecordById("hook_articles", a.id)
    check raw.getString("title") == "Pw3"
    check raw.getString("secret") == changedHash
    check raw.validatePassword("changed456")

    # Password set in a hook goes through normal field validation.
    discard app.onHookArticleUpdate(proc (e: HookArticleEvent) =
      e.hookArticle.secret = "ab"
      e.next(),
      id = "shortpw")
    loaded = app.findHookArticle(a.id).get()
    var gotErr = false
    try:
      app.save(loaded)
    except ValidationError as ve:
      gotErr = true
      check ve.errors.hasKey("secret")
      check ve.errors["secret"]["code"].getStr == "validation_min_text_constraint"
    check gotErr
    raw = app.findRecordById("hook_articles", a.id)
    check raw.validatePassword("changed456")

  test "autodate changes in hooks are ignored":
    var a = HookArticle(title: "Auto", slug: "auto1")
    app.save(a)
    let before = app.findRecordById("hook_articles", a.id)
    let createdBefore = before.getString("created")
    let updatedBefore = before.getString("updated")
    check createdBefore.len == 24
    check updatedBefore.len == 24

    let past = parsePbDate("2000-01-01 00:00:00.000Z")
    var ran = false
    discard app.onHookArticleUpdate(proc (e: HookArticleEvent) =
      ran = true
      e.hookArticle.created = past
      e.hookArticle.updated = past
      e.hookArticle.title = "Auto Changed"
      e.next())

    var loaded = app.findHookArticle(a.id).get()
    app.save(loaded)
    check ran
    let after = app.findRecordById("hook_articles", a.id)
    check after.getString("title") == "Auto Changed"
    check after.getString("created") == createdBefore
    check after.getString("updated") != "2000-01-01 00:00:00.000Z"

  test "json, seq/select and geoPoint field changes are written back":
    var afterNextMetaOk, afterNextTagsOk = false
    discard app.onHookArticleCreate(proc (e: HookArticleEvent) =
      e.hookArticle.body = "from-hook"
      e.hookArticle.meta = %*{"nested": [1, "two"], "ok": true}
      e.hookArticle.tags = @["a", "c"]
      e.hookArticle.location = GeoPoint(lon: 12.5, lat: -34.25)
      e.next()
      afterNextMetaOk = e.hookArticle.meta["nested"][1].getStr == "two"
      afterNextTagsOk = e.hookArticle.tags == @["a", "c"])

    var a = HookArticle(title: "Fields", slug: "fields1")
    app.save(a)
    check afterNextMetaOk
    check afterNextTagsOk
    let stored = app.findHookArticle(a.id).get()
    check stored.body == "from-hook"
    check stored.meta == %*{"nested": [1, "two"], "ok": true}
    check stored.tags == @["a", "c"]
    check stored.location.lon == 12.5
    check stored.location.lat == -34.25

  test "priority ordering and id: duplicate id replaces, unbind removes typed handler":
    var calls: seq[string] = @[]
    let id1 = app.onHookArticleCreate(proc (e: HookArticleEvent) =
      calls.add "A"
      e.next(), id = "same")
    check id1 == "same"
    let id2 = app.onHookArticleCreate(proc (e: HookArticleEvent) =
      calls.add "B"
      e.next(), id = "same")
    check id2 == "same"

    var a = HookArticle(title: "One", slug: "id1")
    app.save(a)
    check calls == @["B"]

    # Typed priorities: lower runs first, regardless of registration order.
    var orderCalls: seq[string] = @[]
    discard app.onHookArticleUpdate(proc (e: HookArticleEvent) =
      orderCalls.add "late"
      e.next(), priority = 10)
    discard app.onHookArticleUpdate(proc (e: HookArticleEvent) =
      orderCalls.add "early"
      e.next(), priority = -5)
    var loaded = app.findHookArticle(a.id).get()
    loaded.title = "Two"
    app.save(loaded)
    check orderCalls == @["early", "late"]

    # Unbind through the untyped hook removes the typed handler.
    var removedCalls = 0
    let remId = app.onHookArticleCreate(proc (e: HookArticleEvent) =
      inc removedCalls
      e.next(), id = "to-remove")
    check remId == "to-remove"
    app.onRecordCreate.unbind(remId)
    calls.setLen(0)
    var b = HookArticle(title: "Two", slug: "id2")
    app.save(b)
    check calls == @["B"]
    check removedCalls == 0

# ---------------------------------------------------------------------------
# Request hooks: auth context, base event, forbiddenError

suite "dsl typed hooks: requests":
  const dir = "tmp/test_dsl_hooks_requests"
  var app: App

  setup:
    app = newHooksTestApp(dir)

  teardown:
    app.close()
    removeDir(dir)

  test "auth with password, e.auth in request hooks, nil for guests/model hooks and e.base":
    var modelArticleAuthNil, modelUserAuthNil, modelBaseOk = false
    discard app.onHookArticleCreate(proc (e: HookArticleEvent) =
      modelArticleAuthNil = e.auth.isNil
      modelBaseOk = (e.base of RecordEvent) and
        e.base.record.collection.name == "hook_articles"
      e.next())
    discard app.onHookUserCreate(proc (e: HookUserEvent) =
      modelUserAuthNil = e.auth.isNil
      e.next())

    var u = HookUser(email: "alice@example.com", password: "secret123", name: "Alice")
    app.save(u)
    check u.id.len > 0
    check modelUserAuthNil

    var art = HookArticle(title: "Auth Target", slug: "auth1")
    app.save(art)
    check modelArticleAuthNil
    check modelBaseOk

    # AuthRequest fires for auth-with-password through the API.
    var authReqCount = 0
    discard app.onHookUserAuthRequest(proc (e: HookUserAuthRequestEvent) =
      inc authReqCount
      check e.hookUser.id == u.id
      check e.record.id == u.id
      check e.base of RecordAuthRequestEvent
      check e.base.record.id == u.id
      check e.base.authMethod == "password"
      check e.base.token.len > 0
      e.next())

    var res = request(app, "POST", "/api/collections/hook_users/auth-with-password", "",
      """{"identity":"alice@example.com","password":"secret123"}""")
    check res.status == 200
    let authBody = bodyJson(res)
    check authBody["record"]["id"].getStr == u.id
    let token = authBody["token"].getStr
    check token.len > 0
    check authReqCount == 1

    # ViewRequest: guest has e.auth == nil, token request gets the record.
    var viewCount = 0
    var viewAuthIsNil = true
    var viewAuthId = ""
    var viewBaseOk = true
    discard app.onHookArticleViewRequest(proc (e: HookArticleRequestEvent) =
      inc viewCount
      viewAuthIsNil = e.auth.isNil
      viewAuthId = if e.auth.isNil: "" else: e.auth.id
      if not (e.base of RecordRequestEvent): viewBaseOk = false
      if e.base.collection.name != "hook_articles": viewBaseOk = false
      if e.base.record.id != e.hookArticle.id: viewBaseOk = false
      if e.hookArticle.id != art.id or e.record.id != art.id: viewBaseOk = false
      e.next())

    res = request(app, "GET", "/api/collections/hook_articles/records/" & art.id)
    check res.status == 200
    check viewCount == 1
    check viewAuthIsNil
    check viewAuthId == ""
    check viewBaseOk

    res = request(app, "GET", "/api/collections/hook_articles/records/" & art.id, token)
    check res.status == 200
    check viewCount == 2
    check not viewAuthIsNil
    check viewAuthId == u.id
    check viewBaseOk

    # CreateRequest: guest and authenticated requests.
    var createReqCount = 0
    var createReqAuthNil = true
    var createReqAuthId = ""
    var createReqBaseOk = true
    discard app.onHookArticleCreateRequest(proc (e: HookArticleRequestEvent) =
      inc createReqCount
      createReqAuthNil = e.auth.isNil
      createReqAuthId = if e.auth.isNil: "" else: e.auth.id
      if not (e.base of RecordRequestEvent): createReqBaseOk = false
      if e.base.record.collection.name != "hook_articles": createReqBaseOk = false
      e.next())

    res = request(app, "POST", "/api/collections/hook_articles/records", "",
      """{"title":"GuestMade","slug":"guest1"}""")
    check res.status == 200
    check createReqCount == 1
    check createReqAuthNil
    check createReqAuthId == ""
    check createReqBaseOk

    res = request(app, "POST", "/api/collections/hook_articles/records", token,
      """{"title":"AuthMade","slug":"authmade1"}""")
    check res.status == 200
    check createReqCount == 2
    check not createReqAuthNil
    check createReqAuthId == u.id
    check createReqBaseOk

    # UpdateRequest and DeleteRequest also get the authenticated record.
    var updateReqAuthId = ""
    discard app.onHookArticleUpdateRequest(proc (e: HookArticleRequestEvent) =
      updateReqAuthId = if e.auth.isNil: "" else: e.auth.id
      e.next())
    res = request(app, "PATCH", "/api/collections/hook_articles/records/" & art.id,
      token, """{"title":"Auth Target Updated"}""")
    check res.status == 200
    check updateReqAuthId == u.id

    var deleteReqAuthId = ""
    discard app.onHookArticleDeleteRequest(proc (e: HookArticleRequestEvent) =
      deleteReqAuthId = if e.auth.isNil: "" else: e.auth.id
      e.next())
    res = request(app, "DELETE", "/api/collections/hook_articles/records/" & art.id, token)
    check res.status == 204
    check deleteReqAuthId == u.id

  test "forbiddenError in CreateRequest gives 403 and no record":
    var called = false
    var modelCreateCalls = 0
    discard app.onHookArticleCreate(proc (e: HookArticleEvent) =
      inc modelCreateCalls
      e.next())
    discard app.onHookArticleCreateRequest(proc (e: HookArticleRequestEvent) =
      called = true
      raise forbiddenError("login first"))

    let before = app.findHookArticles().len
    let res = request(app, "POST", "/api/collections/hook_articles/records", "",
      """{"title":"Blocked","slug":"blocked1"}""")
    check res.status == 403
    check bodyJson(res)["message"].getStr.toLowerAscii == "login first."
    check called
    check modelCreateCalls == 0
    check app.findHookArticles().len == before
    check app.findHookArticles().len == 0

# ---------------------------------------------------------------------------
# Compile-time: hooks = false, reserved accessor name

suite "dsl typed hooks: compile-time":
  test "hooks = false generates no binders":
    let cmd = "nim check --hints:off --warnings:off --path:src " &
              "tests/dsl_errors/hooks_nohooks.nim"
    let (output, exitCode) = execCmdEx(cmd)
    check exitCode != 0
    check "undeclared routine" in output
    check "onNoHookCreate" in output

  test "reserved accessor type name is rejected with message and line":
    let cmd = "nim check --hints:off --warnings:off --path:src " &
              "tests/dsl_errors/hooks_reserved_app.nim"
    let (output, exitCode) = execCmdEx(cmd)
    check exitCode != 0
    check "collection \"reserved_type\"" in output
    check "the typed hook accessor would be `e.app`" in output
    check "dsl_errors/hooks_reserved_app.nim(3," in output
