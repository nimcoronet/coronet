import std/[unittest, json, tables, times]
import coronet/core/[types, tokens, fields]
import coronet/tools/security

proc testTokenOptions(): JsonNode =
  %*{
    "authToken": {"secret": "auth-secret", "duration": 111},
    "fileToken": {"secret": "file-secret", "duration": 222},
    "verificationToken": {"secret": "verification-secret", "duration": 333},
    "passwordResetToken": {"secret": "password-reset-secret", "duration": 444},
    "emailChangeToken": {"secret": "email-change-secret", "duration": 555}
  }

proc addCollection(app: App, id, name, kind: string, options: JsonNode = nil) =
  let c = Collection(id: id, name: name, kind: kind,
                     authOptions: if options.isNil: newJObject() else: options)
  c.fields = @[Field(newTextFieldId()), Field(TextField(name: "tokenKey", hidden: true)),
               Field(EmailField(name: "email")), Field(TextField(name: "name"))]
  app.collectionsById[id] = c

proc findCollection(app: App, id: string): Collection =
  app.collectionsById[id]

proc newTestApp(): App =
  result = App()
  result.db = openDb(":memory:")
  result.collectionsById = initTable[string, Collection]()

proc setupAuth(app: App, collectionId = "users_id", collectionName = "users",
               recordId = "rec1234567890ab", tokenKey = "record-token-key",
               email = "user@example.com"): Record =
  addCollection(app, collectionId, collectionName, CollectionTypeAuth, testTokenOptions())
  let c = app.findCollection(collectionId)
  app.db.execScript(
    "CREATE TABLE " & quoteIdent(collectionName) &
    " (id TEXT PRIMARY KEY, tokenKey TEXT, email TEXT, name TEXT);")
  discard app.db.exec(
    "INSERT INTO " & quoteIdent(collectionName) &
    " (id, tokenKey, email, name) VALUES (?, ?, ?, ?)",
    dbValue(recordId), dbValue(tokenKey), dbValue(email), dbValue("Alice"))
  result = Record(collection: c,
    data: %*{"id": recordId, "tokenKey": tokenKey, "email": email, "name": "Alice"},
    isNew: false)

proc expOf(token: string): int64 =
  let claims = parseUnverifiedJwt(token)
  claims["exp"].getBiggestInt().int64

suite "tokens: creation and claims":
  test "newAuthToken claims and verification":
    let app = newTestApp()
    defer: close(app.db)
    let r = setupAuth(app)
    let before = getTime().toUnix()
    let token = newAuthToken(app, r)
    let after = getTime().toUnix()

    let claims = parseUnverifiedJwt(token)
    check claims["type"].getStr == TokenTypeAuth
    check claims["id"].getStr == "rec1234567890ab"
    check claims["collectionId"].getStr == "users_id"
    check claims["refreshable"].getBool == true
    let exp = claims["exp"].getBiggestInt().int64
    check exp >= before + 111 - 2 and exp <= after + 111 + 2

    # verify signature and lookup
    let found = findRecordByToken(app, token)
    check found != nil
    check found.id == "rec1234567890ab"
    check found.collection.id == "users_id"
    check found.data["tokenKey"].getStr == "record-token-key"
    check found.data["email"].getStr == "user@example.com"
    check found.data["name"].getStr == "Alice"

    # explicit token type filter
    check findRecordByToken(app, token, TokenTypeAuth) != nil
    check findRecordByToken(app, token, TokenTypeAuth, TokenTypeFile) != nil
    check findRecordByToken(app, token, TokenTypeFile) == nil
    check findRecordByToken(app, token, TokenTypeVerification) == nil

  test "newStaticAuthToken uses custom duration and falls back to collection duration":
    let app = newTestApp()
    defer: close(app.db)
    let r = setupAuth(app)

    let now = getTime().toUnix()
    let tCustom = newStaticAuthToken(app, r, 200)
    check parseUnverifiedJwt(tCustom)["refreshable"].getBool == false
    let expCustom = expOf(tCustom)
    check expCustom >= now + 200 - 2 and expCustom <= now + 200 + 2

    for d in [-100'i64, 0'i64]:
      let t = newStaticAuthToken(app, r, d)
      check parseUnverifiedJwt(t)["refreshable"].getBool == false
      let exp = expOf(t)
      check exp >= now + 111 - 2 and exp <= now + 111 + 2

  test "verification, password reset, email change and file tokens":
    let app = newTestApp()
    defer: close(app.db)
    let r = setupAuth(app)
    let now = getTime().toUnix()

    let vToken = newVerificationToken(app, r)
    let vClaims = parseUnverifiedJwt(vToken)
    check vClaims["type"].getStr == TokenTypeVerification
    check vClaims["id"].getStr == "rec1234567890ab"
    check vClaims["collectionId"].getStr == "users_id"
    check vClaims["email"].getStr == "user@example.com"
    check not vClaims.hasKey("newEmail")
    let vExp = expOf(vToken)
    check vExp >= now + 333 - 2 and vExp <= now + 333 + 2
    check findRecordByToken(app, vToken, TokenTypeVerification) != nil
    check findRecordByToken(app, vToken) != nil

    let pToken = newPasswordResetToken(app, r)
    let pClaims = parseUnverifiedJwt(pToken)
    check pClaims["type"].getStr == TokenTypePasswordReset
    check pClaims["email"].getStr == "user@example.com"
    let pExp = expOf(pToken)
    check pExp >= now + 444 - 2 and pExp <= now + 444 + 2
    check findRecordByToken(app, pToken, TokenTypePasswordReset) != nil

    let eToken = newEmailChangeToken(app, r, "new@example.com")
    let eClaims = parseUnverifiedJwt(eToken)
    check eClaims["type"].getStr == TokenTypeEmailChange
    check eClaims["email"].getStr == "user@example.com"
    check eClaims["newEmail"].getStr == "new@example.com"
    let eExp = expOf(eToken)
    check eExp >= now + 555 - 2 and eExp <= now + 555 + 2
    check findRecordByToken(app, eToken, TokenTypeEmailChange) != nil

    let fToken = newFileToken(app, r)
    let fClaims = parseUnverifiedJwt(fToken)
    check fClaims["type"].getStr == TokenTypeFile
    check fClaims["id"].getStr == "rec1234567890ab"
    check fClaims["collectionId"].getStr == "users_id"
    check not fClaims.hasKey("email")
    let fExp = expOf(fToken)
    check fExp >= now + 222 - 2 and fExp <= now + 222 + 2
    check findRecordByToken(app, fToken, TokenTypeFile) != nil

  test "token creation errors":
    let app = newTestApp()
    defer: close(app.db)

    # non-auth collection
    addCollection(app, "base_id", "items", CollectionTypeBase, testTokenOptions())
    let baseCol = app.findCollection("base_id")
    let baseRecord = Record(collection: baseCol,
      data: %*{"id": "item1234567890a", "tokenKey": "abc"})
    expect ValueError:
      discard newAuthToken(app, baseRecord)
    expect ValueError:
      discard newFileToken(app, baseRecord)
    try:
      discard newAuthToken(app, baseRecord)
    except ValueError as e:
      check e.msg == "not an auth collection record"

    # missing signing key (tokenKey empty + secret empty)
    addCollection(app, "empty_id", "emptyauth", CollectionTypeAuth,
      %*{"authToken": {"secret": "", "duration": 100}})
    let emptyCol = app.findCollection("empty_id")
    let emptyRecord = Record(collection: emptyCol, data: %*{"id": "a1234567890abcd"})
    try:
      discard newAuthToken(app, emptyRecord)
      doAssert false, "expected missing signing key error"
    except ValueError as e:
      check e.msg == "missing or invalid signing key"
    try:
      discard newFileToken(app, emptyRecord)
      doAssert false, "expected missing signing key error"
    except ValueError as e:
      check e.msg == "missing or invalid signing key"

  test "signing key is record tokenKey concatenated with collection secret":
    let app = newTestApp()
    defer: close(app.db)
    let r = setupAuth(app, tokenKey = "XYZ")
    let token = newAuthToken(app, r)
    expect JwtError:
      discard parseJwt(token, "XYZwrong-secret")
    let verified = parseJwt(token, "XYZ" & "auth-secret")
    check verified["id"].getStr == "rec1234567890ab"

suite "tokens: lookup failures":
  test "invalid tokens return nil":
    let app = newTestApp()
    defer: close(app.db)
    let r = setupAuth(app)
    let token = newAuthToken(app, r)

    check findRecordByToken(app, "") == nil
    check findRecordByToken(app, "not-a-jwt") == nil
    check findRecordByToken(app, "a.b.c") == nil

    # tampered token
    # Flip a character in the middle of the signature: the last base64url
    # character of a 32-byte signature carries 2 padding bits, so changing
    # only those (e.g. 'B' -> 'A') can decode to the same bytes.
    var tampered = token
    let mid = tampered.len - 10
    tampered[mid] = if tampered[mid] == 'A': 'Q' else: 'A'
    check findRecordByToken(app, tampered) == nil

    # signed with wrong key
    let claims = parseUnverifiedJwt(token)
    let wrongKeyToken = newJwt(claims, "wrong-key", 100)
    check findRecordByToken(app, wrongKeyToken) == nil

    # expired token signed with correct key
    var expiredClaims = newJObject()
    expiredClaims["type"] = %TokenTypeAuth
    expiredClaims["id"] = %"rec1234567890ab"
    expiredClaims["collectionId"] = %"users_id"
    let expiredToken = newJwt(expiredClaims, "record-token-key" & "auth-secret", -10)
    check findRecordByToken(app, expiredToken) == nil

  test "missing or invalid claims return nil":
    let app = newTestApp()
    defer: close(app.db)
    discard setupAuth(app)
    let key = "record-token-key" & "auth-secret"

    let missingId = newJwt(%*{"type": "auth", "collectionId": "users_id"}, key, 100)
    check findRecordByToken(app, missingId) == nil
    let missingCollection = newJwt(%*{"type": "auth", "id": "rec1234567890ab"}, key, 100)
    check findRecordByToken(app, missingCollection) == nil
    let missingType = newJwt(%*{"id": "rec1234567890ab", "collectionId": "users_id"}, key, 100)
    check findRecordByToken(app, missingType) == nil
    let emptyId = newJwt(%*{"type": "auth", "id": "", "collectionId": "users_id"}, key, 100)
    check findRecordByToken(app, emptyId) == nil

    # unknown collection
    let unknownCol = newJwt(%*{
      "type": "auth", "id": "rec1234567890ab", "collectionId": "missing_id"}, key, 100)
    check findRecordByToken(app, unknownCol) == nil

    # unknown record
    let unknownRec = newJwt(%*{
      "type": "auth", "id": "missing_record", "collectionId": "users_id"}, key, 100)
    check findRecordByToken(app, unknownRec) == nil

    # unknown token type
    let unknownType = newJwt(%*{
      "type": "weird", "id": "rec1234567890ab", "collectionId": "users_id"}, key, 100)
    check findRecordByToken(app, unknownType) == nil

  test "non-auth collection and tokenKey invalidation":
    let app = newTestApp()
    defer: close(app.db)
    let r = setupAuth(app)

    # create token, then change record tokenKey in DB -> invalid
    let token = newAuthToken(app, r)
    check findRecordByToken(app, token) != nil
    discard app.db.exec("UPDATE users SET tokenKey = ? WHERE id = ?",
      dbValue("new-token-key"), dbValue("rec1234567890ab"))
    check findRecordByToken(app, token) == nil

    # non-auth collection with matching record in DB
    addCollection(app, "base_col", "base_table", CollectionTypeBase, testTokenOptions())
    app.db.execScript("CREATE TABLE base_table (id TEXT PRIMARY KEY, tokenKey TEXT);")
    discard app.db.exec("INSERT INTO base_table (id, tokenKey) VALUES (?, ?)",
      dbValue("base12345678901"), dbValue("tk"))
    let nonAuthToken = newJwt(%*{
      "type": "auth", "id": "base12345678901", "collectionId": "base_col"},
      "tk" & "auth-secret", 100)
    check findRecordByToken(app, nonAuthToken) == nil
