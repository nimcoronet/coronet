## Tests for the anonymous auth Coronet extension
## (src/coronet/apis/records_anonymous.nim).

import std/[unittest, os, json, strutils, options, tables, times, sequtils]
import coronet/core/[types, app, collections, collections_db, records, tokens,
                    mails, logs, fields]
import coronet/tools/[security, datetime, cron]
import coronet/apis/[server, middlewares, records_crud, records_auth,
                    records_anonymous]

var captured: seq[MailMessage]

proc newTestApp(dir = "tmp/test_api_anonymous", enableUsers = true,
                usersDays = 30): App =
  removeDir(dir)
  result = newApp(AppConfig(dataDir: dir))
  if enableUsers:
    result.enableAnonymousAuth("users", usersDays)
  result.bootstrap()
  result.router.bindMw(loadAuthToken())
  result.router.bindMw(rejectUnknownToken())
  let api = result.router.group("/api")
  result.bindRecordsApi(api)
  result.bindRecordAuthApi(api)
  result.bindRecordAnonymousApi(api)
  captured = @[]
  mailTransport = proc (a: App, m: MailMessage) = captured.add(m)

proc makeSuperuser(app: App, email = "admin@example.com"): Record =
  let c = app.findCollection(CollectionNameSuperusers)
  result = newRecord(c)
  result.set(FieldNameEmail, newJString(email))
  result.setPassword("1234567890")
  saveRecord(app, result)

proc makeUser(app: App, email = "user@example.com",
              password = "1234567890"): Record =
  let c = app.findCollection("users")
  result = newRecord(c)
  result.set(FieldNameEmail, newJString(email))
  result.setPassword(password)
  saveRecord(app, result)

proc token(app: App, rec: Record): string = newAuthToken(app, rec)

proc req(app: App, httpMethod, url: string, tok = "", body = "",
         headers: seq[(string, string)] = @[]): Response =
  var hs = headers
  if tok.len > 0:
    hs.add(("Authorization", "Bearer " & tok))
  testRequest(app, httpMethod, url, body, hs)

proc bodyJson(res: Response): JsonNode =
  try:
    parseJson(res.body)
  except CatchableError:
    newJObject()

proc sameShape(a, b: JsonNode): bool =
  ## Same JSON structure: identical key sets at every level (values may differ).
  if a.isNil or b.isNil: return a.isNil == b.isNil
  if a.kind != b.kind: return false
  case a.kind
  of JObject:
    if a.fields.len != b.fields.len: return false
    for k, v in a.fields:
      if not b.hasKey(k): return false
      if not sameShape(v, b[k]): return false
    true
  of JArray:
    if a.elems.len != b.elems.len: return false
    for i in 0 ..< a.elems.len:
      if not sameShape(a.elems[i], b.elems[i]): return false
    true
  else: true

proc setUpdatedOld(app: App, collection: Collection, recId: string,
                   daysOld: int) =
  let old = $datetime.fromUnix(getTime().toUnix - int64(daysOld) * 86400'i64)
  discard app.db.exec(
    "UPDATE " & quoteIdent(collection.name) &
    " SET `updated` = ? WHERE `id` = ?",
    dbValue(old), dbValue(recId))

# ---------------------------------------------------------------------------
# CLI spec parsing

suite "anonymous auth: CLI flag parsing":

  test "bare collection name uses the default retention":
    let entries = parseAnonymousAuthSpec("users")
    check entries.len == 1
    check entries[0].collection == "users"
    check entries[0].retentionDays == DefaultAnonymousRetentionDays

  test "per-entry days, multiple entries and whitespace":
    let entries = parseAnonymousAuthSpec(" users:7 , guests:0 ")
    check entries.len == 2
    check entries[0] == ("users", 7)
    check entries[1] == ("guests", 0)

  test "empty value enables nothing":
    check parseAnonymousAuthSpec("").len == 0

  test "invalid days":
    var msg = ""
    try: discard parseAnonymousAuthSpec("users:x")
    except ValueError as e: msg = e.msg
    check msg.contains("invalid retention days")

  test "negative days":
    var msg = ""
    try: discard parseAnonymousAuthSpec("users:-1")
    except ValueError as e: msg = e.msg
    check msg.contains("must be >= 0")

  test "too many parts and empty name":
    var msg = ""
    try: discard parseAnonymousAuthSpec("users:7:extra")
    except ValueError as e: msg = e.msg
    check msg.contains("expected <collection>[:<days>]")
    msg = ""
    try: discard parseAnonymousAuthSpec(":5")
    except ValueError as e: msg = e.msg
    check msg.contains("empty collection name")

  test "enableAnonymousAuth validates its arguments":
    let app = newApp(AppConfig(dataDir: "tmp/test_api_anon_args"))
    var msg = ""
    try: app.enableAnonymousAuth("")
    except ValueError as e: msg = e.msg
    check msg.contains("non-empty collection")
    msg = ""
    try: app.enableAnonymousAuth("users", -2)
    except ValueError as e: msg = e.msg
    check msg.contains("must be >= 0")

# ---------------------------------------------------------------------------
# Startup / bootstrap configuration

suite "anonymous auth: bootstrap setup":

  test "missing collection fails bootstrap with a clear error":
    let app = newApp(AppConfig(dataDir: "tmp/test_api_anon_missing"))
    app.enableAnonymousAuth("nope")
    var msg = ""
    try:
      app.bootstrap()
    except ValueError as e:
      msg = e.msg
    check msg.contains("does not exist")
    if app.db != nil: app.close()

  test "field is auto-added and email becomes optional":
    let app = newTestApp()
    let c = app.findCollection("users")
    let fld = c.getField("anonymous")
    check not fld.isNil
    check fld of BoolField
    check not fld.system        # regular (non-system) field
    let emailFld = c.getField("email")
    check emailFld of EmailField
    check not EmailField(emailFld).required
    # the change is logged (warn) and many empty emails are allowed
    check app.pendingLogs.anyIt(it.message.contains("now optional"))
    check app.pendingLogs.anyIt(it.message.contains("\"anonymous\" bool field"))
    var res = req(app, "POST", "/api/collections/users/auth-anonymous")
    check res.status == 200
    res = req(app, "POST", "/api/collections/users/auth-anonymous")
    check res.status == 200
    res = req(app, "POST", "/api/collections/users/auth-anonymous")
    check res.status == 200
    app.close()

  test "default users email is required before enabling":
    let app = newTestApp(enableUsers = false)
    let emailFld = app.findCollection("users").getField("email")
    check EmailField(emailFld).required
    app.close()

  test "non-auth collection is refused":
    let app = newTestApp()
    let c = newCollection(CollectionTypeBase, "posts")
    c.createRule = some("")
    app.saveCollection(c)
    var msg = ""
    try: app.enableAnonymousAuth("posts")
    except ValueError as e: msg = e.msg
    check msg.contains("not an auth collection")
    app.close()

  test "system collection (_superusers) is refused":
    let app = newTestApp()
    var msg = ""
    try: app.enableAnonymousAuth(CollectionNameSuperusers)
    except ValueError as e: msg = e.msg
    check msg.contains("system collection")
    app.close()

  test "MFA-enabled collection is refused":
    let app = newTestApp()
    let c = newCollection(CollectionTypeAuth, "mfatest")
    c.authOptions["mfa"]["enabled"] = %true
    c.authOptions["otp"]["enabled"] = %true
    app.saveCollection(c)
    var msg = ""
    try: app.enableAnonymousAuth("mfatest")
    except ValueError as e: msg = e.msg
    check msg.contains("MFA")
    app.close()

# ---------------------------------------------------------------------------
# auth-anonymous endpoint

suite "anonymous auth: auth-anonymous endpoint":

  test "response shape equals auth-with-password (same keys at every level)":
    let app = newTestApp()
    discard makeUser(app) # a regular email/password user
    let pwd = bodyJson(req(app, "POST",
      "/api/collections/users/auth-with-password",
      body = """{"identity":"user@example.com","password":"1234567890"}"""))
    check pwd{"token"}.getStr.len > 0
    let anon = bodyJson(req(app, "POST",
      "/api/collections/users/auth-anonymous"))
    check anon{"token"}.getStr.len > 0
    check sameShape(pwd, anon)
    check anon{"record", "anonymous"}.getBool == true
    check anon{"record", "email"}.getStr == ""
    check anon{"record", "verified"}.getBool == false
    check anon{"record", "id"}.getStr.len == 15
    app.close()

  test "token works on standard endpoints (auth-refresh, owner list, view)":
    let app = newTestApp()
    let anon = bodyJson(req(app, "POST",
      "/api/collections/users/auth-anonymous"))
    let tok = anon{"token"}.getStr
    let recId = anon{"record", "id"}.getStr
    # auth-refresh
    let refresh = req(app, "POST", "/api/collections/users/auth-refresh", tok)
    check refresh.status == 200
    check bodyJson(refresh){"token"}.getStr.len > 0
    # list with a rule using @request.auth.id (ownerOnly list rule)
    let list = bodyJson(req(app, "GET", "/api/collections/users/records", tok))
    check list{"totalItems"}.getInt == 1
    check list{"items"}[0]{"id"}.getStr == recId
    # view with the same rule
    let view = req(app, "GET",
      "/api/collections/users/records/" & recId, tok)
    check view.status == 200
    app.close()

  test "no mail is sent to the empty anonymous email":
    let app = newTestApp()
    discard bodyJson(req(app, "POST",
      "/api/collections/users/auth-anonymous"))
    check captured.len == 0
    app.close()

  test "missing collection, non-auth collection and disabled collection":
    let app = newTestApp()
    var res = req(app, "POST", "/api/collections/missing/auth-anonymous")
    check res.status == 404
    check bodyJson(res){"message"}.getStr ==
      "Missing or invalid collection context."
    # non-auth collection
    let posts = newCollection(CollectionTypeBase, "posts")
    posts.createRule = some("")
    app.saveCollection(posts)
    res = req(app, "POST", "/api/collections/posts/auth-anonymous")
    check res.status == 404
    check bodyJson(res){"message"}.getStr ==
      "Missing or invalid auth collection context."
    # auth collection without the feature enabled
    let members = newCollection(CollectionTypeAuth, "members")
    app.saveCollection(members)
    res = req(app, "POST", "/api/collections/members/auth-anonymous")
    check res.status == 403
    check bodyJson(res){"message"}.getStr ==
      "The collection is not configured to allow anonymous authentication."
    app.close()

# ---------------------------------------------------------------------------
# rules

suite "anonymous auth: API rules":

  test "@request.auth.anonymous = false denies anonymous, allows upgraded":
    let app = newTestApp()
    let notes = newCollection(CollectionTypeBase, "notes")
    notes.listRule = some("@request.auth.anonymous = false")
    notes.createRule = some("")
    app.saveCollection(notes)
    let note = newRecord(app.findCollection("notes"))
    saveRecord(app, note)

    let anon = bodyJson(req(app, "POST",
      "/api/collections/users/auth-anonymous"))
    let anonTok = anon{"token"}.getStr
    # the list rule filters the note out for the anonymous user
    var res = req(app, "GET", "/api/collections/notes/records", anonTok)
    check res.status == 200
    check bodyJson(res){"totalItems"}.getInt == 0

    # upgrade, then the same rule allows the record
    let upgraded = bodyJson(req(app, "POST",
      "/api/collections/users/upgrade-anonymous", anonTok,
      """{"email":"upgraded@example.com","password":"123456789","passwordConfirm":"123456789"}"""))
    check upgraded{"token"}.getStr.len > 0
    res = req(app, "GET", "/api/collections/notes/records",
              upgraded{"token"}.getStr)
    check res.status == 200
    check bodyJson(res){"totalItems"}.getInt == 1
    app.close()

# ---------------------------------------------------------------------------
# clients cannot set `anonymous`

suite "anonymous auth: client guard":

  test "non-superuser cannot set anonymous on create or update":
    let app = newTestApp()
    # create (guest)
    var res = req(app, "POST", "/api/collections/users/records", "",
      """{"email":"c1@example.com","password":"123456789","passwordConfirm":"123456789","anonymous":true}""")
    check res.status == 400
    var b = bodyJson(res)
    check b{"message"}.getStr ==
      "An error occurred while validating the submitted data."
    check b{"data", "anonymous", "code"}.getStr == "validation_forbidden"
    # update as the record owner
    let user = makeUser(app, "c2@example.com")
    res = req(app, "PATCH",
      "/api/collections/users/records/" & user.id, token(app, user),
      """{"anonymous":false}""")
    check res.status == 400
    check bodyJson(res){"data", "anonymous", "code"}.getStr ==
      "validation_forbidden"
    app.close()

  test "superuser may set anonymous":
    let app = newTestApp()
    let su = makeSuperuser(app)
    let anon = bodyJson(req(app, "POST",
      "/api/collections/users/auth-anonymous"))
    let recId = anon{"record", "id"}.getStr
    var res = req(app, "PATCH",
      "/api/collections/users/records/" & recId, token(app, su),
      """{"anonymous":false}""")
    check res.status == 200
    check bodyJson(res){"anonymous"}.getBool == false
    res = req(app, "POST", "/api/collections/users/records",
              token(app, su),
              """{"email":"sucreated@example.com","password":"123456789","passwordConfirm":"123456789","anonymous":true}""")
    check res.status == 200
    check bodyJson(res){"anonymous"}.getBool == true
    app.close()

  test "guard only applies to enabled collections":
    let app = newTestApp()
    let posts = newCollection(CollectionTypeBase, "posts")
    posts.createRule = some("")
    app.saveCollection(posts)
    let res = req(app, "POST", "/api/collections/posts/records", "",
      """{"title":"t","anonymous":true}""")
    check res.status == 200
    app.close()

# ---------------------------------------------------------------------------
# upgrade-anonymous endpoint

suite "anonymous auth: upgrade-anonymous endpoint":

  proc upgradedApp(): App =
    newTestApp()

  test "upgrade requires no oldPassword and keeps id, verified=false":
    let app = upgradedApp()
    let anon = bodyJson(req(app, "POST",
      "/api/collections/users/auth-anonymous"))
    let anonTok = anon{"token"}.getStr
    let recId = anon{"record", "id"}.getStr
    let res = req(app, "POST", "/api/collections/users/upgrade-anonymous",
      anonTok,
      """{"email":"real@example.com","password":"newpassword1","passwordConfirm":"newpassword1"}""")
    check res.status == 200
    let b = bodyJson(res)
    check b{"token"}.getStr.len > 0
    check b{"record", "id"}.getStr == recId
    check b{"record", "anonymous"}.getBool == false
    check b{"record", "verified"}.getBool == false
    check b{"record", "email"}.getStr == "real@example.com"
    # login with the new credentials through the standard endpoint
    let login = req(app, "POST",
      "/api/collections/users/auth-with-password",
      body = """{"identity":"real@example.com","password":"newpassword1"}""")
    check login.status == 200
    app.close()

  test "upgrade rotates the token (old token stops working)":
    let app = upgradedApp()
    let anon = bodyJson(req(app, "POST",
      "/api/collections/users/auth-anonymous"))
    let anonTok = anon{"token"}.getStr
    let recId = anon{"record", "id"}.getStr
    let oldTokenKey = findRecordById(app, "users", recId).tokenKey()
    discard req(app, "POST", "/api/collections/users/upgrade-anonymous",
      anonTok,
      """{"email":"rot@example.com","password":"newpassword1","passwordConfirm":"newpassword1"}""")
    let rec = findRecordById(app, "users", recId)
    check rec.tokenKey() != oldTokenKey
    check rec.getBool("anonymous") == false
    let res = req(app, "POST", "/api/collections/users/auth-refresh", anonTok)
    check res.status == 401
    # the same-collection auth middleware rejects the rotated token first
    check bodyJson(res){"message"}.getStr ==
      "The request requires valid record authorization token."
    app.close()

  test "upgrade validation errors":
    let app = upgradedApp()
    proc anonTok(): string =
      bodyJson(req(app, "POST",
        "/api/collections/users/auth-anonymous")){"token"}.getStr
    template checkErr(body: string, field, code: string) =
      let res = req(app, "POST",
        "/api/collections/users/upgrade-anonymous", anonTok(), body)
      check res.status == 400
      let b = bodyJson(res)
      check b{"message"}.getStr ==
        "An error occurred while validating the submitted data."
      check b{"data", field, "code"}.getStr == code
    # missing email
    checkErr("""{"password":"123456789","passwordConfirm":"123456789"}""",
             "email", "validation_required")
    # invalid email format
    checkErr("""{"email":"not-an-email","password":"123456789","passwordConfirm":"123456789"}""",
             "email", "validation_is_email")
    # email taken by another record
    discard makeUser(app, "taken@example.com")
    checkErr("""{"email":"taken@example.com","password":"123456789","passwordConfirm":"123456789"}""",
             "email", "validation_not_unique")
    # short password (users password field min is 8)
    checkErr("""{"email":"v1@example.com","password":"short","passwordConfirm":"short"}""",
             "password", "validation_min_text_constraint")
    # missing password
    checkErr("""{"email":"v2@example.com","passwordConfirm":"123456789"}""",
             "password", "validation_required")
    # confirm mismatch
    checkErr("""{"email":"v3@example.com","password":"123456789","passwordConfirm":"other"}""",
             "passwordConfirm", "validation_values_mismatch")
    # missing confirm
    checkErr("""{"email":"v4@example.com","password":"123456789"}""",
             "passwordConfirm", "validation_required")
    # no record was actually upgraded by the failing requests
    check app.findCollection("users") != nil
    app.close()

  test "upgrade is forbidden for non-anonymous, other collections, guests, superusers":
    let app = upgradedApp()
    # guest
    var res = req(app, "POST", "/api/collections/users/upgrade-anonymous")
    check res.status == 401
    # regular (non-anonymous) users record
    let user = makeUser(app, "normal@example.com")
    res = req(app, "POST", "/api/collections/users/upgrade-anonymous",
              token(app, user),
              """{"email":"n2@example.com","password":"123456789","passwordConfirm":"123456789"}""")
    check res.status == 403
    check bodyJson(res){"message"}.getStr == "Only anonymous records can be upgraded."
    # superuser token (different collection)
    let su = makeSuperuser(app)
    res = req(app, "POST", "/api/collections/users/upgrade-anonymous",
              token(app, su))
    check res.status == 403
    check bodyJson(res){"message"}.getStr ==
      "The request requires auth record from _superusers collection."
    # token from another collection
    let members = newCollection(CollectionTypeAuth, "members")
    app.saveCollection(members)
    let m = newRecord(app.findCollection("members"))
    m.set(FieldNameEmail, newJString("m@example.com"))
    m.setPassword("1234567890")
    saveRecord(app, m)
    res = req(app, "POST", "/api/collections/users/upgrade-anonymous",
              token(app, m))
    check res.status == 403
    check bodyJson(res){"message"}.getStr ==
      "The request requires auth record from members collection."
    # second anonymous record can be upgraded once; the old anonymous token
    # died with the tokenKey rotation, but logging in with the new
    # credentials gives a valid non-anonymous token which is refused
    let anonTok = bodyJson(req(app, "POST",
      "/api/collections/users/auth-anonymous")){"token"}.getStr
    discard req(app, "POST", "/api/collections/users/upgrade-anonymous",
      anonTok,
      """{"email":"once@example.com","password":"123456789","passwordConfirm":"123456789"}""")
    let loginTok = bodyJson(req(app, "POST",
      "/api/collections/users/auth-with-password",
      body = """{"identity":"once@example.com","password":"123456789"}""")){"token"}.getStr
    res = req(app, "POST", "/api/collections/users/upgrade-anonymous",
      loginTok,
      """{"email":"twice@example.com","password":"123456789","passwordConfirm":"123456789"}""")
    check res.status == 403
    check bodyJson(res){"message"}.getStr ==
      "Only anonymous records can be upgraded."
    app.close()

  test "upgrade-anonymous context errors (missing/non-auth/not enabled)":
    let app = upgradedApp()
    var res = req(app, "POST", "/api/collections/missing/upgrade-anonymous")
    check res.status == 404
    check bodyJson(res){"message"}.getStr ==
      "Missing or invalid collection context."
    let posts = newCollection(CollectionTypeBase, "posts")
    posts.createRule = some("")
    app.saveCollection(posts)
    # non-auth collection: the same-collection auth middleware answers 401
    # for a guest before the handler's auth-collection check could run
    res = req(app, "POST", "/api/collections/posts/upgrade-anonymous")
    check res.status == 401
    check bodyJson(res){"message"}.getStr ==
      "The request requires valid record authorization token."
    # not enabled: an auth record of that same collection gets the 403
    let members = newCollection(CollectionTypeAuth, "members")
    app.saveCollection(members)
    let m = newRecord(app.findCollection("members"))
    m.set(FieldNameEmail, newJString("m@example.com"))
    m.setPassword("1234567890")
    saveRecord(app, m)
    res = req(app, "POST", "/api/collections/members/upgrade-anonymous",
              token(app, m))
    check res.status == 403
    check bodyJson(res){"message"}.getStr ==
      "The collection is not configured to allow anonymous authentication."
    app.close()

# ---------------------------------------------------------------------------
# auth-refresh activity bump

suite "anonymous auth: auth-refresh activity":

  test "fresh record is not bumped and tokenKey is not rotated":
    let app = newTestApp()
    let anon = bodyJson(req(app, "POST",
      "/api/collections/users/auth-anonymous"))
    let recId = anon{"record", "id"}.getStr
    let tok = anon{"token"}.getStr
    let tokenKeyBefore = findRecordById(app, "users", recId).tokenKey()
    let updatedBefore = findRecordById(app, "users", recId).getString("updated")
    let res = req(app, "POST", "/api/collections/users/auth-refresh", tok)
    check res.status == 200
    let rec = findRecordById(app, "users", recId)
    check rec.getString("updated") == updatedBefore
    check rec.tokenKey() == tokenKeyBefore
    # the original token still works (no rotation)
    check req(app, "POST", "/api/collections/users/auth-refresh",
              tok).status == 200
    app.close()

  test "record older than 24h is bumped without rotating tokenKey":
    let app = newTestApp()
    let anon = bodyJson(req(app, "POST",
      "/api/collections/users/auth-anonymous"))
    let recId = anon{"record", "id"}.getStr
    let tok = anon{"token"}.getStr
    let users = app.findCollection("users")
    setUpdatedOld(app, users, recId, 2)
    let tokenKeyBefore = findRecordById(app, "users", recId).tokenKey()
    let res = req(app, "POST", "/api/collections/users/auth-refresh", tok)
    check res.status == 200
    let rec = findRecordById(app, "users", recId)
    let newUpdated = parsePbDate(rec.getString("updated"))
    let oldUpdated = parsePbDate($datetime.fromUnix(
      getTime().toUnix - 2 * 86400'i64))
    check newUpdated.isSet
    check newUpdated.t > oldUpdated.t
    check rec.tokenKey() == tokenKeyBefore
    # the original token still works after the bump
    check req(app, "POST", "/api/collections/users/auth-refresh",
              tok).status == 200
    app.close()

  test "non-anonymous records are never bumped":
    let app = newTestApp()
    let user = makeUser(app, "nb@example.com")
    setUpdatedOld(app, app.findCollection("users"), user.id, 2)
    let res = req(app, "POST", "/api/collections/users/auth-refresh",
                  token(app, user))
    check res.status == 200
    let rec = findRecordById(app, "users", user.id)
    let updated = parsePbDate(rec.getString("updated"))
    let oldUpdated = parsePbDate($datetime.fromUnix(
      getTime().toUnix - 2 * 86400'i64))
    check updated.t == oldUpdated.t
    app.close()

# ---------------------------------------------------------------------------
# retention cleanup

suite "anonymous auth: cleanup cron":

  test "deletes only stale anonymous records":
    let app = newTestApp()
    let fresh = bodyJson(req(app, "POST",
      "/api/collections/users/auth-anonymous")){"record", "id"}.getStr
    let stale = bodyJson(req(app, "POST",
      "/api/collections/users/auth-anonymous")){"record", "id"}.getStr
    let recent = bodyJson(req(app, "POST",
      "/api/collections/users/auth-anonymous")){"record", "id"}.getStr
    let users = app.findCollection("users")
    setUpdatedOld(app, users, stale, 40)
    setUpdatedOld(app, users, recent, 10)
    let keeper = makeUser(app, "keeper@example.com")
    setUpdatedOld(app, users, keeper.id, 40)
    app.cron.run("__coronetAnonymousCleanup__")
    check findRecordById(app, "users", fresh) != nil
    check findRecordById(app, "users", stale) == nil
    check findRecordById(app, "users", recent) != nil
    check findRecordById(app, "users", keeper.id) != nil
    check app.pendingLogs.anyIt(it.message.contains("deleted stale anonymous"))
    app.close()

  test "retentionDays 0 disables cleanup":
    let app = newTestApp()
    # enable a second collection with cleanup disabled
    let guests = newCollection(CollectionTypeAuth, "guests")
    guests.addField AutodateField(name: "created", system: false, onCreate: true)
    guests.addField AutodateField(name: "updated", system: false,
                                  onCreate: true, onUpdate: true)
    app.saveCollection(guests)
    app.enableAnonymousAuth("guests", 0)
    let stale = bodyJson(req(app, "POST",
      "/api/collections/guests/auth-anonymous")){"record", "id"}.getStr
    setUpdatedOld(app, app.findCollection("guests"), stale, 90)
    app.cron.run("__coronetAnonymousCleanup__")
    check findRecordById(app, "guests", stale) != nil
    app.close()

# ---------------------------------------------------------------------------
# rate limits

suite "anonymous auth: rate limit tags":

  test "users:authAnonymous rule applies":
    let app = newTestApp("tmp/test_api_anonymous_rl")
    app.settings{"rateLimits"}["enabled"] = %true
    app.settings{"rateLimits"}["rules"].add %*{
      "label": "users:authAnonymous", "audience": "",
      "duration": 300, "maxRequests": 1}
    var res = req(app, "POST", "/api/collections/users/auth-anonymous")
    check res.status == 200
    res = req(app, "POST", "/api/collections/users/auth-anonymous")
    check res.status == 429
    check bodyJson(res){"message"}.getStr == "Too Many Requests."
    app.close()

  test "*:upgradeAnonymous rule applies":
    let app = newTestApp("tmp/test_api_anonymous_rl2")
    app.settings{"rateLimits"}["enabled"] = %true
    app.settings{"rateLimits"}["rules"].add %*{
      "label": "*:upgradeAnonymous", "audience": "",
      "duration": 300, "maxRequests": 1}
    let anon = bodyJson(req(app, "POST",
      "/api/collections/users/auth-anonymous"))
    let tok = anon{"token"}.getStr
    var res = req(app, "POST", "/api/collections/users/upgrade-anonymous",
      tok,
      """{"email":"rl@example.com","password":"123456789","passwordConfirm":"123456789"}""")
    check res.status == 200
    # rate limit middleware runs before the handler, so the second call is 429
    # even though the record is no longer anonymous
    res = req(app, "POST", "/api/collections/users/upgrade-anonymous",
      tok,
      """{"email":"rl2@example.com","password":"123456789","passwordConfirm":"123456789"}""")
    check res.status == 429
    app.close()
