import std/[unittest, strutils]
import coronet/db/sqlite
import coronet/db/query

suite "query builder":
  test "newSelect and basic build":
    var q = newSelect("\"posts\"")
    check q.fromExpr == "\"posts\""
    check q.selects.len == 0
    check q.build() == "SELECT * FROM \"posts\""

    q.selects = @["id", "title"]
    check q.build() == "SELECT \"id\", \"title\" FROM \"posts\""

    q.selects = @["*"]
    check q.build() == "SELECT * FROM \"posts\""

    q.selects = @["COUNT(DISTINCT [[test.id]])"]
    check q.build() == "SELECT COUNT(DISTINCT \"test\".\"id\") FROM \"posts\""

  test "distinct order group limit offset":
    var q = newSelect("test")
    q.`distinct` = true
    q.selects = @["a", "b"]
    q.groupBy = @["a"]
    q.orderBy = @["a DESC", "b"]
    q.limit = 10
    q.offset = 20
    check q.build() ==
      "SELECT DISTINCT \"a\", \"b\" FROM \"test\" GROUP BY \"a\" " &
      "ORDER BY \"a\" DESC, \"b\" LIMIT 10 OFFSET 20"

    var q2 = newSelect("test")
    q2.offset = 5
    check q2.build() == "SELECT * FROM \"test\" LIMIT -1 OFFSET 5"

  test "andWhere nesting matches dbx And semantics":
    var q = newSelect("test")
    q.andWhere("NOT (\"test1\" IS NULL)")
    check q.build() == "SELECT * FROM \"test\" WHERE NOT (\"test1\" IS NULL)"

    q.andWhere("((\"test2\" IS NOT '' AND \"test2\" IS NOT NULL))")
    check q.build() ==
      "SELECT * FROM \"test\" WHERE (NOT (\"test1\" IS NULL)) AND " &
      "(((\"test2\" IS NOT '' AND \"test2\" IS NOT NULL)))"

    q.andWhere("test1 >= 2")
    check q.build() ==
      "SELECT * FROM \"test\" WHERE ((NOT (\"test1\" IS NULL)) AND " &
      "(((\"test2\" IS NOT '' AND \"test2\" IS NOT NULL)))) AND (test1 >= 2)"

  test "andWhere merges params, later overwrites same key":
    var q = newSelect("test")
    q.andWhere("a = :p1", @[("p1", dbValue("one")), ("p2", dbValue(2))])
    q.andWhere("b = :p2", @[("p2", dbValue(3)), ("p3", dbValue(4))])
    check q.params.len == 3
    var v: DbValue
    check q.params.paramGet("p1", v) and v.getStr == "one"
    check q.params.paramGet("p2", v) and v.getInt == 3
    check q.params.paramGet("p3", v) and v.getInt == 4
    let merged = mergeParams(@[("x", dbValue(1)), ("y", dbValue(2))],
      @[("y", dbValue(9)), ("z", dbValue(3))])
    check merged.len == 3
    check merged.paramGet("y", v) and v.getInt == 9

  test "joins and deduplication by alias":
    var q = newSelect("collisionTest")
    q.addJoin("LEFT JOIN", "\"demo1\"", "\"collisionTest-demo1\"",
      "[[collisionTest-demo1.id]] = [[collisionTest.demo1]]")
    q.addJoin("LEFT JOIN", "\"demo1\"", "\"collisionTest-demo1-rel_one\"",
      "[[collisionTest-demo1-rel_one.id]] = [[collisionTest-demo1.rel_one]]")
    q.addJoin("LEFT JOIN", "\"users\"", "\"collisionTest-demo1_rel_one\"",
      "[[collisionTest-demo1_rel_one.id]] = [[collisionTest.demo1_rel_one]]")
    q.addJoin("LEFT JOIN", "\"demo2\"", "\"collisionTest-demo1\"",
      "[[collisionTest-demo1.id]] = [[other]]")
    check q.joins.len == 3
    check q.joins[0].table == "\"demo2\""
    check q.joins[0].on == "[[collisionTest-demo1.id]] = [[other]]"
    check q.build() ==
      "SELECT * FROM \"collisionTest\" " &
      "LEFT JOIN \"demo2\" \"collisionTest-demo1\" ON " &
      "\"collisionTest-demo1\".\"id\" = \"other\" " &
      "LEFT JOIN \"demo1\" \"collisionTest-demo1-rel_one\" ON " &
      "\"collisionTest-demo1-rel_one\".\"id\" = \"collisionTest-demo1\".\"rel_one\" " &
      "LEFT JOIN \"users\" \"collisionTest-demo1_rel_one\" ON " &
      "\"collisionTest-demo1_rel_one\".\"id\" = \"collisionTest\".\"demo1_rel_one\""

  test "join without ON and expression table":
    var q = newSelect("demo4")
    q.addJoin("LEFT JOIN", "json_each(CASE WHEN json_valid([[demo4.self_rel_many]]) THEN [[demo4.self_rel_many]] ELSE json_array([[demo4.self_rel_many]]) END)",
      "__je-demo4-self_rel_many", "")
    q.addJoin("LEFT JOIN", "demo4", "demo4-self_rel_many",
      "[[demo4-self_rel_many.id]] = [[__je-demo4-self_rel_many.value]]")
    check q.build() ==
      "SELECT * FROM \"demo4\" " &
      "LEFT JOIN json_each(CASE WHEN json_valid(\"demo4\".\"self_rel_many\") THEN " &
      "\"demo4\".\"self_rel_many\" ELSE json_array(\"demo4\".\"self_rel_many\") END) " &
      "\"__je-demo4-self_rel_many\" " &
      "LEFT JOIN \"demo4\" \"demo4-self_rel_many\" ON " &
      "\"demo4-self_rel_many\".\"id\" = \"__je-demo4-self_rel_many\".\"value\""

  test "addJoin with params":
    var q = newSelect("test")
    q.addJoin("LEFT JOIN", "users", "__auth-users",
      "[[__auth-users.id]] = :p0", @[("p0", dbValue("u1"))])
    check q.params.len == 1
    var v: DbValue
    check q.params.paramGet("p0", v) and v.getStr == "u1"
    check q.build() ==
      "SELECT * FROM \"test\" LEFT JOIN \"users\" \"__auth-users\" ON " &
      "\"__auth-users\".\"id\" = :p0"

  test "normalizeSql markers and placeholders":
    check normalizeSql("[[test1]] > {:t123}") == "\"test1\" > :t123"
    check normalizeSql("{{__sm-ab}}.[[multiMatchValue]]") ==
      "\"__sm-ab\".\"multiMatchValue\""
    check normalizeSql("[[alias.col]] = [[other.col]] AND {{alias}}.x = :p1") ==
      "\"alias\".\"col\" = \"other\".\"col\" AND \"alias\".x = :p1"
    # Idempotent on already normalized SQL:
    let once = "SELECT \"a\".\"b\" FROM \"t\" WHERE \"a\".\"b\" = :t1"
    check normalizeSql(once) == once
    # Unknown markers are left alone.
    check normalizeSql("[[bad!name]]") == "[[bad!name]]"

  test "countSql wraps query without order/limit and keeps distinct":
    var q = newSelect("test")
    q.selects = @["id"]
    q.`distinct` = true
    q.orderBy = @["id DESC"]
    q.limit = 10
    q.offset = 5
    check q.countSql() ==
      "SELECT COUNT(*) FROM (SELECT DISTINCT \"id\" FROM \"test\")"

  test "nextParamName is unique and prefixable":
    let a = nextParamName()
    let b = nextParamName("q")
    let c = nextParamName()
    check a.startsWith("p")
    check b.startsWith("q")
    check c.startsWith("p")
    check a != c
    check a.len > 1

  test "SelectQuery executes against sqlite":
    let db = openDb(":memory:")
    defer: close(db)
    db.execScript("CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT);")
    discard db.exec("INSERT INTO t (id, name) VALUES (?, ?)", dbValue(1), dbValue("a"))
    discard db.exec("INSERT INTO t (id, name) VALUES (?, ?)", dbValue(2), dbValue("b"))
    var q = newSelect("t")
    q.selects = @["id", "name"]
    q.orderBy = @["id DESC"]
    q.andWhere("\"id\" > :min", @[("min", dbValue(0))])
    q.limit = 1
    let rows = db.query(q.build(), q.params)
    check rows.len == 1
    check rows[0]["id"].getInt == 2
    check db.scalar(q.countSql(), q.params).getInt == 2
