import std/[unittest, json, tables, options, strutils]
import coronet/core/[types, fields]
import coronet/db/sqlite

proc `==`(a, b: DbValue): bool =
  if a.kind != b.kind: return false
  case a.kind
  of dvNull: true
  of dvInt: a.i == b.i
  of dvFloat: a.f == b.f
  of dvText: a.s == b.s
  of dvBlob: a.b == b.b

proc testApp(): App =
  App(
    db: openDb(":memory:"),
    collectionsById: initTable[string, Collection](),
    collectionsByName: initTable[string, Collection]()
  )

template withApp(body: untyped) =
  block:
    let app {.inject.} = testApp()
    try:
      body
    finally:
      close(app.db)

proc rec(c: Collection, name: string, value: JsonNode, isNew = true): Record =
  let data = newJObject()
  if not value.isNil:
    data[name] = value
  Record(collection: c, data: data, isNew: isNew)

proc errCode(e: JsonNode): string =
  if e.isNil: return ""
  if e.kind == JObject and e.hasKey("code"): e["code"].getStr else: ""

proc settingsErr(errs: JsonNode, key: string): JsonNode =
  if errs.isNil or errs.kind != JObject: return nil
  if errs.hasKey(key): errs[key] else: nil

proc baseCollection(name = "test_collection"): Collection =
  Collection(id: "col_" & name, name: name, kind: CollectionTypeBase, fields: @[])

suite "fields registry and helpers":
  test "all 14 built-in field types are registered":
    let types = fieldTypes()
    for t in [FieldTypeText, FieldTypeNumber, FieldTypeBool, FieldTypeEmail, FieldTypeUrl,
              FieldTypeEditor, FieldTypeDate, FieldTypeAutodate, FieldTypeSelect,
              FieldTypeJson, FieldTypeFile, FieldTypeRelation, FieldTypePassword,
              FieldTypeGeoPoint]:
      check t in types
      let f = newFieldByType(t)
      check f.typeName == t
    expect ValueError:
      discard newFieldByType("unknown")

  test "defaultFieldId uses crc32 checksum":
    check defaultFieldId(TextField(name: "id")) == "text3208210256"
    check defaultFieldId(TextField(name: "tokenKey")) == "text2504183744"
    check defaultFieldId(EmailField(name: "email")) == "email3885137012"
    check defaultFieldId(BoolField(name: "emailVisibility")) == "bool1547992806"
    check defaultFieldId(BoolField(name: "verified")) == "bool256245529"
    check defaultFieldId(AutodateField(name: "created")) == "autodate2990389176"
    check defaultFieldId(AutodateField(name: "updated")) == "autodate3332085495"

  test "newTextFieldId matches PocketBase default id field":
    let f = newTextFieldId()
    check f.name == "id"
    check f.id == "text3208210256"
    check f.system
    check f.primaryKey
    check f.required
    check f.min == 15 and f.max == 15
    check f.pattern == "^[a-z0-9]+$"
    check f.autogeneratePattern == "[a-z0-9]{15}"
    check f.columnType == "TEXT PRIMARY KEY DEFAULT ('r'||lower(hex(randomblob(7)))) NOT NULL"

  test "fieldsToJson / fieldsFromJson roundtrip":
    let f1 = TextField(id: "text1", name: "title", required: true, min: 2, max: 20,
      pattern: "\\w+", autogeneratePattern: "[a-z]{3}")
    let f2 = NumberField(id: "num1", name: "count", min: some(1.5), max: none(float), onlyInt: true)
    let arr = fieldsToJson(@[Field(f1), Field(f2)])
    check arr.kind == JArray and arr.len == 2
    check arr[0]["type"].getStr == "text"
    check arr[0]["autogeneratePattern"].getStr == "[a-z]{3}"
    check arr[0]["max"].getInt == 20
    check arr[0]["min"].getInt == 2
    check arr[0]["pattern"].getStr == "\\w+"
    check arr[0]["primaryKey"].getBool == false
    check arr[0]["required"].getBool == true
    check arr[1]["min"].getFloat == 1.5
    check arr[1]["max"].kind == JNull
    check arr[1]["onlyInt"].getBool == true
    let parsed = fieldsFromJson(arr)
    check parsed.len == 2
    let p1 = TextField(parsed[0])
    check p1.name == "title" and p1.min == 2 and p1.max == 20 and p1.required
    let p2 = NumberField(parsed[1])
    check p2.onlyInt and p2.min.isSome and p2.min.get == 1.5 and p2.max.isNone

  test "field options JSON keys":
    check fieldToJson(TextField(name: "t")).hasKey("primaryKey")
    check fieldToJson(FileField(name: "f")).hasKey("mimeTypes")
    check not fieldToJson(AutodateField(name: "a")).hasKey("help")
    check not fieldToJson(AutodateField(name: "a")).hasKey("required")
    let relJson = fieldToJson(RelationField(name: "r"))
    for k in ["cascadeDelete", "collectionId", "maxSelect", "minSelect", "required"]:
      check relJson.hasKey(k)
    let numJson = fieldToJson(NumberField(name: "n"))
    check numJson["min"].kind == JNull and numJson["max"].kind == JNull

suite "text field":
  test "basic methods":
    let f = TextField(name: "test")
    check f.typeName == "text"
    check f.columnType == "TEXT DEFAULT '' NOT NULL"
    check not f.isMultiple
    check $f.zeroValue == "\"\""
    let r = rec(baseCollection(), "test", newJNull())
    check f.prepareValue(r, %"").getStr == ""
    check f.prepareValue(r, %"abc").getStr == "abc"
    check f.prepareValue(r, %true).getStr == "true"
    check f.prepareValue(r, %123.456).getStr == "123.456"
    check f.prepareValue(r, %123).getStr == "123"
    check f.toDbValue(r, %"abc") == dbValue("abc")
    check f.fromDbValue(r, dbValue("xyz")).getStr == "xyz"

  test "validate value":
    let c = baseCollection()
    let f = TextField(name: "test", required: true, min: 3, max: 5, pattern: "^[a-z]+$")
    check errCode(f.validateValue(testApp(), rec(c, "test", %"abc"))) == ""
    check errCode(f.validateValue(testApp(), rec(c, "test", %""))) == "validation_required"
    check errCode(f.validateValue(testApp(), rec(c, "test", %"ab"))) == "validation_min_text_constraint"
    check errCode(f.validateValue(testApp(), rec(c, "test", %"abcdef"))) == "validation_max_text_constraint"
    check errCode(f.validateValue(testApp(), rec(c, "test", %"123"))) == "validation_invalid_format"
    check errCode(f.validateValue(testApp(), rec(c, "test", %123))) == "validation_unsupported_value_type"
    let opt = TextField(name: "test", pattern: "\\d+")
    check errCode(opt.validateValue(testApp(), rec(c, "test", %""))) == ""
    check errCode(opt.validateValue(testApp(), rec(c, "test", %"abc"))) == "validation_invalid_format"
    # unicode rune length
    let mn = TextField(name: "test", min: 3)
    check errCode(mn.validateValue(testApp(), rec(c, "test", %"абв"))) == ""
    let mn2 = TextField(name: "test", min: 4)
    check errCode(mn2.validateValue(testApp(), rec(c, "test", %"абв"))) == "validation_min_text_constraint"
    # default max
    let big = TextField(name: "test")
    check errCode(big.validateValue(testApp(), rec(c, "test", %("a".repeat(5001))))) == "validation_max_text_constraint"
    check errCode(big.validateValue(testApp(), rec(c, "test", %("a".repeat(500))))) == ""

  test "primary key validation and duplicate check":
    withApp:
      let c = baseCollection("items")
      app.db.execScript("CREATE TABLE `items` (`id` TEXT PRIMARY KEY)")
      discard app.db.exec("INSERT INTO `items` (`id`) VALUES (?)", dbValue("existingid"))
      let defaultPk = TextField(name: "id", primaryKey: true, required: true, pattern: "^[a-z0-9]+$")
      # default pattern skips duplicate check and plain validators apply
      check errCode(defaultPk.validateValue(app, rec(c, "id", %"abcd"))) == ""
      check errCode(defaultPk.validateValue(app, rec(c, "id", %""))) == "validation_required"
      let customPk = TextField(name: "id", primaryKey: true, required: true, pattern: "^[A-Za-z0-9-]+$")
      check errCode(customPk.validateValue(app, rec(c, "id", %"EXISTINGID"))) == "validation_pk_invalid"
      check errCode(customPk.validateValue(app, rec(c, "id", %"abcd"))) == ""
      # forbidden chars and reserved names
      let pkChars = TextField(name: "id", primaryKey: true)
      check errCode(pkChars.validateValue(app, rec(c, "id", %"abc/"))) == "validation_forbidden_pk_character"
      check errCode(pkChars.validateValue(app, rec(c, "id", %"aUx"))) == "validation_reserved_pk"
      check errCode(pkChars.validateValue(app, rec(c, "id", %"aUx-"))) == ""
      # non PK ignores forbidden chars
      let nonPk = TextField(name: "test")
      check errCode(nonPk.validateValue(app, rec(c, "test", %"abc/"))) == ""
      # existing record pk cannot change
      let oldRec = Record(collection: c, isNew: false,
        original: %*{"id": "oldid"}, data: %*{"id": "newid"})
      check errCode(customPk.validateValue(app, oldRec)) == "validation_pk_change"
      let sameRec = Record(collection: c, isNew: false,
        original: %*{"id": "oldid"}, data: %*{"id": "oldid"})
      check errCode(customPk.validateValue(app, sameRec)) == ""

  test "validate settings":
    let app = testApp()
    let c = baseCollection()
    let good = TextField(id: "test", name: "test")
    check good.validateSettings(app, c).isNil
    let badId = TextField(id: "", name: "test")
    check errCode(settingsErr(badId.validateSettings(app, c), "id")) == "validation_required"
    let longId = TextField(id: "a".repeat(101), name: "test")
    check errCode(settingsErr(longId.validateSettings(app, c), "id")) == "validation_length_out_of_range"
    let badName = TextField(id: "test", name: "test(")
    check errCode(settingsErr(badName.validateSettings(app, c), "name")) == "validation_match_invalid"
    let viaName = TextField(id: "test", name: "a_via_b")
    check errCode(settingsErr(viaName.validateSettings(app, c), "name")) == "validation_found_via"
    let reservedName = TextField(id: "test", name: "expand")
    check errCode(settingsErr(reservedName.validateSettings(app, c), "name")) == "validation_not_in_invalid"
    let longHelp = TextField(id: "test", name: "test", help: "a".repeat(301))
    check errCode(settingsErr(longHelp.validateSettings(app, c), "help")) == "validation_length_out_of_range"

    let pk = TextField(id: "test", name: "test", primaryKey: true, pattern: "\\d+")
    let pkErrs = pk.validateSettings(app, c)
    check not settingsErr(pkErrs, "name").isNil
    check not settingsErr(pkErrs, "required").isNil
    let pkHidden = TextField(id: "test", name: "id", primaryKey: true, required: true,
      hidden: true, pattern: "\\d+")
    check not settingsErr(pkHidden.validateSettings(app, c), "hidden").isNil
    let pkNoPattern = TextField(id: "test", name: "id", primaryKey: true, required: true)
    check not settingsErr(pkNoPattern.validateSettings(app, c), "pattern").isNil
    let c2 = baseCollection()
    c2.fields = @[Field(TextField(id: "id2", name: "id", primaryKey: true)),
                  Field(TextField(id: "test2", name: "other", primaryKey: true))]
    let pk2 = TextField(c2.fields[1])
    check not settingsErr(pk2.validateSettings(app, c2), "primaryKey").isNil

    let badPattern = TextField(id: "test", name: "test", pattern: "(invalid")
    let badPatternErr = settingsErr(badPattern.validateSettings(app, c), "pattern")
    check not badPatternErr.isNil
    check badPatternErr["code"].getStr == "validation_invalid_regex"
    check badPatternErr["message"].getStr == "Error parsing regexp: missing closing ): `(invalid`."
    let badAuto = TextField(id: "test", name: "test", autogeneratePattern: "(invalid")
    let badAutoErr = settingsErr(badAuto.validateSettings(app, c), "autogeneratePattern")
    check not badAutoErr.isNil
    check badAutoErr["message"].getStr == "Error parsing regexp: missing closing ): `(invalid`."
    for (pat, expMsg) in [
      ("[unclosed", "Error parsing regexp: missing closing ]: `[unclosed`."),
      ("*abc", "Error parsing regexp: missing argument to repetition operator: `*`."),
      ("a**", "Error parsing regexp: invalid nested repetition operator: `**`."),
      ("a{2,1}", "Error parsing regexp: invalid repeat count: `{2,1}`."),
      ("[z-a]", "Error parsing regexp: invalid character class range: `z-a`."),
      ("\\", "Error parsing regexp: trailing backslash at end of expression: ``."),
    ]:
      let reErr = settingsErr(TextField(id: "test", name: "test", pattern: pat).validateSettings(app, c), "pattern")
      check not reErr.isNil
      check reErr["code"].getStr == "validation_invalid_regex"
      check reErr["message"].getStr == expMsg
    let conflict = TextField(id: "test", name: "test", pattern: "\\d+", autogeneratePattern: "[a-z]+")
    check not settingsErr(conflict.validateSettings(app, c), "autogeneratePattern").isNil
    let validAuto = TextField(id: "test", name: "test", autogeneratePattern: "[a-z]+")
    check validAuto.validateSettings(app, c).isNil
    check not settingsErr(TextField(id: "test", name: "test", max: 1 shl 53).validateSettings(app, c), "max").isNil
    check not settingsErr(TextField(id: "test", name: "test", min: -1).validateSettings(app, c), "min").isNil
    close(app.db)

  test "onRecordSave autogenerate":
    let f = TextField(name: "slug", autogeneratePattern: "[a-z0-9]{8}")
    let r = rec(baseCollection(), "slug", %"", isNew = true)
    f.onRecordSave(nil, r)
    check r.data["slug"].getStr.len == 8
    let r2 = rec(baseCollection(), "slug", %"existing", isNew = true)
    f.onRecordSave(nil, r2)
    check r2.data["slug"].getStr == "existing"
    let old = rec(baseCollection(), "slug", %"", isNew = false)
    f.onRecordSave(nil, old)
    check old.data["slug"].getStr == ""

suite "number and bool fields":
  test "number basic and validation":
    let f = NumberField(name: "n")
    check f.typeName == "number"
    check f.columnType == "NUMERIC DEFAULT 0 NOT NULL"
    check not f.isMultiple
    check f.zeroValue.kind == JInt and f.zeroValue.getInt == 0
    let r = rec(baseCollection(), "n", newJNull())
    check f.prepareValue(r, %"").getInt == 0
    check f.prepareValue(r, %"test").getInt == 0
    check f.prepareValue(r, %false).getInt == 0
    check f.prepareValue(r, %true).getInt == 1
    check f.prepareValue(r, %(-2)).getInt == -2
    check f.prepareValue(r, %123.456).getFloat == 123.456
    check f.prepareValue(r, %123.0).kind == JInt
    check f.toDbValue(r, %42) == dbValue(42)
    check f.fromDbValue(r, dbValue(42)).getInt == 42

    let c = baseCollection()
    check errCode(f.validateValue(testApp(), rec(c, "n", %"123"))) == "validation_unsupported_value_type"
    check errCode(f.validateValue(testApp(), rec(c, "n", %0))) == ""
    let req = NumberField(name: "n", required: true)
    check errCode(req.validateValue(testApp(), rec(c, "n", %0))) == "validation_required"
    check errCode(req.validateValue(testApp(), rec(c, "n", %123))) == ""
    let oi = NumberField(name: "n", onlyInt: true)
    check errCode(oi.validateValue(testApp(), rec(c, "n", %123.456))) == "validation_only_int_constraint"
    check errCode(oi.validateValue(testApp(), rec(c, "n", %123))) == ""
    let minmax = NumberField(name: "n", min: some(2.0), max: some(2.0))
    check errCode(minmax.validateValue(testApp(), rec(c, "n", %1))) == "validation_min_number_constraint"
    check errCode(minmax.validateValue(testApp(), rec(c, "n", %2))) == ""
    check errCode(minmax.validateValue(testApp(), rec(c, "n", %3))) == "validation_max_number_constraint"
    # Inf/NaN via prepareValue
    let infRec = rec(c, "n", f.prepareValue(r, %"Inf"))
    check errCode(f.validateValue(testApp(), infRec)) == "validation_not_a_number"
    let nanRec = rec(c, "n", f.prepareValue(r, %"NaN"))
    check errCode(f.validateValue(testApp(), nanRec)) == "validation_not_a_number"

  test "number settings":
    let app = testApp()
    let c = baseCollection()
    check NumberField(id: "test", name: "test").validateSettings(app, c).isNil
    check NumberField(id: "test", name: "test", min: some(1.2)).validateSettings(app, c).isNil
    check not settingsErr(NumberField(id: "test", name: "test", onlyInt: true, min: some(1.2)).validateSettings(app, c), "min").isNil
    check not settingsErr(NumberField(id: "test", name: "test", onlyInt: true, max: some(1.2)).validateSettings(app, c), "max").isNil
    check not settingsErr(NumberField(id: "test", name: "test", min: some(2.0), max: some(0.0)).validateSettings(app, c), "max").isNil
    check NumberField(id: "test", name: "test", min: some(2.0), max: some(2.0)).validateSettings(app, c).isNil
    check NumberField(id: "test", name: "test", min: some(2.0), max: some(3.0)).validateSettings(app, c).isNil
    close(app.db)

  test "bool methods":
    let f = BoolField(name: "b")
    check f.typeName == "bool"
    check f.columnType == "BOOLEAN DEFAULT FALSE NOT NULL"
    check not f.isMultiple
    check f.zeroValue.kind == JBool and not f.zeroValue.getBool
    let r = rec(baseCollection(), "b", newJNull())
    check f.prepareValue(r, %"").getBool == false
    check f.prepareValue(r, %"f").getBool == false
    check f.prepareValue(r, %"t").getBool == true
    check f.prepareValue(r, %1).getBool == true
    check f.prepareValue(r, %0).getBool == false
    check f.toDbValue(r, %true) == dbValue(true)
    check f.fromDbValue(r, dbValue(true)).getBool == true
    let c = baseCollection()
    check errCode(f.validateValue(testApp(), rec(c, "b", %123))) == "validation_unsupported_value_type"
    let missing = Record(collection: c, data: newJObject(), isNew: true)
    check errCode(f.validateValue(testApp(), missing)) == "validation_unsupported_value_type"
    check errCode(f.validateValue(testApp(), rec(c, "b", %false))) == ""
    let req = BoolField(name: "b", required: true)
    check errCode(req.validateValue(testApp(), rec(c, "b", %false))) == "validation_required"
    check errCode(req.validateValue(testApp(), rec(c, "b", %true))) == ""
    check BoolField(id: "test", name: "b", required: true).validateSettings(testApp(), c).isNil

suite "email and url fields":
  test "email":
    let f = EmailField(name: "email")
    check f.typeName == "email"
    check f.columnType == "TEXT DEFAULT '' NOT NULL"
    check not f.isMultiple
    check $f.zeroValue == "\"\""
    let r = rec(baseCollection(), "email", newJNull())
    check f.prepareValue(r, %false).getStr == "false"
    check f.prepareValue(r, %"a@b.com").getStr == "a@b.com"
    let c = baseCollection()
    check errCode(f.validateValue(testApp(), rec(c, "email", %123))) == "validation_unsupported_value_type"
    check errCode(f.validateValue(testApp(), rec(c, "email", %""))) == ""
    check errCode(f.validateValue(testApp(), rec(c, "email", %"test@example.com"))) == ""
    check errCode(f.validateValue(testApp(), rec(c, "email", %"invalid"))) == "validation_is_email"
    let req = EmailField(name: "email", required: true)
    check errCode(req.validateValue(testApp(), rec(c, "email", %""))) == "validation_required"
    let only = EmailField(name: "email", onlyDomains: @["example.org", "example.com"])
    check errCode(only.validateValue(testApp(), rec(c, "email", %"test@example.com"))) == ""
    check errCode(only.validateValue(testApp(), rec(c, "email", %"test@other.com"))) == "validation_email_domain_not_allowed"
    let exc = EmailField(name: "email", exceptDomains: @["example.com"])
    check errCode(exc.validateValue(testApp(), rec(c, "email", %"test@example.com"))) == "validation_email_domain_not_allowed"
    check errCode(exc.validateValue(testApp(), rec(c, "email", %"test@other.com"))) == ""

  test "email settings":
    let app = testApp()
    let c = baseCollection()
    check EmailField(id: "test", name: "test").validateSettings(app, c).isNil
    let both = EmailField(id: "test", name: "test", onlyDomains: @["example.com"], exceptDomains: @["example.org"])
    let bothErrs = both.validateSettings(app, c)
    check not settingsErr(bothErrs, "onlyDomains").isNil
    check not settingsErr(bothErrs, "exceptDomains").isNil
    let bad = EmailField(id: "test", name: "test", onlyDomains: @["example.com", "invalid"])
    check not settingsErr(bad.validateSettings(app, c), "onlyDomains").isNil
    check EmailField(id: "test", name: "test", onlyDomains: @["example.com", "example.org"]).validateSettings(app, c).isNil
    close(app.db)

  test "url":
    let f = UrlField(name: "u")
    check f.typeName == "url"
    check f.columnType == "TEXT DEFAULT '' NOT NULL"
    let r = rec(baseCollection(), "u", newJNull())
    check f.prepareValue(r, %true).getStr == "true"
    let c = baseCollection()
    check errCode(f.validateValue(testApp(), rec(c, "u", %""))) == ""
    check errCode(f.validateValue(testApp(), rec(c, "u", %"https://example.com"))) == ""
    check errCode(f.validateValue(testApp(), rec(c, "u", %"http://example.com/path?x=1"))) == ""
    check errCode(f.validateValue(testApp(), rec(c, "u", %"ftp://example.com"))) == "validation_invalid_url"
    check errCode(f.validateValue(testApp(), rec(c, "u", %"example.com"))) == "validation_invalid_url"
    check errCode(f.validateValue(testApp(), rec(c, "u", %"https://"))) == "validation_invalid_url"
    let req = UrlField(name: "u", required: true)
    check errCode(req.validateValue(testApp(), rec(c, "u", %""))) == "validation_required"
    let only = UrlField(name: "u", onlyDomains: @["example.com"])
    check errCode(only.validateValue(testApp(), rec(c, "u", %"https://example.com"))) == ""
    check errCode(only.validateValue(testApp(), rec(c, "u", %"https://other.com"))) == "validation_url_domain_not_allowed"
    let exc = UrlField(name: "u", exceptDomains: @["example.com"])
    check errCode(exc.validateValue(testApp(), rec(c, "u", %"https://example.com"))) == "validation_url_domain_not_allowed"
    check errCode(exc.validateValue(testApp(), rec(c, "u", %"https://other.com"))) == ""
    let both = UrlField(id: "test", name: "test", onlyDomains: @["example.com"], exceptDomains: @["example.org"])
    let errs = both.validateSettings(testApp(), c)
    check not settingsErr(errs, "onlyDomains").isNil
    check not settingsErr(errs, "exceptDomains").isNil

suite "editor, date and autodate fields":
  test "editor":
    let f = EditorField(name: "content")
    check f.typeName == "editor"
    check f.columnType == "TEXT DEFAULT '' NOT NULL"
    let r = rec(baseCollection(), "content", newJNull())
    check f.prepareValue(r, %123.456).getStr == "123.456"
    let c = baseCollection()
    check errCode(f.validateValue(testApp(), rec(c, "content", %123))) == "validation_unsupported_value_type"
    check errCode(f.validateValue(testApp(), rec(c, "content", %""))) == ""
    let req = EditorField(name: "content", required: true)
    check errCode(req.validateValue(testApp(), rec(c, "content", %""))) == "validation_required"
    let small = EditorField(name: "content", maxSize: 5)
    check errCode(small.validateValue(testApp(), rec(c, "content", %"abcdef"))) == "validation_content_size_limit"
    check errCode(small.validateValue(testApp(), rec(c, "content", %"abcde"))) == ""
    check not settingsErr(EditorField(id: "test", name: "test", maxSize: -1).validateSettings(testApp(), c), "maxSize").isNil
    check EditorField(id: "test", name: "test", maxSize: 1).validateSettings(testApp(), c).isNil

  test "date":
    let f = DateField(name: "d")
    check f.typeName == "date"
    check f.columnType == "TEXT DEFAULT '' NOT NULL"
    let r = rec(baseCollection(), "d", newJNull())
    check f.prepareValue(r, %"").getStr == ""
    check f.prepareValue(r, %"invalid").getStr == ""
    check f.prepareValue(r, %"2024-01-01 00:11:22.345Z").getStr == "2024-01-01 00:11:22.345Z"
    check f.toDbValue(r, %"2024-01-01 00:11:22.345Z") == dbValue("2024-01-01 00:11:22.345Z")
    check f.fromDbValue(r, dbValue("2024-01-01 00:11:22.345Z")).getStr == "2024-01-01 00:11:22.345Z"
    let c = baseCollection()
    check errCode(f.validateValue(testApp(), rec(c, "d", %123))) == "validation_unsupported_value_type"
    check errCode(f.validateValue(testApp(), rec(c, "d", %""))) == ""
    let req = DateField(name: "d", required: true)
    check errCode(req.validateValue(testApp(), rec(c, "d", %""))) == "validation_required"
    check errCode(req.validateValue(testApp(), rec(c, "d", %"2024-01-01 00:11:22.345Z"))) == ""
    let ranged = DateField(name: "d", min: "2024-01-02 00:00:00.000Z", max: "2024-01-03 00:00:00.000Z")
    check errCode(ranged.validateValue(testApp(), rec(c, "d", %"2024-01-01 00:00:00.000Z"))) == "validation_min_greater_equal_than_required"
    check errCode(ranged.validateValue(testApp(), rec(c, "d", %"2024-01-04 00:00:00.000Z"))) == "validation_max_less_equal_than_required"
    check errCode(ranged.validateValue(testApp(), rec(c, "d", %"2024-01-02 12:00:00.000Z"))) == ""
    check DateField(id: "test", name: "test").validateSettings(testApp(), c).isNil
    check DateField(id: "test", name: "test", min: "2024-01-01 00:00:00.000Z").validateSettings(testApp(), c).isNil

  test "autodate":
    let f = AutodateField(name: "created", onCreate: true, onUpdate: true)
    check f.typeName == "autodate"
    check f.columnType == "TEXT DEFAULT '' NOT NULL"
    let r = rec(baseCollection(), "created", newJNull())
    check f.prepareValue(r, %"invalid").getStr == ""
    check f.prepareValue(r, %"2024-01-01 00:11:22.345Z").getStr == "2024-01-01 00:11:22.345Z"
    check f.validateValue(testApp(), rec(baseCollection(), "created", %123)).isNil
    let app = testApp()
    let c = baseCollection()
    let errs = AutodateField(id: "test", name: "test").validateSettings(app, c)
    check not settingsErr(errs, "onCreate").isNil
    check not settingsErr(errs, "onUpdate").isNil
    check AutodateField(id: "test", name: "test", onCreate: true).validateSettings(app, c).isNil
    check AutodateField(id: "test", name: "test", onUpdate: true).validateSettings(app, c).isNil

    let oldCol = Collection(id: "sys", name: "sys", kind: CollectionTypeBase,
      fields: @[Field(AutodateField(id: "createdId", name: "created", system: true,
        onCreate: true, onUpdate: false))])
    app.collectionsById["sys"] = oldCol
    let changed = AutodateField(id: "createdId", name: "created", system: true,
      onCreate: false, onUpdate: true)
    let changedErrs = changed.validateSettings(app, oldCol)
    check not settingsErr(changedErrs, "onCreate").isNil
    check not settingsErr(changedErrs, "onUpdate").isNil
    close(app.db)

  test "autodate onRecordSave":
    let c = baseCollection()
    let f = AutodateField(name: "created", onCreate: true, onUpdate: false)
    let newRec = rec(c, "created", %"", isNew = true)
    f.onRecordSave(nil, newRec)
    check newRec.data["created"].getStr.len == 24
    let manualNew = rec(c, "created", %"2024-01-02 03:04:05.678Z", isNew = true)
    f.onRecordSave(nil, manualNew)
    check manualNew.data["created"].getStr == "2024-01-02 03:04:05.678Z"
    let oldRec = rec(c, "created", %"", isNew = false)
    oldRec.original = %*{"created": ""}
    f.onRecordSave(nil, oldRec)
    check oldRec.data["created"].getStr == "" # onUpdate disabled
    let updField = AutodateField(name: "updated", onCreate: true, onUpdate: true)
    let upd = rec(c, "updated", %"2024-01-02 03:04:05.678Z", isNew = false)
    upd.original = %*{"updated": "2024-01-02 03:04:05.678Z"}
    updField.onRecordSave(nil, upd)
    check upd.data["updated"].getStr != "2024-01-02 03:04:05.678Z"
    let manualUpd = rec(c, "updated", %"2024-01-02 03:04:05.678Z", isNew = false)
    manualUpd.original = %*{"updated": "2023-01-01 00:00:00.000Z"}
    updField.onRecordSave(nil, manualUpd)
    check manualUpd.data["updated"].getStr == "2024-01-02 03:04:05.678Z"

suite "select, json, file and relation fields":
  test "select":
    let single = SelectField(name: "s", values: @["a", "b", "c"], maxSelect: 1)
    let multi = SelectField(name: "s", values: @["a", "b", "c"], maxSelect: 2)
    check single.typeName == "select"
    check single.columnType == "TEXT DEFAULT '' NOT NULL"
    check multi.columnType == "JSON DEFAULT '[]' NOT NULL"
    check not single.isMultiple and multi.isMultiple
    check $single.zeroValue == "\"\"" and $multi.zeroValue == "[]"
    let r = rec(baseCollection(), "s", newJNull())
    check $single.prepareValue(r, newJNull()) == "\"\""
    check $single.prepareValue(r, %"a") == "\"a\""
    check $single.prepareValue(r, %"[\"a\",\"b\"]") == "\"b\""
    check $single.prepareValue(r, %["a", "b"]) == "\"b\""
    check $single.prepareValue(r, %123) == "\"123\""
    check $multi.prepareValue(r, newJNull()) == "[]"
    check $multi.prepareValue(r, %"[\"a\",\"a\",\"b\"]") == "[\"a\",\"b\"]"
    check $multi.prepareValue(r, %["a", "", "b", "a"]) == "[\"a\",\"b\"]"
    check single.toDbValue(r, %["a", "b"]) == dbValue("b")
    check multi.toDbValue(r, %["a", "b", "a"]) == dbValue("[\"a\",\"b\"]")
    check $multi.fromDbValue(r, dbValue("[\"a\",\"b\"]")) == "[\"a\",\"b\"]"
    check single.fromDbValue(r, dbValue("a")).getStr == "a"

    let c = baseCollection()
    check errCode(single.validateValue(testApp(), rec(c, "s", %""))) == ""
    let req = SelectField(name: "s", values: @["a"], required: true)
    check errCode(req.validateValue(testApp(), rec(c, "s", %""))) == "validation_required"
    check errCode(single.validateValue(testApp(), rec(c, "s", %"unknown"))) == "validation_invalid_value"
    check errCode(single.validateValue(testApp(), rec(c, "s", %"a"))) == ""
    check errCode(single.validateValue(testApp(), rec(c, "s", %["a", "b"]))) == "validation_too_many_values"
    check errCode(multi.validateValue(testApp(), rec(c, "s", %["a", "b", "a"]))) == ""
    check errCode(multi.validateValue(testApp(), rec(c, "s", %["a", "b", "c"]))) == "validation_too_many_values"
    check not settingsErr(SelectField(id: "test", name: "test").validateSettings(testApp(), c), "values").isNil
    check not settingsErr(SelectField(id: "test", name: "test", values: @["a", "b"], maxSelect: 3).validateSettings(testApp(), c), "maxSelect").isNil
    check SelectField(id: "test", name: "test", values: @["a", "b"], maxSelect: 2).validateSettings(testApp(), c).isNil
    let sj = fieldToJson(multi)
    check sj["values"].kind == JArray
    check sj["maxSelect"].getInt == 2
    check sj.hasKey("required")

  test "json":
    let f = JsonField(name: "j")
    check f.typeName == "json"
    check f.columnType == "JSON DEFAULT NULL"
    check f.zeroValue.kind == JNull
    let r = rec(baseCollection(), "j", newJNull())
    check $f.prepareValue(r, %"null") == "null"
    check f.prepareValue(r, %"null").kind == JNull
    check $f.prepareValue(r, %"") == "\"\""
    check f.prepareValue(r, %"true").kind == JBool and f.prepareValue(r, %"true").getBool
    check f.prepareValue(r, %"false").kind == JBool and not f.prepareValue(r, %"false").getBool
    check f.prepareValue(r, %"test").kind == JString and f.prepareValue(r, %"test").getStr == "test"
    check $f.prepareValue(r, %"123") == "123"
    check $f.prepareValue(r, %"-456") == "-456"
    check $f.prepareValue(r, %"[1,2,3]") == "[1,2,3]"
    check $f.prepareValue(r, %"[1,2,3") == "\"[1,2,3\""
    check $f.prepareValue(r, %"{\"a\":1,\"b\":2}") == "{\"a\":1,\"b\":2}"
    check f.prepareValue(r, %"{\"a\":1,\"b\":2").kind == JString
    check f.prepareValue(r, newJNull()).kind == JNull
    check f.prepareValue(r, %false).kind == JBool
    check f.prepareValue(r, %(-78)).getInt == -78
    check f.prepareValue(r, %123.456).getFloat == 123.456
    # roundtrip including tricky strings
    for val in [newJNull(), newJString("null"), %"test", %123, %[1, 2], %*{"a": 1}]:
      let dbv = f.toDbValue(r, val)
      let back = f.fromDbValue(r, dbv)
      check $back == $val

    let c = baseCollection()
    check errCode(f.validateValue(testApp(), rec(c, "j", newJNull()))) == ""
    let req = JsonField(name: "j", required: true)
    check errCode(req.validateValue(testApp(), rec(c, "j", newJNull()))) == "validation_required"
    check errCode(req.validateValue(testApp(), rec(c, "j", %""))) == "validation_required"
    check errCode(req.validateValue(testApp(), rec(c, "j", %[]))) == "validation_required"
    check errCode(req.validateValue(testApp(), rec(c, "j", %*{}))) == "validation_required"
    check errCode(req.validateValue(testApp(), rec(c, "j", %[1, 2]))) == ""
    check errCode(req.validateValue(testApp(), rec(c, "j", %"aaa"))) == ""
    check errCode(JsonField(name: "j", maxSize: 5).validateValue(testApp(), rec(c, "j", %"aaaa"))) == "validation_json_size_limit"
    check errCode(JsonField(name: "j", maxSize: 5).validateValue(testApp(), rec(c, "j", %"aaa"))) == ""
    check not settingsErr(JsonField(id: "test", name: "test", maxSize: -1).validateSettings(testApp(), c), "maxSize").isNil
    check JsonField(id: "test", name: "test", maxSize: 1).validateSettings(testApp(), c).isNil
    let jj = fieldToJson(f)
    check jj.hasKey("maxSize") and jj.hasKey("required")

  test "file prepare and db":
    let single = FileField(name: "f")
    let multi = FileField(name: "f", maxSelect: 2)
    check single.typeName == "file"
    check single.columnType == "TEXT DEFAULT '' NOT NULL"
    check multi.columnType == "JSON DEFAULT '[]' NOT NULL"
    check not single.isMultiple and multi.isMultiple
    check $single.zeroValue == "\"\"" and $multi.zeroValue == "[]"
    let r = rec(baseCollection(), "f", newJNull())
    check $single.prepareValue(r, newJNull()) == "\"\""
    check $single.prepareValue(r, %123) == "\"123\""
    check $single.prepareValue(r, %"[\"a\"]") == "\"a\""
    check $single.prepareValue(r, %["a", "b"]) == "\"b\""
    check $multi.prepareValue(r, newJNull()) == "[]"
    check $multi.prepareValue(r, %["a", "b", "a"]) == "[\"a\",\"b\"]"
    check single.toDbValue(r, %["a", "b"]) == dbValue("b")
    check multi.toDbValue(r, %["a", "b"]) == dbValue("[\"a\",\"b\"]")
    check $multi.fromDbValue(r, dbValue("[\"a\",\"b\"]")) == "[\"a\",\"b\"]"

  test "file validate":
    let app = testApp()
    let c = baseCollection()
    let single = FileField(name: "f", maxSize: 9999, maxSelect: 1)
    check errCode(single.validateValue(app, rec(c, "f", %""))) == ""
    check errCode(FileField(name: "f", required: true).validateValue(app, rec(c, "f", %""))) == "validation_required"
    # new plain filename not in original -> invalid
    check errCode(single.validateValue(app, rec(c, "f", %"a"))) == "validation_invalid_file"
    # existing filename from original allowed
    let existing = Record(collection: c, isNew: false, data: %*{"f": "old.txt"},
      original: %*{"f": "old.txt"})
    check errCode(single.validateValue(app, existing)) == ""
    # pending upload valid
    let r1 = rec(c, "f", %"")
    r1.newFiles["f"] = @[UploadedFile(fieldName: "f", filename: "test1.txt", content: "test")]
    check errCode(single.validateValue(app, r1)) == ""
    # pending upload too many
    let r2 = rec(c, "f", %"")
    r2.newFiles["f"] = @[UploadedFile(fieldName: "f", filename: "test1.txt", content: "test"),
                         UploadedFile(fieldName: "f", filename: "test2.txt", content: "test")]
    check errCode(single.validateValue(app, r2)) == "validation_too_many_files"
    # pending upload too large
    let r3 = rec(c, "f", %"")
    r3.newFiles["f"] = @[UploadedFile(fieldName: "f", filename: "big.txt", content: "abcdef")]
    check errCode(FileField(name: "f", maxSize: 4).validateValue(app, r3)) == "validation_file_size_limit"
    # mime type
    let r4 = rec(c, "f", %"")
    r4.newFiles["f"] = @[UploadedFile(fieldName: "f", filename: "test1.txt", content: "test")]
    check errCode(FileField(name: "f", mimeTypes: @["a", "b"]).validateValue(app, r4)) == "validation_invalid_mime_type"
    check errCode(FileField(name: "f", mimeTypes: @["text/plain", "b"]).validateValue(app, r4)) == ""
    # existing files ignore size/mime
    let existingMany = Record(collection: c, isNew: false,
      data: %*{"f": ["a.txt", "b.txt"]}, original: %*{"f": ["a.txt", "b.txt"]})
    check errCode(FileField(name: "f", maxSize: 1, maxSelect: 2, mimeTypes: @["a"]).validateValue(app, existingMany)) == ""
    check errCode(FileField(name: "f", maxSelect: 1).validateValue(app, existingMany)) == "validation_too_many_files"
    # existing + new plain invalid
    let existingPlus = Record(collection: c, isNew: false, data: %*{"f": ["a.txt", "new.png"]},
      original: %*{"f": ["a.txt"]})
    check errCode(FileField(name: "f", maxSelect: 99).validateValue(app, existingPlus)) == "validation_invalid_file"
    # settings
    check FileField(id: "test", name: "test").validateSettings(app, c).isNil
    for thumb in ["0x0", "0x0t", "0x0b", "0x0f", "100x"]:
      check not settingsErr(FileField(id: "test", name: "test", thumbs: @["100x200", thumb]).validateSettings(app, c), "thumbs").isNil
    check FileField(id: "test", name: "test", thumbs: @["100x200", "100x40"]).validateSettings(app, c).isNil
    check FileField(id: "test", name: "test", thumbs: @["", "100x200"]).validateSettings(app, c).isNil
    let thumbErrs = settingsErr(FileField(id: "test", name: "test",
      thumbs: @["0x0", "bad"]).validateSettings(app, c), "thumbs")
    check not thumbErrs.isNil
    check thumbErrs.kind == JObject
    check thumbErrs["0"]["code"].getStr == "validation_not_in_invalid"
    check thumbErrs["0"]["message"].getStr == "Must not be in list."
    check thumbErrs["1"]["code"].getStr == "validation_match_invalid"
    check thumbErrs["1"]["message"].getStr == "Must be in a valid format."
    check not settingsErr(FileField(id: "test", name: "test", maxSize: 1 shl 53).validateSettings(app, c), "maxSize").isNil
    check not settingsErr(FileField(id: "test", name: "test", maxSelect: -1).validateSettings(app, c), "maxSelect").isNil
    close(app.db)

  test "relation":
    withApp:
      let target = Collection(id: "rel1", name: "related", kind: CollectionTypeBase, fields: @[])
      app.collectionsById["rel1"] = target
      app.db.execScript("CREATE TABLE `related` (`id` TEXT PRIMARY KEY)")
      discard app.db.exec("INSERT INTO `related` (`id`) VALUES (?)", dbValue("rec1"))
      discard app.db.exec("INSERT INTO `related` (`id`) VALUES (?)", dbValue("rec2"))
      let c = baseCollection()
      let single = RelationField(name: "r", collectionId: "rel1", maxSelect: 1)
      let multi = RelationField(name: "r", collectionId: "rel1", minSelect: 1, maxSelect: 2)
      check single.typeName == "relation"
      check single.columnType == "TEXT DEFAULT '' NOT NULL"
      check multi.columnType == "JSON DEFAULT '[]' NOT NULL"
      check not single.isMultiple and multi.isMultiple
      check $single.zeroValue == "\"\"" and $multi.zeroValue == "[]"
      let tmp = rec(c, "r", newJNull())
      check $single.prepareValue(tmp, %["rec1", "rec2"]) == "\"rec2\""
      check $multi.prepareValue(tmp, %["rec1", "rec1", "rec2"]) == "[\"rec1\",\"rec2\"]"
      check single.toDbValue(tmp, %["rec1", "rec2"]) == dbValue("rec2")
      check multi.toDbValue(tmp, %["rec1", "rec2"]) == dbValue("[\"rec1\",\"rec2\"]")
      check $multi.fromDbValue(tmp, dbValue("[\"rec1\",\"rec2\"]")) == "[\"rec1\",\"rec2\"]"

      check errCode(single.validateValue(app, rec(c, "r", %""))) == ""
      check errCode(RelationField(name: "r", collectionId: "rel1", required: true).validateValue(app, rec(c, "r", %""))) == "validation_required"
      check errCode(single.validateValue(app, rec(c, "r", %"missing"))) == "validation_missing_rel_records"
      check errCode(single.validateValue(app, rec(c, "r", %"rec1"))) == ""
      check errCode(multi.validateValue(app, rec(c, "r", %["rec1", "rec2"]))) == ""
      check errCode(multi.validateValue(app, rec(c, "r", %["rec1", "rec2", "rec1"]))) == ""
      check errCode(RelationField(name: "r", collectionId: "rel1", minSelect: 2, maxSelect: 3).validateValue(app, rec(c, "r", %["rec1"]))) == "validation_not_enough_values"
      check errCode(RelationField(name: "r", collectionId: "nope", maxSelect: 1).validateValue(app, rec(c, "r", %"rec1"))) == "validation_missing_rel_collection"
      # settings
      check not settingsErr(RelationField(id: "test", name: "test").validateSettings(app, c), "collectionId").isNil
      let nameAsId = RelationField(id: "test", name: "test", collectionId: "related")
      check not settingsErr(nameAsId.validateSettings(app, c), "collectionId").isNil
      check RelationField(id: "test", name: "test", collectionId: "rel1").validateSettings(app, c).isNil
      let viewCol = Collection(id: "view1", name: "viewcol", kind: CollectionTypeView, fields: @[])
      app.collectionsById["view1"] = viewCol
      check not settingsErr(RelationField(id: "test", name: "test", collectionId: "view1").validateSettings(app, c), "collectionId").isNil
      let viewBase = Collection(id: "viewbase", name: "viewbase", kind: CollectionTypeView, fields: @[])
      check RelationField(id: "test", name: "test", collectionId: "view1").validateSettings(app, viewBase).isNil
      check not settingsErr(RelationField(id: "test", name: "test", collectionId: "rel1", minSelect: -1).validateSettings(app, c), "minSelect").isNil
      check not settingsErr(RelationField(id: "test", name: "test", collectionId: "rel1", minSelect: 1, maxSelect: 0).validateSettings(app, c), "maxSelect").isNil
      check not settingsErr(RelationField(id: "test", name: "test", collectionId: "rel1", minSelect: 2, maxSelect: 1).validateSettings(app, c), "maxSelect").isNil
      check RelationField(id: "test", name: "test", collectionId: "rel1", minSelect: 2, maxSelect: 2).validateSettings(app, c).isNil
      # relation collection id cannot change
      let old = Collection(id: "oldcol", name: "oldcol", kind: CollectionTypeBase,
        fields: @[Field(RelationField(id: "relfield", name: "r", collectionId: "rel1"))])
      app.collectionsById["oldcol"] = old
      let changed = RelationField(id: "relfield", name: "r", collectionId: target.id & "x")
      check not settingsErr(changed.validateSettings(app, old), "collectionId").isNil

suite "password and geoPoint fields":
  test "password":
    let f = PasswordField(name: "password", min: 8, required: true)
    check f.typeName == "password"
    check f.columnType == "TEXT DEFAULT '' NOT NULL"
    check $f.zeroValue == "\"\""
    let r = rec(baseCollection(), "password", newJNull())
    check f.prepareValue(r, %"$2a$10$abc").getStr == "$2a$10$abc"
    check f.prepareValue(r, %true).getStr == "true"
    check f.toDbValue(r, %"hash") == dbValue("hash")
    check f.fromDbValue(r, dbValue("hash")).getStr == "hash"
    let c = baseCollection()
    check errCode(f.validateValue(testApp(), rec(c, "password", %123))) == "validation_unsupported_value_type"
    check errCode(f.validateValue(testApp(), rec(c, "password", %""))) == "validation_required"
    let okRec = rec(c, "password", %"$2a$10$hash")
    check errCode(f.validateValue(testApp(), okRec)) == ""
    # plain password checked only when passwordChanged
    let short = rec(c, "password", %"hash")
    short.plainPassword = "abc"
    short.passwordChanged = true
    check errCode(f.validateValue(testApp(), short)) == "validation_min_text_constraint"
    short.passwordChanged = false
    check errCode(f.validateValue(testApp(), short)) == ""
    let longRec = rec(c, "password", %"hash")
    longRec.plainPassword = "a".repeat(72)
    longRec.passwordChanged = true
    check errCode(f.validateValue(testApp(), longRec)) == "validation_max_text_constraint"
    let patRec = rec(c, "password", %"hash")
    let patField = PasswordField(name: "password", pattern: "\\d+")
    patRec.plainPassword = "abc"
    patRec.passwordChanged = true
    check errCode(patField.validateValue(testApp(), patRec)) == "validation_invalid_format"
    patRec.plainPassword = "123"
    check errCode(patField.validateValue(testApp(), patRec)) == ""

    let app = testApp()
    check PasswordField(id: "test", name: "test").validateSettings(app, c).isNil
    let badPassErr = settingsErr(PasswordField(id: "test", name: "test", pattern: "(invalid").validateSettings(app, c), "pattern")
    check not badPassErr.isNil
    check badPassErr["message"].getStr == "Error parsing regexp: missing closing ): `(invalid`."
    check not settingsErr(PasswordField(id: "test", name: "test", min: -1).validateSettings(app, c), "min").isNil
    check not settingsErr(PasswordField(id: "test", name: "test", min: 72).validateSettings(app, c), "min").isNil
    check not settingsErr(PasswordField(id: "test", name: "test", min: 2, max: 1).validateSettings(app, c), "max").isNil
    check not settingsErr(PasswordField(id: "test", name: "test", max: 72).validateSettings(app, c), "max").isNil
    check not settingsErr(PasswordField(id: "test", name: "test", cost: 3).validateSettings(app, c), "cost").isNil
    check not settingsErr(PasswordField(id: "test", name: "test", cost: 32).validateSettings(app, c), "cost").isNil
    check PasswordField(id: "test", name: "test", min: 5, max: 10, cost: 12).validateSettings(app, c).isNil
    close(app.db)

  test "geoPoint":
    let f = GeoPointField(name: "loc")
    check f.typeName == "geoPoint"
    check f.columnType == "JSON DEFAULT '{\"lon\":0,\"lat\":0}' NOT NULL"
    check not f.isMultiple
    check $f.zeroValue == "{\"lon\":0,\"lat\":0}"
    let r = rec(baseCollection(), "loc", newJNull())
    check $f.prepareValue(r, newJNull()) == "{\"lon\":0,\"lat\":0}"
    check $f.prepareValue(r, %"") == "{\"lon\":0,\"lat\":0}"
    check $f.prepareValue(r, %*{}) == "{\"lon\":0,\"lat\":0}"
    check $f.prepareValue(r, %*{"lon": 10, "lat": 20}) == "{\"lon\":10,\"lat\":20}"
    check $f.prepareValue(r, %"{\"lon\": 10, \"lat\": 20}") == "{\"lon\":10,\"lat\":20}"
    check $f.prepareValue(r, %*{"lon": -1.5, "lat": 2.5}) == "{\"lon\":-1.5,\"lat\":2.5}"
    check f.toDbValue(r, %*{"lon": 10, "lat": 20}) == dbValue("{\"lon\":10,\"lat\":20}")
    check $f.fromDbValue(r, dbValue("{\"lon\":10,\"lat\":20}")) == "{\"lon\":10,\"lat\":20}"

    let c = baseCollection()
    check errCode(f.validateValue(testApp(), rec(c, "loc", %123))) == "validation_unsupported_value_type"
    check errCode(f.validateValue(testApp(), rec(c, "loc", %*{"lon": 0, "lat": 0}))) == ""
    let req = GeoPointField(name: "loc", required: true)
    check errCode(req.validateValue(testApp(), rec(c, "loc", %*{"lon": 0, "lat": 0}))) == "validation_required"
    check errCode(req.validateValue(testApp(), rec(c, "loc", %*{"lon": 1, "lat": 0}))) == ""
    check errCode(f.validateValue(testApp(), rec(c, "loc", %*{"lon": 0, "lat": 90.1}))) == "validation_invalid_latitude"
    check errCode(f.validateValue(testApp(), rec(c, "loc", %*{"lon": 0, "lat": -90.1}))) == "validation_invalid_latitude"
    check errCode(f.validateValue(testApp(), rec(c, "loc", %*{"lon": 180.1, "lat": 1}))) == "validation_invalid_longitude"
    check errCode(f.validateValue(testApp(), rec(c, "loc", %*{"lon": -180.1, "lat": 1}))) == "validation_invalid_longitude"
    check GeoPointField(id: "test", name: "loc").validateSettings(testApp(), c).isNil
    let gj = fieldToJson(f)
    check gj.hasKey("required")
