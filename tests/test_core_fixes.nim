import std/[unittest, json, options, tables, strutils]
import nimbase/core/[types, fields, collections, collections_db, migrations]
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

proc ruleCollection(rule: string): Collection =
  result = newCollection("base", "fixcore_rules")
  result.fields.add TextField(name: "title", id: "f_title")
  result.fields.add NumberField(name: "n", id: "f_n")
  result.listRule = some(rule)

proc expectRuleInvalid(app: App, rule, expectedMessage: string) =
  let c = ruleCollection(rule)
  try:
    validateCollection(app, c, nil)
  except ValidationError as e:
    check e.errors.hasKey("listRule")
    check e.errors["listRule"]["code"].str == "validation_invalid_rule"
    check e.errors["listRule"]["message"].str == expectedMessage
    return
  checkpoint("expected rule to be rejected: " & rule)
  check false

suite "core fixes":
  test "rule validation resolves fields, paths, modifiers and functions at save":
    let app = newTestApp()
    let users = newCollection("base", "users")
    app.collectionsById[users.id] = users
    app.collectionsByName[users.name.toLowerAscii] = users

    # unknown field
    expectRuleInvalid(app, "missing = 'x'",
      "Invalid rule. Raw error: invalid left operand \"missing\" - unknown field \"missing\".")
    # bad @request path (rejected by the resolver allowed-fields list)
    expectRuleInvalid(app, "@request.nope = 'x'",
      "Invalid rule. Raw error: invalid left operand \"@request.nope\" - failed to resolve field \"@request.nope\".")
    # bad @collection collection name
    expectRuleInvalid(app, "@collection.nope.id = 'x'",
      "Invalid rule. Raw error: invalid left operand \"@collection.nope.id\" - failed to load collection \"nope\" from field path \"@collection.nope.id\".")
    # bad @collection field
    expectRuleInvalid(app, "@collection.users.missing = 'x'",
      "Invalid rule. Raw error: invalid left operand \"@collection.users.missing\" - unknown field \"missing\".")
    # bad modifier
    expectRuleInvalid(app, "title:foo = 'x'",
      "Invalid rule. Raw error: invalid left operand \"title:foo\" - unknown modifier in \"title:foo\".")
    # unknown function
    expectRuleInvalid(app, "missingFn(title) = 'x'",
      "Invalid rule. Raw error: invalid left operand \"missingFn\" - unknown function \"missingFn\".")
    # wrong function arity
    expectRuleInvalid(app, "geoDistance(1, 2) = 1",
      "Invalid rule. Raw error: invalid left operand \"geoDistance\" - [geoDistance] expected 4 arguments, got 2.")
    # traversing a non-relation field
    expectRuleInvalid(app, "title.foo = 'x'",
      "Invalid rule. Raw error: invalid left operand \"title.foo\" - field \"title\" is not a valid relation.")

    # valid complex rule with known fields, @request paths, modifiers and functions
    let ok = ruleCollection(
      "@request.auth.id != '' && title != '' && " &
      "@request.body.title:changed = false && " &
      "@request.headers.x_test != '' && " &
      "geoDistance(1, 2, 3, 4) < 10 && strftime('%Y', @now) != ''")
    validateCollection(app, ok, nil)

  test "rule validation covers authRule, manageRule and mfa.rule":
    let app = newTestApp()
    let badAuth = newCollection("auth", "fixcore_bad_auth_rule")
    badAuth.authRule = some("@request.nope = 1")
    try:
      validateCollection(app, badAuth, nil)
      check false
    except ValidationError as e:
      check e.errors["authRule"]["code"].str == "validation_invalid_rule"

    let badManage = newCollection("auth", "fixcore_bad_manage_rule")
    badManage.manageRule = some("missing = 1")
    try:
      validateCollection(app, badManage, nil)
      check false
    except ValidationError as e:
      check e.errors["manageRule"]["code"].str == "validation_invalid_rule"

    let badMfa = newCollection("auth", "fixcore_bad_mfa_rule")
    badMfa.authOptions["mfa"]["enabled"] = newJBool(true)
    badMfa.authOptions["otp"]["enabled"] = newJBool(true)
    badMfa.authOptions["mfa"]["rule"] = newJString("missingFn(title) = 1")
    try:
      validateCollection(app, badMfa, nil)
      check false
    except ValidationError as e:
      check e.errors["mfa"]["rule"]["code"].str == "validation_invalid_rule"

  test "oauth2 provider allow-list matches PocketBase":
    let app = newTestApp()
    const PbProviders = [
      "apple", "bitbucket", "box", "discord", "facebook", "gitea", "gitee",
      "github", "gitlab", "google", "instagram2", "kakao", "lark", "linear",
      "livechat", "mailcow", "microsoft", "monday", "notion", "oidc", "oidc2",
      "oidc3", "patreon", "planningcenter", "spotify", "strava", "trakt",
      "twitch", "twitter", "vk", "wakatime", "yandex"
    ]
    for i, provider in PbProviders:
      let c = newCollection("auth", "fixcore_o2_ok_" & $i)
      c.authOptions["oauth2"]["enabled"] = newJBool(true)
      c.authOptions["oauth2"]["providers"] = %*[
        {"name": provider, "clientId": "cid", "clientSecret": "csecret"}
      ]
      validateCollection(app, c, nil)

    for i, provider in ["instagram", "okta"]:
      let c = newCollection("auth", "fixcore_o2_bad_" & $i)
      c.authOptions["oauth2"]["enabled"] = newJBool(true)
      c.authOptions["oauth2"]["providers"] = %*[
        {"name": provider, "clientId": "cid", "clientSecret": "csecret"}
      ]
      try:
        validateCollection(app, c, nil)
        check false
      except ValidationError as e:
        check e.errors["oauth2"]["providers"]["0"]["name"]["code"].str ==
          "validation_missing_provider"

  test "revertMigrations reverts nil-down migrations and deletes their row":
    let app = App(db: openDb(":memory:"))
    discard app.db.exec("CREATE TABLE IF NOT EXISTS `_migrations` " &
      "(file VARCHAR(255) PRIMARY KEY NOT NULL, applied INTEGER NOT NULL)")
    var downCalled = false
    registerMigration("29990101000001_fixcore_nil_down",
      up = proc (app: App) = discard)
    registerMigration("29990101000002_fixcore_with_down",
      up = proc (app: App) = discard,
      down = proc (app: App) = downCalled = true)

    let applied = runMigrations(app)
    check applied == @["29990101000001_fixcore_nil_down",
                       "29990101000002_fixcore_with_down"]
    check app.db.scalar("SELECT COUNT(*) FROM `_migrations`").getInt == 2

    let reverted1 = revertMigrations(app, 1)
    check reverted1 == @["29990101000002_fixcore_with_down"]
    check downCalled
    check app.db.scalar("SELECT COUNT(*) FROM `_migrations`").getInt == 1

    # down = nil is still reverted and its _migrations row is removed (PB behavior)
    let reverted2 = revertMigrations(app, 1)
    check reverted2 == @["29990101000001_fixcore_nil_down"]
    check app.db.scalar("SELECT COUNT(*) FROM `_migrations`").getInt == 0

  test "deleteCollection raises plain ValueError, not ValidationError":
    let app = newTestApp()
    let target = newCollection("base", "fixcore_target")
    app.saveCollection(target)
    let referrer = newCollection("base", "fixcore_referrer")
    referrer.fields.add RelationField(name: "rel", id: "f_rel",
      collectionId: target.id, maxSelect: 1)
    app.saveCollection(referrer)

    var caught: ref CatchableError
    try:
      app.deleteCollection(target)
    except CatchableError as e:
      caught = e
    check not caught.isNil
    check not (caught of ValidationError)
    check caught of ValueError
    check "existing relation references" in caught.msg
    check "fixcore_referrer" in caught.msg
