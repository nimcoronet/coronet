import std/[unittest, json, tables, options, strutils, algorithm, math]
import regex
import nimbase/core/[types, fields, resolver]
import nimbase/db/[sqlite, query]
import nimbase/tools/[search, inflector]

# ---------------------------------------------------------------------------
# Test fixtures (equivalent collections built by hand, mirroring PB test data)
# ---------------------------------------------------------------------------

proc fText(name: string, hidden = false): Field =
  TextField(name: name, hidden: hidden)
proc fNum(name: string): Field = NumberField(name: name)
proc fBool(name: string): Field = BoolField(name: name)
proc fEmail(name: string): Field = EmailField(name: name)
proc fUrl(name: string): Field = UrlField(name: name)
proc fDate(name: string): Field = DateField(name: name)
proc fAuto(name: string): Field = AutodateField(name: name)
proc fJson(name: string): Field = JsonField(name: name)
proc fGeo(name: string): Field = GeoPointField(name: name)
proc fPass(name: string, hidden = false): Field =
  PasswordField(name: name, hidden: hidden)
proc fSelect(name: string, maxSelect = 1, values: seq[string] = @[]): Field =
  SelectField(name: name, maxSelect: maxSelect, values: values)
proc fFile(name: string, maxSelect = 1): Field =
  FileField(name: name, maxSelect: maxSelect)
proc fRel(name: string, collectionId: string, maxSelect = 1): Field =
  RelationField(name: name, collectionId: collectionId, maxSelect: maxSelect)

proc addCollection(app: App, c: Collection) =
  app.collectionsById[c.id] = c
  app.collectionsByName[c.name.toLowerAscii] = c

proc findColl(app: App, nameOrId: string): Collection =
  if app.collectionsById.hasKey(nameOrId):
    return app.collectionsById[nameOrId]
  app.collectionsByName[nameOrId.toLowerAscii]

proc newTestApp(): App =
  result = App(
    db: openDb(":memory:"),
    collectionsById: initTable[string, Collection](),
    collectionsByName: initTable[string, Collection](),
  )
  let app = result

  let users = Collection(
    id: "_pb_users_auth_", name: "users", kind: CollectionTypeAuth,
    listRule: none(string),
    fields: @[
      fText("id"), fPass("password", hidden = true), fText("tokenKey", hidden = true),
      fEmail("email"), fBool("emailVisibility"), fBool("verified"),
      fText("username"), fText("name"), fFile("avatar", 1), fFile("file", 5),
      fRel("rel", "sz5l5z67tg7gku0", 1), fAuto("created"), fAuto("updated"),
    ],
    indexes: @[
      """CREATE UNIQUE INDEX `__pb_users_auth__username_idx` ON `users` (username)""",
      """CREATE UNIQUE INDEX `__pb_users_auth__email_idx` ON `users` (email) WHERE email != ''""",
      """CREATE UNIQUE INDEX `__pb_users_auth__tokenKey_idx` ON `users` (tokenKey)""",
      """CREATE INDEX `__pb_users_auth__created_idx` ON `users` (`created`)""",
    ],
  )
  addCollection(app, users)

  let demo1 = Collection(
    id: "wsmn24bux7wo113", name: "demo1", kind: CollectionTypeBase,
    listRule: none(string),
    fields: @[
      fText("id"), fText("text"), fBool("bool"), fUrl("url"),
      fSelect("select_one", 1, @["optionA", "optionB", "optionC"]),
      fSelect("select_many", 3, @["optionA", "optionB", "optionC"]),
      fFile("file_one", 1), fFile("file_many", 99), fNum("number"),
      fEmail("email"), fDate("datetime"), fJson("json"),
      fRel("rel_one", "wsmn24bux7wo113", 1),
      fRel("rel_many", "_pb_users_auth_", 9999),
      fGeo("point"), fAuto("created"), fAuto("updated"),
    ],
    indexes: @[
      """CREATE INDEX `_wsmn24bux7wo113_created_idx` ON `demo1` (`created`)""",
    ],
  )
  addCollection(app, demo1)

  let demo2 = Collection(
    id: "sz5l5z67tg7gku0", name: "demo2", kind: CollectionTypeBase,
    listRule: some(""),
    fields: @[
      fText("id"), fText("title"), fBool("active"),
      fAuto("created"), fAuto("updated"),
    ],
    indexes: @[
      """CREATE INDEX `idx_demo2_created` ON `demo2` (`created`)""",
      """CREATE UNIQUE INDEX "idx_unique_demo2_title" on "demo2" ("title")""",
    ],
  )
  addCollection(app, demo2)

  let demo3 = Collection(
    id: "wzlqyes4orhoygb", name: "demo3", kind: CollectionTypeBase,
    listRule: some("// example leading comment...\n@request.auth.id != \"\" && @request.auth.collectionName != \"users\"\n// example trailing comment..."),
    fields: @[
      fText("id"), fText("title"), fFile("files", 99),
      fAuto("created"), fAuto("updated"),
    ],
    indexes: @[
      """CREATE INDEX `_wzlqyes4orhoygb_created_idx` ON `demo3` (`created`)""",
    ],
  )
  addCollection(app, demo3)

  let demo4 = Collection(
    id: "4d1blo5cuycfaca", name: "demo4", kind: CollectionTypeBase,
    listRule: some(""),
    fields: @[
      fText("id"), fText("title"),
      fRel("rel_one_no_cascade", "wzlqyes4orhoygb", 1),
      fRel("rel_one_no_cascade_required", "wzlqyes4orhoygb", 1),
      fRel("rel_one_cascade", "wzlqyes4orhoygb", 1),
      fRel("rel_many_no_cascade", "wzlqyes4orhoygb", 999),
      fRel("rel_many_no_cascade_required", "wzlqyes4orhoygb", 999),
      fRel("rel_many_cascade", "wzlqyes4orhoygb", 999),
      fRel("rel_one_unique", "wzlqyes4orhoygb", 1),
      fRel("rel_many_unique", "wzlqyes4orhoygb", 999),
      fRel("self_rel_one", "4d1blo5cuycfaca", 1),
      fRel("self_rel_many", "4d1blo5cuycfaca", 999),
      fJson("json_array"), fJson("json_object"),
      fAuto("created"), fAuto("updated"),
    ],
    indexes: @[
      """CREATE INDEX `_4d1blo5cuycfaca_created_idx` ON `demo4` (`created`)""",
      """CREATE UNIQUE INDEX `idx_luoQV2A` ON `demo4` (`rel_one_unique`) WHERE rel_one_unique != ''""",
      """CREATE UNIQUE INDEX `idx_IjL94ze` ON `demo4` (`rel_many_unique`) WHERE rel_many_unique != '[]'""",
    ],
  )
  addCollection(app, demo4)

  let demo5 = Collection(
    id: "9n89pl5vkct6330", name: "demo5", kind: CollectionTypeBase,
    listRule: some("select_many:length = 3"),
    fields: @[
      fText("id"), fSelect("select_one", 1), fSelect("select_many", 5),
      fRel("rel_one", "4d1blo5cuycfaca", 1),
      fRel("rel_many", "4d1blo5cuycfaca", 5),
      fNum("total"), fFile("file", 1), fAuto("created"), fAuto("updated"),
    ],
    indexes: @[
      """CREATE INDEX `_9n89pl5vkct6330_created_idx` ON `demo5` (`created`)""",
    ],
  )
  addCollection(app, demo5)

  let nologin = Collection(
    id: "kpv709sk2lqbqk8", name: "nologin", kind: CollectionTypeAuth,
    listRule: some(""),
    fields: @[
      fText("id"), fPass("password", hidden = true), fText("tokenKey", hidden = true),
      fEmail("email"), fBool("emailVisibility"), fBool("verified"),
      fText("username"), fText("name"), fAuto("created"), fAuto("updated"),
    ],
    indexes: @[
      """CREATE UNIQUE INDEX `_kpv709sk2lqbqk8_username_idx` ON `nologin` (username)""",
      """CREATE UNIQUE INDEX `_kpv709sk2lqbqk8_email_idx` ON `nologin` (email) WHERE email != ''""",
    ],
  )
  addCollection(app, nologin)

  let view1 = Collection(
    id: "v9gwnfh02gjq1q0", name: "view1", kind: CollectionTypeView,
    listRule: some("""@request.auth.id != "" && bool = true"""),
    fields: @[
      fText("id"), fText("text"), fBool("bool"), fUrl("url"),
      fSelect("select_one", 1), fSelect("select_many", 3),
      fFile("file_one", 1), fFile("file_many", 99), fNum("number"),
      fEmail("email"), fDate("datetime"), fJson("json"),
      fRel("rel_one", "wsmn24bux7wo113", 1),
      fRel("rel_many", "_pb_users_auth_", 9999),
      fGeo("point"), fAuto("created"),
    ],
  )
  addCollection(app, view1)

  let superusers = Collection(
    id: "_pb_superusers_auth_", name: "_superusers", kind: CollectionTypeAuth,
    listRule: none(string),
    fields: @[
      fText("id"), fPass("password", hidden = true), fText("tokenKey", hidden = true),
      fEmail("email"), fBool("emailVisibility"), fBool("verified"),
      fAuto("created"), fAuto("updated"),
    ],
  )
  addCollection(app, superusers)

proc addCollisionCollection(app: App): Collection =
  let c = Collection(
    id: "collisionTest_id", name: "collisionTest", kind: CollectionTypeBase,
    listRule: none(string),
    fields: @[
      fText("id"),
      fRel("demo1", "wsmn24bux7wo113", 1),
      fRel("demo1_rel_one", "_pb_users_auth_", 1),
    ],
  )
  addCollection(app, c)
  c

proc authRecord(app: App): Record =
  let users = findColl(app, "users")
  Record(
    collection: users, isNew: false,
    data: %*{
      "id": "4q1xlclmfloku33",
      "password": "$2a$13$uULN32dHTkWQIALJP1N54.22HW/K9/qkXqcmsfz2hOA1wGeuUDbfG",
      "tokenKey": "tfYe7rCTX4D2KuWQY3pJjBifgsrMbecyXBatEPjrSfGEGS2jh6",
      "email": "test@example.com",
      "emailVisibility": false,
      "verified": false,
      "username": "users75657",
      "name": "test1",
      "avatar": "",
      "file": [],
      "rel": "llvuca81nly1qls",
      "created": "2022-10-10 10:36:26.879Z",
      "updated": "2022-10-12 11:46:10.490Z",
    },
  )

proc baseRequestInfo(app: App): RequestInfo =
  RequestInfo(
    context: "ctx",
    httpMethod: "",
    query: %*{"a": "", "b": "123"},
    headers: %*{"a": "123", "b": "456"},
    body: %*{
      "a": newJNull(), "b": 123, "number": 10,
      "select_many": ["optionA", "optionC"],
      "rel_one": "test",
      "rel_many": ["test1", "test2"],
      "file_one": "test",
      "file_many": ["test1", "test2", "test3"],
      "self_rel_one": "test",
      "self_rel_many": ["test1"],
      "rel_many_cascade": ["test1", "test2"],
      "rel_one_cascade": "test1",
      "rel_one_no_cascade": "test1",
    },
    auth: authRecord(app),
  )

# ---------------------------------------------------------------------------
# SQL comparison helpers
# ---------------------------------------------------------------------------

proc escapeRegex(s: string): string =
  for c in s:
    if c in {'\\', '^', '$', '.', '|', '?', '*', '+', '(', ')', '[', ']', '{', '}'}:
      result.add '\\'
    result.add c

proc transformExpected(sql: string): string =
  # Go test sources encode SQL ESCAPE '\' as '\\'
  var s = sql.replace("\\\\", "\\")
  var res = ""
  var i = 0
  while i < s.len:
    if i + 1 < s.len and s[i] == '{' and s[i + 1] == ':':
      let closeP = s.find('}', i + 2)
      if closeP >= 0:
        var inner = s[i + 2 ..< closeP]
        if inner.len >= 2 and inner[0] == 'p':
          var allDigits = true
          for k in 1 ..< inner.len:
            if inner[k] < '0' or inner[k] > '9':
              allDigits = false
              break
          if allDigits:
            inner = "pTEST"
        res.add ':'
        res.add inner
        i = closeP + 1
        continue
    if i + 1 < s.len and s[i] == '{' and s[i + 1] == '{':
      let closeP = s.find("}}", i + 2)
      if closeP >= 0:
        res.add '"'
        res.add s[i + 2 ..< closeP]
        res.add '"'
        i = closeP + 2
        continue
    if i + 1 < s.len and s[i] == '[' and s[i + 1] == '[':
      let closeP = s.find("]]", i + 2)
      if closeP >= 0:
        let inner = s[i + 2 ..< closeP]
        let parts = inner.split('.')
        for j, p in parts:
          if j > 0:
            res.add "."
          res.add '"' & p & '"'
        i = closeP + 2
        continue
    if s[i] == '`':
      res.add '"'
      inc i
      continue
    res.add s[i]
    inc i
  result = escapeRegex(res).replace("TEST", "\\w+")

proc sqlMatches(actual, expectedPattern: string): bool =
  let pat = "^" & transformExpected(expectedPattern) & "$"
  contains(actual, re2(pat))

proc expectSql(actual, expectedPattern: string) =
  if not sqlMatches(actual, expectedPattern):
    checkpoint("expected pattern: " & transformExpected(expectedPattern) &
      "\nactual:           " & actual)
  check sqlMatches(actual, expectedPattern)

proc buildScenarioQuery(c: Collection, resolver: RecordFieldResolver,
                        rule: string): string =
  var q = newSelect(quoteIdent(c.name))
  q.selects = @[columnify(c.name) & ".*"]
  let (expr, params) = buildFilterExpr(rule, resolver)
  resolver.updateQuery(q)
  q.andWhere(expr, params)
  q.build()

proc dbgActual(actual, expectedPattern: string) =
  if not sqlMatches(actual, expectedPattern):
    echo "EXPECTED REGEX: ", transformExpected(expectedPattern)
    echo "ACTUAL:         ", actual

# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

suite "RecordFieldResolver allowed fields / hidden flag":
  test "allowed fields are cloned and replaceable":
    let app = newTestApp()
    defer: close(app.db)
    let c = findColl(app, "demo1")
    let r = newRecordFieldResolver(app, c, nil, false)
    check r.allowedFields.len == 8
    var newFields = @["a", "b", "c"]
    r.setAllowedFields(newFields)
    newFields[2] = "d"
    let fields = r.allowedFields
    check fields == @["a", "b", "c"]

  test "allowHiddenFields getter/setter":
    let app = newTestApp()
    defer: close(app.db)
    let c = findColl(app, "demo1")
    let r = newRecordFieldResolver(app, c, nil, false)
    check not r.allowHiddenFields
    r.setAllowHiddenFields(true)
    check r.allowHiddenFields

suite "RecordFieldResolver UpdateQuery SQL":
  test "scenario SQL shapes":
    let app = newTestApp()
    defer: close(app.db)
    let reqInfo = baseRequestInfo(app)
    discard addCollisionCollection(app)

    type Scenario = tuple[name, coll, rule: string, allowHidden: bool, expected: string]
    let scenarios: seq[Scenario] = @[
      (
        "none relation field (with all default operators)", "demo4",
        """title = true || title != 'test' || title ~ 'test1' || title !~ '%test2' || title > 1 || title >= 2 || title < 3 || title <= 4""",
        false,
        """SELECT `demo4`.* FROM `demo4` WHERE ([[demo4.title]] = 1 OR [[demo4.title]] IS NOT {:TEST} OR [[demo4.title]] LIKE {:TEST} ESCAPE '\\' OR [[demo4.title]] NOT LIKE {:TEST} ESCAPE '\\' OR [[demo4.title]] > {:TEST} OR [[demo4.title]] >= {:TEST} OR [[demo4.title]] < {:TEST} OR [[demo4.title]] <= {:TEST})""",
      ),
      (
        "none relation field (with all opt/any operators)", "demo4",
        """title ?= true || title ?!= 'test' || title ?~ 'test1' || title ?!~ '%test2' || title ?> 1 || title ?>= 2 || title ?< 3 || title ?<= 4""",
        false,
        """SELECT `demo4`.* FROM `demo4` WHERE ([[demo4.title]] = 1 OR [[demo4.title]] IS NOT {:TEST} OR [[demo4.title]] LIKE {:TEST} ESCAPE '\\' OR [[demo4.title]] NOT LIKE {:TEST} ESCAPE '\\' OR [[demo4.title]] > {:TEST} OR [[demo4.title]] >= {:TEST} OR [[demo4.title]] < {:TEST} OR [[demo4.title]] <= {:TEST})""",
      ),
      (
        "single direct rel", "demo4", "self_rel_one > true", false,
        """SELECT `demo4`.* FROM `demo4` WHERE [[demo4.self_rel_one]] > 1""",
      ),
      (
        "single direct rel (with id)", "demo4", "self_rel_one.id > true", false,
        """SELECT `demo4`.* FROM `demo4` WHERE [[demo4.self_rel_one]] > 1""",
      ),
      (
        "multiple direct rel (with id)", "demo4", "self_rel_many.id ?> true", false,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo4.self_rel_many]]), json_type([[demo4.self_rel_many]])='array', FALSE) THEN [[demo4.self_rel_many]] ELSE json_array([[demo4.self_rel_many]]) END) `__je-demo4-self_rel_many` LEFT JOIN `demo4` `demo4-self_rel_many` ON [[demo4-self_rel_many.id]] = [[__je-demo4-self_rel_many.value]] WHERE [[demo4-self_rel_many.id]] > 1""",
      ),
      (
        "rel to collection with empty list rule", "demo4",
        "self_rel_one.created > true", false,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN `demo4` `demo4-self_rel_one` ON [[demo4-self_rel_one.id]] = [[demo4.self_rel_one]] WHERE [[demo4-self_rel_one.created]] > 1""",
      ),
      (
        "rel to collection with non-empty list rule", "demo4",
        "rel_one_cascade.created > true", false,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN `demo3` `demo4-rel_one_cascade` ON [[demo4-rel_one_cascade.id]] = [[demo4.rel_one_cascade]] WHERE ((([[demo4-rel_one_cascade.id]] = '' OR [[demo4-rel_one_cascade.id]] IS NULL) OR ({:fTEST} IS NOT '' AND {:fTEST} IS NOT {:tTEST}))) AND ([[demo4-rel_one_cascade.created]] > 1)""",
      ),
      (
        "rel to collection with non-empty list rule (with allowHiddenFields)", "demo4",
        "rel_one_cascade.created > true", true,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN `demo3` `demo4-rel_one_cascade` ON [[demo4-rel_one_cascade.id]] = [[demo4.rel_one_cascade]] WHERE [[demo4-rel_one_cascade.created]] > 1""",
      ),
      (
        "rel to collection with superusers only list rule", "demo1",
        "rel_many.created ?> true", false, "",
      ),
      (
        "rel to collection with superusers only list rule (with allowHiddenFields)", "demo1",
        "rel_many.created ?> true", true,
        """SELECT DISTINCT `demo1`.* FROM `demo1` LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo1.rel_many]]), json_type([[demo1.rel_many]])='array', FALSE) THEN [[demo1.rel_many]] ELSE json_array([[demo1.rel_many]]) END) `__je-demo1-rel_many` LEFT JOIN `users` `demo1-rel_many` ON [[demo1-rel_many.id]] = [[__je-demo1-rel_many.value]] WHERE [[demo1-rel_many.created]] > 1""",
      ),
      (
        "nested rels with all empty list rules", "demo4",
        "self_rel_one.self_rel_one.title > true", false,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN `demo4` `demo4-self_rel_one` ON [[demo4-self_rel_one.id]] = [[demo4.self_rel_one]] LEFT JOIN `demo4` `demo4-self_rel_one-self_rel_one` ON [[demo4-self_rel_one-self_rel_one.id]] = [[demo4-self_rel_one.self_rel_one]] WHERE [[demo4-self_rel_one-self_rel_one.title]] > 1""",
      ),
      (
        "nested rels with non-empty list rule", "demo4",
        "self_rel_one.rel_one_cascade.created > true", false,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN `demo4` `demo4-self_rel_one` ON [[demo4-self_rel_one.id]] = [[demo4.self_rel_one]] LEFT JOIN `demo3` `demo4-self_rel_one-rel_one_cascade` ON [[demo4-self_rel_one-rel_one_cascade.id]] = [[demo4-self_rel_one.rel_one_cascade]] WHERE ((([[demo4-self_rel_one-rel_one_cascade.id]] = '' OR [[demo4-self_rel_one-rel_one_cascade.id]] IS NULL) OR ({:fTEST} IS NOT '' AND {:fTEST} IS NOT {:tTEST}))) AND ([[demo4-self_rel_one-rel_one_cascade.created]] > 1)""",
      ),
      (
        "nested rels with non-empty list rule (joins reuse test)", "demo4",
        "self_rel_one.rel_one_cascade.created > true && self_rel_one.rel_one_cascade.updated > true", false,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN `demo4` `demo4-self_rel_one` ON [[demo4-self_rel_one.id]] = [[demo4.self_rel_one]] LEFT JOIN `demo3` `demo4-self_rel_one-rel_one_cascade` ON [[demo4-self_rel_one-rel_one_cascade.id]] = [[demo4-self_rel_one.rel_one_cascade]] WHERE ((([[demo4-self_rel_one-rel_one_cascade.id]] = '' OR [[demo4-self_rel_one-rel_one_cascade.id]] IS NULL) OR ({:fTEST} IS NOT '' AND {:fTEST} IS NOT {:tTEST}))) AND (([[demo4-self_rel_one-rel_one_cascade.created]] > 1 AND [[demo4-self_rel_one-rel_one_cascade.updated]] > 1))""",
      ),
      (
        "nested rels with non-empty list rule (with allowHiddenFields)", "demo4",
        "self_rel_one.rel_one_cascade.created > true", true,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN `demo4` `demo4-self_rel_one` ON [[demo4-self_rel_one.id]] = [[demo4.self_rel_one]] LEFT JOIN `demo3` `demo4-self_rel_one-rel_one_cascade` ON [[demo4-self_rel_one-rel_one_cascade.id]] = [[demo4-self_rel_one.rel_one_cascade]] WHERE [[demo4-self_rel_one-rel_one_cascade.created]] > 1""",
      ),
      (
        "non-relation field + single rel", "demo4",
        "title > true || self_rel_one.title > true", false,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN `demo4` `demo4-self_rel_one` ON [[demo4-self_rel_one.id]] = [[demo4.self_rel_one]] WHERE ([[demo4.title]] > 1 OR [[demo4-self_rel_one.title]] > 1)""",
      ),
      (
        "nested incomplete relations (opt/any operator)", "demo4",
        "self_rel_many.self_rel_one ?> true", false,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo4.self_rel_many]]), json_type([[demo4.self_rel_many]])='array', FALSE) THEN [[demo4.self_rel_many]] ELSE json_array([[demo4.self_rel_many]]) END) `__je-demo4-self_rel_many` LEFT JOIN `demo4` `demo4-self_rel_many` ON [[demo4-self_rel_many.id]] = [[__je-demo4-self_rel_many.value]] WHERE [[demo4-self_rel_many.self_rel_one]] > 1""",
      ),
      (
        "nested incomplete relations (multi-match operator)", "demo4",
        "self_rel_many.self_rel_one > true", false,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo4.self_rel_many]]), json_type([[demo4.self_rel_many]])='array', FALSE) THEN [[demo4.self_rel_many]] ELSE json_array([[demo4.self_rel_many]]) END) `__je-demo4-self_rel_many` LEFT JOIN `demo4` `demo4-self_rel_many` ON [[demo4-self_rel_many.id]] = [[__je-demo4-self_rel_many.value]] WHERE ((([[demo4-self_rel_many.self_rel_one]] > 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-demo4-self_rel_many.self_rel_one]] as [[multiMatchValue]] FROM `demo4` `__mm-demo4` LEFT JOIN json_each(CASE WHEN iif(json_valid([[__mm-demo4.self_rel_many]]), json_type([[__mm-demo4.self_rel_many]])='array', FALSE) THEN [[__mm-demo4.self_rel_many]] ELSE json_array([[__mm-demo4.self_rel_many]]) END) `__mm-demo4-self_rel_many-je` LEFT JOIN `demo4` `__mm-demo4-self_rel_many` ON [[__mm-demo4-self_rel_many.id]] = [[__mm-demo4-self_rel_many-je.value]] WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] > 1)))))""",
      ),
      (
        "nested complete relations (opt/any operator)", "demo4",
        "self_rel_many.self_rel_one.title ?> true", false,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo4.self_rel_many]]), json_type([[demo4.self_rel_many]])='array', FALSE) THEN [[demo4.self_rel_many]] ELSE json_array([[demo4.self_rel_many]]) END) `__je-demo4-self_rel_many` LEFT JOIN `demo4` `demo4-self_rel_many` ON [[demo4-self_rel_many.id]] = [[__je-demo4-self_rel_many.value]] LEFT JOIN `demo4` `demo4-self_rel_many-self_rel_one` ON [[demo4-self_rel_many-self_rel_one.id]] = [[demo4-self_rel_many.self_rel_one]] WHERE [[demo4-self_rel_many-self_rel_one.title]] > 1""",
      ),
      (
        "nested complete relations (multi-match operator)", "demo4",
        "self_rel_many.self_rel_one.title > true", false,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo4.self_rel_many]]), json_type([[demo4.self_rel_many]])='array', FALSE) THEN [[demo4.self_rel_many]] ELSE json_array([[demo4.self_rel_many]]) END) `__je-demo4-self_rel_many` LEFT JOIN `demo4` `demo4-self_rel_many` ON [[demo4-self_rel_many.id]] = [[__je-demo4-self_rel_many.value]] LEFT JOIN `demo4` `demo4-self_rel_many-self_rel_one` ON [[demo4-self_rel_many-self_rel_one.id]] = [[demo4-self_rel_many.self_rel_one]] WHERE ((([[demo4-self_rel_many-self_rel_one.title]] > 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-demo4-self_rel_many-self_rel_one.title]] as [[multiMatchValue]] FROM `demo4` `__mm-demo4` LEFT JOIN json_each(CASE WHEN iif(json_valid([[__mm-demo4.self_rel_many]]), json_type([[__mm-demo4.self_rel_many]])='array', FALSE) THEN [[__mm-demo4.self_rel_many]] ELSE json_array([[__mm-demo4.self_rel_many]]) END) `__mm-demo4-self_rel_many-je` LEFT JOIN `demo4` `__mm-demo4-self_rel_many` ON [[__mm-demo4-self_rel_many.id]] = [[__mm-demo4-self_rel_many-je.value]] LEFT JOIN `demo4` `__mm-demo4-self_rel_many-self_rel_one` ON [[__mm-demo4-self_rel_many-self_rel_one.id]] = [[__mm-demo4-self_rel_many.self_rel_one]] WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] > 1)))))""",
      ),
      (
        "back relations via single relation field (without unique index)", "demo3",
        "demo4_via_rel_one_cascade.id = true", false,
        """SELECT DISTINCT `demo3`.* FROM `demo3` LEFT JOIN `demo4` `demo3-demo4_via_rel_one_cascade` ON [[demo3-demo4_via_rel_one_cascade.rel_one_cascade]] = [[demo3.id]] WHERE ((([[demo3-demo4_via_rel_one_cascade.id]] = 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-demo3-demo4_via_rel_one_cascade.id]] as [[multiMatchValue]] FROM `demo3` `__mm-demo3` LEFT JOIN `demo4` `__mm-demo3-demo4_via_rel_one_cascade` ON [[__mm-demo3-demo4_via_rel_one_cascade.rel_one_cascade]] = [[__mm-demo3.id]] WHERE `__mm-demo3`.`id` = `demo3`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] = 1)))))""",
      ),
      (
        "back relations via single relation field (with unique index)", "demo3",
        "demo4_via_rel_one_unique.id = true", false,
        """SELECT DISTINCT `demo3`.* FROM `demo3` LEFT JOIN `demo4` `demo3-demo4_via_rel_one_unique` ON [[demo3-demo4_via_rel_one_unique.rel_one_unique]] = [[demo3.id]] WHERE [[demo3-demo4_via_rel_one_unique.id]] = 1""",
      ),
      (
        "back relations via multiple relation field (opt/any operators)", "demo3",
        "demo4_via_rel_many_cascade.id ?= true", false,
        """SELECT DISTINCT `demo3`.* FROM `demo3` LEFT JOIN `demo4` `demo3-demo4_via_rel_many_cascade` ON [[demo3.id]] IN (SELECT [[__je-demo3-demo4_via_rel_many_cascade.value]] FROM json_each(CASE WHEN iif(json_valid([[demo3-demo4_via_rel_many_cascade.rel_many_cascade]]), json_type([[demo3-demo4_via_rel_many_cascade.rel_many_cascade]])='array', FALSE) THEN [[demo3-demo4_via_rel_many_cascade.rel_many_cascade]] ELSE json_array([[demo3-demo4_via_rel_many_cascade.rel_many_cascade]]) END) {{__je-demo3-demo4_via_rel_many_cascade}}) WHERE [[demo3-demo4_via_rel_many_cascade.id]] = 1""",
      ),
      (
        "back relations via multiple relation field (multi-match operators)", "demo3",
        "demo4_via_rel_many_cascade.id = true", false,
        """SELECT DISTINCT `demo3`.* FROM `demo3` LEFT JOIN `demo4` `demo3-demo4_via_rel_many_cascade` ON [[demo3.id]] IN (SELECT [[__je-demo3-demo4_via_rel_many_cascade.value]] FROM json_each(CASE WHEN iif(json_valid([[demo3-demo4_via_rel_many_cascade.rel_many_cascade]]), json_type([[demo3-demo4_via_rel_many_cascade.rel_many_cascade]])='array', FALSE) THEN [[demo3-demo4_via_rel_many_cascade.rel_many_cascade]] ELSE json_array([[demo3-demo4_via_rel_many_cascade.rel_many_cascade]]) END) {{__je-demo3-demo4_via_rel_many_cascade}}) WHERE ((([[demo3-demo4_via_rel_many_cascade.id]] = 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-demo3-demo4_via_rel_many_cascade.id]] as [[multiMatchValue]] FROM `demo3` `__mm-demo3` LEFT JOIN `demo4` `__mm-demo3-demo4_via_rel_many_cascade` ON [[__mm-demo3.id]] IN (SELECT [[__je-__mm-demo3-demo4_via_rel_many_cascade.value]] FROM json_each(CASE WHEN iif(json_valid([[__mm-demo3-demo4_via_rel_many_cascade.rel_many_cascade]]), json_type([[__mm-demo3-demo4_via_rel_many_cascade.rel_many_cascade]])='array', FALSE) THEN [[__mm-demo3-demo4_via_rel_many_cascade.rel_many_cascade]] ELSE json_array([[__mm-demo3-demo4_via_rel_many_cascade.rel_many_cascade]]) END) {{__je-__mm-demo3-demo4_via_rel_many_cascade}}) WHERE `__mm-demo3`.`id` = `demo3`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] = 1)))))""",
      ),
      (
        "@collection join (opt/any operators)", "demo4",
        "@collection.demo1.text ?> true || @collection.demo2.active ?> true || @collection.demo1:demo1_alias.file_one ?> true",
        true,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN `demo1` `__collection-demo1` LEFT JOIN `demo2` `__collection-demo2` LEFT JOIN `demo1` `__collection_alias-demo1_alias` WHERE ([[__collection-demo1.text]] > 1 OR [[__collection-demo2.active]] > 1 OR [[__collection_alias-demo1_alias.file_one]] > 1)""",
      ),
      (
        "@collection join (multi-match operators)", "demo4",
        "@collection.demo1.text > true || @collection.demo2.active > true || @collection.demo1.file_one > true",
        true,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN `demo1` `__collection-demo1` LEFT JOIN `demo2` `__collection-demo2` WHERE ((([[__collection-demo1.text]] > 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-__collection-demo1.text]] as [[multiMatchValue]] FROM `demo4` `__mm-demo4` LEFT JOIN `demo1` `__mm-__collection-demo1` WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] > 1)))) OR (([[__collection-demo2.active]] > 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-__collection-demo2.active]] as [[multiMatchValue]] FROM `demo4` `__mm-demo4` LEFT JOIN `demo2` `__mm-__collection-demo2` WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] > 1)))) OR (([[__collection-demo1.file_one]] > 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-__collection-demo1.file_one]] as [[multiMatchValue]] FROM `demo4` `__mm-demo4` LEFT JOIN `demo1` `__mm-__collection-demo1` WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] > 1)))))""",
      ),
      (
        "@request.auth fields", "demo4",
        "@request.auth.id > true || @request.auth.username > true || @request.auth.rel.title > true || @request.body.demo < true || @request.auth.missingA.missingB > false",
        true,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN `users` `__auth-users` ON `__auth-users`.`id`={:p0} LEFT JOIN `demo2` `__auth-users-rel` ON [[__auth-users-rel.id]] = [[__auth-users.rel]] WHERE ({:TEST} > 1 OR [[__auth-users.username]] > 1 OR [[__auth-users-rel.title]] > 1 OR NULL < 1 OR NULL > 0)""",
      ),
      (
        "@request.* static fields", "demo4",
        "@request.context = true || @request.query.a = true || @request.query.b = true || @request.query.missing = true || @request.headers.a = true || @request.headers.missing = true",
        true,
        """SELECT `demo4`.* FROM `demo4` WHERE ({:TEST} = 1 OR '' = 1 OR {:TEST} = 1 OR '' = 1 OR {:TEST} = 1 OR '' = 1)""",
      ),
      (
        "direct hidden field (add emailVisibility)", "users",
        "email > true", false,
        """SELECT `users`.* FROM `users` WHERE ((([[users.email]] > 1) AND ([[users.emailVisibility]] = TRUE)))""",
      ),
      (
        "direct hidden field (force ignore emailVisibility)", "users",
        "email > true", true,
        """SELECT `users`.* FROM `users` WHERE [[users.email]] > 1""",
      ),
      (
        "mixed regular with hidden field and modifier (add emailVisibility)", "nologin",
        "id > true || email > true || email:lower > false", false,
        """SELECT `nologin`.* FROM `nologin` WHERE ([[nologin.id]] > 1 OR (([[nologin.email]] > 1) AND ([[nologin.emailVisibility]] = TRUE)) OR ((LOWER([[nologin.email]]) > 0) AND ([[nologin.emailVisibility]] = TRUE)))""",
      ),
      (
        "system filters in a public auth collection with hidden field and no allowHiddenFields", "demo4",
        "@collection.nologin.email > true || @request.auth.email > true", false,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN `nologin` `__collection-nologin` WHERE ((((([[__collection-nologin.email]] > 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-__collection-nologin.email]] as [[multiMatchValue]] FROM `demo4` `__mm-demo4` LEFT JOIN `nologin` `__mm-__collection-nologin` WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] > 1))))) AND ([[__collection-nologin.emailVisibility]] = TRUE)) OR {:TEST} > 1)""",
      ),
      (
        "system filters in a superuser auth collection with hidden field and NO allowHiddenFields", "demo4",
        "@collection.users.email > true || @request.auth.email > true", false, "",
      ),
      (
        "system filters in a superuser auth collection with hidden field and allowHiddenFields", "demo4",
        "@collection.users.email > true || @request.auth.email > true", true,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN `users` `__collection-users` WHERE ((([[__collection-users.email]] > 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-__collection-users.email]] as [[multiMatchValue]] FROM `demo4` `__mm-demo4` LEFT JOIN `users` `__mm-__collection-users` WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] > 1)))) OR {:TEST} > 1)""",
      ),
      (
        "collection filter in a non-empty list rule collection", "demo4",
        "@collection.demo3.title > true", false,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN `demo3` `__collection-demo3` WHERE ((([[__collection-demo3.id]] = '' OR [[__collection-demo3.id]] IS NULL) OR ({:fTEST} IS NOT '' AND {:fTEST} IS NOT {:tTEST}))) AND (((([[__collection-demo3.title]] > 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-__collection-demo3.title]] as [[multiMatchValue]] FROM `demo4` `__mm-demo4` LEFT JOIN `demo3` `__mm-__collection-demo3` WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] > 1))))))""",
      ),
      (
        "collection filter in a non-empty list rule collection (with allowHiddenFields)", "demo4",
        "@collection.demo3.title > true", true,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN `demo3` `__collection-demo3` WHERE ((([[__collection-demo3.title]] > 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-__collection-demo3.title]] as [[multiMatchValue]] FROM `demo4` `__mm-demo4` LEFT JOIN `demo3` `__mm-__collection-demo3` WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] > 1)))))""",
      ),
      (
        "static @request fields with :lower modifier", "demo1",
        "@request.body.a:lower > true || @request.body.b:lower > true || @request.body.c:lower > true || @request.query.a:lower > true || @request.query.b:lower > true || @request.query.c:lower > true || @request.headers.a:lower > true || @request.headers.c:lower > true",
        false,
        """SELECT `demo1`.* FROM `demo1` WHERE (NULL > 1 OR LOWER({:TEST}) > 1 OR NULL > 1 OR LOWER({:TEST}) > 1 OR LOWER({:TEST}) > 1 OR NULL > 1 OR LOWER({:TEST}) > 1 OR NULL > 1)""",
      ),
      (
        "isset modifier", "demo1",
        "@request.body.a:isset > true || @request.body.b:isset > true || @request.body.c:isset > true || @request.query.a:isset > true || @request.query.b:isset > true || @request.query.c:isset > true || @request.headers.a:isset > true || @request.headers.c:isset > true",
        false,
        """SELECT `demo1`.* FROM `demo1` WHERE (TRUE > 1 OR TRUE > 1 OR FALSE > 1 OR TRUE > 1 OR TRUE > 1 OR FALSE > 1 OR TRUE > 1 OR FALSE > 1)""",
      ),
      (
        "@request.body.rel.* fields", "demo4",
        "@request.body.rel_one_cascade.title > true && @request.body.rel_one_no_cascade.title < true && @request.body.self_rel_many.title = true",
        false,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN `demo3` `__data-demo3-rel_one_cascade` ON [[__data-demo3-rel_one_cascade.id]]={:p0} LEFT JOIN `demo3` `__data-demo3-rel_one_no_cascade` ON [[__data-demo3-rel_one_no_cascade.id]]={:p1} LEFT JOIN `demo4` `__data-demo4-self_rel_many` ON [[__data-demo4-self_rel_many.id]]={:p2} WHERE (((([[__data-demo3-rel_one_cascade.id]] = '' OR [[__data-demo3-rel_one_cascade.id]] IS NULL) OR ({:fTEST} IS NOT '' AND {:fTEST} IS NOT {:tTEST}))) AND ((([[__data-demo3-rel_one_no_cascade.id]] = '' OR [[__data-demo3-rel_one_no_cascade.id]] IS NULL) OR ({:fTEST} IS NOT '' AND {:fTEST} IS NOT {:tTEST})))) AND (([[__data-demo3-rel_one_cascade.title]] > 1 AND [[__data-demo3-rel_one_no_cascade.title]] < 1 AND (([[__data-demo4-self_rel_many.title]] = 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-__data-demo4-self_rel_many.title]] as [[multiMatchValue]] FROM `demo4` `__mm-demo4` LEFT JOIN `demo4` `__mm-__data-demo4-self_rel_many` ON [[__mm-__data-demo4-self_rel_many.id]]={:p13} WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] = 1))))))""",
      ),
      (
        "@request.body.arrayable:each fields", "demo1",
        "@request.body.select_one:each > true && @request.body.select_one:each ?< true && @request.body.select_many:each > true && @request.body.select_many:each ?< true && @request.body.file_one:each > true && @request.body.file_one:each ?< true && @request.body.file_many:each > true && @request.body.file_many:each ?< true && @request.body.rel_one:each > true && @request.body.rel_one:each ?< true && @request.body.rel_many:each > true && @request.body.rel_many:each ?< true",
        false,
        """SELECT DISTINCT `demo1`.* FROM `demo1` LEFT JOIN json_each({:dataEachTEST}) `__dataEach_je-select_one` LEFT JOIN json_each({:dataEachTEST}) `__dataEach_je-select_many` LEFT JOIN json_each({:dataEachTEST}) `__dataEach_je-file_one` LEFT JOIN json_each({:dataEachTEST}) `__dataEach_je-file_many` LEFT JOIN json_each({:dataEachTEST}) `__dataEach_je-rel_one` LEFT JOIN json_each({:dataEachTEST}) `__dataEach_je-rel_many` WHERE ([[__dataEach_je-select_one.value]] > 1 AND [[__dataEach_je-select_one.value]] < 1 AND (([[__dataEach_je-select_many.value]] > 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-__dataEach_je-select_many.value]] as [[multiMatchValue]] FROM `demo1` `__mm-demo1` LEFT JOIN json_each({:mmdataEachTEST}) `__mm-__dataEach_je-select_many` WHERE `__mm-demo1`.`id` = `demo1`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] > 1)))) AND [[__dataEach_je-select_many.value]] < 1 AND [[__dataEach_je-file_one.value]] > 1 AND [[__dataEach_je-file_one.value]] < 1 AND (([[__dataEach_je-file_many.value]] > 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-__dataEach_je-file_many.value]] as [[multiMatchValue]] FROM `demo1` `__mm-demo1` LEFT JOIN json_each({:mmdataEachTEST}) `__mm-__dataEach_je-file_many` WHERE `__mm-demo1`.`id` = `demo1`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] > 1)))) AND [[__dataEach_je-file_many.value]] < 1 AND [[__dataEach_je-rel_one.value]] > 1 AND [[__dataEach_je-rel_one.value]] < 1 AND (([[__dataEach_je-rel_many.value]] > 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-__dataEach_je-rel_many.value]] as [[multiMatchValue]] FROM `demo1` `__mm-demo1` LEFT JOIN json_each({:mmdataEachTEST}) `__mm-__dataEach_je-rel_many` WHERE `__mm-demo1`.`id` = `demo1`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] > 1)))) AND [[__dataEach_je-rel_many.value]] < 1)""",
      ),
      (
        "@request.body.arrayable:length fields", "demo1",
        "@request.body.select_one:length > 1 && @request.body.select_one:length ?> 2 && @request.body.select_many:length < 3 && @request.body.select_many:length ?> 4 && @request.body.rel_one:length = 5 && @request.body.rel_one:length ?= 6 && @request.body.rel_many:length != 7 && @request.body.rel_many:length ?!= 8 && @request.body.file_one:length = 9 && @request.body.file_one:length ?= 0 && @request.body.file_many:length != 1 && @request.body.file_many:length ?!= 2",
        false,
        """SELECT `demo1`.* FROM `demo1` WHERE (0 > {:TEST} AND 0 > {:TEST} AND 2 < {:TEST} AND 2 > {:TEST} AND 1 = {:TEST} AND 1 = {:TEST} AND 2 IS NOT {:TEST} AND 2 IS NOT {:TEST} AND 1 = {:TEST} AND 1 = {:TEST} AND 3 IS NOT {:TEST} AND 3 IS NOT {:TEST})""",
      ),
      (
        "request body :changed modifier with non-existing collection field", "demo1",
        "@request.body.a:changed > 1", true, "",
      ),
      (
        "regular body :changed modifier", "demo1",
        "@request.body.number:changed = false && @request.body.email:changed = true && @request.body.number:changed = @request.body.select_many:changed",
        true,
        """SELECT `demo1`.* FROM `demo1` WHERE ((TRUE = 1 AND {:TEST} IS NOT [[demo1.number]]) IS 0 AND (FALSE = 1 AND ('' IS NOT [[demo1.email]] AND [[demo1.email]] IS NOT NULL)) IS 1 AND (TRUE = 1 AND {:TEST} IS NOT [[demo1.number]]) IS (TRUE = 1 AND {:TEST} IS NOT [[demo1.select_many]]))""",
      ),
      (
        "geoPoint props access", "view1",
        "point = '' || point.lat > 1 || point.lon < 2 || point.something > 3",
        false,
        """SELECT `view1`.* FROM `view1` WHERE (([[view1.point]] = '' OR [[view1.point]] IS NULL) OR (CASE WHEN json_valid([[view1.point]]) THEN JSON_EXTRACT([[view1.point]], '$.lat') ELSE JSON_EXTRACT(json_object('pb', [[view1.point]]), '$.pb.lat') END) > {:TEST} OR (CASE WHEN json_valid([[view1.point]]) THEN JSON_EXTRACT([[view1.point]], '$.lon') ELSE JSON_EXTRACT(json_object('pb', [[view1.point]]), '$.pb.lon') END) < {:TEST} OR (CASE WHEN json_valid([[view1.point]]) THEN JSON_EXTRACT([[view1.point]], '$.something') ELSE JSON_EXTRACT(json_object('pb', [[view1.point]]), '$.pb.something') END) > {:TEST})""",
      ),
      (
        "strftime with fixed string as time-value against known empty value (null normalizations)", "demo5",
        "strftime('%Y-%m', '2026-01-01') = ''", false,
        """SELECT `demo5`.* FROM `demo5` WHERE ((strftime({:TEST},{:TEST}) = '' OR strftime({:TEST},{:TEST}) IS NULL))""",
      ),
      (
        "strftime without multi-match", "demo5",
        "strftime('%Y-%m', rel_one.created) = true", false,
        """SELECT DISTINCT `demo5`.* FROM `demo5` LEFT JOIN `demo4` `demo5-rel_one` ON [[demo5-rel_one.id]] = [[demo5.rel_one]] WHERE strftime({:TEST},[[demo5-rel_one.created]]) = 1""",
      ),
      (
        "strftime with multi-match", "demo5",
        "strftime('%Y-%m', rel_many.created) = true", false,
        """SELECT DISTINCT `demo5`.* FROM `demo5` LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo5.rel_many]]), json_type([[demo5.rel_many]])='array', FALSE) THEN [[demo5.rel_many]] ELSE json_array([[demo5.rel_many]]) END) `__je-demo5-rel_many` LEFT JOIN `demo4` `demo5-rel_many` ON [[demo5-rel_many.id]] = [[__je-demo5-rel_many.value]] WHERE (((strftime({:TEST},[[demo5-rel_many.created]]) = 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT strftime({:TEST},[[__mm-demo5-rel_many.created]]) as [[multiMatchValue]] FROM `demo5` `__mm-demo5` LEFT JOIN json_each(CASE WHEN iif(json_valid([[__mm-demo5.rel_many]]), json_type([[__mm-demo5.rel_many]])='array', FALSE) THEN [[__mm-demo5.rel_many]] ELSE json_array([[__mm-demo5.rel_many]]) END) `__mm-demo5-rel_many-je` LEFT JOIN `demo4` `__mm-demo5-rel_many` ON [[__mm-demo5-rel_many.id]] = [[__mm-demo5-rel_many-je.value]] WHERE `__mm-demo5`.`id` = `demo5`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] = 1)))))""",
      ),
      (
        "joins collision check", "collisionTest",
        "demo1.rel_one.email = demo1_rel_one.email", true,
        """SELECT DISTINCT `collisionTest`.* FROM `collisionTest` LEFT JOIN `demo1` `collisionTest-demo1` ON [[collisionTest-demo1.id]] = [[collisionTest.demo1]] LEFT JOIN `demo1` `collisionTest-demo1-rel_one` ON [[collisionTest-demo1-rel_one.id]] = [[collisionTest-demo1.rel_one]] LEFT JOIN `users` `collisionTest-demo1_rel_one` ON [[collisionTest-demo1_rel_one.id]] = [[collisionTest.demo1_rel_one]] WHERE COALESCE([[collisionTest-demo1-rel_one.email]], '') = COALESCE([[collisionTest-demo1_rel_one.email]], '')""",
      ),
      (
        "repeated nested relations (opt/any operator)", "demo4",
        "self_rel_many.self_rel_one.self_rel_many.self_rel_one.title ?> true", false,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo4.self_rel_many]]), json_type([[demo4.self_rel_many]])='array', FALSE) THEN [[demo4.self_rel_many]] ELSE json_array([[demo4.self_rel_many]]) END) `__je-demo4-self_rel_many` LEFT JOIN `demo4` `demo4-self_rel_many` ON [[demo4-self_rel_many.id]] = [[__je-demo4-self_rel_many.value]] LEFT JOIN `demo4` `demo4-self_rel_many-self_rel_one` ON [[demo4-self_rel_many-self_rel_one.id]] = [[demo4-self_rel_many.self_rel_one]] LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo4-self_rel_many-self_rel_one.self_rel_many]]), json_type([[demo4-self_rel_many-self_rel_one.self_rel_many]])='array', FALSE) THEN [[demo4-self_rel_many-self_rel_one.self_rel_many]] ELSE json_array([[demo4-self_rel_many-self_rel_one.self_rel_many]]) END) `__je-demo4-self_rel_many-self_rel_one-self_rel_many` LEFT JOIN `demo4` `demo4-self_rel_many-self_rel_one-self_rel_many` ON [[demo4-self_rel_many-self_rel_one-self_rel_many.id]] = [[__je-demo4-self_rel_many-self_rel_one-self_rel_many.value]] LEFT JOIN `demo4` `demo4-self_rel_many-self_rel_one-self_rel_many-self_rel_one` ON [[demo4-self_rel_many-self_rel_one-self_rel_many-self_rel_one.id]] = [[demo4-self_rel_many-self_rel_one-self_rel_many.self_rel_one]] WHERE [[demo4-self_rel_many-self_rel_one-self_rel_many-self_rel_one.title]] > 1""",
      ),
      (
        "repeated nested relations (multi-match operator)", "demo4",
        "self_rel_many.self_rel_one.self_rel_many.self_rel_one.title > true", false,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo4.self_rel_many]]), json_type([[demo4.self_rel_many]])='array', FALSE) THEN [[demo4.self_rel_many]] ELSE json_array([[demo4.self_rel_many]]) END) `__je-demo4-self_rel_many` LEFT JOIN `demo4` `demo4-self_rel_many` ON [[demo4-self_rel_many.id]] = [[__je-demo4-self_rel_many.value]] LEFT JOIN `demo4` `demo4-self_rel_many-self_rel_one` ON [[demo4-self_rel_many-self_rel_one.id]] = [[demo4-self_rel_many.self_rel_one]] LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo4-self_rel_many-self_rel_one.self_rel_many]]), json_type([[demo4-self_rel_many-self_rel_one.self_rel_many]])='array', FALSE) THEN [[demo4-self_rel_many-self_rel_one.self_rel_many]] ELSE json_array([[demo4-self_rel_many-self_rel_one.self_rel_many]]) END) `__je-demo4-self_rel_many-self_rel_one-self_rel_many` LEFT JOIN `demo4` `demo4-self_rel_many-self_rel_one-self_rel_many` ON [[demo4-self_rel_many-self_rel_one-self_rel_many.id]] = [[__je-demo4-self_rel_many-self_rel_one-self_rel_many.value]] LEFT JOIN `demo4` `demo4-self_rel_many-self_rel_one-self_rel_many-self_rel_one` ON [[demo4-self_rel_many-self_rel_one-self_rel_many-self_rel_one.id]] = [[demo4-self_rel_many-self_rel_one-self_rel_many.self_rel_one]] WHERE ((([[demo4-self_rel_many-self_rel_one-self_rel_many-self_rel_one.title]] > 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-demo4-self_rel_many-self_rel_one-self_rel_many-self_rel_one.title]] as [[multiMatchValue]] FROM `demo4` `__mm-demo4` LEFT JOIN json_each(CASE WHEN iif(json_valid([[__mm-demo4.self_rel_many]]), json_type([[__mm-demo4.self_rel_many]])='array', FALSE) THEN [[__mm-demo4.self_rel_many]] ELSE json_array([[__mm-demo4.self_rel_many]]) END) `__mm-demo4-self_rel_many-je` LEFT JOIN `demo4` `__mm-demo4-self_rel_many` ON [[__mm-demo4-self_rel_many.id]] = [[__mm-demo4-self_rel_many-je.value]] LEFT JOIN `demo4` `__mm-demo4-self_rel_many-self_rel_one` ON [[__mm-demo4-self_rel_many-self_rel_one.id]] = [[__mm-demo4-self_rel_many.self_rel_one]] LEFT JOIN json_each(CASE WHEN iif(json_valid([[__mm-demo4-self_rel_many-self_rel_one.self_rel_many]]), json_type([[__mm-demo4-self_rel_many-self_rel_one.self_rel_many]])='array', FALSE) THEN [[__mm-demo4-self_rel_many-self_rel_one.self_rel_many]] ELSE json_array([[__mm-demo4-self_rel_many-self_rel_one.self_rel_many]]) END) `__mm-demo4-self_rel_many-self_rel_one-self_rel_many-je` LEFT JOIN `demo4` `__mm-demo4-self_rel_many-self_rel_one-self_rel_many` ON [[__mm-demo4-self_rel_many-self_rel_one-self_rel_many.id]] = [[__mm-demo4-self_rel_many-self_rel_one-self_rel_many-je.value]] LEFT JOIN `demo4` `__mm-demo4-self_rel_many-self_rel_one-self_rel_many-self_rel_one` ON [[__mm-demo4-self_rel_many-self_rel_one-self_rel_many-self_rel_one.id]] = [[__mm-demo4-self_rel_many-self_rel_one-self_rel_many.self_rel_one]] WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] > 1)))))""",
      ),
      (
        "multiple relations (opt/any operators)", "demo4",
        "self_rel_many.title ?= 'test' || self_rel_one.json_object.a ?> true", false,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo4.self_rel_many]]), json_type([[demo4.self_rel_many]])='array', FALSE) THEN [[demo4.self_rel_many]] ELSE json_array([[demo4.self_rel_many]]) END) `__je-demo4-self_rel_many` LEFT JOIN `demo4` `demo4-self_rel_many` ON [[demo4-self_rel_many.id]] = [[__je-demo4-self_rel_many.value]] LEFT JOIN `demo4` `demo4-self_rel_one` ON [[demo4-self_rel_one.id]] = [[demo4.self_rel_one]] WHERE ([[demo4-self_rel_many.title]] = {:TEST} OR (CASE WHEN json_valid([[demo4-self_rel_one.json_object]]) THEN JSON_EXTRACT([[demo4-self_rel_one.json_object]], '$.a') ELSE JSON_EXTRACT(json_object('pb', [[demo4-self_rel_one.json_object]]), '$.pb.a') END) > 1)""",
      ),
      (
        "multiple relations (multi-match operators)", "demo4",
        "self_rel_many.title = 'test' || self_rel_one.json_object.a > true", false,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo4.self_rel_many]]), json_type([[demo4.self_rel_many]])='array', FALSE) THEN [[demo4.self_rel_many]] ELSE json_array([[demo4.self_rel_many]]) END) `__je-demo4-self_rel_many` LEFT JOIN `demo4` `demo4-self_rel_many` ON [[demo4-self_rel_many.id]] = [[__je-demo4-self_rel_many.value]] LEFT JOIN `demo4` `demo4-self_rel_one` ON [[demo4-self_rel_one.id]] = [[demo4.self_rel_one]] WHERE ((([[demo4-self_rel_many.title]] = {:TEST}) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-demo4-self_rel_many.title]] as [[multiMatchValue]] FROM `demo4` `__mm-demo4` LEFT JOIN json_each(CASE WHEN iif(json_valid([[__mm-demo4.self_rel_many]]), json_type([[__mm-demo4.self_rel_many]])='array', FALSE) THEN [[__mm-demo4.self_rel_many]] ELSE json_array([[__mm-demo4.self_rel_many]]) END) `__mm-demo4-self_rel_many-je` LEFT JOIN `demo4` `__mm-demo4-self_rel_many` ON [[__mm-demo4-self_rel_many.id]] = [[__mm-demo4-self_rel_many-je.value]] WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] = {:TEST})))) OR (CASE WHEN json_valid([[demo4-self_rel_one.json_object]]) THEN JSON_EXTRACT([[demo4-self_rel_one.json_object]], '$.a') ELSE JSON_EXTRACT(json_object('pb', [[demo4-self_rel_one.json_object]]), '$.pb.a') END) > 1)""",
      ),
      (
        "back relations via unique multiple relation field (should be the same as multi-match)", "demo3",
        "demo4_via_rel_many_unique.id = true", false,
        """SELECT DISTINCT `demo3`.* FROM `demo3` LEFT JOIN `demo4` `demo3-demo4_via_rel_many_unique` ON [[demo3.id]] IN (SELECT [[__je-demo3-demo4_via_rel_many_unique.value]] FROM json_each(CASE WHEN iif(json_valid([[demo3-demo4_via_rel_many_unique.rel_many_unique]]), json_type([[demo3-demo4_via_rel_many_unique.rel_many_unique]])='array', FALSE) THEN [[demo3-demo4_via_rel_many_unique.rel_many_unique]] ELSE json_array([[demo3-demo4_via_rel_many_unique.rel_many_unique]]) END) {{__je-demo3-demo4_via_rel_many_unique}}) WHERE ((([[demo3-demo4_via_rel_many_unique.id]] = 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__mm-demo3-demo4_via_rel_many_unique.id]] as [[multiMatchValue]] FROM `demo3` `__mm-demo3` LEFT JOIN `demo4` `__mm-demo3-demo4_via_rel_many_unique` ON [[__mm-demo3.id]] IN (SELECT [[__je-__mm-demo3-demo4_via_rel_many_unique.value]] FROM json_each(CASE WHEN iif(json_valid([[__mm-demo3-demo4_via_rel_many_unique.rel_many_unique]]), json_type([[__mm-demo3-demo4_via_rel_many_unique.rel_many_unique]])='array', FALSE) THEN [[__mm-demo3-demo4_via_rel_many_unique.rel_many_unique]] ELSE json_array([[__mm-demo3-demo4_via_rel_many_unique.rel_many_unique]]) END) {{__je-__mm-demo3-demo4_via_rel_many_unique}}) WHERE `__mm-demo3`.`id` = `demo3`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] = 1)))))""",
      ),
      (
        "view back relation with non-empty and superusers list rules", "demo1",
        "view1_via_rel_one.rel_many.created ?> true", false, "",
      ),
      (
        "view back relation with non-empty and superusers list rules (with allowHiddenFields)", "demo1",
        "view1_via_rel_one.rel_many.created ?> true", true,
        """SELECT DISTINCT `demo1`.* FROM `demo1` LEFT JOIN `view1` `demo1-view1_via_rel_one` ON [[demo1-view1_via_rel_one.rel_one]] = [[demo1.id]] LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo1-view1_via_rel_one.rel_many]]), json_type([[demo1-view1_via_rel_one.rel_many]])='array', FALSE) THEN [[demo1-view1_via_rel_one.rel_many]] ELSE json_array([[demo1-view1_via_rel_one.rel_many]]) END) `__je-demo1-view1_via_rel_one-rel_many` LEFT JOIN `users` `demo1-view1_via_rel_one-rel_many` ON [[demo1-view1_via_rel_one-rel_many.id]] = [[__je-demo1-view1_via_rel_one-rel_many.value]] WHERE [[demo1-view1_via_rel_one-rel_many.created]] > 1""",
      ),
      (
        "recursive back relations with non-empty list rule", "demo3",
        "demo4_via_rel_many_cascade.rel_one_cascade.demo4_via_rel_many_cascade.id ?= true", false,
        """SELECT DISTINCT `demo3`.* FROM `demo3` LEFT JOIN `demo4` `demo3-demo4_via_rel_many_cascade` ON [[demo3.id]] IN (SELECT [[__je-demo3-demo4_via_rel_many_cascade.value]] FROM json_each(CASE WHEN iif(json_valid([[demo3-demo4_via_rel_many_cascade.rel_many_cascade]]), json_type([[demo3-demo4_via_rel_many_cascade.rel_many_cascade]])='array', FALSE) THEN [[demo3-demo4_via_rel_many_cascade.rel_many_cascade]] ELSE json_array([[demo3-demo4_via_rel_many_cascade.rel_many_cascade]]) END) {{__je-demo3-demo4_via_rel_many_cascade}}) LEFT JOIN `demo3` `demo3-demo4_via_rel_many_cascade-rel_one_cascade` ON [[demo3-demo4_via_rel_many_cascade-rel_one_cascade.id]] = [[demo3-demo4_via_rel_many_cascade.rel_one_cascade]] LEFT JOIN `demo4` `demo3-demo4_via_rel_many_cascade-rel_one_cascade-demo4_via_rel_many_cascade` ON [[demo3-demo4_via_rel_many_cascade-rel_one_cascade.id]] IN (SELECT [[__je-demo3-demo4_via_rel_many_cascade-rel_one_cascade-demo4_via_rel_many_cascade.value]] FROM json_each(CASE WHEN iif(json_valid([[demo3-demo4_via_rel_many_cascade-rel_one_cascade-demo4_via_rel_many_cascade.rel_many_cascade]]), json_type([[demo3-demo4_via_rel_many_cascade-rel_one_cascade-demo4_via_rel_many_cascade.rel_many_cascade]])='array', FALSE) THEN [[demo3-demo4_via_rel_many_cascade-rel_one_cascade-demo4_via_rel_many_cascade.rel_many_cascade]] ELSE json_array([[demo3-demo4_via_rel_many_cascade-rel_one_cascade-demo4_via_rel_many_cascade.rel_many_cascade]]) END) {{__je-demo3-demo4_via_rel_many_cascade-rel_one_cascade-demo4_via_rel_many_cascade}}) WHERE ((([[demo3-demo4_via_rel_many_cascade-rel_one_cascade.id]] = '' OR [[demo3-demo4_via_rel_many_cascade-rel_one_cascade.id]] IS NULL) OR ({:fTEST} IS NOT '' AND {:fTEST} IS NOT {:tTEST}))) AND ([[demo3-demo4_via_rel_many_cascade-rel_one_cascade-demo4_via_rel_many_cascade.id]] = 1)""",
      ),
      (
        "recursive back relations with non-empty list rule (with allowHiddenFields)", "demo3",
        "demo4_via_rel_many_cascade.rel_one_cascade.demo4_via_rel_many_cascade.id ?= true", true,
        """SELECT DISTINCT `demo3`.* FROM `demo3` LEFT JOIN `demo4` `demo3-demo4_via_rel_many_cascade` ON [[demo3.id]] IN (SELECT [[__je-demo3-demo4_via_rel_many_cascade.value]] FROM json_each(CASE WHEN iif(json_valid([[demo3-demo4_via_rel_many_cascade.rel_many_cascade]]), json_type([[demo3-demo4_via_rel_many_cascade.rel_many_cascade]])='array', FALSE) THEN [[demo3-demo4_via_rel_many_cascade.rel_many_cascade]] ELSE json_array([[demo3-demo4_via_rel_many_cascade.rel_many_cascade]]) END) {{__je-demo3-demo4_via_rel_many_cascade}}) LEFT JOIN `demo3` `demo3-demo4_via_rel_many_cascade-rel_one_cascade` ON [[demo3-demo4_via_rel_many_cascade-rel_one_cascade.id]] = [[demo3-demo4_via_rel_many_cascade.rel_one_cascade]] LEFT JOIN `demo4` `demo3-demo4_via_rel_many_cascade-rel_one_cascade-demo4_via_rel_many_cascade` ON [[demo3-demo4_via_rel_many_cascade-rel_one_cascade.id]] IN (SELECT [[__je-demo3-demo4_via_rel_many_cascade-rel_one_cascade-demo4_via_rel_many_cascade.value]] FROM json_each(CASE WHEN iif(json_valid([[demo3-demo4_via_rel_many_cascade-rel_one_cascade-demo4_via_rel_many_cascade.rel_many_cascade]]), json_type([[demo3-demo4_via_rel_many_cascade-rel_one_cascade-demo4_via_rel_many_cascade.rel_many_cascade]])='array', FALSE) THEN [[demo3-demo4_via_rel_many_cascade-rel_one_cascade-demo4_via_rel_many_cascade.rel_many_cascade]] ELSE json_array([[demo3-demo4_via_rel_many_cascade-rel_one_cascade-demo4_via_rel_many_cascade.rel_many_cascade]]) END) {{__je-demo3-demo4_via_rel_many_cascade-rel_one_cascade-demo4_via_rel_many_cascade}}) WHERE [[demo3-demo4_via_rel_many_cascade-rel_one_cascade-demo4_via_rel_many_cascade.id]] = 1""",
      ),
      (
        "json_extract and json_array_length COALESCE equal normalizations", "demo4",
        "json_object.a.b = '' && self_rel_many:length != 2 && json_object.a.b > 3 && self_rel_many:length <= 4",
        false,
        """SELECT `demo4`.* FROM `demo4` WHERE ((CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$.a.b') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb.a.b') END) IS {:TEST} AND json_array_length(CASE WHEN iif(json_valid([[demo4.self_rel_many]]), json_type([[demo4.self_rel_many]])='array', FALSE) THEN [[demo4.self_rel_many]] ELSE (CASE WHEN [[demo4.self_rel_many]] = '' OR [[demo4.self_rel_many]] IS NULL THEN json_array() ELSE json_array([[demo4.self_rel_many]]) END) END) IS NOT {:TEST} AND (CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$.a.b') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb.a.b') END) > {:TEST} AND json_array_length(CASE WHEN iif(json_valid([[demo4.self_rel_many]]), json_type([[demo4.self_rel_many]])='array', FALSE) THEN [[demo4.self_rel_many]] ELSE (CASE WHEN [[demo4.self_rel_many]] = '' OR [[demo4.self_rel_many]] IS NULL THEN json_array() ELSE json_array([[demo4.self_rel_many]]) END) END) <= {:TEST})""",
      ),
      (
        "collection fields with :lower modifier", "demo1",
        "@request.body.rel_one:lower > true || @request.body.rel_many:lower > true || @request.body.rel_many.email:lower > true || text:lower > true || bool:lower > true || url:lower > true || select_one:lower > true || select_many:lower > true || file_one:lower > true || file_many:lower > true || number:lower > true || email:lower > true || datetime:lower > true || json:lower > true || rel_one:lower > true || rel_many:lower > true || rel_many.name:lower > true || created:lower > true",
        true,
        """SELECT DISTINCT `demo1`.* FROM `demo1` LEFT JOIN `users` `__data-users-rel_many` ON [[__data-users-rel_many.id]] IN ({:p0}, {:p1}) LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo1.rel_many]]), json_type([[demo1.rel_many]])='array', FALSE) THEN [[demo1.rel_many]] ELSE json_array([[demo1.rel_many]]) END) `__je-demo1-rel_many` LEFT JOIN `users` `demo1-rel_many` ON [[demo1-rel_many.id]] = [[__je-demo1-rel_many.value]] WHERE (LOWER({:infoLowerrel_oneTEST}) > 1 OR LOWER({:infoLowerrel_manyTEST}) > 1 OR ((LOWER([[__data-users-rel_many.email]]) > 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT LOWER([[__mm-__data-users-rel_many.email]]) as [[multiMatchValue]] FROM `demo1` `__mm-demo1` LEFT JOIN `users` `__mm-__data-users-rel_many` ON [[__mm-__data-users-rel_many.id]] IN ({:p4}, {:p5}) WHERE `__mm-demo1`.`id` = `demo1`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] > 1)))) OR LOWER([[demo1.text]]) > 1 OR LOWER([[demo1.bool]]) > 1 OR LOWER([[demo1.url]]) > 1 OR LOWER([[demo1.select_one]]) > 1 OR LOWER([[demo1.select_many]]) > 1 OR LOWER([[demo1.file_one]]) > 1 OR LOWER([[demo1.file_many]]) > 1 OR LOWER([[demo1.number]]) > 1 OR LOWER([[demo1.email]]) > 1 OR LOWER([[demo1.datetime]]) > 1 OR LOWER((CASE WHEN json_valid([[demo1.json]]) THEN JSON_EXTRACT([[demo1.json]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo1.json]]), '$.pb') END)) > 1 OR LOWER([[demo1.rel_one]]) > 1 OR LOWER([[demo1.rel_many]]) > 1 OR ((LOWER([[demo1-rel_many.name]]) > 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT LOWER([[__mm-demo1-rel_many.name]]) as [[multiMatchValue]] FROM `demo1` `__mm-demo1` LEFT JOIN json_each(CASE WHEN iif(json_valid([[__mm-demo1.rel_many]]), json_type([[__mm-demo1.rel_many]])='array', FALSE) THEN [[__mm-demo1.rel_many]] ELSE json_array([[__mm-demo1.rel_many]]) END) `__mm-demo1-rel_many-je` LEFT JOIN `users` `__mm-demo1-rel_many` ON [[__mm-demo1-rel_many.id]] = [[__mm-demo1-rel_many-je.value]] WHERE `__mm-demo1`.`id` = `demo1`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] > 1)))) OR LOWER([[demo1.created]]) > 1)""",
      ),
      (
        "regular arrayble:each fields", "view1",
        "select_one:each > true && select_one:each ?< true && select_many:each > true && select_many:each ?< true && file_one:each > true && file_one:each ?< true && file_many:each > true && file_many:each ?< true && rel_one:each > true && rel_one:each ?< true && rel_many:each > true && rel_many:each ?< true",
        false,
        """SELECT DISTINCT `view1`.* FROM `view1` LEFT JOIN json_each(CASE WHEN iif(json_valid([[view1.select_one]]), json_type([[view1.select_one]])='array', FALSE) THEN [[view1.select_one]] ELSE json_array([[view1.select_one]]) END) `__je-view1-select_one` LEFT JOIN json_each(CASE WHEN iif(json_valid([[view1.select_many]]), json_type([[view1.select_many]])='array', FALSE) THEN [[view1.select_many]] ELSE json_array([[view1.select_many]]) END) `__je-view1-select_many` LEFT JOIN json_each(CASE WHEN iif(json_valid([[view1.file_one]]), json_type([[view1.file_one]])='array', FALSE) THEN [[view1.file_one]] ELSE json_array([[view1.file_one]]) END) `__je-view1-file_one` LEFT JOIN json_each(CASE WHEN iif(json_valid([[view1.file_many]]), json_type([[view1.file_many]])='array', FALSE) THEN [[view1.file_many]] ELSE json_array([[view1.file_many]]) END) `__je-view1-file_many` LEFT JOIN json_each(CASE WHEN iif(json_valid([[view1.rel_one]]), json_type([[view1.rel_one]])='array', FALSE) THEN [[view1.rel_one]] ELSE json_array([[view1.rel_one]]) END) `__je-view1-rel_one` LEFT JOIN json_each(CASE WHEN iif(json_valid([[view1.rel_many]]), json_type([[view1.rel_many]])='array', FALSE) THEN [[view1.rel_many]] ELSE json_array([[view1.rel_many]]) END) `__je-view1-rel_many` WHERE ([[__je-view1-select_one.value]] > 1 AND [[__je-view1-select_one.value]] < 1 AND (([[__je-view1-select_many.value]] > 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__je-__mm-view1-select_many.value]] as [[multiMatchValue]] FROM `view1` `__mm-view1` LEFT JOIN json_each(CASE WHEN iif(json_valid([[__mm-view1.select_many]]), json_type([[__mm-view1.select_many]])='array', FALSE) THEN [[__mm-view1.select_many]] ELSE json_array([[__mm-view1.select_many]]) END) `__je-__mm-view1-select_many` WHERE `__mm-view1`.`id` = `view1`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] > 1)))) AND [[__je-view1-select_many.value]] < 1 AND [[__je-view1-file_one.value]] > 1 AND [[__je-view1-file_one.value]] < 1 AND (([[__je-view1-file_many.value]] > 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__je-__mm-view1-file_many.value]] as [[multiMatchValue]] FROM `view1` `__mm-view1` LEFT JOIN json_each(CASE WHEN iif(json_valid([[__mm-view1.file_many]]), json_type([[__mm-view1.file_many]])='array', FALSE) THEN [[__mm-view1.file_many]] ELSE json_array([[__mm-view1.file_many]]) END) `__je-__mm-view1-file_many` WHERE `__mm-view1`.`id` = `view1`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] > 1)))) AND [[__je-view1-file_many.value]] < 1 AND [[__je-view1-rel_one.value]] > 1 AND [[__je-view1-rel_one.value]] < 1 AND (([[__je-view1-rel_many.value]] > 1) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__je-__mm-view1-rel_many.value]] as [[multiMatchValue]] FROM `view1` `__mm-view1` LEFT JOIN json_each(CASE WHEN iif(json_valid([[__mm-view1.rel_many]]), json_type([[__mm-view1.rel_many]])='array', FALSE) THEN [[__mm-view1.rel_many]] ELSE json_array([[__mm-view1.rel_many]]) END) `__je-__mm-view1-rel_many` WHERE `__mm-view1`.`id` = `view1`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] > 1)))) AND [[__je-view1-rel_many.value]] < 1)""",
      ),
      (
        "arrayble:each vs arrayble:each", "demo1",
        "select_one:each != select_many:each && select_many:each > select_one:each && select_many:each ?< select_one:each && select_many:each = @request.body.select_many:each",
        false,
        """SELECT DISTINCT `demo1`.* FROM `demo1` LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo1.select_one]]), json_type([[demo1.select_one]])='array', FALSE) THEN [[demo1.select_one]] ELSE json_array([[demo1.select_one]]) END) `__je-demo1-select_one` LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo1.select_many]]), json_type([[demo1.select_many]])='array', FALSE) THEN [[demo1.select_many]] ELSE json_array([[demo1.select_many]]) END) `__je-demo1-select_many` LEFT JOIN json_each({:dataEachTEST}) `__dataEach_je-select_many` WHERE (((COALESCE([[__je-demo1-select_one.value]], '') IS NOT COALESCE([[__je-demo1-select_many.value]], '')) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__je-__mm-demo1-select_many.value]] as [[multiMatchValue]] FROM `demo1` `__mm-demo1` LEFT JOIN json_each(CASE WHEN iif(json_valid([[__mm-demo1.select_many]]), json_type([[__mm-demo1.select_many]])='array', FALSE) THEN [[__mm-demo1.select_many]] ELSE json_array([[__mm-demo1.select_many]]) END) `__je-__mm-demo1-select_many` WHERE `__mm-demo1`.`id` = `demo1`.`id`) {{__smTEST}} WHERE NOT (COALESCE([[__je-demo1-select_one.value]], '') IS NOT COALESCE([[__smTEST.multiMatchValue]], ''))))) AND (([[__je-demo1-select_many.value]] > [[__je-demo1-select_one.value]]) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__je-__mm-demo1-select_many.value]] as [[multiMatchValue]] FROM `demo1` `__mm-demo1` LEFT JOIN json_each(CASE WHEN iif(json_valid([[__mm-demo1.select_many]]), json_type([[__mm-demo1.select_many]])='array', FALSE) THEN [[__mm-demo1.select_many]] ELSE json_array([[__mm-demo1.select_many]]) END) `__je-__mm-demo1-select_many` WHERE `__mm-demo1`.`id` = `demo1`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] > [[__je-demo1-select_one.value]])))) AND [[__je-demo1-select_many.value]] < [[__je-demo1-select_one.value]] AND (([[__je-demo1-select_many.value]] = [[__dataEach_je-select_many.value]]) AND (NOT EXISTS (SELECT 1 FROM (SELECT [[__je-__mm-demo1-select_many.value]] as [[multiMatchValue]] FROM `demo1` `__mm-demo1` LEFT JOIN json_each(CASE WHEN iif(json_valid([[__mm-demo1.select_many]]), json_type([[__mm-demo1.select_many]])='array', FALSE) THEN [[__mm-demo1.select_many]] ELSE json_array([[__mm-demo1.select_many]]) END) `__je-__mm-demo1-select_many` WHERE `__mm-demo1`.`id` = `demo1`.`id`) {{__mlTEST}} LEFT JOIN (SELECT [[__mm-__dataEach_je-select_many.value]] as [[multiMatchValue]] FROM `demo1` `__mm-demo1` LEFT JOIN json_each({:mmdataEachTEST}) `__mm-__dataEach_je-select_many` WHERE `__mm-demo1`.`id` = `demo1`.`id`) {{__mrTEST}} WHERE NOT (COALESCE([[__mlTEST.multiMatchValue]], '') = COALESCE([[__mrTEST.multiMatchValue]], ''))))))""",
      ),
      (
        "mixed multi-match vs multi-match in superuser only collections", "demo1",
        "rel_many.rel.active != rel_many.name && rel_many.rel.active ?= rel_many.name && rel_many.rel.title ~ rel_one.email && @collection.demo2.active = rel_many.rel.active && @collection.demo2.active ?= rel_many.rel.active && rel_many.verified > @request.body.rel_many.verified",
        false, "",
      ),
      (
        "json field equal normalization checks", "demo4",
        "json_object = '' || json_object != '' || '' = json_object || '' != json_object || json_object = null || json_object != null || null = json_object || null != json_object || json_object = true || json_object != true || true = json_object || true != json_object || json_object = json_object || json_object != json_object || json_object = title || title != json_object || self_rel_many.json_object = '' || null = self_rel_many.json_object || self_rel_many.json_object = self_rel_many.json_object",
        false,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo4.self_rel_many]]), json_type([[demo4.self_rel_many]])='array', FALSE) THEN [[demo4.self_rel_many]] ELSE json_array([[demo4.self_rel_many]]) END) `__je-demo4-self_rel_many` LEFT JOIN `demo4` `demo4-self_rel_many` ON [[demo4-self_rel_many.id]] = [[__je-demo4-self_rel_many.value]] WHERE ((CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb') END) IS {:TEST} OR (CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb') END) IS NOT {:TEST} OR {:TEST} IS (CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb') END) OR {:TEST} IS NOT (CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb') END) OR (CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb') END) IS NULL OR (CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb') END) IS NOT NULL OR NULL IS (CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb') END) OR NULL IS NOT (CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb') END) OR (CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb') END) IS 1 OR (CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb') END) IS NOT 1 OR 1 IS (CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb') END) OR 1 IS NOT (CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb') END) OR (CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb') END) IS (CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb') END) OR (CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb') END) IS NOT (CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb') END) OR (CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb') END) IS [[demo4.title]] OR [[demo4.title]] IS NOT (CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb') END) OR (((CASE WHEN json_valid([[demo4-self_rel_many.json_object]]) THEN JSON_EXTRACT([[demo4-self_rel_many.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4-self_rel_many.json_object]]), '$.pb') END) IS {:TEST}) AND (NOT EXISTS (SELECT 1 FROM (SELECT (CASE WHEN json_valid([[__mm-demo4-self_rel_many.json_object]]) THEN JSON_EXTRACT([[__mm-demo4-self_rel_many.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[__mm-demo4-self_rel_many.json_object]]), '$.pb') END) as [[multiMatchValue]] FROM `demo4` `__mm-demo4` LEFT JOIN json_each(CASE WHEN iif(json_valid([[__mm-demo4.self_rel_many]]), json_type([[__mm-demo4.self_rel_many]])='array', FALSE) THEN [[__mm-demo4.self_rel_many]] ELSE json_array([[__mm-demo4.self_rel_many]]) END) `__mm-demo4-self_rel_many-je` LEFT JOIN `demo4` `__mm-demo4-self_rel_many` ON [[__mm-demo4-self_rel_many.id]] = [[__mm-demo4-self_rel_many-je.value]] WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] IS {:TEST})))) OR ((NULL IS (CASE WHEN json_valid([[demo4-self_rel_many.json_object]]) THEN JSON_EXTRACT([[demo4-self_rel_many.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4-self_rel_many.json_object]]), '$.pb') END)) AND (NOT EXISTS (SELECT 1 FROM (SELECT (CASE WHEN json_valid([[__mm-demo4-self_rel_many.json_object]]) THEN JSON_EXTRACT([[__mm-demo4-self_rel_many.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[__mm-demo4-self_rel_many.json_object]]), '$.pb') END) as [[multiMatchValue]] FROM `demo4` `__mm-demo4` LEFT JOIN json_each(CASE WHEN iif(json_valid([[__mm-demo4.self_rel_many]]), json_type([[__mm-demo4.self_rel_many]])='array', FALSE) THEN [[__mm-demo4.self_rel_many]] ELSE json_array([[__mm-demo4.self_rel_many]]) END) `__mm-demo4-self_rel_many-je` LEFT JOIN `demo4` `__mm-demo4-self_rel_many` ON [[__mm-demo4-self_rel_many.id]] = [[__mm-demo4-self_rel_many-je.value]] WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}} WHERE NOT (NULL IS [[__smTEST.multiMatchValue]])))) OR (((CASE WHEN json_valid([[demo4-self_rel_many.json_object]]) THEN JSON_EXTRACT([[demo4-self_rel_many.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4-self_rel_many.json_object]]), '$.pb') END) IS (CASE WHEN json_valid([[demo4-self_rel_many.json_object]]) THEN JSON_EXTRACT([[demo4-self_rel_many.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[demo4-self_rel_many.json_object]]), '$.pb') END)) AND (NOT EXISTS (SELECT 1 FROM (SELECT (CASE WHEN json_valid([[__mm-demo4-self_rel_many.json_object]]) THEN JSON_EXTRACT([[__mm-demo4-self_rel_many.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[__mm-demo4-self_rel_many.json_object]]), '$.pb') END) as [[multiMatchValue]] FROM `demo4` `__mm-demo4` LEFT JOIN json_each(CASE WHEN iif(json_valid([[__mm-demo4.self_rel_many]]), json_type([[__mm-demo4.self_rel_many]])='array', FALSE) THEN [[__mm-demo4.self_rel_many]] ELSE json_array([[__mm-demo4.self_rel_many]]) END) `__mm-demo4-self_rel_many-je` LEFT JOIN `demo4` `__mm-demo4-self_rel_many` ON [[__mm-demo4-self_rel_many.id]] = [[__mm-demo4-self_rel_many-je.value]] WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__mlTEST}} LEFT JOIN (SELECT (CASE WHEN json_valid([[__mm-demo4-self_rel_many.json_object]]) THEN JSON_EXTRACT([[__mm-demo4-self_rel_many.json_object]], '$') ELSE JSON_EXTRACT(json_object('pb', [[__mm-demo4-self_rel_many.json_object]]), '$.pb') END) as [[multiMatchValue]] FROM `demo4` `__mm-demo4` LEFT JOIN json_each(CASE WHEN iif(json_valid([[__mm-demo4.self_rel_many]]), json_type([[__mm-demo4.self_rel_many]])='array', FALSE) THEN [[__mm-demo4.self_rel_many]] ELSE json_array([[__mm-demo4.self_rel_many]]) END) `__mm-demo4-self_rel_many-je` LEFT JOIN `demo4` `__mm-demo4-self_rel_many` ON [[__mm-demo4-self_rel_many.id]] = [[__mm-demo4-self_rel_many-je.value]] WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__mrTEST}} WHERE NOT ([[__mlTEST.multiMatchValue]] IS [[__mrTEST.multiMatchValue]])))))""",
      ),
      (
        "regular arrayable:length fields", "demo4",
        "@request.body.self_rel_one.self_rel_many:length > 1 && @request.body.self_rel_one.self_rel_many:length ?> 2 && @request.body.rel_many_cascade.files:length ?< 3 && @request.body.rel_many_cascade.files:length < 4 && @request.body.rel_one_cascade.files:length < 4.1 && self_rel_one.self_rel_many:length = 5 && self_rel_one.self_rel_many:length ?= 6 && self_rel_one.rel_many_cascade.files:length != 7 && self_rel_one.rel_many_cascade.files:length ?!= 8",
        true,
        """SELECT DISTINCT `demo4`.* FROM `demo4` LEFT JOIN `demo4` `__data-demo4-self_rel_one` ON [[__data-demo4-self_rel_one.id]]={:p0} LEFT JOIN `demo3` `__data-demo3-rel_many_cascade` ON [[__data-demo3-rel_many_cascade.id]] IN ({:p1}, {:p2}) LEFT JOIN `demo3` `__data-demo3-rel_one_cascade` ON [[__data-demo3-rel_one_cascade.id]]={:p3} LEFT JOIN `demo4` `demo4-self_rel_one` ON [[demo4-self_rel_one.id]] = [[demo4.self_rel_one]] LEFT JOIN json_each(CASE WHEN iif(json_valid([[demo4-self_rel_one.rel_many_cascade]]), json_type([[demo4-self_rel_one.rel_many_cascade]])='array', FALSE) THEN [[demo4-self_rel_one.rel_many_cascade]] ELSE json_array([[demo4-self_rel_one.rel_many_cascade]]) END) `__je-demo4-self_rel_one-rel_many_cascade` LEFT JOIN `demo3` `demo4-self_rel_one-rel_many_cascade` ON [[demo4-self_rel_one-rel_many_cascade.id]] = [[__je-demo4-self_rel_one-rel_many_cascade.value]] WHERE (json_array_length(CASE WHEN iif(json_valid([[__data-demo4-self_rel_one.self_rel_many]]), json_type([[__data-demo4-self_rel_one.self_rel_many]])='array', FALSE) THEN [[__data-demo4-self_rel_one.self_rel_many]] ELSE (CASE WHEN [[__data-demo4-self_rel_one.self_rel_many]] = '' OR [[__data-demo4-self_rel_one.self_rel_many]] IS NULL THEN json_array() ELSE json_array([[__data-demo4-self_rel_one.self_rel_many]]) END) END) > {:TEST} AND json_array_length(CASE WHEN iif(json_valid([[__data-demo4-self_rel_one.self_rel_many]]), json_type([[__data-demo4-self_rel_one.self_rel_many]])='array', FALSE) THEN [[__data-demo4-self_rel_one.self_rel_many]] ELSE (CASE WHEN [[__data-demo4-self_rel_one.self_rel_many]] = '' OR [[__data-demo4-self_rel_one.self_rel_many]] IS NULL THEN json_array() ELSE json_array([[__data-demo4-self_rel_one.self_rel_many]]) END) END) > {:TEST} AND json_array_length(CASE WHEN iif(json_valid([[__data-demo3-rel_many_cascade.files]]), json_type([[__data-demo3-rel_many_cascade.files]])='array', FALSE) THEN [[__data-demo3-rel_many_cascade.files]] ELSE (CASE WHEN [[__data-demo3-rel_many_cascade.files]] = '' OR [[__data-demo3-rel_many_cascade.files]] IS NULL THEN json_array() ELSE json_array([[__data-demo3-rel_many_cascade.files]]) END) END) < {:TEST} AND ((json_array_length(CASE WHEN iif(json_valid([[__data-demo3-rel_many_cascade.files]]), json_type([[__data-demo3-rel_many_cascade.files]])='array', FALSE) THEN [[__data-demo3-rel_many_cascade.files]] ELSE (CASE WHEN [[__data-demo3-rel_many_cascade.files]] = '' OR [[__data-demo3-rel_many_cascade.files]] IS NULL THEN json_array() ELSE json_array([[__data-demo3-rel_many_cascade.files]]) END) END) < {:TEST}) AND (NOT EXISTS (SELECT 1 FROM (SELECT json_array_length(CASE WHEN iif(json_valid([[__mm-__data-demo3-rel_many_cascade.files]]), json_type([[__mm-__data-demo3-rel_many_cascade.files]])='array', FALSE) THEN [[__mm-__data-demo3-rel_many_cascade.files]] ELSE (CASE WHEN [[__mm-__data-demo3-rel_many_cascade.files]] = '' OR [[__mm-__data-demo3-rel_many_cascade.files]] IS NULL THEN json_array() ELSE json_array([[__mm-__data-demo3-rel_many_cascade.files]]) END) END) as [[multiMatchValue]] FROM `demo4` `__mm-demo4` LEFT JOIN `demo3` `__mm-__data-demo3-rel_many_cascade` ON [[__mm-__data-demo3-rel_many_cascade.id]] IN ({:p8}, {:p9}) WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] < {:TEST})))) AND json_array_length(CASE WHEN iif(json_valid([[__data-demo3-rel_one_cascade.files]]), json_type([[__data-demo3-rel_one_cascade.files]])='array', FALSE) THEN [[__data-demo3-rel_one_cascade.files]] ELSE (CASE WHEN [[__data-demo3-rel_one_cascade.files]] = '' OR [[__data-demo3-rel_one_cascade.files]] IS NULL THEN json_array() ELSE json_array([[__data-demo3-rel_one_cascade.files]]) END) END) < {:TEST} AND json_array_length(CASE WHEN iif(json_valid([[demo4-self_rel_one.self_rel_many]]), json_type([[demo4-self_rel_one.self_rel_many]])='array', FALSE) THEN [[demo4-self_rel_one.self_rel_many]] ELSE (CASE WHEN [[demo4-self_rel_one.self_rel_many]] = '' OR [[demo4-self_rel_one.self_rel_many]] IS NULL THEN json_array() ELSE json_array([[demo4-self_rel_one.self_rel_many]]) END) END) = {:TEST} AND json_array_length(CASE WHEN iif(json_valid([[demo4-self_rel_one.self_rel_many]]), json_type([[demo4-self_rel_one.self_rel_many]])='array', FALSE) THEN [[demo4-self_rel_one.self_rel_many]] ELSE (CASE WHEN [[demo4-self_rel_one.self_rel_many]] = '' OR [[demo4-self_rel_one.self_rel_many]] IS NULL THEN json_array() ELSE json_array([[demo4-self_rel_one.self_rel_many]]) END) END) = {:TEST} AND ((json_array_length(CASE WHEN iif(json_valid([[demo4-self_rel_one-rel_many_cascade.files]]), json_type([[demo4-self_rel_one-rel_many_cascade.files]])='array', FALSE) THEN [[demo4-self_rel_one-rel_many_cascade.files]] ELSE (CASE WHEN [[demo4-self_rel_one-rel_many_cascade.files]] = '' OR [[demo4-self_rel_one-rel_many_cascade.files]] IS NULL THEN json_array() ELSE json_array([[demo4-self_rel_one-rel_many_cascade.files]]) END) END) IS NOT {:TEST}) AND (NOT EXISTS (SELECT 1 FROM (SELECT json_array_length(CASE WHEN iif(json_valid([[__mm-demo4-self_rel_one-rel_many_cascade.files]]), json_type([[__mm-demo4-self_rel_one-rel_many_cascade.files]])='array', FALSE) THEN [[__mm-demo4-self_rel_one-rel_many_cascade.files]] ELSE (CASE WHEN [[__mm-demo4-self_rel_one-rel_many_cascade.files]] = '' OR [[__mm-demo4-self_rel_one-rel_many_cascade.files]] IS NULL THEN json_array() ELSE json_array([[__mm-demo4-self_rel_one-rel_many_cascade.files]]) END) END) as [[multiMatchValue]] FROM `demo4` `__mm-demo4` LEFT JOIN `demo4` `__mm-demo4-self_rel_one` ON [[__mm-demo4-self_rel_one.id]] = [[__mm-demo4.self_rel_one]] LEFT JOIN json_each(CASE WHEN iif(json_valid([[__mm-demo4-self_rel_one.rel_many_cascade]]), json_type([[__mm-demo4-self_rel_one.rel_many_cascade]])='array', FALSE) THEN [[__mm-demo4-self_rel_one.rel_many_cascade]] ELSE json_array([[__mm-demo4-self_rel_one.rel_many_cascade]]) END) `__mm-demo4-self_rel_one-rel_many_cascade-je` LEFT JOIN `demo3` `__mm-demo4-self_rel_one-rel_many_cascade` ON [[__mm-demo4-self_rel_one-rel_many_cascade.id]] = [[__mm-demo4-self_rel_one-rel_many_cascade-je.value]] WHERE `__mm-demo4`.`id` = `demo4`.`id`) {{__smTEST}} WHERE NOT ([[__smTEST.multiMatchValue]] IS NOT {:TEST})))) AND json_array_length(CASE WHEN iif(json_valid([[demo4-self_rel_one-rel_many_cascade.files]]), json_type([[demo4-self_rel_one-rel_many_cascade.files]])='array', FALSE) THEN [[demo4-self_rel_one-rel_many_cascade.files]] ELSE (CASE WHEN [[demo4-self_rel_one-rel_many_cascade.files]] = '' OR [[demo4-self_rel_one-rel_many_cascade.files]] IS NULL THEN json_array() ELSE json_array([[demo4-self_rel_one-rel_many_cascade.files]]) END) END) IS NOT {:TEST})""",
      ),
    ]

    for s in scenarios:
      let c = findColl(app, s.coll)
      let resolver = newRecordFieldResolver(app, c, reqInfo, s.allowHidden)
      let expectError = s.expected == ""
      var actual = ""
      var raised = false
      try:
        actual = buildScenarioQuery(c, resolver, s.rule)
      except ValueError:
        raised = true
      check raised == expectError
      if not expectError and not raised:
        if not sqlMatches(actual, s.expected):
          dbgActual(actual, s.expected)
        check sqlMatches(actual, s.expected)

suite "RecordFieldResolver ResolveStaticRequestInfoFields":
  test "static @request fields":
    let app = newTestApp()
    defer: close(app.db)
    let c = findColl(app, "demo1")
    let auth = authRecord(app)
    let requestInfo = RequestInfo(
      context: "ctx",
      httpMethod: "get",
      query: %*{"a": "123"},
      body: %*{
        "number": "10",
        "number_unknown": "20",
        "raw_json_obj": {"a": 123},
        "raw_json_arr1": [123, 456],
        "raw_json_arr2": [{"a": 123}, {"b": 456}],
        "raw_json_simple": "123",
        "b": 456,
        "c": {"sub": 1},
      },
      headers: %*{"d": "789"},
      auth: auth,
    )
    let r = newRecordFieldResolver(app, c, requestInfo, true)

    type StaticScenario = tuple[field: string, expectError: bool, expected: string]
    let scenarios: seq[StaticScenario] = @[
      ("@request", true, ""),
      ("@request.invalid format", true, ""),
      ("@request.invalid_format2!", true, ""),
      ("@request.missing", true, ""),
      ("@request.context", false, "ctx"),
      ("@request.method", false, "get"),
      ("@request.query", true, ""),
      ("@request.query.a", false, "123"),
      ("@request.query.a.missing", false, "NULL"),
      ("@request.headers", true, ""),
      ("@request.headers.missing", false, "NULL"),
      ("@request.headers.d", false, "789"),
      ("@request.headers.d.sub", false, "NULL"),
      ("@request.body", true, ""),
      ("@request.body.b", false, "456"),
      ("@request.body.number", false, "10"),
      ("@request.body.number_unknown", false, "20"),
      ("@request.body.b.missing", false, "NULL"),
      ("@request.body.c", false, """{"sub":1}"""),
      ("@request.auth", true, ""),
      ("@request.auth.id", false, "4q1xlclmfloku33"),
      ("@request.auth.collectionId", false, "_pb_users_auth_"),
      ("@request.auth.collectionName", false, "users"),
      ("@request.auth.verified", false, "false"),
      ("@request.auth.emailVisibility", false, "false"),
      ("@request.auth.email", false, "test@example.com"),
      ("@request.auth.missing", false, "NULL"),
      ("@request.body.raw_json_simple", false, "123"),
      ("@request.body.raw_json_simple.a", false, "NULL"),
      ("@request.body.raw_json_obj.a", false, "123"),
      ("@request.body.raw_json_obj.b", false, "NULL"),
      ("@request.body.raw_json_arr1.1", false, "456"),
      ("@request.body.raw_json_arr1.3", false, "NULL"),
      ("@request.body.raw_json_arr2.0.a", false, "123"),
      ("@request.body.raw_json_arr2.0.b", false, "NULL"),
    ]

    proc fmtFloat(f: float): string =
      if f == trunc(f) and abs(f) < 1.0e15:
        $int64(f)
      else:
        $f

    proc paramMatches(dv: DbValue, expected: string): bool =
      if expected == "NULL":
        return false
      if expected == "false":
        return (dv.kind == dvInt and dv.i == 0) or
               (dv.kind == dvText and dv.s == "false")
      if expected == "true":
        return (dv.kind == dvInt and dv.i == 1) or
               (dv.kind == dvText and dv.s == "true")
      let expNum = try: some(parseFloat(expected)) except ValueError: none(float)
      if expNum.isSome and dv.kind in {dvInt, dvFloat}:
        let actual = if dv.kind == dvInt: float(dv.i) else: dv.f
        return actual == expNum.get
      if dv.kind == dvText:
        return dv.s == expected
      if dv.kind == dvInt:
        return $dv.i == expected
      if dv.kind == dvFloat:
        return fmtFloat(dv.f) == expected
      false

    for s in scenarios:
      var raised = false
      var res: ResolverResult
      try:
        res = r.resolve(s.field)
      except ValueError:
        raised = true
      if raised != s.expectError:
        checkpoint("field: " & s.field)
      check raised == s.expectError
      if raised:
        continue
      if s.expected == "NULL":
        if res.identifier != "NULL" or res.params.len != 0:
          checkpoint("field: " & s.field & " expected NULL got " &
            res.identifier & " " & $res.params.len)
        check res.identifier == "NULL" and res.params.len == 0
        continue
      check res.params.len == 1
      if res.params.len != 1:
        continue
      let paramName = res.params[0][0]
      check res.identifier == "{:" & paramName & "}"
      if not paramMatches(res.params[0][1], s.expected):
        checkpoint("field: " & s.field & " expected param " & s.expected &
          " got " & $res.params[0][1])
      check paramMatches(res.params[0][1], s.expected)

    # original auth record must not be mutated
    check not auth.data["emailVisibility"].getBool
    check auth.data.hasKey("tokenKey")
    check auth.data["email"].getStr == "test@example.com"

  test "nil requestInfo resolves all @request fields to NULL":
    let app = newTestApp()
    defer: close(app.db)
    let c = findColl(app, "demo1")
    let r = newRecordFieldResolver(app, c, nil, false)
    for f in ["@request.context", "@request.method", "@request.auth.id",
              "@request.body.x", "@request.query.a", "@request.headers.a"]:
      let res = r.resolve(f)
      check res.identifier == "NULL"
      check res.params.len == 0

# ---------------------------------------------------------------------------
# Execution tests against a real in-memory sqlite DB
# ---------------------------------------------------------------------------

proc createTables(app: App) =
  for c in app.collectionsById.values:
    var defs: seq[string]
    for f in c.fields:
      defs.add quoteIdent(f.name) & " " & f.columnType
    app.db.execScript("CREATE TABLE " & quoteIdent(c.name) & " (" &
      defs.join(", ") & ")")

proc insertRow(app: App, c: Collection, data: JsonNode) =
  var cols: seq[string]
  var placeholders: seq[string]
  var vals: seq[DbValue]
  let rec = Record(collection: c, data: data)
  for f in c.fields:
    cols.add quoteIdent(f.name)
    placeholders.add "?"
    let v = if data.hasKey(f.name): data[f.name] else: f.zeroValue
    vals.add f.toDbValue(rec, v)
  let sql = "INSERT INTO " & quoteIdent(c.name) & " (" & cols.join(",") &
    ") VALUES (" & placeholders.join(",") & ")"
  discard app.db.exec(sql, vals)

proc seedDatabase(app: App) =
  createTables(app)
  let demo1 = findColl(app, "demo1")
  let demo2 = findColl(app, "demo2")
  let demo3 = findColl(app, "demo3")
  let demo4 = findColl(app, "demo4")
  let demo5 = findColl(app, "demo5")
  let users = findColl(app, "users")
  let nologin = findColl(app, "nologin")

  insertRow(app, users, %*{
    "id": "4q1xlclmfloku33", "password": "x", "tokenKey": "tk1",
    "email": "test@example.com", "emailVisibility": false, "verified": false,
    "username": "users75657", "name": "test1", "avatar": "", "file": [],
    "rel": "llvuca81nly1qls",
    "created": "2022-10-10 10:36:26.879Z", "updated": "2022-10-10 10:36:26.879Z",
  })
  insertRow(app, users, %*{
    "id": "oap640cot4yru2s", "password": "x", "tokenKey": "tk2",
    "email": "test2@example.com", "emailVisibility": false, "verified": true,
    "username": "test2_username", "name": "", "avatar": "", "file": [],
    "rel": "",
    "created": "2022-10-10 10:36:59.438Z", "updated": "2022-10-10 10:36:59.438Z",
  })
  insertRow(app, users, %*{
    "id": "bgs820n361vj1qd", "password": "x", "tokenKey": "tk3",
    "email": "test3@example.com", "emailVisibility": true, "verified": true,
    "username": "users69238", "name": "test3", "avatar": "", "file": [],
    "rel": "0yxhwia2amd8gec",
    "created": "2022-10-10 10:37:33.119Z", "updated": "2022-10-10 10:37:33.119Z",
  })
  insertRow(app, users, %*{
    "id": "visibleuser123", "password": "x", "tokenKey": "tk4",
    "email": "test@example.com", "emailVisibility": true, "verified": false,
    "username": "visible_user", "name": "visible", "avatar": "", "file": [],
    "rel": "",
    "created": "2022-10-10 10:38:00.000Z", "updated": "2022-10-10 10:38:00.000Z",
  })

  insertRow(app, nologin, %*{
    "id": "nologin0000001", "password": "x", "tokenKey": "tk",
    "email": "nologin@example.com", "emailVisibility": false, "verified": false,
    "username": "nologin1", "name": "",
    "created": "2022-10-10 10:38:00.000Z", "updated": "2022-10-10 10:38:00.000Z",
  })
  insertRow(app, nologin, %*{
    "id": "nologin0000002", "password": "x", "tokenKey": "tk",
    "email": "public@example.com", "emailVisibility": true, "verified": false,
    "username": "nologin2", "name": "",
    "created": "2022-10-10 10:38:00.000Z", "updated": "2022-10-10 10:38:00.000Z",
  })

  insertRow(app, demo1, %*{
    "id": "84nmscqy84lsi1t", "text": "test", "bool": true,
    "url": "https://example.copm", "select_one": "optionB",
    "select_many": ["optionB", "optionC"], "file_one": "test_d61b33QdDU.txt",
    "file_many": ["test_QZFjKjXchk.txt"], "number": 123456,
    "email": "test@example.com", "datetime": "2022-10-01 12:00:00.000Z",
    "json": [1, 2, 3], "rel_one": "", "rel_many": ["oap640cot4yru2s"],
    "point": {"lat": 0, "lon": 0},
    "created": "2022-10-14 10:13:12.397Z", "updated": "2023-01-04 20:11:20.732Z",
  })
  insertRow(app, demo1, %*{
    "id": "al1h9ijdeojtsjy", "text": "test2", "bool": false, "url": "",
    "select_one": "optionB", "select_many": ["optionB"],
    "file_one": "300_Jsjq7RdBgA.png", "file_many": [], "number": 456,
    "email": "test2@example.com", "datetime": "", "json": newJNull(),
    "rel_one": "84nmscqy84lsi1t",
    "rel_many": ["bgs820n361vj1qd", "4q1xlclmfloku33", "oap640cot4yru2s"],
    "point": {"lon": 23.333157, "lat": 42.654318},
    "created": "2022-10-14 10:14:04.685Z", "updated": "2025-04-02 11:05:26.292Z",
  })
  insertRow(app, demo1, %*{
    "id": "imy661ixudk5izi", "text": "lorem ipsum", "bool": false, "url": "",
    "select_one": "", "select_many": [], "file_one": "", "file_many": [],
    "number": 0, "email": "", "datetime": "", "json": newJNull(),
    "rel_one": "", "rel_many": [],
    "point": {"lon": -74.006015, "lat": 40.712728},
    "created": "2022-10-14 10:36:21.012Z", "updated": "2025-04-02 11:05:03.433Z",
  })

  insertRow(app, demo2, %*{
    "id": "llvuca81nly1qls", "title": "test1", "active": false,
    "created": "2022-10-12 11:42:51.509Z", "updated": "2022-10-12 11:42:51.509Z",
  })
  insertRow(app, demo2, %*{
    "id": "achvryl401bhse3", "title": "test2", "active": true,
    "created": "2022-10-12 11:42:55.076Z", "updated": "2022-10-12 11:42:55.076Z",
  })
  insertRow(app, demo2, %*{
    "id": "0yxhwia2amd8gec", "title": "test3", "active": true,
    "created": "2022-10-12 11:42:58.215Z", "updated": "2022-10-12 11:42:58.215Z",
  })

  insertRow(app, demo3, %*{
    "id": "1tmknxy2868d869", "title": "test1", "files": [],
    "created": "2022-10-14 11:41:09.381Z", "updated": "2022-10-14 11:41:09.381Z",
  })
  insertRow(app, demo3, %*{
    "id": "lcl9d87w22ml6jy", "title": "test2",
    "files": ["test_FLurQTgrY8.txt", "300_UhLKX91HVb.png"],
    "created": "2022-10-14 11:41:12.548Z", "updated": "2022-10-14 14:08:29.095Z",
  })
  insertRow(app, demo3, %*{
    "id": "7nwo8tuiatetxdm", "title": "test3", "files": ["test_JnXeKEwgwr.txt"],
    "created": "2022-10-14 11:41:15.689Z", "updated": "2022-10-14 14:08:16.072Z",
  })
  insertRow(app, demo3, %*{
    "id": "mk5fmymtx4wsprk", "title": "test4", "files": ["300_JdfBOieXAW.png"],
    "created": "2022-10-14 11:41:18.877Z", "updated": "2022-10-14 14:08:06.446Z",
  })

  insertRow(app, demo4, %*{
    "id": "qzaqccwrmva4o1n", "title": "test1",
    "rel_one_no_cascade": "mk5fmymtx4wsprk",
    "rel_one_no_cascade_required": "lcl9d87w22ml6jy",
    "rel_one_cascade": "7nwo8tuiatetxdm",
    "rel_many_no_cascade": ["1tmknxy2868d869"],
    "rel_many_no_cascade_required": ["lcl9d87w22ml6jy", "1tmknxy2868d869"],
    "rel_many_cascade": ["mk5fmymtx4wsprk"],
    "rel_one_unique": "", "rel_many_unique": [],
    "self_rel_one": "i9naidtvr6qsgb4",
    "self_rel_many": ["i9naidtvr6qsgb4", "qzaqccwrmva4o1n"],
    "json_array": [1], "json_object": {"a": 123},
    "created": "2022-10-14 14:15:43.771Z", "updated": "2022-10-20 19:23:59.427Z",
  })
  insertRow(app, demo4, %*{
    "id": "i9naidtvr6qsgb4", "title": "test2",
    "rel_one_no_cascade": "",
    "rel_one_no_cascade_required": "lcl9d87w22ml6jy",
    "rel_one_cascade": "",
    "rel_many_no_cascade": [],
    "rel_many_no_cascade_required": ["7nwo8tuiatetxdm"],
    "rel_many_cascade": [],
    "rel_one_unique": "", "rel_many_unique": [],
    "self_rel_one": "qzaqccwrmva4o1n", "self_rel_many": [],
    "json_array": [1, 2, 3], "json_object": {"a": {"b": "test"}},
    "created": "2022-10-14 17:35:18.647Z", "updated": "2022-10-20 19:23:39.645Z",
  })

  insertRow(app, demo5, %*{
    "id": "qjeql998mtp1azp", "select_one": "b",
    "select_many": ["b", "c", "a"],
    "rel_one": "i9naidtvr6qsgb4",
    "rel_many": ["qzaqccwrmva4o1n", "i9naidtvr6qsgb4"],
    "total": 0, "file": "logo.svg",
    "created": "2023-01-07 13:13:24.249Z", "updated": "2023-02-18 11:51:08.128Z",
  })
  insertRow(app, demo5, %*{
    "id": "la4y2w4o98acwuj", "select_one": "", "select_many": [],
    "rel_one": "", "rel_many": [], "total": 2, "file": "",
    "created": "2023-01-07 13:13:28.337Z", "updated": "2023-02-18 11:50:46.943Z",
  })

proc queryIds(app: App, c: Collection, resolver: RecordFieldResolver,
              rule: string, sort = ""): seq[string] =
  var q = newSelect(quoteIdent(c.name))
  q.selects = @[columnify(c.name) & ".id"]
  let (expr, params) = buildFilterExpr(rule, resolver)
  if sort.len > 0:
    for sf in parseSortFromString(sort):
      let se = buildSortExpr(sf, resolver)
      if se.len > 0:
        q.orderBy.add se
  resolver.updateQuery(q)
  q.andWhere(expr, params)
  let rows = app.db.query(q.build(), q.params)
  result = @[]
  for row in rows:
    result.add row["id"].getStr
  if sort.len == 0:
    result.sort()

suite "RecordFieldResolver execution":
  test "basic field filters":
    let app = newTestApp()
    defer: close(app.db)
    seedDatabase(app)
    let c = findColl(app, "demo4")
    proc ids(rule: string): seq[string] =
      let r = newRecordFieldResolver(app, c, nil, false)
      queryIds(app, c, r, rule)
    check ids("title = 'test1'") == @["qzaqccwrmva4o1n"]
    check ids("title ~ 'test'") == @["i9naidtvr6qsgb4", "qzaqccwrmva4o1n"]
    check ids("title !~ '1'") == @["i9naidtvr6qsgb4"]
    check ids("title != 'test1'") == @["i9naidtvr6qsgb4"]

  test "relation joins and multi-match semantics":
    let app = newTestApp()
    defer: close(app.db)
    seedDatabase(app)
    let c = findColl(app, "demo4")
    proc ids(rule: string): seq[string] =
      let r = newRecordFieldResolver(app, c, nil, false)
      queryIds(app, c, r, rule)
    check ids("self_rel_one.id = 'qzaqccwrmva4o1n'") == @["i9naidtvr6qsgb4"]
    check ids("self_rel_one.title = 'test2'") == @["qzaqccwrmva4o1n"]
    check ids("self_rel_many.title ?= 'test1'") == @["qzaqccwrmva4o1n"]
    check ids("self_rel_many.title ?= 'test2'") == @["qzaqccwrmva4o1n"]
    # unprefixed operator requires all related rows to satisfy the condition
    check ids("self_rel_many.title = 'test1'").len == 0
    check ids("json_object.a = 123") == @["qzaqccwrmva4o1n"]
    check ids("json_object.a.b = 'test'") == @["i9naidtvr6qsgb4"]
    check ids("json_array.1 = 2") == @["i9naidtvr6qsgb4"]

  test "back relations execute correctly":
    let app = newTestApp()
    defer: close(app.db)
    seedDatabase(app)
    let c = findColl(app, "demo3")
    proc ids(rule: string, allowHidden = false): seq[string] =
      let r = newRecordFieldResolver(app, c, nil, allowHidden)
      queryIds(app, c, r, rule)
    check ids("demo4_via_rel_one_cascade.id = 'qzaqccwrmva4o1n'") ==
      @["7nwo8tuiatetxdm"]
    check ids("demo4_via_rel_many_cascade.id ?= 'qzaqccwrmva4o1n'") ==
      @["mk5fmymtx4wsprk"]
    check ids("demo4_via_rel_many_cascade.id = 'qzaqccwrmva4o1n'") ==
      @["mk5fmymtx4wsprk"]
    # unique index single back relation needs no multi-match
    check ids("demo4_via_rel_one_unique.id = 'none'").len == 0

  test "@collection fields execute correctly":
    let app = newTestApp()
    defer: close(app.db)
    seedDatabase(app)
    let c = findColl(app, "demo4")
    proc ids(rule: string, allowHidden: bool): seq[string] =
      let r = newRecordFieldResolver(app, c, nil, allowHidden)
      queryIds(app, c, r, rule)
    check ids("@collection.demo2.active ?= true", true) ==
      @["i9naidtvr6qsgb4", "qzaqccwrmva4o1n"]
    check ids("@collection.demo2.active = true", true).len == 0
    check ids("@collection.demo2:alias.title ?= 'test3'", true) ==
      @["i9naidtvr6qsgb4", "qzaqccwrmva4o1n"]
    check ids("@collection.demo2.active ?= true", false) ==
      @["i9naidtvr6qsgb4", "qzaqccwrmva4o1n"]

  test "@request fields and modifiers execute correctly":
    let app = newTestApp()
    defer: close(app.db)
    seedDatabase(app)
    let c = findColl(app, "demo4")
    let auth = authRecord(app)
    let reqInfo = RequestInfo(
      context: "ctx", httpMethod: "GET",
      query: %*{"b": "123"},
      headers: %*{"a": "123"},
      body: %*{
        "self_rel_one": "test",
        "rel_one_cascade": "mk5fmymtx4wsprk",
        "select_many": ["optionA", "optionC"],
      },
      auth: auth,
    )
    proc ids(rule: string, ri: RequestInfo): seq[string] =
      let r = newRecordFieldResolver(app, c, ri, true)
      queryIds(app, c, r, rule)
    check ids("@request.auth.username = 'users75657'", reqInfo) ==
      @["i9naidtvr6qsgb4", "qzaqccwrmva4o1n"]
    check ids("@request.auth.rel.title = 'test1'", reqInfo) ==
      @["i9naidtvr6qsgb4", "qzaqccwrmva4o1n"]
    check ids("@request.auth.email = 'test@example.com'", reqInfo) ==
      @["i9naidtvr6qsgb4", "qzaqccwrmva4o1n"]
    check ids("@request.auth.verified = true", reqInfo).len == 0
    check ids("@request.context = 'ctx' && @request.method = 'GET'", reqInfo) ==
      @["i9naidtvr6qsgb4", "qzaqccwrmva4o1n"]
    check ids("@request.query.b = '123' && @request.headers.a = '123'", reqInfo) ==
      @["i9naidtvr6qsgb4", "qzaqccwrmva4o1n"]
    check ids("@request.body.self_rel_one = 'test'", reqInfo) ==
      @["i9naidtvr6qsgb4", "qzaqccwrmva4o1n"]
    check ids("@request.body.rel_one_cascade.title = 'test4'", reqInfo) ==
      @["i9naidtvr6qsgb4", "qzaqccwrmva4o1n"]
    check ids("@request.body.missing = 'x'", reqInfo).len == 0

    let c1 = findColl(app, "demo1")
    let reqChanged = RequestInfo(
      body: %*{"number": 456, "text": "test"},
      auth: auth,
    )
    let r1 = newRecordFieldResolver(app, c1, reqChanged, true)
    check queryIds(app, c1, r1, "@request.body.number:changed = true") ==
      @["84nmscqy84lsi1t", "imy661ixudk5izi"]

    let r2 = newRecordFieldResolver(app, c1, reqChanged, true)
    check queryIds(app, c1, r2, "@request.body.text:changed = false") ==
      @["84nmscqy84lsi1t"]

    let reqEach = RequestInfo(
      body: %*{"select_many": ["optionA", "optionC"], "select_one": "x"},
      auth: auth,
    )
    let r3 = newRecordFieldResolver(app, c1, reqEach, true)
    check queryIds(app, c1, r3, "@request.body.select_many:each ?= 'optionC'") ==
      @["84nmscqy84lsi1t", "al1h9ijdeojtsjy", "imy661ixudk5izi"]
    let r4 = newRecordFieldResolver(app, c1, reqEach, true)
    check queryIds(app, c1, r4, "@request.body.select_many:length = 2") ==
      @["84nmscqy84lsi1t", "al1h9ijdeojtsjy", "imy661ixudk5izi"]

    # regular field :each semantics (all vs any)
    let r5 = newRecordFieldResolver(app, c1, nil, false)
    check queryIds(app, c1, r5, "select_many:each ?= 'optionB'") ==
      @["84nmscqy84lsi1t", "al1h9ijdeojtsjy"]
    let r6 = newRecordFieldResolver(app, c1, nil, false)
    check queryIds(app, c1, r6, "select_many:each = 'optionB'") ==
      @["al1h9ijdeojtsjy"]
    let r7 = newRecordFieldResolver(app, c1, nil, false)
    check queryIds(app, c1, r7, "select_many:length ?= 2") ==
      @["84nmscqy84lsi1t"]
    let r8 = newRecordFieldResolver(app, c1, nil, false)
    check queryIds(app, c1, r8, "select_many:length = 2") ==
      @["84nmscqy84lsi1t"]

    # lower modifier
    let r9 = newRecordFieldResolver(app, c1, nil, false)
    check queryIds(app, c1, r9, "text:lower = 'test'") ==
      @["84nmscqy84lsi1t"]

  test "hidden fields, emailVisibility and list rule wrappers":
    let app = newTestApp()
    defer: close(app.db)
    seedDatabase(app)
    let users = findColl(app, "users")
    # email on auth collection requires emailVisibility = TRUE unless hidden allowed
    let ru1 = newRecordFieldResolver(app, users, nil, false)
    check queryIds(app, users, ru1, "email = 'test@example.com'") ==
      @["visibleuser123"]
    let ru2 = newRecordFieldResolver(app, users, nil, true)
    check queryIds(app, users, ru2, "email = 'test@example.com'") ==
      @["4q1xlclmfloku33", "visibleuser123"]

    # hidden password field is non-filterable unless allowHiddenFields
    let ru3 = newRecordFieldResolver(app, users, nil, false)
    expect ValueError:
      discard ru3.resolve("password")
    let ru4 = newRecordFieldResolver(app, users, nil, true)
    check ru4.resolve("password").identifier == "[[users.password]]"

    # @collection on auth collection applies emailVisibility guard
    let c4 = findColl(app, "demo4")
    let reqInfo = RequestInfo(auth: authRecord(app))
    let rn1 = newRecordFieldResolver(app, c4, reqInfo, false)
    check queryIds(app, c4, rn1,
      "@collection.nologin.email ?= 'nologin@example.com'").len == 0
    let rn2 = newRecordFieldResolver(app, c4, reqInfo, false)
    check queryIds(app, c4, rn2,
      "@collection.nologin.email ?= 'public@example.com'") ==
      @["i9naidtvr6qsgb4", "qzaqccwrmva4o1n"]

    # collection list rule wrapper blocks relation joins for non-public collections
    let rl1 = newRecordFieldResolver(app, c4, reqInfo, false)
    check queryIds(app, c4, rl1,
      "rel_one_cascade.title = 'test3'").len == 0
    let rl2 = newRecordFieldResolver(app, c4, reqInfo, true)
    check queryIds(app, c4, rl2,
      "rel_one_cascade.title = 'test3'") == @["qzaqccwrmva4o1n"]

  test "buildRuleFilter / ruleWhere":
    let app = newTestApp()
    defer: close(app.db)
    seedDatabase(app)
    let c = findColl(app, "demo3")
    let (expr, params, resolver) = buildRuleFilter(app, c, "title ~ 'test'", nil)
    check expr.len > 0
    check params.len == 1
    var q = newSelect(quoteIdent(c.name))
    q.selects = @[columnify(c.name) & ".id"]
    q.andWhere(expr, params)
    resolver.updateQuery(q)
    let rows = app.db.query(q.build(), q.params)
    var got: seq[string]
    for row in rows: got.add row["id"].getStr
    got.sort()
    check got == @["1tmknxy2868d869", "7nwo8tuiatetxdm",
      "lcl9d87w22ml6jy", "mk5fmymtx4wsprk"]

    let (emptyExpr, emptyParams, res2) = buildRuleFilter(app, c, "", nil)
    check emptyExpr == "" and emptyParams.len == 0 and not res2.isNil

    let (whereExpr, whereParams, whereRes) = ruleWhere(app, c, "title = 'test3'", nil)
    check whereExpr.len > 0
    var q2 = newSelect(quoteIdent(c.name))
    q2.selects = @["(1)"]
    q2.andWhere(whereExpr, whereParams)
    whereRes.updateQuery(q2)
    check app.db.query(q2.build(), q2.params).len == 1

  test "recordMatchesRule":
    let app = newTestApp()
    defer: close(app.db)
    seedDatabase(app)
    let c = findColl(app, "demo3")
    check recordMatchesRule(app, c, "7nwo8tuiatetxdm", "title = 'test3'", nil)
    check not recordMatchesRule(app, c, "7nwo8tuiatetxdm", "title = 'test1'", nil)
    check recordMatchesRule(app, c, "7nwo8tuiatetxdm",
      "demo4_via_rel_one_cascade.title = 'test1'", nil)
    check not recordMatchesRule(app, c, "1tmknxy2868d869",
      "demo4_via_rel_one_cascade.title = 'test1'", nil)
    check recordMatchesRule(app, c, "7nwo8tuiatetxdm", "", nil)
    check not recordMatchesRule(app, c, "missingid123456", "", nil)
    check recordMatchesRule(app, c, "7nwo8tuiatetxdm",
      "@request.context = 'ctx'",
      RequestInfo(context: "ctx"))

  test "findRecordsByFilter / findFirstRecordByFilter":
    let app = newTestApp()
    defer: close(app.db)
    seedDatabase(app)
    let c = findColl(app, "demo2")
    let recs = findRecordsByFilter(app, c,
      "title ~ {:title} && active = {:active}", "-title", 10, 0,
      %*{"title": "test", "active": true})
    var ids: seq[string]
    for r in recs:
      ids.add r.data["id"].getStr
    check ids == @["0yxhwia2amd8gec", "achvryl401bhse3"]

    let recs2 = findRecordsByFilter(app, c, "active = true", "title", 1, 1)
    check recs2.len == 1
    check recs2[0].data["id"].getStr == "0yxhwia2amd8gec"
    check recs2[0].data["title"].getStr == "test3"
    check recs2[0].data["active"].getBool == true

    let all = findRecordsByFilter(app, c, "", "title")
    check all.len == 3
    check all[0].data["title"].getStr == "test1"

    let first = findFirstRecordByFilter(app, c, "title = {:t}",
      %*{"t": "test2"})
    check not first.isNil
    check first.data["id"].getStr == "achvryl401bhse3"
    check findFirstRecordByFilter(app, c, "title = 'nope'").isNil

    expect ValueError:
      discard findRecordsByFilter(app, c, "unknown > 1")

  test "canAccessRecord":
    let app = newTestApp()
    defer: close(app.db)
    seedDatabase(app)
    let c = findColl(app, "demo3")
    let r = Record(collection: c, data: %*{"id": "7nwo8tuiatetxdm"})
    let rOther = Record(collection: c, data: %*{"id": "1tmknxy2868d869"})

    check not canAccessRecord(app, r, nil, none(string))
    check canAccessRecord(app, r, nil, some(""))
    check canAccessRecord(app, r, nil, some("title = 'test3'"))
    check not canAccessRecord(app, rOther, nil, some("title = 'test3'"))
    check not canAccessRecord(app, r, nil, some("invalid >"))

    let suColl = findColl(app, "_superusers")
    let su = Record(collection: suColl, data: %*{"id": "su0000000000000"})
    let suReq = RequestInfo(auth: su)
    check canAccessRecord(app, r, suReq, none(string))

suite "RecordFieldResolver ResolveCollectionFields":
  test "identifier resolution scenarios":
    let app = newTestApp()
    defer: close(app.db)
    let c = findColl(app, "demo4")
    let reqInfo = RequestInfo(auth: authRecord(app))
    let r = newRecordFieldResolver(app, c, reqInfo, true)

    type ResolveScenario = tuple[field: string, expectError: bool, expectName: string]
    let scenarios: seq[ResolveScenario] = @[
      ("", true, ""),
      (" ", true, ""),
      ("unknown", true, ""),
      ("invalid format", true, ""),
      ("id", false, "[[demo4.id]]"),
      ("created", false, "[[demo4.created]]"),
      ("updated", false, "[[demo4.updated]]"),
      ("title", false, "[[demo4.title]]"),
      ("title.test", true, ""),
      ("self_rel_many", false, "[[demo4.self_rel_many]]"),
      ("self_rel_many.", true, ""),
      ("self_rel_many.unknown", true, ""),
      ("self_rel_many.title", false, "[[demo4-self_rel_many.title]]"),
      ("self_rel_many.self_rel_one.self_rel_many.title", false,
        "[[demo4-self_rel_many-self_rel_one-self_rel_many.title]]"),
      ("self_rel_many.self_rel_many.self_rel_many.self_rel_many.self_rel_many.self_rel_many.id", false,
        "[[demo4-self_rel_many-self_rel_many-self_rel_many-self_rel_many-self_rel_many-self_rel_many.id]]"),
      ("self_rel_many.self_rel_many.self_rel_many.self_rel_many.self_rel_many.self_rel_many.self_rel_many.id", true, ""),
      ("rel_one_cascade.demo4_via_title.id", true, ""),
      ("rel_one_cascade.demo4_via_self_rel_one.id", true, ""),
      ("rel_one_cascade.demo4_via_rel_one_cascade.id", false,
        "[[demo4-rel_one_cascade-demo4_via_rel_one_cascade.id]]"),
      ("rel_one_cascade.demo4_via_rel_one_cascade.rel_one_cascade.demo4_via_rel_one_cascade.id", false,
        "[[demo4-rel_one_cascade-demo4_via_rel_one_cascade-rel_one_cascade-demo4_via_rel_one_cascade.id]]"),
      ("json_array.0", false,
        """(CASE WHEN json_valid([[demo4.json_array]]) THEN JSON_EXTRACT([[demo4.json_array]], '$[0]') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_array]]), '$.pb[0]') END)"""),
      ("json_object.a.b.c", false,
        """(CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$.a.b.c') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb.a.b.c') END)"""),
      ("json_object.a.b.c.e.f.g.h.i.j.k.l.m.n.o.p", false,
        """(CASE WHEN json_valid([[demo4.json_object]]) THEN JSON_EXTRACT([[demo4.json_object]], '$.a.b.c.e.f.g.h.i.j.k.l.m.n.o.p') ELSE JSON_EXTRACT(json_object('pb', [[demo4.json_object]]), '$.pb.a.b.c.e.f.g.h.i.j.k.l.m.n.o.p') END)"""),
      ("@request.auth.rel", false, "[[__auth-users.rel]]"),
      ("@request.auth.rel.title", false, "[[__auth-users-rel.title]]"),
      ("@request.auth.demo1_via_rel_many.id", false, "[[__auth-users-demo1_via_rel_many.id]]"),
      ("@request.auth.rel.missing", false, "NULL"),
      ("@request.auth.missing_via_rel", false, "NULL"),
      ("@request.auth.demo1_via_file_one.id", false, "NULL"),
      ("@request.auth.demo1_via_rel_one.id", false, "NULL"),
      ("@collect", true, ""),
      ("collection.demo4.title", true, ""),
      ("@collection", true, ""),
      ("@collection.unknown", true, ""),
      ("@collection.demo2", true, ""),
      ("@collection.demo2.", true, ""),
      ("@collection.demo2:someAlias", true, ""),
      ("@collection.demo2:someAlias.", true, ""),
      ("@collection.demo2.title", false, "[[__collection-demo2.title]]"),
      ("@collection.demo2:someAlias.title", false, "[[__collection_alias-someAlias.title]]"),
      ("@collection.demo4.id", false, "[[__collection-demo4.id]]"),
      ("@collection.demo4.created", false, "[[__collection-demo4.created]]"),
      ("@collection.demo4.updated", false, "[[__collection-demo4.updated]]"),
      ("@collection.demo4.self_rel_many.missing", true, ""),
      ("@collection.demo4.self_rel_many.self_rel_one.self_rel_many.self_rel_one.title", false,
        "[[__collection-demo4-self_rel_many-self_rel_one-self_rel_many-self_rel_one.title]]"),
    ]

    for s in scenarios:
      var raised = false
      var res: ResolverResult
      try:
        res = r.resolve(s.field)
      except ValueError:
        raised = true
      if raised != s.expectError:
        checkpoint("field: " & s.field)
      check raised == s.expectError
      if not raised:
        if res.identifier != s.expectName:
          checkpoint("field: " & s.field & " expected " & s.expectName &
            " got " & res.identifier)
        check res.identifier == s.expectName
        check res.params.len == 0
