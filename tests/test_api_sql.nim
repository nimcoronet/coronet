import std/[unittest, os, json, strutils]
import coronet/core/[types, app, collections, collections_db, records, tokens]
import coronet/apis/[server, sql, middlewares]

const DataDir = "tmp/test_api_sql"

proc newTestApp(): App =
  removeDir(DataDir)
  result = newApp(AppConfig(dataDir: DataDir))
  result.bootstrap()
  result.router.bindMw(loadAuthToken())
  let api = result.router.group("/api")
  bindSqlApi(result, api)

proc makeSuperuser(app: App, email = "admin@example.com"): Record =
  let c = app.findCollection(CollectionNameSuperusers)
  let r = newRecord(c)
  r.set(FieldNameEmail, newJString(email))
  r.setPassword("1234567890")
  saveRecord(app, r)
  r

proc makeRegularUser(app: App, email = "user@example.com"): Record =
  let c = app.findCollection("users")
  let r = newRecord(c)
  r.set(FieldNameEmail, newJString(email))
  r.setPassword("1234567890")
  saveRecord(app, r)
  r

proc request(app: App; httpMethod = "", url = "", token = "", body = "",
             headers: seq[(string, string)] = @[]): Response =
  var hs = headers
  if token.len > 0:
    hs.add(("Authorization", "Bearer " & token))
  testRequest(app, httpMethod, url, body, hs)

proc parseBody(res: Response): JsonNode = parseJson(res.body)

proc sqlQuery(app: App, token, query: string): Response =
  request(app, "POST", "/api/sql", token, $(%*{"query": query}))

proc sqlPost(app: App, token, body: string,
             headers: seq[(string, string)] = @[]): Response =
  request(app, "POST", "/api/sql", token, body, headers)

suite "sql API":
  var app: App
  var suToken: string
  var userToken: string

  setup:
    app = newTestApp()
    let su = makeSuperuser(app)
    suToken = newAuthToken(app, su)
    let user = makeRegularUser(app)
    userToken = newAuthToken(app, user)

  teardown:
    app.close()
    removeDir(DataDir)

  test "auth guards: guest 401, regular user 403":
    var res = sqlQuery(app, "", "SELECT 1")
    check res.status == 401
    var body = parseBody(res)
    check body["message"].str ==
      "The request requires valid record authorization token."
    check body["data"].kind == JObject and body["data"].len == 0
    check body["status"].getInt == 401

    res = sqlQuery(app, userToken, "SELECT 1")
    check res.status == 403
    body = parseBody(res)
    check body["message"].str ==
      "The authorized record is not allowed to perform this action."
    check body["data"].kind == JObject and body["data"].len == 0
    check body["status"].getInt == 403

  test "validation: missing/blank/too long/bad JSON/wrong types":
    # missing query and blank query
    for rawBody in ["{}", "{\"query\":\"\"}", "{\"query\":null}"]:
      let res = sqlPost(app, suToken, rawBody)
      check res.status == 400
      let body = parseBody(res)
      check body["message"].str ==
        "An error occurred while validating the submitted data."
      check body["data"]["query"]["code"].str == "validation_required"
      check body["data"]["query"]["message"].str == "Cannot be blank."

    # empty body also binds to the zero form
    var res = request(app, "POST", "/api/sql", suToken, "")
    check res.status == 400
    check parseBody(res)["data"]["query"]["code"].str == "validation_required"

    # 5001 chars -> validation_length_too_long
    res = sqlQuery(app, suToken, "a".repeat(5001))
    check res.status == 400
    var body = parseBody(res)
    check body["message"].str ==
      "An error occurred while validating the submitted data."
    check body["data"]["query"]["code"].str == "validation_length_too_long"
    check body["data"]["query"]["message"].str ==
      "The length must be no more than 5000."
    check body["data"]["query"]["params"]["max"].getInt == 5000
    check body["data"]["query"]["params"]["min"].getInt == 0

    # 5000 bytes is accepted (ozzo Length counts bytes, not runes)
    let exact = "select '" & "a".repeat(4985) & "' as id"
    check exact.len == 5000
    res = sqlQuery(app, suToken, exact)
    check res.status == 200
    body = parseBody(res)
    check body["columns"][0]["name"].str == "id"
    check body["rows"][0][0].str.len == 4985

    # multi-byte runes count by encoded byte length (4995 bytes passes,
    # 5015 bytes fails even though it is under 5000 runes)
    res = sqlQuery(app, suToken, "select '" & "é".repeat(2490) & "' as s")
    check res.status == 200
    res = sqlQuery(app, suToken, "select '" & "é".repeat(2500) & "' as s")
    check res.status == 400
    check parseBody(res)["data"]["query"]["code"].str ==
      "validation_length_too_long"

    # unparseable / wrong-shape JSON -> loading error
    for rawBody in ["{bad", "[]", "{\"query\":123}", "{\"query\":true}",
                    "{\"query\":{}}", "{\"query\":[]}"]:
      res = sqlPost(app, suToken, rawBody)
      check res.status == 400
      body = parseBody(res)
      check body["message"].str ==
        "An error occurred while loading the submitted data."
      check body["data"].kind == JObject and body["data"].len == 0

    # JSON null decodes to the zero struct -> validation error
    res = sqlPost(app, suToken, "null")
    check res.status == 400
    check parseBody(res)["data"]["query"]["code"].str == "validation_required"

    # form-urlencoded and multipart bodies are supported
    res = sqlPost(app, suToken, "query=SELECT+7+AS+n",
      @[("Content-Type", "application/x-www-form-urlencoded")])
    check res.status == 200
    body = parseBody(res)
    check body["columns"][0]["name"].str == "n"
    check body["rows"][0][0].str == "7"

    res = sqlPost(app, suToken,
      "--b\r\nContent-Disposition: form-data; name=\"query\"\r\n\r\nSELECT 8 AS n\r\n--b--\r\n",
      @[("Content-Type", "multipart/form-data; boundary=b")])
    check res.status == 200
    check parseBody(res)["rows"][0][0].str == "8"

    # non-empty body with unsupported Content-Type
    res = sqlPost(app, suToken, "{\"query\":\"SELECT 1\"}",
      @[("Content-Type", "text/plain")])
    check res.status == 400
    body = parseBody(res)
    check body["message"].str == "Unsupported Content-Type."
    check body["data"].kind == JObject and body["data"].len == 0

  test "SELECT on a real table: types, strings, NULL, blobs":
    var res = sqlQuery(app, suToken,
      "CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL, " &
      "price REAL, note TEXT, data BLOB)")
    check res.status == 200
    res = sqlQuery(app, suToken,
      "INSERT INTO items (id, name, price, note, data) VALUES " &
      "(1, 'alpha', 1.5, NULL, CAST('blob' AS BLOB))")
    check res.status == 200
    res = sqlQuery(app, suToken,
      "INSERT INTO items (id, name, price, note) VALUES (2, 'beta', 2, 'hello')")
    check res.status == 200

    res = sqlQuery(app, suToken, "SELECT id, name, price, note, data FROM items ORDER BY id")
    check res.status == 200
    let body = parseBody(res)
    check body["execTime"].kind == JInt
    check body["execTime"].getInt >= 0
    check body["affectedRows"].getInt == 0
    let cols = body["columns"]
    check cols.len == 5
    check cols[0]["name"].str == "id"
    check cols[0]["type"].str == "INTEGER"
    check cols[0]["nullable"].getBool == true
    check cols[1]["name"].str == "name"
    check cols[1]["type"].str == "TEXT"
    check cols[2]["type"].str == "REAL"
    check cols[3]["type"].str == "TEXT"
    check cols[4]["type"].str == "BLOB"
    let rows = body["rows"]
    check rows.len == 2
    check rows[0][0].kind == JString
    check rows[0][0].str == "1"
    check rows[0][1].str == "alpha"
    check rows[0][2].str == "1.5"
    check rows[0][3].kind == JNull
    check rows[0][4].str == "blob"
    check rows[1][0].str == "2"
    check rows[1][1].str == "beta"
    check rows[1][2].str == "2"
    check rows[1][3].str == "hello"
    check rows[1][4].kind == JNull

  test "expression columns, aggregates and empty result sets":
    var res = sqlQuery(app, suToken,
      "CREATE TABLE t (v INTEGER, s TEXT)")
    check res.status == 200
    res = sqlQuery(app, suToken, "INSERT INTO t (v, s) VALUES (1, 'a'), (2, 'b')")
    check res.status == 200

    res = sqlQuery(app, suToken, "SELECT 1 + 1 AS two, 'x' AS s, count(*) AS cnt FROM t")
    check res.status == 200
    var body = parseBody(res)
    for i, expected in ["two", "s", "cnt"]:
      check body["columns"][i]["name"].str == expected
      check body["columns"][i]["type"].str == ""
      check body["columns"][i]["nullable"].getBool == true
    check body["rows"].len == 1
    check body["rows"][0][0].kind == JString
    check body["rows"][0][0].str == "2"
    check body["rows"][0][1].str == "x"
    check body["rows"][0][2].str == "2"

    # lower-case declared types are reported upper-case
    res = sqlQuery(app, suToken, "CREATE TABLE lc (a integer, b text)")
    check res.status == 200
    res = sqlQuery(app, suToken, "SELECT * FROM lc")
    check res.status == 200
    body = parseBody(res)
    check body["columns"][0]["name"].str == "a"
    check body["columns"][0]["type"].str == "INTEGER"
    check body["columns"][1]["type"].str == "TEXT"
    check body["rows"].kind == JArray and body["rows"].len == 0

    # view columns: underlying declared type kept, expressions have ""
    res = sqlQuery(app, suToken,
      "CREATE VIEW tv AS SELECT v, v * 2 AS doubled FROM t")
    check res.status == 200
    res = sqlQuery(app, suToken, "SELECT * FROM tv ORDER BY v")
    check res.status == 200
    body = parseBody(res)
    check body["columns"][0]["name"].str == "v"
    check body["columns"][0]["type"].str == "INTEGER"
    check body["columns"][1]["name"].str == "doubled"
    check body["columns"][1]["type"].str == ""
    check body["rows"][0][0].str == "1"
    check body["rows"][0][1].str == "2"
    check body["rows"][1][0].str == "2"
    check body["rows"][1][1].str == "4"

  test "1000-row cap":
    let q = "WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL " &
            "SELECT x+1 FROM c WHERE x < 1100) SELECT x FROM c"
    let res = sqlQuery(app, suToken, q)
    check res.status == 200
    let body = parseBody(res)
    check body["columns"][0]["name"].str == "x"
    check body["columns"][0]["type"].str == ""
    check body["columns"][0]["nullable"].getBool == true
    check body["rows"].kind == JArray
    check body["rows"].len == 1000
    check body["rows"][0][0].str == "1"
    check body["rows"][999][0].str == "1000"

  test "write queries: affectedRows and empty arrays":
    var res = sqlQuery(app, suToken,
      "CREATE TABLE w (id INTEGER PRIMARY KEY, name TEXT NOT NULL)")
    check res.status == 200
    var body = parseBody(res)
    check body["columns"].kind == JArray and body["columns"].len == 0
    check body["rows"].kind == JArray and body["rows"].len == 0
    check body["affectedRows"].kind == JInt

    res = sqlQuery(app, suToken, "INSERT INTO w (id, name) VALUES (1, 'a')")
    check res.status == 200
    body = parseBody(res)
    check body["affectedRows"].getInt == 1
    check body["columns"].kind == JArray and body["columns"].len == 0
    check body["rows"].kind == JArray and body["rows"].len == 0
    check body["execTime"].kind == JInt

    res = sqlQuery(app, suToken,
      "INSERT INTO w (id, name) VALUES (2, 'b'), (3, 'c')")
    check res.status == 200
    check parseBody(res)["affectedRows"].getInt == 2

    res = sqlQuery(app, suToken, "UPDATE w SET name = 'z' WHERE id IN (1, 2)")
    check res.status == 200
    check parseBody(res)["affectedRows"].getInt == 2

    res = sqlQuery(app, suToken, "DELETE FROM w WHERE id = 999")
    check res.status == 200
    check parseBody(res)["affectedRows"].getInt == 0

    # multi-statement write: affectedRows is the last DML change count
    res = sqlQuery(app, suToken,
      "INSERT INTO w (id, name) VALUES (4, 'd'); " &
      "UPDATE w SET name = 'e' WHERE id = 4")
    check res.status == 200
    check parseBody(res)["affectedRows"].getInt == 1

  test "multi-statement write is atomic (rollback on error)":
    discard sqlQuery(app, suToken,
      "CREATE TABLE a (id INTEGER PRIMARY KEY, name TEXT NOT NULL)")

    var res = sqlQuery(app, suToken,
      "INSERT INTO a (id, name) VALUES (1, 'ok'); " &
      "INSERT INTO a (id, name) VALUES (2, NULL)")
    check res.status == 400
    var body = parseBody(res)
    check body["message"].str ==
      "Failed to execute query. Raw error:\n" &
      "constraint failed: NOT NULL constraint failed: a.name (1299)."
    check body["data"].kind == JObject and body["data"].len == 0

    res = sqlQuery(app, suToken, "SELECT count(*) FROM a")
    check res.status == 200
    check parseBody(res)["rows"][0][0].str == "0"

    # DDL in a failed multi-statement write is rolled back too
    res = sqlQuery(app, suToken, "CREATE TABLE rollback_t (x); SELEC")
    check res.status == 400
    res = sqlQuery(app, suToken,
      "SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = 'rollback_t'")
    check res.status == 200
    check parseBody(res)["rows"][0][0].str == "0"

  test "row path multi-statement returns the last statement result":
    var res = sqlQuery(app, suToken, "SELECT 1 AS a; SELECT 2 AS b")
    check res.status == 200
    var body = parseBody(res)
    check body["affectedRows"].getInt == 0
    check body["columns"].len == 1
    check body["columns"][0]["name"].str == "b"
    check body["columns"][0]["type"].str == ""
    check body["columns"][0]["nullable"].getBool == true
    check body["rows"].len == 1
    check body["rows"][0][0].str == "2"

    res = sqlQuery(app, suToken, "SELECT 1 AS a; CREATE TABLE multi_t (x)")
    check res.status == 200
    body = parseBody(res)
    check body["columns"].len == 0
    check body["rows"].len == 0

  test "execution error message format":
    var res = sqlQuery(app, suToken, "   ")
    check res.status == 400
    var body = parseBody(res)
    check body["message"].str ==
      "Failed to execute query. Raw error:\nempty query."
    check body["data"].kind == JObject and body["data"].len == 0

    res = sqlQuery(app, suToken, "SELEC 1")
    check res.status == 400
    body = parseBody(res)
    check body["message"].str ==
      "Failed to execute query. Raw error:\n" &
      "SQL logic error: near \"SELEC\": syntax error (1)."
    check body["data"].kind == JObject and body["data"].len == 0

    res = sqlQuery(app, suToken, "SELECT * FROM missing_table")
    check res.status == 400
    body = parseBody(res)
    check body["message"].str ==
      "Failed to execute query. Raw error:\n" &
      "SQL logic error: no such table: missing_table (1)."

    # errors in a later statement of a row-classified query also fail
    res = sqlQuery(app, suToken, "SELECT 1; SELECT nope FROM missing_table")
    check res.status == 400
    body = parseBody(res)
    check body["message"].str ==
      "Failed to execute query. Raw error:\n" &
      "SQL logic error: no such table: missing_table (1)."
