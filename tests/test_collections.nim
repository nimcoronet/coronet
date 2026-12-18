import std/[unittest, json, options, tables, strutils, sets]
import nimbase/core/[types, fields, collections, tablesync, collections_db]
import nimbase/db/sqlite

proc newTestApp(): App =
  let db = openDb(":memory:")
  result = App(
    db: db,
    collectionsById: initTable[string, Collection](),
    collectionsByName: initTable[string, Collection](),
    store: initTable[string, JsonNode](),
    onCollectionValidate: newHook[CollectionEvent](),
    onCollectionCreate: newHook[CollectionEvent](),
    onCollectionAfterCreateSuccess: newHook[CollectionEvent](),
    onCollectionUpdate: newHook[CollectionEvent](),
    onCollectionAfterUpdateSuccess: newHook[CollectionEvent](),
    onCollectionDelete: newHook[CollectionEvent](),
    onCollectionAfterDeleteSuccess: newHook[CollectionEvent]()
  )
  createCollectionsTable(db)
  reloadCollections(result)

proc jkeys(node: JsonNode): HashSet[string] =
  result = initHashSet[string]()
  if node.kind == JObject:
    for k, _ in node.pairs: result.incl k

proc expectErrors(app: App, c: Collection, original: Collection,
                  expected: seq[string]): JsonNode =
  try:
    validateCollection(app, c, original)
  except ValidationError as e:
    result = e.errors
    var got: seq[string] = @[]
    for k, _ in result.pairs: got.add k
    check got.len == expected.len
    for k in expected:
      check result.hasKey(k)
    return result
  raise newException(ValueError, "expected ValidationError with keys " & $expected)

proc saveBase(app: App, name: string, fields: varargs[Field]): Collection =
  let c = newCollection("base", name)
  for f in fields: c.fields.add f
  app.saveCollection(c)
  copyCollection(c)

suite "collections model":
  test "generateId and newCollection base":
    let id = generateId()
    check id.len == 15
    for ch in id:
      check ch in {'a'..'z', '0'..'9'}
    check generateId() != generateId()

    let c = newCollection("base", "posts")
    check c.kind == "base"
    check c.name == "posts"
    check c.id == collectionChecksumId("base", "posts")
    check c.id.startsWith("pbc_")
    check c.fields.len == 1
    let f = c.fields[0]
    check f of TextField
    let tf = TextField(f)
    check tf.name == "id"
    check tf.id == "text3208210256"
    check tf.system and tf.primaryKey and tf.required
    check not tf.hidden
    check tf.min == 15 and tf.max == 15
    check tf.pattern == "^[a-z0-9]+$"
    check tf.autogeneratePattern == "[a-z0-9]{15}"
    check c.indexes.len == 0
    check c.listRule.isNone and c.viewRule.isNone and c.createRule.isNone
    check c.updateRule.isNone and c.deleteRule.isNone
    check c.system == false
    let j = collectionToJson(c)
    check jkeys(j) == toHashSet([
      "id", "listRule", "viewRule", "createRule", "updateRule", "deleteRule",
      "name", "type", "fields", "indexes", "created", "updated", "system"])
    check j["type"].str == "base"
    check j["listRule"].kind == JNull

    let unknown = newCollection("unknown", "x")
    check unknown.kind == "base"
    check newCollection("base", "same", "custom_id").id == "custom_id"
    check collectionChecksumId("auth", "_superusers") == "pbc_3142635823"
    check collectionChecksumId("auth", "_mfas") == "pbc_2279338944" or
      collectionChecksumId("base", "_mfas") == "pbc_2279338944"

  test "newCollection auth defaults and JSON shape":
    let c = newCollection("auth", "users")
    check c.kind == "auth"
    check c.fields.len == 6
    var names: seq[string] = @[]
    for f in c.fields: names.add f.name
    check names == @["id", "password", "tokenKey", "email",
                     "emailVisibility", "verified"]
    check c.fields[0].id == "text3208210256"
    check c.fields[1].id == "password901924565"
    check c.fields[2].id == "text2504183744"
    check c.fields[3].id == "email3885137012"
    check c.fields[4].id == "bool1547992806"
    check c.fields[5].id == "bool256245529"
    check PasswordField(c.fields[1]).min == 8
    check PasswordField(c.fields[1]).hidden
    check TextField(c.fields[2]).min == 30
    check TextField(c.fields[2]).max == 60
    check TextField(c.fields[2]).autogeneratePattern == "[a-zA-Z0-9]{50}"
    check c.indexes.len == 2
    check c.indexes[0] == "CREATE UNIQUE INDEX `idx_tokenKey_" & c.id &
      "` ON `users` (`tokenKey`)"
    check c.indexes[1] == "CREATE UNIQUE INDEX `idx_email_" & c.id &
      "` ON `users` (`email`) WHERE `email` != ''"
    check c.authRule == some("")
    check c.manageRule.isNone
    check c.tokenDuration("authToken") == 432000
    check c.tokenDuration("passwordResetToken") == 1800
    check c.tokenDuration("emailChangeToken") == 1800
    check c.tokenDuration("verificationToken") == 86400
    check c.tokenDuration("fileToken") == 180
    for t in ["authToken", "passwordResetToken", "emailChangeToken",
              "verificationToken", "fileToken"]:
      check c.tokenSecret(t).len == 50
    check c.tokenSecret("authToken") != c.tokenSecret("fileToken")
    check c.passwordAuthEnabled
    check c.identityFields() == @["email"]
    check not c.otpEnabled
    check not c.mfaEnabled
    check not c.oauth2Enabled

    let j = collectionToJson(c)
    let expectedTop = toHashSet([
      "id", "listRule", "viewRule", "createRule", "updateRule", "deleteRule",
      "name", "type", "fields", "indexes", "created", "updated", "system",
      "authRule", "manageRule", "authAlert", "oauth2", "passwordAuth", "mfa",
      "otp", "authToken", "passwordResetToken", "emailChangeToken",
      "verificationToken", "fileToken", "verificationTemplate",
      "resetPasswordTemplate", "confirmEmailChangeTemplate"])
    check jkeys(j) == expectedTop
    check j["authRule"].kind == JString and j["authRule"].str == ""
    check j["manageRule"].kind == JNull
    for t in ["authToken", "passwordResetToken", "emailChangeToken",
              "verificationToken", "fileToken"]:
      check jkeys(j[t]) == toHashSet(["duration"])
      check not j[t].hasKey("secret")
    check j["authToken"]["duration"].getInt == 432000
    check jkeys(j["oauth2"]) == toHashSet(["providers", "mappedFields", "enabled"])
    check j["oauth2"]["providers"].kind == JArray
    check j["oauth2"]["providers"].len == 0
    check jkeys(j["oauth2"]["mappedFields"]) ==
      toHashSet(["id", "name", "username", "avatarURL"])
    check j["oauth2"]["enabled"].bval == false
    check jkeys(j["passwordAuth"]) == toHashSet(["enabled", "identityFields"])
    check j["passwordAuth"]["identityFields"][0].str == "email"
    check jkeys(j["mfa"]) == toHashSet(["enabled", "duration", "rule"])
    check j["mfa"]["duration"].getInt == 600
    check jkeys(j["otp"]) == toHashSet(["enabled", "duration", "length", "emailTemplate"])
    check j["otp"]["duration"].getInt == 180
    check j["otp"]["length"].getInt == 8
    check j["authAlert"]["emailTemplate"]["subject"].str == "Login from a new location"
    check "Thank you for joining us" in
      j["verificationTemplate"]["body"].str
    check j["verificationTemplate"]["subject"].str == "Verify your {APP_NAME} email"
    check j["resetPasswordTemplate"]["subject"].str == "Reset your {APP_NAME} password"
    check j["confirmEmailChangeTemplate"]["subject"].str ==
      "Confirm your {APP_NAME} new email address"

    # includeSecrets exposes real secrets and oauth clientSecret
    c.authOptions["oauth2"]["providers"] = %*[
      {"name": "gitlab", "clientId": "cid", "clientSecret": "csecret"}
    ]
    let publicJ = collectionToJson(c)
    check not publicJ["oauth2"]["providers"][0].hasKey("clientSecret")
    let fullJ = collectionToJson(c, includeSecrets = true)
    check fullJ["oauth2"]["providers"][0]["clientSecret"].str == "csecret"
    check fullJ["authToken"]["secret"].str.len == 50
    # public serialization did not mutate the cached collection secrets
    check c.tokenSecret("authToken").len == 50
    check c.authOptions["oauth2"]["providers"][0]["clientSecret"].str == "csecret"

  test "newCollection view and rules":
    let c = newCollection("view", "active")
    check c.kind == "view"
    check c.fields.len == 0
    check c.indexes.len == 0
    c.viewQuery = "select 1 as id"
    let j = collectionToJson(c)
    check jkeys(j) == toHashSet([
      "id", "listRule", "viewRule", "createRule", "updateRule", "deleteRule",
      "name", "type", "fields", "indexes", "created", "updated", "system",
      "viewQuery"])
    check j["viewQuery"].str == "select 1 as id"

  test "normalizeCollection restores system fields/options/indexes":
    let base = newCollection("base", "demo")
    base.fields = @[]
    normalizeCollection(base)
    check base.fields.len == 1
    check base.fields[0].name == "id"
    check base.fields[0].id == "text3208210256"

    let auth = newCollection("auth", "members")
    # remove password/email and customize tokenKey
    var kept: seq[Field] = @[]
    for f in auth.fields:
      if f.name in ["password", "email"]: continue
      if f.name == "tokenKey":
        let tf = TextField(f)
        tf.min = 10; tf.max = 0; tf.hidden = false; tf.system = false
        tf.autogeneratePattern = ""
      kept.add f
    auth.fields = kept
    normalizeCollection(auth)
    check not auth.getField("password").isNil
    check not auth.getField("email").isNil
    let tk = TextField(auth.getField("tokenKey"))
    check tk.min == 10 and tk.max == 0
    check tk.system and tk.hidden and tk.required
    check tk.autogeneratePattern == ""

    # field with empty id gets a deterministic default id
    let b2 = newCollection("base", "b2")
    b2.fields.add TextField(name: "bio")
    normalizeCollection(b2)
    let bio = b2.getField("bio")
    check bio.id == defaultFieldId(bio)

    # mappedFields are cleared when the referenced fields are missing
    let auth2 = newCollection("auth", "members2")
    auth2.authOptions["oauth2"]["mappedFields"]["name"] = newJString("name")
    auth2.authOptions["oauth2"]["mappedFields"]["avatarURL"] = newJString("avatar")
    normalizeCollection(auth2)
    check auth2.authOptions["oauth2"]["mappedFields"]["name"].str == ""
    check auth2.authOptions["oauth2"]["mappedFields"]["avatarURL"].str == ""
    auth2.fields.add TextField(name: "name", id: "f_name")
    auth2.authOptions["oauth2"]["mappedFields"]["name"] = newJString("name")
    normalizeCollection(auth2)
    check auth2.authOptions["oauth2"]["mappedFields"]["name"].str == "name"

    # index table names are normalized
    let b3 = newCollection("base", "b3")
    b3.indexes = @["create index `idx_x` on `wrong` (`id`)"]
    normalizeCollection(b3)
    check b3.indexes[0] == "CREATE INDEX `idx_x` ON `b3` (`id`)"

  test "collectionFromJson new, defaults and patch semantics":
    let minimal = collectionFromJson(%*{"name": "minimal"})
    check minimal.kind == "base"
    check minimal.id == collectionChecksumId("base", "minimal")
    check minimal.fields.len == 1
    check minimal.fields[0].name == "id"

    let auth = collectionFromJson(%*{
      "type": "auth", "name": "myauth",
      "authToken": {"duration": 123},
      "fields": [{"name": "test", "type": "text"}]
    })
    check auth.kind == "auth"
    check auth.tokenDuration("authToken") == 123
    check auth.tokenSecret("authToken").len == 50
    check auth.tokenDuration("fileToken") == 180
    check auth.authRule == some("")
    for name in ["id", "test", "password", "tokenKey", "email",
                 "emailVisibility", "verified"]:
      check not auth.getField(name).isNil
    check auth.indexes.len == 2

    # patch preserves omitted keys/secrets and merges fields by id
    let app = newTestApp()
    let base = newCollection("base", "patchbase")
    base.fields.add TextField(name: "title", id: "f_title", min: 5, max: 100,
      pattern: "^[a-z]+$")
    base.listRule = some("id != ''")
    app.saveCollection(base)

    let patched = collectionFromJson(%*{
      "listRule": "id = 'x'",
      "fields": [{"id": "f_title", "type": "text", "required": true}]
    }, base)
    check patched.listRule == some("id = 'x'")
    check patched.viewRule.isNone
    check patched.fields.len == 1
    let tf = TextField(patched.fields[0])
    check tf.name == "title"
    check tf.min == 5 and tf.max == 100 and tf.pattern == "^[a-z]+$"
    check tf.required == true

    let authBase = newCollection("auth", "authbase")
    authBase.authOptions["oauth2"]["providers"] = %*[
      {"name": "gitlab", "clientId": "id1", "clientSecret": "sec1",
       "authURL": "https://a"},
      {"name": "github", "clientId": "id2", "clientSecret": "sec2"}
    ]
    let origSecret = authBase.tokenSecret("authToken")
    let patchedAuth = collectionFromJson(%*{
      "authToken": {"duration": 999},
      "oauth2": {
        "enabled": true,
        "providers": [
          {"name": "gitlab", "displayName": "GL"},
          {"name": "newp", "clientId": "nid", "clientSecret": "nsec"}
        ]
      }
    }, authBase)
    check patchedAuth.tokenSecret("authToken") == origSecret
    check patchedAuth.tokenDuration("authToken") == 999
    check patchedAuth.oauth2Enabled
    let provs = patchedAuth.authOptions["oauth2"]["providers"]
    check provs.len == 2
    check provs[0]["name"].str == "gitlab"
    check provs[0]["clientId"].str == "id1"
    check provs[0]["clientSecret"].str == "sec1"
    check provs[0]["authURL"].str == "https://a"
    check provs[0]["displayName"].str == "GL"
    check provs[1]["name"].str == "newp"
    check provs[1]["clientSecret"].str == "nsec"
    # original base unchanged (deep copy)
    check authBase.authOptions["oauth2"]["providers"].len == 2
    check not authBase.authOptions["oauth2"]["providers"][0].hasKey("displayName")

    # explicit providers [] clears the list
    let cleared = collectionFromJson(%*{"oauth2": {"providers": []}}, authBase)
    check cleared.authOptions["oauth2"]["providers"].len == 0
    # omitted providers preserves the list
    let untouched = collectionFromJson(%*{"oauth2": {"enabled": true}}, authBase)
    check untouched.authOptions["oauth2"]["providers"].len == 2

  test "copyCollection is a deep copy preserving secrets":
    let c = newCollection("auth", "copytest")
    c.fields.add TextField(name: "extra", id: "f_extra")
    let secret = c.tokenSecret("authToken")
    let d = copyCollection(c)
    check d.tokenSecret("authToken") == secret
    check d.fields.len == c.fields.len
    d.fields.add TextField(name: "another", id: "f_another")
    check d.fields.len == c.fields.len + 1
    d.authOptions["authToken"]["secret"] = newJString("changed")
    check c.tokenSecret("authToken") == secret

  test "collectionToDbParams and collectionFromRow roundtrip":
    let app = newTestApp()
    let c = newCollection("auth", "roundtrip")
    c.fields.add TextField(name: "nick", id: "f_nick")
    c.listRule = some("id != ''")
    c.createRule = some("")
    c.authRule = some("verified = true")
    c.manageRule = some("id != ''")
    normalizeCollection(c)
    let params = collectionToDbParams(c)
    var paramNames = initHashSet[string]()
    for (k, _) in params: paramNames.incl k
    check paramNames == toHashSet(["id", "system", "type", "name", "fields",
      "indexes", "listRule", "viewRule", "createRule", "updateRule",
      "deleteRule", "options", "created", "updated"])
    discard app.db.exec(
      "INSERT INTO `_collections` (`id`,`system`,`type`,`name`,`fields`,`indexes`," &
      "`listRule`,`viewRule`,`createRule`,`updateRule`,`deleteRule`,`options`," &
      "`created`,`updated`) VALUES (:id,:system,:type,:name,:fields,:indexes," &
      ":listRule,:viewRule,:createRule,:updateRule,:deleteRule,:options," &
      ":created,:updated)", params)
    let row = app.db.queryOne("SELECT * FROM `_collections` WHERE `id` = ?",
      dbValue(c.id))
    check row.isSome
    let loaded = collectionFromRow(row.get)
    check loaded.id == c.id
    check loaded.name == "roundtrip"
    check loaded.kind == "auth"
    check loaded.listRule == some("id != ''")
    check loaded.viewRule.isNone
    check loaded.createRule == some("")
    check loaded.authRule == some("verified = true")
    check loaded.manageRule == some("id != ''")
    check loaded.tokenSecret("authToken") == c.tokenSecret("authToken")
    check loaded.tokenDuration("authToken") == 432000
    check loaded.fields.len == c.fields.len
    check loaded.indexes == c.indexes
    check loaded.indexes.len == 2

suite "collections validation":
  test "base new validation and empty/invalid collections":
    let app = newTestApp()
    let ok = newCollection("base", "valid_new")
    validateCollection(app, ok, nil)
    check ok.fields.len == 1

    let empty = Collection()
    let errs1 = expectErrors(app, empty, nil, @["id", "name", "type", "fields"])
    check errs1["id"]["code"].str == "validation_required"
    check errs1["name"]["code"].str == "validation_required"
    check errs1["type"]["code"].str == "validation_required"

    let bad = Collection()
    bad.id = "invalid_id ?!@#$"
    bad.name = "invalid_name ?!@#$"
    bad.kind = "invalid_type"
    bad.listRule = some("missing = '123'")
    bad.viewRule = some("missing = '123'")
    bad.createRule = some("missing = '123'")
    bad.updateRule = some("missing = '123'")
    bad.deleteRule = some("missing = '123'")
    bad.indexes = @["create index '' on '' ()"]
    let errs2 = expectErrors(app, bad, nil,
      @["id", "name", "type", "indexes", "listRule", "viewRule", "createRule",
        "updateRule", "deleteRule", "fields"])
    check errs2["listRule"]["code"].str == "validation_invalid_rule"
    check errs2["indexes"]["0"]["code"].str == "validation_invalid_index_expression"

    let badName = newCollection("base", "invalid name ?!")
    let errs3 = expectErrors(app, badName, nil, @["name"])
    check errs3["name"]["code"].str == "validation_match_invalid"

    let via = newCollection("base", "a_via_b")
    let errs4 = expectErrors(app, via, nil, @["name"])
    check errs4["name"]["code"].str == "validation_found_via"

    let emptyType = newCollection("base", "test")
    emptyType.kind = ""
    let errs5 = expectErrors(app, emptyType, nil, @["type"])
    check errs5["type"]["code"].str == "validation_required"

    let unknownType = newCollection("base", "test2")
    unknownType.kind = "unknown"
    let errs6 = expectErrors(app, unknownType, nil, @["type"])
    check errs6["type"]["code"].str == "validation_in_invalid"

  test "valid rules and field references":
    let app = newTestApp()
    let c = newCollection("base", "rules")
    c.fields.add TextField(name: "f1", id: "f1_id")
    c.listRule = some("")
    c.viewRule = some("f1 = 123")
    c.createRule = some("id = 123 && f1 = 456")
    c.updateRule = some("(id = 123 && @request.body.f1:changed = false)")
    c.deleteRule = some("f1 = 123")
    validateCollection(app, c, nil)

    let bad = newCollection("base", "badrules")
    bad.listRule = some("!invalid")
    let err = expectErrors(app, bad, nil, @["listRule"])
    check err["listRule"]["code"].str == "validation_invalid_rule"

  test "names, ids and uniqueness":
    let app = newTestApp()
    # empty id
    let c1 = newCollection("base", "x1")
    c1.id = ""
    let e1 = expectErrors(app, c1, nil, @["id"])
    check e1["id"]["code"].str == "validation_required"
    # invalid id
    let c2 = newCollection("base", "x2")
    c2.id = "!invalid"
    let e2 = expectErrors(app, c2, nil, @["id"])
    check e2["id"]["code"].str == "validation_match_invalid"
    # valid custom id
    let c3 = newCollection("base", "x3")
    c3.id = "anything"
    validateCollection(app, c3, nil)

    # duplicate name and id checks
    let existing = saveBase(app, "existing_name")
    let dupName = newCollection("base", "existing_name")
    let e3 = expectErrors(app, dupName, nil, @["name"])
    check e3["name"]["code"].str == "validation_collection_name_exists"

    let dupId = newCollection("base", "new_name_ok")
    dupId.id = existing.id
    let e4 = expectErrors(app, dupId, nil, @["id"])
    check e4["id"]["code"].str == "validation_invalid_or_existing_id"

    let internalName = newCollection("base", "_collections")
    let e5 = expectErrors(app, internalName, nil, @["name"])
    check e5["name"]["code"].str == "validation_collection_name_invalid"

    let idCollisionName = newCollection("base", "somecustomid")
    idCollisionName.id = "another_custom_id"
    discard saveBase(app, "id_holder") # just another row
    let holder = newCollection("base", "holder")
    holder.id = "somecustomid"
    app.saveCollection(holder)
    let nameMatchesId = newCollection("base", "somecustomid")
    let e6 = expectErrors(app, nameMatchesId, nil, @["name"])
    check e6["name"]["code"].str == "validation_collection_name_id_duplicate"

  test "existing collection update checks":
    let app = newTestApp()
    let original = saveBase(app, "upd_demo", TextField(name: "title", id: "f_title"))
    let authOrig = newCollection("auth", "upd_auth")
    app.saveCollection(authOrig)
    let authOriginal = copyCollection(app.findCollection("upd_auth"))
    let c = copyCollection(authOriginal)
    c.kind = "base"
    let e1 = expectErrors(app, c, authOriginal, @["type"])
    check e1["type"]["code"].str == "validation_collection_type_change"

    let c2 = copyCollection(original)
    c2.id = "changed_id"
    let e2 = expectErrors(app, c2, original, @["id"])
    check e2["id"]["code"].str == "validation_values_mismatch"

    let c3 = copyCollection(original)
    c3.system = true
    let e3 = expectErrors(app, c3, original, @["system"])
    check e3["system"]["code"].str == "validation_collection_system_flag_change"

  test "system collection rules/name changes":
    let app = newTestApp()
    let sys = newCollection("base", "_sys_test")
    sys.system = true
    sys.listRule = some("id != ''")
    app.saveCollection(sys)
    let orig = copyCollection(app.findCollection("_sys_test"))

    let c = copyCollection(orig)
    c.name = "_sys_renamed"
    let e1 = expectErrors(app, c, orig, @["name"])
    check e1["name"]["code"].str == "validation_collection_system_name_change"

    let c2 = copyCollection(orig)
    c2.listRule = some("id = 'x'")
    c2.viewRule = some("id = 'x'")
    c2.createRule = some("id = 'x'")
    c2.updateRule = some("id = 'x'")
    c2.deleteRule = some("id = 'x'")
    let e2 = expectErrors(app, c2, orig,
      @["listRule", "viewRule", "createRule", "updateRule", "deleteRule"])
    check e2["listRule"]["code"].str == "validation_collection_system_rule_change"

    let c3 = copyCollection(orig)
    c3.system = false
    let e3 = expectErrors(app, c3, orig, @["system"])
    check e3["system"]["code"].str == "validation_collection_system_flag_change"

  test "fields validation scenarios":
    let app = newTestApp()
    let emptyFields = newCollection("base", "empty_fields")
    emptyFields.fields = @[]
    let e1 = expectErrors(app, emptyFields, nil, @["fields"])
    check e1["fields"]["code"].str == "validation_required"

    let noPk = newCollection("base", "no_pk")
    noPk.fields = @[]
    noPk.fields.add TextField(name: "id", id: "id1")
    let e2 = expectErrors(app, noPk, nil, @["fields"])
    check e2["fields"]["code"].str == "validation_missing_primary_key"

    let dupNames = newCollection("base", "dup_names")
    dupNames.fields.add TextField(name: "Test", id: "f1")
    dupNames.fields.add BoolField(name: "test", id: "f2")
    let e3 = expectErrors(app, dupNames, nil, @["fields"])
    check e3["fields"].hasKey("2")
    check e3["fields"]["2"]["name"]["code"].str == "validation_duplicated_field_name"

    let dupIds = newCollection("base", "dup_ids")
    dupIds.fields.add TextField(name: "a", id: "sameid")
    dupIds.fields.add BoolField(name: "b", id: "sameid")
    let e4 = expectErrors(app, dupIds, nil, @["fields"])
    check e4["fields"]["2"]["id"]["code"].str == "validation_duplicated_field_id"

    let invalidSetting = newCollection("base", "invalid_setting")
    invalidSetting.fields.add TextField(name: "f1", id: "f1_id", min: -10)
    let e5 = expectErrors(app, invalidSetting, nil, @["fields"])
    check e5["fields"].hasKey("1")

    # direct seq-added fields without ids get default ids/FieldsList.Add semantics
    let pkOnly = newCollection("base", "pk_only")
    pkOnly.fields = @[]
    pkOnly.fields.add TextField(name: "id", primaryKey: true, required: true,
      pattern: r"\w+")
    validateCollection(app, pkOnly, nil)
    check pkOnly.fields[0].id.len > 0

    let authBadPw = newCollection("auth", "auth_bad_pw")
    authBadPw.fields.add TextField(name: "password", system: true, hidden: true)
    let ePw = expectErrors(app, authBadPw, nil, @["fields"])
    check ePw["fields"]["code"].str == "validation_missing_password_field"

    let authOkPw = newCollection("auth", "auth_ok_pw")
    authOkPw.fields.add PasswordField(name: "password", system: true, hidden: true)
    validateCollection(app, authOkPw, nil)

    # system field rename/delete on update
    let saved = saveBase(app, "sysfield_coll", TextField(name: "sysf", id: "f_sys"))
    let orig = copyCollection(app.findCollection("sysfield_coll"))
    let newC = copyCollection(orig)
    newC.getField("sysf").system = true
    # save to make original field system
    app.saveCollection(newC)
    let orig2 = copyCollection(app.findCollection("sysfield_coll"))
    let renamed = copyCollection(orig2)
    renamed.getField("sysf").name = "sysf_renamed"
    let e6 = expectErrors(app, renamed, orig2, @["fields"])
    check e6["fields"]["code"].str == "validation_system_field_change"
    let deleted = copyCollection(orig2)
    var kept: seq[Field] = @[]
    for f in deleted.fields:
      if f.name != "sysf": kept.add f
    deleted.fields = kept
    let e7 = expectErrors(app, deleted, orig2, @["fields"])
    check e7["fields"]["code"].str == "validation_system_field_change"

    # field type change
    let base2 = saveBase(app, "typechange", TextField(name: "txt", id: "f_txt"))
    let changed = copyCollection(base2)
    for i in 0 ..< changed.fields.len:
      if changed.fields[i].id == "f_txt":
        changed.fields[i] = BoolField(name: "txt", id: "f_txt")
    let e8 = expectErrors(app, changed, base2, @["fields"])
    check e8["fields"]["1"]["code"].str == "validation_field_type_change"

    # reserved auth field names
    let auth = newCollection("auth", "reserved_auth")
    auth.fields.add TextField(name: "passwordConfirm", id: "f_pc")
    let e9 = expectErrors(app, auth, nil, @["fields"])
    var foundReserved = false
    for k, v in e9["fields"].pairs:
      if v.hasKey("name") and v["name"]["code"].str == "validation_reserved_field_name":
        foundReserved = true
    check foundReserved

    # auth system fields must be hidden/system
    let auth2 = newCollection("auth", "bad_auth_fields")
    auth2.getField("tokenKey").hidden = false
    let e10 = expectErrors(app, auth2, nil, @["fields"])
    check e10["fields"].hasKey("tokenKey")
    check e10["fields"]["tokenKey"]["code"].str == "validation_must_be_system_and_hidden"

    let auth3 = newCollection("auth", "bad_auth_fields2")
    auth3.getField("email").system = false
    let e11 = expectErrors(app, auth3, nil, @["fields"])
    check e11["fields"]["email"]["code"].str == "validation_must_be_system"

  test "indexes validation scenarios":
    let app = newTestApp()
    let existing = newCollection("base", "idx_owner")
    existing.indexes = @["CREATE INDEX `idx_used_elsewhere` ON `idx_owner` (`id`)"]
    app.saveCollection(existing)

    let invalid = newCollection("base", "idx_bad")
    invalid.indexes = @["create index invalid"]
    let e1 = expectErrors(app, invalid, nil, @["indexes"])
    check e1["indexes"]["0"]["code"].str == "validation_invalid_index_expression"

    let dupName = newCollection("base", "idx_dup_name")
    dupName.indexes = @[
      "create index same_idx on x (id)",
      "create index same_idx on y (id)"
    ]
    let e2 = expectErrors(app, dupName, nil, @["indexes"])
    check e2["indexes"]["1"]["code"].str == "validation_duplicated_index_name"

    let dupDef = newCollection("base", "idx_dup_def")
    dupDef.indexes = @[
      "create index idx_one on x (id)",
      "create index idx_two on y (id)"
    ]
    let e3 = expectErrors(app, dupDef, nil, @["indexes"])
    check e3["indexes"]["1"]["code"].str == "validation_duplicated_index_definition"

    let used = newCollection("base", "idx_used")
    used.indexes = @["create index idx_used_elsewhere on idx_used (id)"]
    let e4 = expectErrors(app, used, nil, @["indexes"])
    check e4["indexes"]["0"]["code"].str == "validation_existing_index_name"

    let view = newCollection("view", "idx_view")
    view.viewQuery = "select 1 as id"
    view.indexes = @["create index idx_v on v (id)"]
    let e5 = expectErrors(app, view, nil, @["indexes"])
    check e5["indexes"]["code"].str == "validation_indexes_not_supported"

    # auth missing required unique indexes
    let auth = newCollection("auth", "idx_auth")
    auth.indexes = @[]
    let e6 = expectErrors(app, auth, nil, @["indexes", "passwordAuth"])
    check e6["indexes"]["code"].str == "validation_missing_required_unique_index"
    check e6["passwordAuth"]["identityFields"]["code"].str ==
      "validation_missing_unique_constraint"

    # unique index on system field cannot be removed
    let ubase = saveBase(app, "sys_unique", TextField(name: "title", id: "f_title"))
    ubase.indexes.add "CREATE UNIQUE INDEX `idx_unique_title` ON `sys_unique` (`title`)"
    app.saveCollection(ubase)
    let ubase2 = copyCollection(app.findCollection("sys_unique"))
    ubase2.getField("title").system = true
    app.saveCollection(ubase2)
    let orig = copyCollection(app.findCollection("sys_unique"))
    let removed = copyCollection(orig)
    removed.indexes = @[]
    let e7 = expectErrors(app, removed, orig, @["indexes"])
    check e7["indexes"]["code"].str ==
      "validation_invalid_unique_system_field_index"
    let partial = copyCollection(orig)
    partial.indexes = @[
      "CREATE UNIQUE INDEX `idx_unique_title2` ON `sys_unique` (`title`) WHERE 1 = 1"
    ]
    validateCollection(app, partial, orig)

  test "auth options validation scenarios":
    let app = newTestApp()

    # valid default auth collection
    let valid = newCollection("auth", "valid_auth")
    validateCollection(app, valid, nil)

    # nil authRule is allowed, invalid authRule rejected
    let nilRule = newCollection("auth", "nil_auth_rule")
    nilRule.authRule = none(string)
    validateCollection(app, nilRule, nil)
    let badAuthRule = newCollection("auth", "bad_auth_rule")
    badAuthRule.authRule = some("missing != ''")
    let e1 = expectErrors(app, badAuthRule, nil, @["authRule"])
    check e1["authRule"]["code"].str == "validation_invalid_rule"

    # manageRule nil or not empty
    let emptyManage = newCollection("auth", "empty_manage")
    emptyManage.manageRule = some("")
    let e2 = expectErrors(app, emptyManage, nil, @["manageRule"])
    check e2["manageRule"]["code"].str == "validation_nil_or_not_empty_required"
    let okManage = newCollection("auth", "ok_manage")
    okManage.manageRule = some("id != ''")
    validateCollection(app, okManage, nil)

    # passwordAuth
    let pa = newCollection("auth", "pa_auth")
    pa.authOptions["passwordAuth"] = %*{"enabled": true, "identityFields": []}
    let e3 = expectErrors(app, pa, nil, @["passwordAuth"])
    check e3["passwordAuth"]["identityFields"]["code"].str == "validation_required"
    let pa2 = newCollection("auth", "pa_auth2")
    pa2.fields.add TextField(name: "test", id: "f_test")
    pa2.authOptions["passwordAuth"] = %*{"enabled": true,
      "identityFields": ["email", "test"]}
    let e4 = expectErrors(app, pa2, nil, @["passwordAuth"])
    check e4["passwordAuth"]["identityFields"]["code"].str ==
      "validation_missing_unique_constraint"
    let pa3 = newCollection("auth", "pa_auth3")
    pa3.fields.add TextField(name: "test", id: "f_test")
    pa3.indexes.add "CREATE UNIQUE INDEX `idx_test_u` ON `pa_auth3` (`test`)"
    pa3.authOptions["passwordAuth"] = %*{"enabled": true,
      "identityFields": ["email", "test"]}
    validateCollection(app, pa3, nil)

    # tokens
    let tok = newCollection("auth", "tok_auth")
    tok.authOptions["authToken"]["secret"] = newJString("")
    let e5 = expectErrors(app, tok, nil, @["authToken"])
    check e5["authToken"]["secret"]["code"].str == "validation_required"
    let tok2 = newCollection("auth", "tok_auth2")
    tok2.authOptions["fileToken"]["duration"] = newJInt(9)
    let e6 = expectErrors(app, tok2, nil, @["fileToken"])
    check e6["fileToken"]["duration"]["code"].str ==
      "validation_min_greater_equal_than_required"

    # templates
    let tpl = newCollection("auth", "tpl_auth")
    tpl.authOptions["verificationTemplate"]["body"] = newJString("")
    let e7 = expectErrors(app, tpl, nil, @["verificationTemplate"])
    check e7["verificationTemplate"]["body"]["code"].str == "validation_required"

    # otp
    let otp = newCollection("auth", "otp_auth")
    otp.authOptions["otp"]["enabled"] = newJBool(true)
    otp.authOptions["otp"]["duration"] = newJInt(-10)
    let e8 = expectErrors(app, otp, nil, @["otp"])
    check e8["otp"]["duration"]["code"].str ==
      "validation_min_greater_equal_than_required"

    # mfa
    let mfa = newCollection("auth", "mfa_auth")
    mfa.authOptions["mfa"]["enabled"] = newJBool(true)
    mfa.authOptions["mfa"]["duration"] = newJInt(-10)
    let e9 = expectErrors(app, mfa, nil, @["mfa"])
    check e9["mfa"]["duration"]["code"].str ==
      "validation_min_greater_equal_than_required"

    let mfa2 = newCollection("auth", "mfa_auth2")
    mfa2.authOptions["mfa"]["enabled"] = newJBool(true)
    let e10 = expectErrors(app, mfa2, nil, @["mfa"])
    check e10["mfa"]["enabled"]["code"].str == "validation_mfa_not_enough_auths"

    let mfa3 = newCollection("auth", "mfa_auth3")
    mfa3.authOptions["mfa"]["enabled"] = newJBool(true)
    mfa3.authOptions["otp"]["enabled"] = newJBool(true)
    validateCollection(app, mfa3, nil)

    let mfaDisabled = newCollection("auth", "mfa_auth4")
    mfaDisabled.authOptions["mfa"]["enabled"] = newJBool(false)
    mfaDisabled.authOptions["mfa"]["rule"] = newJString("invalid")
    mfaDisabled.authOptions["otp"]["enabled"] = newJBool(true)
    validateCollection(app, mfaDisabled, nil)

    let mfaBadRule = newCollection("auth", "mfa_auth5")
    mfaBadRule.authOptions["mfa"]["enabled"] = newJBool(true)
    mfaBadRule.authOptions["mfa"]["rule"] = newJString("invalid")
    mfaBadRule.authOptions["otp"]["enabled"] = newJBool(true)
    let e11 = expectErrors(app, mfaBadRule, nil, @["mfa"])
    check e11["mfa"]["rule"]["code"].str == "validation_invalid_rule"

    # oauth2
    let o2 = newCollection("auth", "oauth_auth")
    o2.authOptions["oauth2"]["enabled"] = newJBool(true)
    o2.authOptions["oauth2"]["providers"] = %*[
      {"name": "missing", "clientId": "abc", "clientSecret": "456"}
    ]
    let e12 = expectErrors(app, o2, nil, @["oauth2"])
    check e12["oauth2"]["providers"]["0"]["name"]["code"].str ==
      "validation_missing_provider"

    let o2dup = newCollection("auth", "oauth_auth2")
    o2dup.authOptions["oauth2"]["enabled"] = newJBool(true)
    o2dup.authOptions["oauth2"]["providers"] = %*[
      {"name": "gitlab", "clientId": "a", "clientSecret": "b"},
      {"name": "gitlab", "clientId": "c", "clientSecret": "d"}
    ]
    let e13 = expectErrors(app, o2dup, nil, @["oauth2"])
    check e13["oauth2"]["providers"]["1"]["name"]["code"].str ==
      "validation_duplicated_provider"

    let o2ok = newCollection("auth", "oauth_auth3")
    o2ok.authOptions["oauth2"]["enabled"] = newJBool(true)
    o2ok.authOptions["oauth2"]["providers"] = %*[
      {"name": "gitlab", "clientId": "a", "clientSecret": "b",
       "tokenURL": "https://example.com"}
    ]
    validateCollection(app, o2ok, nil)

  test "view validation scenarios":
    let app = newTestApp()
    let ok = newCollection("view", "v_ok")
    ok.viewQuery = "select 1 as id"
    validateCollection(app, ok, nil)
    check ok.fields.len == 1
    check ok.fields[0] of TextField
    check TextField(ok.fields[0]).primaryKey

    let bad = newCollection("view", "v_bad")
    bad.createRule = some("")
    bad.viewQuery = "invalid"
    let errs = expectErrors(app, bad, nil, @["fields", "createRule", "viewQuery"])
    check errs["createRule"]["code"].str == "validation_nil"
    check errs["viewQuery"]["code"].str == "validation_invalid_view_query"

    let emptyQ = newCollection("view", "v_empty")
    let errs2 = expectErrors(app, emptyQ, nil, @["fields", "viewQuery"])
    check errs2["viewQuery"]["code"].str == "validation_required"
