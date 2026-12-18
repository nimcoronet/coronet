import std/[unittest, json, os, strutils]
import nimbase/core/[types, settings]
import nimbase/tools/security

proc newTestApp(encryptionEnv = ""): App =
  result = App()
  result.config = AppConfig(dataDir: "tmp/test_settings_data", encryptionEnv: encryptionEnv)
  result.db = openDb(":memory:")
  result.db.execScript("""
    CREATE TABLE "_params" (
      "id" TEXT PRIMARY KEY DEFAULT ('r'||lower(hex(randomblob(7)))) NOT NULL,
      "value" JSON DEFAULT NULL,
      "created" TEXT DEFAULT (strftime('%Y-%m-%d %H:%M:%fZ')) NOT NULL,
      "updated" TEXT DEFAULT (strftime('%Y-%m-%d %H:%M:%fZ')) NOT NULL
    );
  """)

proc captureValidationError(s: JsonNode): JsonNode =
  try:
    validateSettings(s)
  except ValidationError as e:
    return e.errors
  doAssert false, "expected ValidationError"
  nil

proc codeAt(errors: JsonNode, path: varargs[string]): string =
  var cur = errors
  for key in path:
    doAssert not cur.isNil, "missing error path component: " & key
    if cur.kind == JObject:
      doAssert cur.hasKey(key), "missing error key " & key & " in " & $cur
      cur = cur[key]
    else:
      doAssert false, "not an object at " & key
  if not cur.isNil and cur.kind == JObject and cur.hasKey("code"):
    cur["code"].getStr
  else:
    ""

suite "settings: defaults and masking":
  test "defaultSettings shape and values":
    let s = defaultSettings()
    check s.kind == JObject
    check s["superuserIPs"].kind == JArray and s["superuserIPs"].len == 0

    check s["smtp"]["enabled"].getBool == false
    check s["smtp"]["port"].getInt == 587
    check s["smtp"]["host"].getStr == "smtp.example.com"
    check s["smtp"]["username"].getStr == ""
    check s["smtp"]["password"].getStr == ""
    check s["smtp"]["authMethod"].getStr == ""
    check s["smtp"]["tls"].getBool == false
    check s["smtp"]["localName"].getStr == ""

    check s["meta"]["accentColor"].getStr == "#1055c9"
    check s["meta"]["appName"].getStr == "Acme"
    check s["meta"]["appURL"].getStr == "http://localhost:8090"
    check s["meta"]["senderName"].getStr == "Support"
    check s["meta"]["senderAddress"].getStr == "support@example.com"
    check s["meta"]["hideControls"].getBool == false

    check s["logs"]["maxDataSize"].getInt == 0
    check s["logs"]["maxDays"].getInt == 5
    check s["logs"]["minLevel"].getInt == 0
    check s["logs"]["logIP"].getBool == true
    check s["logs"]["logAuthId"].getBool == false

    check s["backups"]["cron"].getStr == ""
    check s["backups"]["cronMaxKeep"].getInt == 3
    check s["backups"]["s3"]["enabled"].getBool == false
    check s["backups"]["s3"]["bucket"].getStr == ""

    check s["s3"]["enabled"].getBool == false
    check s["s3"]["forcePathStyle"].getBool == false

    check s["batch"]["enabled"].getBool == false
    check s["batch"]["maxRequests"].getInt == 50
    check s["batch"]["timeout"].getInt == 3
    check s["batch"]["maxBodySize"].getInt == 0

    check s["rateLimits"]["enabled"].getBool == false
    check s["rateLimits"]["excludedIPs"].len == 0
    let rules = s["rateLimits"]["rules"]
    check rules.len == 4
    check rules[0]["label"].getStr == "*:auth"
    check rules[0]["maxRequests"].getInt == 2
    check rules[0]["duration"].getInt == 3
    check rules[1]["label"].getStr == "*:create"
    check rules[2]["label"].getStr == "/api/batch"
    check rules[3]["label"].getStr == "/api/"

    check s["trustedProxy"]["headers"].len == 0
    check s["trustedProxy"]["useLeftmostIP"].getBool == false

  test "defaultSettings returns a fresh independent copy":
    var a = defaultSettings()
    a["meta"]["appName"] = %"Changed"
    a["rateLimits"]["rules"].add(%*{"label": "x", "audience": "", "duration": 1, "maxRequests": 1})
    let b = defaultSettings()
    check b["meta"]["appName"].getStr == "Acme"
    check b["rateLimits"]["rules"].len == 4

  test "redactedSettings removes secrets and preserves original":
    var s = defaultSettings()
    s["smtp"]["password"] = %"smtp-secret"
    s["s3"]["secret"] = %"s3-secret"
    s["backups"]["s3"]["secret"] = %"backups-secret"
    s["meta"]["appName"] = %"MyApp"

    let red = redactedSettings(s)
    check red["meta"]["appName"].getStr == "MyApp"
    check not red["smtp"].hasKey("password")
    check not red["s3"].hasKey("secret")
    check not red["backups"]["s3"].hasKey("secret")
    # original untouched
    check s["smtp"]["password"].getStr == "smtp-secret"
    check s["s3"]["secret"].getStr == "s3-secret"
    check s["backups"]["s3"]["secret"].getStr == "backups-secret"

  test "redactedSettings omits keys even when empty":
    let red = redactedSettings(defaultSettings())
    check not red["smtp"].hasKey("password")
    check not red["s3"].hasKey("secret")
    check not red["backups"]["s3"].hasKey("secret")

suite "settings: validation":
  test "defaults are valid":
    validateSettings(defaultSettings())

  test "partial settings are merged over defaults for validation":
    validateSettings(%*{"meta": {"appName": "Test"}})
    let errs = captureValidationError(%*{"meta": {"appName": ""}})
    check codeAt(errs, "meta", "appName") == "validation_required"
    check errs["meta"]["appName"]["message"].getStr == "Cannot be blank."

  test "meta validation errors and codes":
    var s = defaultSettings()
    s["meta"]["accentColor"] = %"#fff"
    s["meta"]["appName"] = %repeat("a", 300)
    s["meta"]["appURL"] = %"test"
    s["meta"]["senderName"] = %repeat("a", 300)
    s["meta"]["senderAddress"] = %"invalid_email"
    let errs = captureValidationError(s)
    check codeAt(errs, "meta", "accentColor") == "validation_length_invalid"
    check errs["meta"]["accentColor"]["message"].getStr == "The length must be exactly 7."
    check codeAt(errs, "meta", "appName") == "validation_length_out_of_range"
    check errs["meta"]["appName"]["message"].getStr == "The length must be between 1 and 255."
    check codeAt(errs, "meta", "appURL") == "validation_is_url"
    check errs["meta"]["appURL"]["message"].getStr == "Must be a valid URL."
    check codeAt(errs, "meta", "senderName") == "validation_length_out_of_range"
    check codeAt(errs, "meta", "senderAddress") == "validation_is_email"
    check errs["meta"]["senderAddress"]["message"].getStr == "Must be a valid email address."

    var s2 = defaultSettings()
    s2["meta"]["accentColor"] = %"#zzzzzz"
    let errs2 = captureValidationError(s2)
    check codeAt(errs2, "meta", "accentColor") == "validation_is_hex_color"

    var s3 = defaultSettings()
    s3["meta"]["appName"] = %""
    s3["meta"]["appURL"] = %""
    s3["meta"]["senderName"] = %""
    s3["meta"]["senderAddress"] = %""
    let errs3 = captureValidationError(s3)
    check codeAt(errs3, "meta", "appName") == "validation_required"
    check codeAt(errs3, "meta", "appURL") == "validation_required"
    check codeAt(errs3, "meta", "senderName") == "validation_required"
    check codeAt(errs3, "meta", "senderAddress") == "validation_required"

  test "superuserIPs validation":
    var s = defaultSettings()
    s["superuserIPs"] = %*["127.0.0.1", "", "bad ip", "10.0.0.1/20", "::1", "10.0.0.0/33"]
    let errs = captureValidationError(s)
    check codeAt(errs, "superuserIPs", "1") == "validation_required"
    check codeAt(errs, "superuserIPs", "2") == "validation_invlaid_ip_or_subnet"
    check errs["superuserIPs"]["2"]["message"].getStr == "Invalid IP or CIDR subnet."
    check not errs["superuserIPs"].hasKey("0")
    check not errs["superuserIPs"].hasKey("3")
    check not errs["superuserIPs"].hasKey("4")
    check codeAt(errs, "superuserIPs", "5") == "validation_invlaid_ip_or_subnet"

  test "logs validation":
    var s = defaultSettings()
    s["logs"]["maxDays"] = %(-1)
    s["logs"]["maxDataSize"] = %(-2)
    let errs = captureValidationError(s)
    check codeAt(errs, "logs", "maxDays") == "validation_min_greater_equal_than_required"
    check errs["logs"]["maxDays"]["message"].getStr == "Must be no less than 0."
    check codeAt(errs, "logs", "maxDataSize") == "validation_min_greater_equal_than_required"

    var ok = defaultSettings()
    ok["logs"]["minLevel"] = %(-5)
    validateSettings(ok)

    var tooBig = defaultSettings()
    tooBig["logs"]["maxDataSize"] = %(9007199254740992'i64)
    let errs2 = captureValidationError(tooBig)
    check codeAt(errs2, "logs", "maxDataSize") == "validation_max_less_equal_than_required"

  test "smtp validation":
    var emptyEnabled = defaultSettings()
    emptyEnabled["smtp"]["enabled"] = %true
    emptyEnabled["smtp"]["host"] = %""
    emptyEnabled["smtp"]["port"] = %0
    let errs = captureValidationError(emptyEnabled)
    check codeAt(errs, "smtp", "host") == "validation_required"
    check codeAt(errs, "smtp", "port") == "validation_required"

    var invalid = defaultSettings()
    invalid["smtp"]["enabled"] = %true
    invalid["smtp"]["host"] = %"test:test:test"
    invalid["smtp"]["port"] = %(-10)
    invalid["smtp"]["localName"] = %"invalid!"
    invalid["smtp"]["authMethod"] = %"invalid"
    let errs2 = captureValidationError(invalid)
    check codeAt(errs2, "smtp", "host") == "validation_is_host"
    check errs2["smtp"]["host"]["message"].getStr == "Must be a valid IP address or DNS name."
    check codeAt(errs2, "smtp", "port") == "validation_min_greater_equal_than_required"
    check codeAt(errs2, "smtp", "authMethod") == "validation_in_invalid"
    check codeAt(errs2, "smtp", "localName") == "validation_is_host"

    var validAuth = defaultSettings()
    validAuth["smtp"]["enabled"] = %true
    validAuth["smtp"]["host"] = %"example.com"
    validAuth["smtp"]["port"] = %100
    validAuth["smtp"]["authMethod"] = %"LOGIN"
    validAuth["smtp"]["localName"] = %"example.com"
    validateSettings(validAuth)
    var validPlain = validAuth
    validPlain["smtp"]["authMethod"] = %"PLAIN"
    validateSettings(validPlain)
    # disabled with zero/negative host is still host-checked only when non-empty
    var disabled = defaultSettings()
    disabled["smtp"]["host"] = %""
    disabled["smtp"]["port"] = %0
    validateSettings(disabled)

  test "s3 and backups.s3 validation":
    var emptyEnabled = defaultSettings()
    emptyEnabled["s3"]["enabled"] = %true
    let errs = captureValidationError(emptyEnabled)
    for key in ["endpoint", "bucket", "region", "accessKey", "secret"]:
      check codeAt(errs, "s3", key) == "validation_required"

    var badEndpoint = defaultSettings()
    badEndpoint["s3"]["enabled"] = %true
    badEndpoint["s3"]["endpoint"] = %"test:test:test"
    let errs2 = captureValidationError(badEndpoint)
    check codeAt(errs2, "s3", "endpoint") == "validation_is_url"

    var validUrl = defaultSettings()
    validUrl["s3"]["enabled"] = %true
    validUrl["s3"]["endpoint"] = %"https://localhost:8090"
    validUrl["s3"]["bucket"] = %"test"
    validUrl["s3"]["region"] = %"test"
    validUrl["s3"]["accessKey"] = %"test"
    validUrl["s3"]["secret"] = %"test"
    validateSettings(validUrl)

    var validHost = validUrl
    validHost["s3"]["endpoint"] = %"example.com"
    validateSettings(validHost)

    var backupsS3 = defaultSettings()
    backupsS3["backups"]["s3"]["enabled"] = %true
    let errs3 = captureValidationError(backupsS3)
    check codeAt(errs3, "backups", "s3", "bucket") == "validation_required"

  test "backups validation":
    var invalidCron = defaultSettings()
    invalidCron["backups"]["cron"] = %"invalid"
    invalidCron["backups"]["cronMaxKeep"] = %0
    let errs = captureValidationError(invalidCron)
    check codeAt(errs, "backups", "cron") == "validation_invalid_cron"
    check codeAt(errs, "backups", "cronMaxKeep") == "validation_required"

    var negKeep = defaultSettings()
    negKeep["backups"]["cronMaxKeep"] = %(-10)
    let errs2 = captureValidationError(negKeep)
    check codeAt(errs2, "backups", "cronMaxKeep") == "validation_min_greater_equal_than_required"
    check errs2["backups"]["cronMaxKeep"]["message"].getStr == "Must be no less than 1."

    var valid = defaultSettings()
    valid["backups"]["cron"] = %"*/10 * * * *"
    valid["backups"]["cronMaxKeep"] = %1
    validateSettings(valid)

  test "batch validation":
    var zeroEnabled = defaultSettings()
    zeroEnabled["batch"]["enabled"] = %true
    zeroEnabled["batch"]["maxRequests"] = %0
    zeroEnabled["batch"]["timeout"] = %0
    let errs = captureValidationError(zeroEnabled)
    check codeAt(errs, "batch", "maxRequests") == "validation_required"
    check codeAt(errs, "batch", "timeout") == "validation_required"

    var negative = defaultSettings()
    negative["batch"]["maxRequests"] = %(-1)
    negative["batch"]["timeout"] = %(-1)
    negative["batch"]["maxBodySize"] = %(-1)
    let errs2 = captureValidationError(negative)
    check codeAt(errs2, "batch", "maxRequests") == "validation_min_greater_equal_than_required"
    check codeAt(errs2, "batch", "timeout") == "validation_min_greater_equal_than_required"
    check codeAt(errs2, "batch", "maxBodySize") == "validation_min_greater_equal_than_required"

    var valid = defaultSettings()
    valid["batch"]["enabled"] = %true
    valid["batch"]["maxRequests"] = %10
    valid["batch"]["timeout"] = %1
    valid["batch"]["maxBodySize"] = %1
    validateSettings(valid)

  test "rateLimits validation":
    var enabledEmpty = defaultSettings()
    enabledEmpty["rateLimits"]["enabled"] = %true
    enabledEmpty["rateLimits"]["rules"] = %*[]
    let errs = captureValidationError(enabledEmpty)
    check codeAt(errs, "rateLimits", "rules") == "validation_required"

    var invalidRules = defaultSettings()
    invalidRules["rateLimits"]["enabled"] = %true
    invalidRules["rateLimits"]["rules"] = %*[
      {"label": "", "audience": "invalid", "duration": 0, "maxRequests": 0},
      {"label": "!abc", "audience": "", "duration": -1, "maxRequests": -1}
    ]
    invalidRules["rateLimits"]["excludedIPs"] = %*["", "127.0.0.1", "bad"]
    let errs2 = captureValidationError(invalidRules)
    check codeAt(errs2, "rateLimits", "rules", "0", "label") == "validation_required"
    check codeAt(errs2, "rateLimits", "rules", "0", "duration") == "validation_required"
    check codeAt(errs2, "rateLimits", "rules", "0", "maxRequests") == "validation_required"
    check codeAt(errs2, "rateLimits", "rules", "0", "audience") == "validation_in_invalid"
    check codeAt(errs2, "rateLimits", "rules", "1", "label") == "validation_match_invalid"
    check codeAt(errs2, "rateLimits", "rules", "1", "duration") == "validation_min_greater_equal_than_required"
    check codeAt(errs2, "rateLimits", "rules", "1", "maxRequests") == "validation_min_greater_equal_than_required"
    check codeAt(errs2, "rateLimits", "excludedIPs", "0") == "validation_required"
    check not errs2["rateLimits"]["excludedIPs"].hasKey("1")
    check codeAt(errs2, "rateLimits", "excludedIPs", "2") == "validation_invlaid_ip_or_subnet"

    var duplicate = defaultSettings()
    duplicate["rateLimits"]["enabled"] = %true
    duplicate["rateLimits"]["rules"] = %*[
      {"label": "/a", "audience": "", "duration": 1, "maxRequests": 2},
      {"label": "/a", "audience": "@guest", "duration": 1, "maxRequests": 2}
    ]
    let errs3 = captureValidationError(duplicate)
    check codeAt(errs3, "rateLimits", "rules", "1", "label") == "validation_conflicting_rate_limit_rule"

    var nonConflicting = defaultSettings()
    nonConflicting["rateLimits"]["enabled"] = %true
    nonConflicting["rateLimits"]["rules"] = %*[
      {"label": "/a", "audience": "@auth", "duration": 1, "maxRequests": 2},
      {"label": "/a", "audience": "@guest", "duration": 1, "maxRequests": 2},
      {"label": "123_abc", "audience": "", "duration": 1, "maxRequests": 2},
      {"label": "/456-abc", "audience": "", "duration": 1, "maxRequests": 2},
      {"label": "POST /a/b/", "audience": "", "duration": 1, "maxRequests": 2},
      {"label": "*:create", "audience": "", "duration": 1, "maxRequests": 2},
      {"label": "abc:123", "audience": "", "duration": 1, "maxRequests": 2}
    ]
    nonConflicting["rateLimits"]["excludedIPs"] = %*["127.0.0.1", "10.0.0.1/20"]
    validateSettings(nonConflicting)

suite "settings: persistence":
  test "saveSettings validates and persists, loadSettings merges over defaults":
    let app = newTestApp()
    defer: close(app.db)

    let defaults = defaultSettings()
    saveSettings(app, defaults)
    check app.settings["meta"]["appName"].getStr == "Acme"
    let row = app.db.queryOne("SELECT id, value, created, updated FROM _params WHERE id = ?",
      dbValue("settings"))
    check row.isSome
    check row.get["id"].getStr == "settings"
    check row.get["value"].getStr.contains("Acme")
    check row.get["created"].getStr.len > 0

    var s = defaultSettings()
    s["meta"]["appName"] = %"My App"
    s["logs"]["maxDays"] = %9
    s["smtp"]["password"] = %"smtp-pw"
    s["s3"]["secret"] = %"s3-secret"
    saveSettings(app, s)
    check app.settings["meta"]["appName"].getStr == "My App"
    check app.db.scalar("SELECT COUNT(*) FROM _params WHERE id = ?", dbValue("settings")).getInt == 1

    let raw = app.db.scalar("SELECT value FROM _params WHERE id = ?", dbValue("settings")).getStr
    let stored = parseJson(raw)
    check stored["smtp"]["password"].getStr == "smtp-pw"
    check stored["s3"]["secret"].getStr == "s3-secret"

    # invalid settings raise and do not overwrite
    var bad = defaultSettings()
    bad["meta"]["appName"] = %""
    expect ValidationError:
      saveSettings(app, bad)
    check app.settings["meta"]["appName"].getStr == "My App"

    # load partial stored settings merged over defaults into a fresh app
    let app3 = App()
    app3.db = openDb(":memory:")
    app3.db.execScript("""CREATE TABLE "_params" ("id" TEXT PRIMARY KEY, "value" JSON, "created" TEXT, "updated" TEXT);""")
    discard app3.db.exec("INSERT INTO _params (id, value, created, updated) VALUES (?, ?, ?, ?)",
      dbValue("settings"),
      dbValue("""{"meta":{"appName":"FromDB"},"logs":{"maxDays":9}}"""),
      dbValue("2024-01-01 00:00:00.000Z"), dbValue("2024-01-01 00:00:00.000Z"))
    loadSettings(app3)
    check app3.settings["meta"]["appName"].getStr == "FromDB"
    check app3.settings["meta"]["appURL"].getStr == "http://localhost:8090"
    check app3.settings["logs"]["maxDays"].getInt == 9
    check app3.settings["logs"]["logIP"].getBool == true
    check app3.settings["smtp"]["host"].getStr == "smtp.example.com"
    close(app3.db)

  test "loadSettings persists defaults/current settings when row is missing":
    let app = newTestApp()
    defer: close(app.db)
    loadSettings(app)
    check app.settings["meta"]["appName"].getStr == "Acme"
    check app.db.scalar("SELECT COUNT(*) FROM _params WHERE id = ?", dbValue("settings")).getInt == 1

    app.settings["meta"]["appName"] = %"Kept Name"
    discard app.db.exec("DELETE FROM _params")
    loadSettings(app)
    check app.settings["meta"]["appName"].getStr == "Kept Name"
    let raw = app.db.scalar("SELECT value FROM _params WHERE id = ?", dbValue("settings")).getStr
    check raw.contains("Kept Name")

  test "settings encryption round-trip":
    const envName = "PB_TEST_SETTINGS_KEY"
    let key = repeat("a", 32)
    putEnv(envName, key)
    defer: delEnv(envName)

    let app = newTestApp(envName)
    defer: close(app.db)
    var s = defaultSettings()
    s["meta"]["appName"] = %"Encrypted App"
    saveSettings(app, s)

    let raw = app.db.scalar("SELECT value FROM _params WHERE id = ?", dbValue("settings")).getStr
    check raw.len > 0
    check not raw.contains("Encrypted App")
    var plainFailed = false
    try:
      discard parseJson(raw)
    except CatchableError:
      plainFailed = true
    check plainFailed
    let decrypted = decrypt(raw, key)
    let parsed = parseJson(decrypted)
    check parsed["meta"]["appName"].getStr == "Encrypted App"

    # load into another app with the same encryption env
    let app2 = App()
    app2.config = AppConfig(encryptionEnv: envName)
    app2.db = app.db
    loadSettings(app2)
    check app2.settings["meta"]["appName"].getStr == "Encrypted App"

    # missing env key -> error
    delEnv(envName)
    let app3 = App()
    app3.config = AppConfig(encryptionEnv: envName)
    app3.db = openDb(":memory:")
    defer: close(app3.db)
    app3.db.execScript("""CREATE TABLE "_params" ("id" TEXT PRIMARY KEY, "value" JSON, "created" TEXT, "updated" TEXT);""")
    discard app3.db.exec("INSERT INTO _params (id, value, created, updated) VALUES (?, ?, ?, ?)",
      dbValue("settings"), dbValue(raw), dbValue("2024-01-01 00:00:00.000Z"), dbValue("2024-01-01 00:00:00.000Z"))
    expect ValueError:
      loadSettings(app3)

  test "plaintext settings still load when encryption env is configured":
    const envName = "PB_TEST_SETTINGS_KEY_PLAIN"
    putEnv(envName, repeat("b", 32))
    defer: delEnv(envName)
    let app = App()
    app.config = AppConfig(encryptionEnv: envName)
    app.db = openDb(":memory:")
    defer: close(app.db)
    app.db.execScript("""CREATE TABLE "_params" ("id" TEXT PRIMARY KEY, "value" JSON, "created" TEXT, "updated" TEXT);""")
    discard app.db.exec("INSERT INTO _params (id, value, created, updated) VALUES (?, ?, ?, ?)",
      dbValue("settings"), dbValue("""{"meta":{"appName":"Plain"}}"""),
      dbValue("2024-01-01 00:00:00.000Z"), dbValue("2024-01-01 00:00:00.000Z"))
    loadSettings(app)
    check app.settings["meta"]["appName"].getStr == "Plain"

  test "empty s3 secrets are omitted from stored json":
    let app = newTestApp()
    defer: close(app.db)
    let s = defaultSettings()
    saveSettings(app, s)
    let raw = app.db.scalar("SELECT value FROM _params WHERE id = ?", dbValue("settings")).getStr
    let stored = parseJson(raw)
    check stored["smtp"].hasKey("password")
    check not stored["s3"].hasKey("secret")
    check not stored["backups"]["s3"].hasKey("secret")
