import std/[unittest, os, json, options, base64, strutils]
import coronet/db/sqlite

proc cleanFiles(path: string) =
  for suffix in ["", "-wal", "-shm"]:
    if fileExists(path & suffix):
      removeFile(path & suffix)

proc sameException(a, b: ref CatchableError): bool =
  cast[pointer](a) == cast[pointer](b)

suite "sqlite":
  test "in-memory CRUD, row access and helpers":
    let db = openDb(":memory:")
    defer: close(db)
    check db.inTransaction == false
    db.execScript("CREATE TABLE items (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, qty INTEGER, price REAL, active INTEGER, data BLOB, note TEXT);")
    check db.exec("INSERT INTO items (name, qty, price, active, data) VALUES (?, ?, ?, ?, ?)",
      dbValue("apple"), dbValue(3), dbValue(1.5), dbValue(true),
      dbValue(@[1'u8, 2'u8, 3'u8])) == 1
    check db.lastInsertRowId == 1
    check db.exec("INSERT INTO items (name, qty, price, active) VALUES (:name, :qty, :price, :active)",
      @[("name", dbValue("banana")), ("qty", dbValue(5)),
        ("price", dbValue(2.25)), ("active", dbValue(false))]) == 1
    check db.lastInsertRowId == 2

    let rows = db.query("SELECT id, name, qty, price, active, data, note FROM items ORDER BY id")
    check rows.len == 2
    check rows[0].cols == @["id", "name", "qty", "price", "active", "data", "note"]
    check rows[0]["id"].getInt == 1
    check rows[0][1].getStr == "apple"
    check rows[0]["name"].getStr == "apple"
    check rows[0]["qty"].getInt == 3
    check rows[0]["price"].getFloat == 1.5
    check rows[0]["active"].getBool == true
    check rows[0]["data"].kind == dvBlob
    check rows[0]["data"].b == @[1'u8, 2'u8, 3'u8]
    check rows[0]["note"].isNull
    check rows[0]["note"].kind == dvNull
    check rows[1]["name"].getStr == "banana"
    check rows[1]["active"].getBool == false
    doAssertRaises(KeyError):
      discard rows[0]["nope"]
    doAssertRaises(KeyError):
      discard rows[0][99]

    check db.queryOne("SELECT name FROM items WHERE id = ?", dbValue(1)).get["name"].getStr == "apple"
    check db.queryOne("SELECT name FROM items WHERE id = ?", dbValue(999)).isNone
    check db.queryOne("SELECT name FROM items WHERE id = :id", @[("id", dbValue(2))]).get["name"].getStr == "banana"
    check db.scalar("SELECT COUNT(*) FROM items").getInt == 2
    check db.scalar("SELECT name FROM items WHERE id = ?", dbValue(1)).getStr == "apple"
    check db.scalar("SELECT name FROM items WHERE id = ?", dbValue(999)).isNull
    check db.scalar("SELECT name FROM items WHERE id = :id", @[("id", dbValue(2))]).getStr == "banana"

    var names: seq[string]
    for row in db.rows("SELECT name FROM items WHERE qty >= :min ORDER BY qty", @[("min", dbValue(3))]):
      names.add row["name"].getStr
    check names == @["apple", "banana"]

    check db.exec("UPDATE items SET qty = qty + ? WHERE id = ?", dbValue(2), dbValue(1)) == 1
    check db.scalar("SELECT qty FROM items WHERE id = 1").getInt == 5
    check db.exec("UPDATE items SET qty = ? WHERE id = ?", dbValue(10), dbValue(999)) == 0
    check db.exec("DELETE FROM items WHERE id = ?", dbValue(2)) == 1
    check db.scalar("SELECT COUNT(*) FROM items").getInt == 1

  test "file db, pragmas, introspection and backup":
    createDir("tmp")
    let path = "tmp/test_sqlite_main.db"
    cleanFiles(path)
    let db = openDb(path)
    check fileExists(path)
    check db.scalar("PRAGMA journal_mode").getStr.toLowerAscii == "wal"
    check db.scalar("PRAGMA foreign_keys").getInt == 1

    db.execScript("CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT);")
    check db.exec("INSERT INTO notes (body) VALUES (?)", dbValue("hello")) == 1
    check db.tableExists("notes")
    check not db.tableExists("missing_table")
    check db.tableColumns("notes") == @["id", "body"]

    check quoteIdent("abc") == "\"abc\""
    check quoteIdent("a\"b") == "\"a\"\"b\""
    let weird = "weird\"name"
    db.execScript("CREATE TABLE " & quoteIdent(weird) & " (id INTEGER, \"first name\" TEXT);")
    check db.tableExists(weird)
    check db.tableColumns(weird) == @["id", "first name"]

    let bkRoot = "tmp/test_sqlite_backup_dir"
    let bkPath = bkRoot / "nested" / "copy.db"
    cleanFiles(bkPath)
    db.backupTo(bkPath)
    check fileExists(bkPath)
    let bdb = openDb(bkPath)
    check bdb.scalar("SELECT body FROM notes WHERE id = 1").getStr == "hello"
    check bdb.tableExists("notes")
    bdb.close()
    cleanFiles(bkPath)

    close(db)
    cleanFiles(path)

    # memory -> file backup
    let mem = openDb(":memory:")
    mem.execScript("CREATE TABLE m (k TEXT, v INTEGER);")
    discard mem.exec("INSERT INTO m VALUES (?, ?)", dbValue("x"), dbValue(7))
    let memBk = "tmp/test_sqlite_mem_backup.db"
    cleanFiles(memBk)
    mem.backupTo(memBk)
    mem.close()
    let mdb = openDb(memBk)
    check mdb.scalar("SELECT v FROM m WHERE k = ?", dbValue("x")).getInt == 7
    mdb.close()
    cleanFiles(memBk)

    # openDb creates missing parent directories
    let nestedPath = "tmp/test_sqlite_open_sub/deeper/nested.db"
    cleanFiles(nestedPath)
    let ndb = openDb(nestedPath)
    check fileExists(nestedPath)
    ndb.close()
    cleanFiles(nestedPath)

  test "named and positional params and validation":
    let db = openDb(":memory:")
    defer: close(db)
    db.execScript("CREATE TABLE p (id INTEGER PRIMARY KEY, a TEXT, b INTEGER, c REAL, d BLOB);")
    check db.exec("INSERT INTO p (a, b, c, d) VALUES (:a, :b, :c, :d)",
      @[("a", dbValue("one")), ("b", dbValue(11)), ("c", dbValue(1.25)),
        ("d", dbValue(@[9'u8, 8'u8])), ("not_in_sql", dbValue("ignored"))]) == 1
    check db.exec("INSERT INTO p (a, b, c) VALUES (?, ?, ?)",
      dbValue("two"), dbValue(22), dbValue(2.5)) == 1

    let rows = db.query("SELECT id, a, b, c, d FROM p WHERE a = :a OR b = :b ORDER BY id",
      @[("a", dbValue("one")), ("b", dbValue(22)), ("extra", dbValue(1))])
    check rows.len == 2
    check rows[0]["a"].getStr == "one"
    check rows[0]["d"].b == @[9'u8, 8'u8]
    check rows[1]["a"].getStr == "two"

    check db.query("SELECT a, b FROM p WHERE a = ? AND b = ?",
      dbValue("two"), dbValue(22)).len == 1

    # repeated named parameter in the same statement
    let r = db.scalar("SELECT :x + :x", @[("x", dbValue(21))])
    check r.getInt == 42

    # named parameter in SQL not supplied must raise, even with no params
    var caughtEmpty: ref DbError = nil
    try:
      discard db.query("SELECT :missing AS v", newSeq[(string, DbValue)]())
    except DbError as e:
      caughtEmpty = e
    check caughtEmpty != nil
    check caughtEmpty.msg.contains("SELECT :missing AS v")
    check caughtEmpty.msg.contains(":missing")
    check caughtEmpty.msg.contains("sqlite error")

    var caughtMissing: ref DbError = nil
    try:
      discard db.query("SELECT :a, :b FROM p", @[("a", dbValue(1))])
    except DbError as e:
      caughtMissing = e
    check caughtMissing != nil
    check caughtMissing.msg.contains("SELECT :a, :b FROM p")
    check caughtMissing.msg.contains(":b")
    # cached statement can be reused after a binding error
    check db.query("SELECT a FROM p WHERE a = :a", @[("a", dbValue("two"))])[0]["a"].getStr == "two"

    # extra positional arguments are rejected
    var caughtExtra: ref DbError = nil
    try:
      discard db.query("SELECT ?", dbValue(1), dbValue(2))
    except DbError as e:
      caughtExtra = e
    check caughtExtra != nil
    check caughtExtra.msg.contains("SELECT ?")

  test "transactions and nested savepoints":
    let db = openDb(":memory:")
    defer: close(db)
    db.execScript("CREATE TABLE tx (id INTEGER PRIMARY KEY, v TEXT);")
    check not db.inTransaction

    db.transaction(proc () =
      check db.inTransaction
      discard db.exec("INSERT INTO tx (id, v) VALUES (?, ?)", dbValue(1), dbValue("outer1"))
      db.transaction(proc () =
        check db.inTransaction
        discard db.exec("INSERT INTO tx (id, v) VALUES (?, ?)", dbValue(2), dbValue("inner_ok"))
      )
      check db.inTransaction
    )
    check not db.inTransaction
    check db.scalar("SELECT COUNT(*) FROM tx").getInt == 2

    # Nested rollback keeps outer changes; exception identity preserved.
    let innerEx = newException(ValueError, "inner boom")
    var sawInner = false
    db.transaction(proc () =
      discard db.exec("INSERT INTO tx (id, v) VALUES (?, ?)", dbValue(3), dbValue("outer_keep"))
      try:
        db.transaction(proc () =
          discard db.exec("INSERT INTO tx (id, v) VALUES (?, ?)", dbValue(4), dbValue("inner_drop"))
          raise innerEx
        )
      except ValueError as e:
        sawInner = true
        check sameException(e, innerEx)
      # inner changes rolled back, outer still alive
      check db.scalar("SELECT COUNT(*) FROM tx WHERE id = 4").getInt == 0
      check db.scalar("SELECT COUNT(*) FROM tx WHERE id = 3").getInt == 1
      db.transaction(proc () =
        discard db.exec("INSERT INTO tx (id, v) VALUES (?, ?)", dbValue(5), dbValue("inner2"))
      )
    )
    check sawInner
    check not db.inTransaction
    check db.scalar("SELECT COUNT(*) FROM tx WHERE id = 4").getInt == 0
    check db.scalar("SELECT COUNT(*) FROM tx WHERE id IN (1,2,3,5)").getInt == 4

    # Exception rolling back the outermost transaction is re-raised unchanged.
    let outerEx = newException(ValueError, "outer boom")
    var sawOuter = false
    try:
      db.transaction(proc () =
        discard db.exec("INSERT INTO tx (id, v) VALUES (?, ?)", dbValue(10), dbValue("rolled_back"))
        raise outerEx
      )
    except ValueError as e:
      sawOuter = true
      check sameException(e, outerEx)
    check sawOuter
    check not db.inTransaction
    check db.scalar("SELECT COUNT(*) FROM tx WHERE id = 10").getInt == 0

    # Nested exception escaping to the outermost rolls back everything.
    let nestedFatal = newException(ValueError, "nested fatal")
    var sawFatal = false
    try:
      db.transaction(proc () =
        discard db.exec("INSERT INTO tx (id, v) VALUES (?, ?)", dbValue(20), dbValue("outer"))
        db.transaction(proc () =
          discard db.exec("INSERT INTO tx (id, v) VALUES (?, ?)", dbValue(21), dbValue("nested"))
          raise nestedFatal
        )
      )
    except ValueError as e:
      sawFatal = true
      check sameException(e, nestedFatal)
    check sawFatal
    check not db.inTransaction
    check db.scalar("SELECT COUNT(*) FROM tx WHERE id IN (20,21)").getInt == 0

    # SQL error inside transaction also rolls back.
    db.execScript("CREATE TABLE uq (id INTEGER PRIMARY KEY);")
    discard db.exec("INSERT INTO uq (id) VALUES (?)", dbValue(1))
    var caughtSql = false
    try:
      db.transaction(proc () =
        discard db.exec("INSERT INTO uq (id) VALUES (?)", dbValue(2))
        discard db.exec("INSERT INTO uq (id) VALUES (?)", dbValue(1))
      )
    except DbError:
      caughtSql = true
    check caughtSql
    check not db.inTransaction
    check db.scalar("SELECT COUNT(*) FROM uq").getInt == 1

  test "onTxComplete outside a transaction runs immediately":
    let db = openDb(":memory:")
    defer: close(db)
    var calls: seq[bool]
    db.onTxComplete(proc (committed: bool) = calls.add committed)
    check calls == @[true]

    # callback exceptions are swallowed (logged), not propagated
    var secondRan = false
    db.onTxComplete(proc (committed: bool) =
      raise newException(ValueError, "boom"))
    db.onTxComplete(proc (committed: bool) = secondRan = true)
    check secondRan

  test "onTxComplete deferred until the outermost commit, in order":
    let db = openDb(":memory:")
    defer: close(db)
    db.execScript("CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT);")
    var order: seq[string]
    db.onTxComplete(proc (committed: bool) = order.add "before")
    db.transaction(proc () =
      db.onTxComplete(proc (committed: bool) = order.add "outer")
      db.transaction(proc () =
        db.onTxComplete(proc (committed: bool) = order.add "savepoint"))
      db.onTxComplete(proc (committed: bool) = order.add "after-savepoint")
      discard db.exec("INSERT INTO t (id, v) VALUES (?, ?)", dbValue(1), dbValue("a"))
    )
    check order == @["before", "outer", "savepoint", "after-savepoint"]
    # ("before" was registered outside the transaction, so it ran immediately)
    check db.scalar("SELECT COUNT(*) FROM t").getInt == 1

  test "onTxComplete runs with false when the outermost transaction rolls back":
    let db = openDb(":memory:")
    defer: close(db)
    var outcomes: seq[bool]
    var sawRollback = false
    try:
      db.transaction(proc () =
        db.onTxComplete(proc (committed: bool) = outcomes.add committed)
        db.transaction(proc () =
          db.onTxComplete(proc (committed: bool) = outcomes.add committed))
        raise newException(ValueError, "outer boom")
      )
    except ValueError:
      sawRollback = true
    check sawRollback
    check outcomes == @[false, false]

  test "nested savepoint rollback fails only its own callbacks":
    let db = openDb(":memory:")
    defer: close(db)
    db.execScript("CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT);")
    var log: seq[string]
    db.transaction(proc () =
      db.onTxComplete(proc (committed: bool) =
        log.add "outer:" & (if committed: "ok" else: "fail"))
      discard db.exec("INSERT INTO t (id, v) VALUES (?, ?)", dbValue(1), dbValue("kept"))
      var caught = false
      try:
        db.transaction(proc () =
          db.onTxComplete(proc (committed: bool) =
            log.add "inner:" & (if committed: "ok" else: "fail"))
          discard db.exec("INSERT INTO t (id, v) VALUES (?, ?)", dbValue(2), dbValue("dropped"))
          raise newException(ValueError, "inner boom")
        )
      except ValueError:
        caught = true
      check caught
      # inner write rolled back, outer write still pending
      check db.scalar("SELECT COUNT(*) FROM t WHERE id = 2").getInt == 0
      db.onTxComplete(proc (committed: bool) =
        log.add "late:" & (if committed: "ok" else: "fail"))
    )
    # outer transaction committed: inner callback failed, outer ones succeeded
    check log == @["inner:fail", "outer:ok", "late:ok"]
    check db.scalar("SELECT COUNT(*) FROM t").getInt == 1

  test "onTxComplete callbacks may open new transactions":
    let db = openDb(":memory:")
    defer: close(db)
    db.execScript("CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT);")
    var ran = false
    db.transaction(proc () =
      discard db.exec("INSERT INTO t (id, v) VALUES (?, ?)", dbValue(1), dbValue("a"))
      db.onTxComplete(proc (committed: bool) =
        ran = true
        db.transaction(proc () =
          discard db.exec("INSERT INTO t (id, v) VALUES (?, ?)", dbValue(2), dbValue("b")))
        ))
    check ran
    check db.scalar("SELECT COUNT(*) FROM t").getInt == 2
    check not db.inTransaction

  test "prepared statement cache reuse, eviction and clearing":
    let db = openDb(":memory:")
    check db.stmtCacheSize == 0
    check db.scalar("SELECT 1").getInt == 1
    check db.scalar("SELECT 1").getInt == 1
    check db.scalar("SELECT 1").getInt == 1
    check db.stmtCacheSize == 1

    # Bindings are cleared after each use: a fresh call without args is NULL.
    check db.scalar("SELECT ? AS v", dbValue(42)).getInt == 42
    check db.scalar("SELECT ? AS v").isNull
    check db.scalar("SELECT ? AS v", dbValue("abc")).getStr == "abc"
    check db.scalar("SELECT ? AS v").isNull

    # Failed prepare isn't cached
    let before = db.stmtCacheSize
    var bad = false
    try:
      discard db.query("SELEC nope")
    except DbError:
      bad = true
    check bad
    check db.stmtCacheSize == before

    # Breaking out of an iterator early leaves the cached statement reusable.
    let noParams: Params = @[]
    for row in db.rows("SELECT 1 AS x UNION ALL SELECT 2", noParams):
      check row["x"].getInt == 1
      break
    check db.query("SELECT 1 AS x UNION ALL SELECT 2").len == 2

    # Cache is bounded at 256 statements, evicting/finalizing old ones.
    for i in 0 ..< 300:
      check db.scalar("SELECT " & $i & " AS n").getInt == i
    check db.stmtCacheSize == 256
    check db.scalar("SELECT 0 AS n").getInt == 0
    check db.scalar("SELECT 299 AS n").getInt == 299
    check db.stmtCacheSize == 256

    db.close()
    check db.stmtCacheSize == 0
    db.close() # idempotent
    var closedErr: ref DbError = nil
    try:
      discard db.query("SELECT 1")
    except DbError as e:
      closedErr = e
    check closedErr != nil
    check closedErr.code == 0

  test "errors contain sqlite3_errmsg and SQL":
    let db = openDb(":memory:")
    defer: close(db)
    db.execScript("CREATE TABLE errs (id INTEGER PRIMARY KEY, name TEXT UNIQUE NOT NULL);")
    check db.exec("INSERT INTO errs (id, name) VALUES (?, ?)", dbValue(1), dbValue("a")) == 1

    # Prepare error
    var prepareErr: ref DbError = nil
    try:
      discard db.query("SELEC * FROM errs")
    except DbError as e:
      prepareErr = e
    check prepareErr != nil
    check prepareErr.code != 0
    check prepareErr.msg.contains("syntax error")
    check prepareErr.msg.contains("SELEC * FROM errs")

    # Step / constraint error (extended result code)
    var stepErr: ref DbError = nil
    try:
      discard db.exec("INSERT INTO errs (id, name) VALUES (?, ?)", dbValue(2), dbValue("a"))
    except DbError as e:
      stepErr = e
    check stepErr != nil
    check stepErr.code != 0
    check stepErr.msg.contains("UNIQUE constraint failed")
    check stepErr.msg.contains("INSERT INTO errs")

    # Script error
    var scriptErr: ref DbError = nil
    try:
      db.execScript("CREATE TABLE tmp1 (x INTEGER); THIS IS NOT SQL;")
    except DbError as e:
      scriptErr = e
    check scriptErr != nil
    check scriptErr.code != 0
    check scriptErr.msg.contains("syntax error")
    check scriptErr.msg.contains("THIS IS NOT SQL")
    check db.tableExists("tmp1")

    # Closed database error
    let db2 = openDb(":memory:")
    db2.close()
    var closedErr: ref DbError = nil
    try:
      db2.execScript("SELECT 1")
    except DbError as e:
      closedErr = e
    check closedErr != nil
    check closedErr.msg.contains("closed")

  test "JSON conversions, unicode text and blobs":
    let db = openDb(":memory:")
    defer: close(db)
    db.execScript("CREATE TABLE vals (id INTEGER PRIMARY KEY, txt TEXT, bin BLOB, extra TEXT);")
    let uni = "héllo 世界 🚀\nline\ttab"
    let bytes = @[0'u8, 1'u8, 2'u8, 127'u8, 128'u8, 255'u8]
    let empty: seq[byte] = @[]
    let obj = %*{"a": [1, true, nil, "x"], "b": {"nested": 2.5}}

    check db.exec("INSERT INTO vals (id, txt, bin, extra) VALUES (?, ?, ?, ?)",
      dbValue(1), dbValue(uni), dbValue(bytes), dbValue(obj)) == 1
    check db.exec("INSERT INTO vals (id, txt, bin, extra) VALUES (?, ?, ?, ?)",
      dbValue(2), dbValue(""), dbValue(empty), dbValue(nil)) == 1
    let nulText = "before" & '\0' & "after"
    check db.exec("INSERT INTO vals (id, txt, bin, extra) VALUES (?, ?, ?, ?)",
      dbValue(3), dbValue(nulText), dbValue(bytes), dbValue(nil)) == 1

    let r = db.queryOne("SELECT id, txt, bin, extra FROM vals WHERE id = 1").get
    check r["txt"].kind == dvText
    check r["txt"].s == uni
    check r["txt"].getStr == uni
    check r["bin"].kind == dvBlob
    check r["bin"].b == bytes
    check r["extra"].kind == dvText
    check parseJson(r["extra"].getStr) == obj
    check toJson(r["bin"]) == newJString(base64.encode(bytes))

    let jo = toJsonObject(r)
    check jo["id"].getInt == 1
    check jo["txt"].getStr == uni
    check jo["bin"].getStr == base64.encode(bytes)
    check jo["extra"].getStr == $obj

    let r2 = db.queryOne("SELECT txt, bin, extra FROM vals WHERE id = 2").get
    check r2["txt"].kind == dvText and r2["txt"].s == ""
    check r2["bin"].kind == dvBlob and r2["bin"].b.len == 0
    check r2["extra"].isNull
    check toJson(r2["extra"]) == newJNull()

    let r3 = db.queryOne("SELECT txt FROM vals WHERE id = ?", dbValue(3)).get
    check r3["txt"].kind == dvText
    check r3["txt"].s == nulText

    # dbValue overloads
    check dbValue(12).kind == dvInt and dbValue(12).i == 12'i64
    check dbValue(12'i64).i == 12'i64
    check dbValue(1.5).kind == dvFloat and dbValue(1.5).f == 1.5
    check dbValue("s").kind == dvText and dbValue("s").s == "s"
    check dbValue(true).kind == dvInt and dbValue(true).i == 1
    check dbValue(false).i == 0
    check dbValue(nil).kind == dvNull
    check isNull(dbValue(nil))
    check not isNull(dbValue(""))
    check dbValue(bytes).kind == dvBlob and dbValue(bytes).b == bytes

    check dbValue(parseJson("null")).kind == dvNull
    check dbValue(parseJson("42")).kind == dvInt and dbValue(parseJson("42")).i == 42
    check dbValue(parseJson("1.5")).kind == dvFloat and dbValue(parseJson("1.5")).f == 1.5
    check dbValue(parseJson("\"hi\\n世界\"")).kind == dvText
    check dbValue(parseJson("\"hi\\n世界\"")).s == "hi\n世界"
    check dbValue(parseJson("true")).kind == dvInt and dbValue(parseJson("true")).i == 1
    check dbValue(parseJson("false")).i == 0
    check dbValue(parseJson("[1,2]")).kind == dvText and dbValue(parseJson("[1,2]")).s == "[1,2]"
    check parseJson(dbValue(obj).getStr) == obj

    check toJson(dbValue(nil)).kind == JNull
    check toJson(dbValue(5)).kind == JInt and toJson(dbValue(5)).getInt == 5
    check toJson(dbValue(2.5)).kind == JFloat
    check toJson(dbValue("txt")).kind == JString and toJson(dbValue("txt")).getStr == "txt"
    check toJson(dbValue(bytes)).kind == JString
    check toJson(dbValue(bytes)).getStr == base64.encode(bytes)

    # Lenient conversions
    check getStr(dbValue(nil)) == ""
    check getStr(dbValue(15)) == "15"
    check getStr(dbValue(1.5)) == "1.5"
    check getInt(dbValue(" 42 ")) == 42
    check getInt(dbValue("3.9")) == 3
    check getInt(dbValue("nope")) == 0
    check getInt(dbValue(3.9)) == 3
    check getInt(dbValue(nil)) == 0
    check getFloat(dbValue(4)) == 4.0
    check getFloat(dbValue(" 2.5 ")) == 2.5
    check getFloat(dbValue("bad")) == 0.0
    check getFloat(dbValue(nil)) == 0.0
    check getBool(dbValue(1)) == true
    check getBool(dbValue(0)) == false
    check getBool(dbValue(2.0)) == true
    check getBool(dbValue("TRUE")) == true
    check getBool(dbValue("yes")) == true
    check getBool(dbValue("0")) == false
    check getBool(dbValue("nope")) == false
    check getBool(dbValue(nil)) == false
    check $dbValue("abc") == "abc"
    check $dbValue(12) == "12"
    check $dbValue(1.5) == "1.5"
    check $dbValue(nil) == "NULL"
    check $dbValue(bytes) == base64.encode(bytes)
