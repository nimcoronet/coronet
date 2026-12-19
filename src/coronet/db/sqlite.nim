## Thin, synchronous wrapper around the vendored SQLite library.
##
## Features: typed values, positional and named parameters, a bounded prepared
## statement cache, nested transactions via savepoints, online backup and
## small convenience helpers used by the rest of Coronet.

import std/[tables, options, json, base64, os, strutils, syncio,
            monotimes, times]
import ./sqlite3_ffi

type
  ProgressHandlerCb = proc (p: pointer): cint {.cdecl, gcsafe.}

proc sqlite3_progress_handler(db: PSqlite3, nOps: cint, cb: ProgressHandlerCb,
                              pArg: pointer) {.importc, cdecl.}

type
  DbError* = object of CatchableError
    code*: int                    # sqlite extended result code
  DbValueKind* = enum dvNull, dvInt, dvFloat, dvText, dvBlob
  DbValue* = object
    case kind*: DbValueKind
    of dvNull: discard
    of dvInt: i*: int64
    of dvFloat: f*: float64
    of dvText: s*: string
    of dvBlob: b*: seq[byte]
  Row* = object
    cols*: seq[string]            # column names (same order as vals)
    vals*: seq[DbValue]
  TxCompleteCb* = proc (committed: bool) {.closure.}
    ## Completion callback registered with `onTxComplete`.
  DbConn* = ref object            # owns the sqlite3 handle + prepared statement cache
    db: PSqlite3
    stmts: Table[string, PStmt]
    stmtOrder: seq[string]
    txDepth: int
    closed: bool
    # One callback frame per open transaction nesting level (index 0 = the
    # outermost transaction, 1 = the first savepoint, ...). Callbacks
    # registered while at depth N are appended to txFrames[N-1].
    txFrames: seq[seq[TxCompleteCb]]
    queryTimeoutMs: int
    queryStart: MonoTime
  Params* = seq[(string, DbValue)]   # named params, names WITHOUT the leading ':'

const DefaultPragmas* = [ "journal_mode = WAL", "synchronous = NORMAL",
  "foreign_keys = ON", "busy_timeout = 10000", "journal_size_limit = 200000000",
  "temp_store = MEMORY", "cache_size = -32000" ]

const MaxStmtCache = 256

# ---------------------------------------------------------------------------
# DbValue construction / conversion
# ---------------------------------------------------------------------------

proc dbValue*(x: int): DbValue =
  DbValue(kind: dvInt, i: x.int64)

proc dbValue*(x: int64): DbValue =
  DbValue(kind: dvInt, i: x)

proc dbValue*(x: float): DbValue =
  DbValue(kind: dvFloat, f: x.float64)

proc dbValue*(x: string): DbValue =
  DbValue(kind: dvText, s: x)

proc dbValue*(x: bool): DbValue =
  DbValue(kind: dvInt, i: (if x: 1'i64 else: 0'i64))

proc dbValue*(x: seq[byte]): DbValue =
  DbValue(kind: dvBlob, b: x)

proc dbValue*(x: JsonNode): DbValue =
  if x.isNil:
    return DbValue(kind: dvNull)
  case x.kind
  of JNull: DbValue(kind: dvNull)
  of JInt: DbValue(kind: dvInt, i: x.getBiggestInt().int64)
  of JFloat: DbValue(kind: dvFloat, f: x.getFloat())
  of JString: DbValue(kind: dvText, s: x.getStr())
  of JBool: DbValue(kind: dvInt, i: (if x.getBool(): 1'i64 else: 0'i64))
  of JArray, JObject: DbValue(kind: dvText, s: $x)

proc dbValue*(x: typeof(nil)): DbValue =
  DbValue(kind: dvNull)

proc toJson*(v: DbValue): JsonNode =
  case v.kind
  of dvNull: newJNull()
  of dvInt: newJInt(BiggestInt(v.i))
  of dvFloat: newJFloat(v.f)
  of dvText: newJString(v.s)
  of dvBlob: newJString(base64.encode(v.b))

proc `$`*(v: DbValue): string =
  case v.kind
  of dvNull: "NULL"
  of dvInt: $v.i
  of dvFloat: $v.f
  of dvText: v.s
  of dvBlob: base64.encode(v.b)

proc isNull*(v: DbValue): bool =
  v.kind == dvNull

proc safeInt64(f: float64): int64 {.inline.} =
  if f != f or f >= 9223372036854775808.0 or f < -9223372036854775808.0:
    0'i64
  else:
    int64(f)

proc getStr*(v: DbValue): string =
  case v.kind
  of dvNull: result = ""
  of dvInt: result = $v.i
  of dvFloat: result = $v.f
  of dvText: result = v.s
  of dvBlob: result = base64.encode(v.b)

proc getInt*(v: DbValue): int64 =
  case v.kind
  of dvNull: result = 0'i64
  of dvInt: result = v.i
  of dvFloat: result = safeInt64(v.f)
  of dvBlob: result = 0'i64
  of dvText:
    let s = v.s.strip()
    try:
      result = parseBiggestInt(s)
    except ValueError:
      try:
        result = safeInt64(parseFloat(s))
      except ValueError:
        result = 0'i64

proc getFloat*(v: DbValue): float =
  case v.kind
  of dvNull: result = 0.0
  of dvInt: result = float(v.i)
  of dvFloat: result = v.f
  of dvBlob: result = 0.0
  of dvText:
    try:
      result = parseFloat(v.s.strip())
    except ValueError:
      result = 0.0

proc getBool*(v: DbValue): bool =
  case v.kind
  of dvNull: false
  of dvInt: v.i != 0
  of dvFloat: v.f != 0.0
  of dvBlob: false
  of dvText:
    let s = v.s.strip().toLowerAscii()
    case s
    of "1", "true", "t", "yes", "y", "on": true
    of "0", "false", "f", "no", "n", "off", "": false
    else:
      try:
        parseBiggestInt(s) != 0
      except ValueError:
        false

# ---------------------------------------------------------------------------
# Row accessors
# ---------------------------------------------------------------------------

proc `[]`*(r: Row, col: string): DbValue =
  for i, c in r.cols:
    if c == col:
      return r.vals[i]
  raise newException(KeyError, "column not found: " & col)

proc `[]`*(r: Row, i: int): DbValue =
  if i < 0 or i >= r.vals.len:
    raise newException(KeyError, "column index out of range: " & $i)
  r.vals[i]

proc toJsonObject*(r: Row): JsonNode =
  result = newJObject()
  for i, c in r.cols:
    if i < r.vals.len:
      result[c] = toJson(r.vals[i])

# ---------------------------------------------------------------------------
# Internal helpers
# ---------------------------------------------------------------------------

proc queryProgressHandler(p: pointer): cint {.cdecl, gcsafe.} =
  if p == nil:
    return 0
  let db = cast[DbConn](p)
  if db.queryTimeoutMs <= 0:
    return 0
  let elapsedMs = (getMonoTime() - db.queryStart).inMilliseconds
  if elapsedMs >= int64(db.queryTimeoutMs):
    return 1
  0

proc beginQuery(db: DbConn) {.inline.} =
  if not db.isNil and db.queryTimeoutMs > 0:
    db.queryStart = getMonoTime()

proc setQueryTimeout*(db: DbConn, timeoutMs: int) =
  ## Configures the per-statement query timeout using SQLite's progress
  ## handler. A value <= 0 disables the timeout.
  if db.isNil or db.db.isNil:
    return
  db.queryTimeoutMs = if timeoutMs > 0: timeoutMs else: 0
  db.queryStart = getMonoTime()
  let ops = if db.queryTimeoutMs > 0: 1000.cint else: 0.cint
  sqlite3_progress_handler(db.db, ops, queryProgressHandler,
                           cast[pointer](db))

proc checkOpen(db: DbConn) =
  if db.isNil or db.closed or db.db.isNil:
    var e = newException(DbError, "sqlite error: database is closed: ")
    e.code = 0
    raise e

proc makeDbError(db: DbConn, sql: string): ref DbError =
  var code = 0
  var msg = ""
  if not db.isNil and not db.db.isNil:
    let ext = int(sqlite3_extended_errcode(db.db))
    code = ext
    let m = sqlite3_errmsg(db.db)
    if m != nil:
      msg = $m
  if code == 0:
    code = 1
  if msg.len == 0:
    msg = "unknown error"
  result = newException(DbError,
    "sqlite error: " & msg & " (code " & $code & "): " & sql)
  result.code = code

proc makeRawError(h: PSqlite3, context: string, rc: cint): ref DbError =
  var msg = ""
  var code = int(rc)
  if h != nil:
    let m = sqlite3_errmsg(h)
    if m != nil:
      msg = $m
  if msg.len == 0:
    let s = sqlite3_errstr(rc)
    if s != nil:
      msg = $s
  if code == 0:
    code = 1
  if msg.len == 0:
    msg = "unknown error"
  result = newException(DbError,
    "sqlite error: " & msg & " (code " & $code & "): " & context)
  result.code = code

proc resetStmt(stmt: PStmt) =
  if not stmt.isNil:
    discard sqlite3_reset(stmt)
    discard sqlite3_clear_bindings(stmt)

proc getStmt(db: DbConn, sql: string): PStmt =
  checkOpen(db)
  if db.stmts.hasKey(sql):
    return db.stmts[sql]

  var stmt: PStmt = nil
  let rc = sqlite3_prepare_v2(db.db, cstring(sql), -1, stmt, nil)
  if rc != SQLITE_OK:
    raise makeDbError(db, sql)
  if stmt.isNil:
    # Empty / whitespace-only SQL: nothing to execute.
    return nil

  if db.stmts.len >= MaxStmtCache:
    while db.stmtOrder.len > 0:
      let oldKey = db.stmtOrder[0]
      db.stmtOrder.delete(0)
      if db.stmts.hasKey(oldKey):
        discard sqlite3_finalize(db.stmts[oldKey])
        db.stmts.del(oldKey)
        break

  db.stmts[sql] = stmt
  db.stmtOrder.add(sql)
  stmt

proc bindValue(db: DbConn, stmt: PStmt, idx: cint, v: DbValue, sql: string) =
  var rc: cint
  case v.kind
  of dvNull:
    rc = sqlite3_bind_null(stmt, idx)
  of dvInt:
    rc = sqlite3_bind_int64(stmt, idx, v.i)
  of dvFloat:
    rc = sqlite3_bind_double(stmt, idx, v.f)
  of dvText:
    rc = sqlite3_bind_text(stmt, idx, cstring(v.s), cint(v.s.len), SQLITE_TRANSIENT)
  of dvBlob:
    if v.b.len == 0:
      var dummy: byte = 0
      rc = sqlite3_bind_blob(stmt, idx, addr dummy, 0, SQLITE_TRANSIENT)
    else:
      rc = sqlite3_bind_blob(stmt, idx, unsafeAddr v.b[0], cint(v.b.len), SQLITE_TRANSIENT)
  if rc != SQLITE_OK:
    raise makeDbError(db, sql)

proc bindPositional(db: DbConn, stmt: PStmt, args: openArray[DbValue], sql: string) =
  if stmt.isNil or args.len == 0:
    return
  for i, v in args:
    bindValue(db, stmt, cint(i + 1), v, sql)

proc bindNamed(db: DbConn, stmt: PStmt, params: Params, sql: string) =
  if stmt.isNil:
    return
  let count = int(sqlite3_bind_parameter_count(stmt))
  var supplied = newSeq[string]()
  for (name, val) in params:
    let idx = sqlite3_bind_parameter_index(stmt, cstring(":" & name))
    if idx == 0:
      continue  # ignore params not present in the SQL
    bindValue(db, stmt, idx, val, sql)
    # If the same named parameter appears more than once with distinct
    # indices, bind all occurrences as well.
    let key = ":" & name
    for i in 1..count:
      let nmPtr = sqlite3_bind_parameter_name(stmt, cint(i))
      if nmPtr != nil and $nmPtr == key and cint(i) != idx:
        bindValue(db, stmt, cint(i), val, sql)
    supplied.add(name)

  # Make sure every named parameter in the SQL was supplied.
  for i in 1..count:
    let nmPtr = sqlite3_bind_parameter_name(stmt, cint(i))
    if nmPtr == nil:
      continue
    let nm = $nmPtr
    if nm.len >= 2 and nm[0] in {':', '@', '$'}:
      let bare = nm[1..^1]
      var found = false
      for s in supplied:
        if s == bare:
          found = true
          break
      if not found:
        var e = makeDbError(db, sql)
        e.msg = "missing named parameter " & nm & ": " & e.msg
        raise e

proc prepareBindPos(db: DbConn, sql: string, args: openArray[DbValue]): PStmt =
  let stmt = db.getStmt(sql)
  if stmt.isNil:
    return nil
  resetStmt(stmt)
  try:
    bindPositional(db, stmt, args, sql)
  except CatchableError:
    resetStmt(stmt)
    raise
  stmt

proc prepareBindNamed(db: DbConn, sql: string, params: Params): PStmt =
  let stmt = db.getStmt(sql)
  if stmt.isNil:
    return nil
  resetStmt(stmt)
  try:
    bindNamed(db, stmt, params, sql)
  except CatchableError:
    resetStmt(stmt)
    raise
  stmt

proc readColumn(stmt: PStmt, i: cint): DbValue =
  case sqlite3_column_type(stmt, i)
  of SQLITE_NULL:
    result = DbValue(kind: dvNull)
  of SQLITE_INTEGER:
    result = DbValue(kind: dvInt, i: sqlite3_column_int64(stmt, i))
  of SQLITE_FLOAT:
    result = DbValue(kind: dvFloat, f: sqlite3_column_double(stmt, i))
  of SQLITE_TEXT:
    let p = sqlite3_column_text(stmt, i)
    let n = int(sqlite3_column_bytes(stmt, i))
    if p == nil or n <= 0:
      result = DbValue(kind: dvText, s: "")
    else:
      var s = newString(n)
      copyMem(addr s[0], p, n)
      result = DbValue(kind: dvText, s: s)
  of SQLITE_BLOB:
    let p = sqlite3_column_blob(stmt, i)
    let n = int(sqlite3_column_bytes(stmt, i))
    # PocketBase's Go driver stores JSONRaw values (for example `_params.value`)
    # as BLOBs whose bytes are UTF-8 JSON text. SQLite's declared column type
    # lets us return those as text while keeping real binary BLOBs intact.
    let declPtr = sqlite3_column_decltype(stmt, i)
    let declType = if declPtr == nil: "" else: $declPtr
    if declType.strip().toUpperAscii == "JSON":
      if p == nil or n <= 0:
        result = DbValue(kind: dvText, s: "")
      else:
        var s = newString(n)
        copyMem(addr s[0], p, n)
        result = DbValue(kind: dvText, s: s)
    elif p == nil or n <= 0:
      result = DbValue(kind: dvBlob, b: newSeq[byte]())
    else:
      var b = newSeq[byte](n)
      copyMem(addr b[0], p, n)
      result = DbValue(kind: dvBlob, b: b)
  else:
    result = DbValue(kind: dvNull)

proc readColumns(stmt: PStmt): seq[string] =
  let colCount = int(sqlite3_column_count(stmt))
  result = newSeq[string](colCount)
  for i in 0..<colCount:
    let nm = sqlite3_column_name(stmt, cint(i))
    result[i] = if nm == nil: "" else: $nm

# ---------------------------------------------------------------------------
# Connection lifecycle
# ---------------------------------------------------------------------------

proc close*(db: DbConn) =
  if db.isNil or db.closed:
    return
  for key in db.stmtOrder:
    if db.stmts.hasKey(key):
      discard sqlite3_finalize(db.stmts[key])
  db.stmts.clear()
  db.stmtOrder.setLen(0)
  if not db.db.isNil:
    discard sqlite3_close_v2(db.db)
    db.db = nil
  db.closed = true

proc execScript*(db: DbConn, sql: string) =
  checkOpen(db)
  beginQuery(db)
  var errmsg: cstring = nil
  let rc = sqlite3_exec(db.db, cstring(sql), nil, nil, addr errmsg)
  if rc != SQLITE_OK:
    var msg = ""
    if errmsg != nil:
      msg = $errmsg
      sqlite3_free(cast[pointer](errmsg))
    var code = int(sqlite3_extended_errcode(db.db))
    if code == 0:
      code = int(rc)
    if msg.len == 0:
      let m = sqlite3_errmsg(db.db)
      if m != nil:
        msg = $m
    if msg.len == 0:
      let s = sqlite3_errstr(rc)
      if s != nil:
        msg = $s
    var e = newException(DbError,
      "sqlite error: " & msg & " (code " & $code & "): " & sql)
    e.code = code
    raise e

proc openDb*(path: string, pragmas: openArray[string] = DefaultPragmas,
            queryTimeoutMs = 0, cacheKb = 0): DbConn =
  ## `cacheKb > 0` replaces the default `cache_size` pragma (in KiB) with
  ## `cache_size = -<cacheKb>`; 0 keeps the pragma list as passed.
  if path != ":memory:" and not path.startsWith("file:"):
    let dir = parentDir(path)
    if dir.len > 0 and dir != "." and not dirExists(dir):
      createDir(dir)

  var handle: PSqlite3 = nil
  let flags = cint(SQLITE_OPEN_READWRITE or SQLITE_OPEN_CREATE or SQLITE_OPEN_FULLMUTEX)
  let rc = sqlite3_open_v2(cstring(path), handle, flags, nil)
  if rc != SQLITE_OK:
    let e = makeRawError(handle, "open " & path, rc)
    if not handle.isNil:
      discard sqlite3_close_v2(handle)
    raise e

  result = DbConn(db: handle, stmts: initTable[string, PStmt](), stmtOrder: @[],
    txDepth: 0, closed: false)
  try:
    result.setQueryTimeout(queryTimeoutMs)
    for p in pragmas:
      if cacheKb > 0 and p.startsWith("cache_size = "):
        result.execScript("PRAGMA cache_size = -" & $cacheKb)
      else:
        result.execScript("PRAGMA " & p)
  except CatchableError:
    result.close()
    raise

# ---------------------------------------------------------------------------
# Execution / querying
# ---------------------------------------------------------------------------

proc runExec(db: DbConn, sql: string, stmt: PStmt): int64 =
  if stmt.isNil:
    return 0
  var err: ref DbError = nil
  var rc: cint = SQLITE_DONE
  try:
    while true:
      rc = sqlite3_step(stmt)
      if rc != SQLITE_ROW:
        break
    if rc != SQLITE_DONE:
      err = makeDbError(db, sql)
  finally:
    resetStmt(stmt)
  if not err.isNil:
    raise err
  sqlite3_changes64(db.db)

proc exec*(db: DbConn, sql: string, args: varargs[DbValue]): int64 =
  beginQuery(db)
  runExec(db, sql, db.prepareBindPos(sql, args))

proc exec*(db: DbConn, sql: string, params: Params): int64 =
  beginQuery(db)
  runExec(db, sql, db.prepareBindNamed(sql, params))

proc runQuery(db: DbConn, sql: string, stmt: PStmt): seq[Row] =
  if stmt.isNil:
    return @[]
  var err: ref DbError = nil
  var outRows: seq[Row] = @[]
  try:
    let cols = readColumns(stmt)
    let colCount = cols.len
    while true:
      let rc = sqlite3_step(stmt)
      if rc == SQLITE_ROW:
        var row = Row(cols: cols, vals: newSeq[DbValue](colCount))
        for i in 0..<colCount:
          row.vals[i] = readColumn(stmt, cint(i))
        outRows.add row
      elif rc == SQLITE_DONE:
        break
      else:
        err = makeDbError(db, sql)
        break
  finally:
    resetStmt(stmt)
  if not err.isNil:
    raise err
  outRows

proc query*(db: DbConn, sql: string, args: varargs[DbValue]): seq[Row] =
  beginQuery(db)
  runQuery(db, sql, db.prepareBindPos(sql, args))

proc query*(db: DbConn, sql: string, params: Params): seq[Row] =
  beginQuery(db)
  runQuery(db, sql, db.prepareBindNamed(sql, params))

proc queryOne*(db: DbConn, sql: string, args: varargs[DbValue]): Option[Row] =
  let rows = query(db, sql, args)
  if rows.len > 0: some(rows[0]) else: none(Row)

proc queryOne*(db: DbConn, sql: string, params: Params): Option[Row] =
  let rows = query(db, sql, params)
  if rows.len > 0: some(rows[0]) else: none(Row)

proc scalar*(db: DbConn, sql: string, args: varargs[DbValue]): DbValue =
  let rows = query(db, sql, args)
  if rows.len > 0 and rows[0].vals.len > 0:
    rows[0].vals[0]
  else:
    DbValue(kind: dvNull)

proc scalar*(db: DbConn, sql: string, params: Params): DbValue =
  let rows = query(db, sql, params)
  if rows.len > 0 and rows[0].vals.len > 0:
    rows[0].vals[0]
  else:
    DbValue(kind: dvNull)

iterator rows*(db: DbConn, sql: string, params: Params): Row =
  beginQuery(db)
  let stmt = db.prepareBindNamed(sql, params)
  if not stmt.isNil:
    var err: ref DbError = nil
    var cols: seq[string]
    try:
      cols = readColumns(stmt)
      let colCount = cols.len
      while true:
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW:
          var row = Row(cols: cols, vals: newSeq[DbValue](colCount))
          for i in 0..<colCount:
            row.vals[i] = readColumn(stmt, cint(i))
          yield row
        elif rc == SQLITE_DONE:
          break
        else:
          err = makeDbError(db, sql)
          break
    finally:
      resetStmt(stmt)
    if not err.isNil:
      raise err

proc lastInsertRowId*(db: DbConn): int64 =
  checkOpen(db)
  sqlite3_last_insert_rowid(db.db)

proc inTransaction*(db: DbConn): bool =
  checkOpen(db)
  sqlite3_get_autocommit(db.db) == 0

# ---------------------------------------------------------------------------
# Transactions
# ---------------------------------------------------------------------------

proc logTxCallbackError(e: ref CatchableError) =
  try:
    stderr.writeLine("[coronet] transaction completion callback failed: ",
      e.msg, "\n", e.getStackTrace())
  except CatchableError:
    discard

proc runTxCallbacks(cbs: seq[TxCompleteCb], committed: bool) =
  ## Runs the callbacks in order; exceptions are caught and logged so that
  ## one failing callback cannot prevent the remaining ones from running.
  for cb in cbs:
    if cb == nil:
      continue
    try:
      cb(committed)
    except CatchableError as e:
      logTxCallbackError(e)

proc runAllTxCallbacks(db: DbConn, committed: bool) =
  ## Runs (and clears) every pending completion frame, outermost first.
  if db.txFrames.len == 0:
    return
  var frames: seq[seq[TxCompleteCb]] = @[]
  swap(frames, db.txFrames)
  for frame in frames:
    runTxCallbacks(frame, committed)

proc onTxComplete*(db: DbConn, cb: TxCompleteCb) =
  ## Registers a callback that runs once the OUTERMOST `transaction` finishes.
  ##
  ## * Outside a transaction the callback runs immediately with `true`.
  ## * Inside a transaction it is queued and runs - in registration order -
  ##   after the outermost COMMIT (with `true`) or ROLLBACK (with `false`).
  ## * Callbacks registered inside a nested (savepoint) transaction that gets
  ##   rolled back run with `false` as soon as that savepoint is rolled back,
  ##   and only the callbacks from that savepoint are affected; when the
  ##   savepoint is released, its callbacks are merged into the parent frame.
  ##
  ## Exceptions raised by a callback are caught and logged to stderr.
  checkOpen(db)
  if cb == nil:
    return
  if db.txDepth == 0:
    runTxCallbacks(@[cb], true)
  else:
    while db.txFrames.len < db.txDepth:
      db.txFrames.add @[]
    db.txFrames[db.txDepth - 1].add cb

proc transaction*(db: DbConn, body: proc ()) =
  checkOpen(db)
  if db.txDepth == 0:
    db.execScript("BEGIN IMMEDIATE")
    db.txDepth = 1
    try:
      body()
      db.execScript("COMMIT")
    except:
      let saved = getCurrentException()
      try:
        db.execScript("ROLLBACK")
      except CatchableError:
        discard
      db.txDepth = 0
      runAllTxCallbacks(db, false)
      if not saved.isNil:
        raise saved
      raise
    finally:
      db.txDepth = 0
    runAllTxCallbacks(db, true)
  else:
    let depth = db.txDepth
    let sp = "sp" & $depth
    db.execScript("SAVEPOINT " & sp)
    db.txDepth = depth + 1
    while db.txFrames.len < db.txDepth:
      db.txFrames.add @[]
    try:
      body()
      db.execScript("RELEASE " & sp)
      # The savepoint's writes become part of the parent transaction:
      # merge its callbacks into the parent frame (keeps global run order).
      let inner = db.txFrames[depth]
      db.txFrames[depth] = @[]
      if inner.len > 0:
        db.txFrames[depth - 1].add inner
    except:
      let saved = getCurrentException()
      try:
        db.execScript("ROLLBACK TO " & sp)
      except CatchableError:
        discard
      try:
        db.execScript("RELEASE " & sp)
      except CatchableError:
        discard
      # The savepoint was rolled back: fail ONLY the callbacks that were
      # registered inside it; the parent transaction keeps going.
      let inner = db.txFrames[depth]
      db.txFrames[depth] = @[]
      db.txDepth = depth
      runTxCallbacks(inner, false)
      if not saved.isNil:
        raise saved
      raise
    finally:
      db.txDepth = depth

# ---------------------------------------------------------------------------
# Introspection / helpers / backup
# ---------------------------------------------------------------------------

proc tableExists*(db: DbConn, name: string): bool =
  let opt = queryOne(db,
    "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1",
    dbValue(name))
  opt.isSome

proc tableColumns*(db: DbConn, name: string): seq[string] =
  for r in query(db, "SELECT name FROM pragma_table_info(?) ORDER BY cid", dbValue(name)):
    result.add r["name"].getStr()

proc quoteIdent*(name: string): string =
  "\"" & name.replace("\"", "\"\"") & "\""

proc backupTo*(db: DbConn, destPath: string) =
  checkOpen(db)
  beginQuery(db)
  if destPath != ":memory:" and not destPath.startsWith("file:"):
    let dir = parentDir(destPath)
    if dir.len > 0 and dir != "." and not dirExists(dir):
      createDir(dir)

  var dest: PSqlite3 = nil
  let flags = cint(SQLITE_OPEN_READWRITE or SQLITE_OPEN_CREATE or SQLITE_OPEN_FULLMUTEX)
  let rc = sqlite3_open_v2(cstring(destPath), dest, flags, nil)
  if rc != SQLITE_OK:
    let e = makeRawError(dest, "backupTo " & destPath, rc)
    if not dest.isNil:
      discard sqlite3_close_v2(dest)
    raise e

  let bk = sqlite3_backup_init(dest, "main", db.db, "main")
  if bk.isNil:
    let e = makeRawError(dest, "backupTo " & destPath, SQLITE_ERROR)
    discard sqlite3_close_v2(dest)
    raise e

  var brc = sqlite3_backup_step(bk, -1)
  while brc == SQLITE_OK:
    brc = sqlite3_backup_step(bk, -1)
  let finRc = sqlite3_backup_finish(bk)

  if brc != SQLITE_DONE:
    let code = if brc != SQLITE_OK: brc else: finRc
    let e = makeRawError(dest, "backupTo " & destPath, code)
    discard sqlite3_close_v2(dest)
    raise e
  if finRc != SQLITE_OK:
    let e = makeRawError(dest, "backupTo " & destPath, finRc)
    discard sqlite3_close_v2(dest)
    raise e

  let crc = sqlite3_close_v2(dest)
  if crc != SQLITE_OK:
    raise makeRawError(db.db, "backupTo " & destPath & " (close)", crc)

# Small helpers mostly useful for diagnostics and tests.
proc stmtCacheSize*(db: DbConn): int =
  if db.isNil: 0 else: db.stmts.len

# ---------------------------------------------------------------------------
# SQL console helpers (POST /api/sql)
# ---------------------------------------------------------------------------

type
  SqlColumnDef* = object
    name*: string
    typeName*: string

proc sqlConsoleError(db: DbConn, rc: cint, fallbackMsg = ""): ref DbError =
  ## Formats errors like modernc.org/sqlite (`<errstr>: <errmsg> (<code>)`).
  var code = 0
  var msg = fallbackMsg
  if not db.isNil and not db.db.isNil:
    code = int(sqlite3_extended_errcode(db.db))
    if msg.len == 0:
      let m = sqlite3_errmsg(db.db)
      if m != nil: msg = $m
  if code == 0: code = int(rc)
  if code == 0: code = 1
  if msg.len == 0: msg = "unknown error"
  var errstr = ""
  let es = sqlite3_errstr(cint(code))
  if es != nil: errstr = $es
  if errstr.len == 0: errstr = "SQL logic error"
  result = newException(DbError, errstr & ": " & msg & " (" & $code & ")")
  result.code = code

proc execAllStatements*(db: DbConn, sql: string): int64 =
  ## Runs every statement in `sql` (sqlite3_exec) and returns the last DML
  ## change count (`sqlite3_changes64`). Raises DbError with modernc-style msg.
  checkOpen(db)
  beginQuery(db)
  var errmsg: cstring = nil
  let rc = sqlite3_exec(db.db, cstring(sql), nil, nil, addr errmsg)
  if rc != SQLITE_OK:
    var emsg = ""
    if errmsg != nil:
      emsg = $errmsg
      sqlite3_free(cast[pointer](errmsg))
    raise sqlConsoleError(db, rc, emsg)
  sqlite3_changes64(db.db)

proc queryAllStatements*(db: DbConn, sql: string, maxRows: int,
                         columns: var seq[SqlColumnDef],
                         rows: var seq[seq[DbValue]]) =
  ## Executes every statement in `sql` sequentially and returns the columns
  ## and (capped) rows of the LAST statement that produced a result.
  checkOpen(db)
  beginQuery(db)
  columns = @[]
  rows = @[]
  var pos = 0
  while pos < sql.len:
    let chunk = sql[pos .. ^1]
    let chunkC = cstring(chunk)
    var stmt: PStmt = nil
    var tail: cstring = nil
    let chunkPtr = cast[int](chunkC)
    let rc = sqlite3_prepare_v2(db.db, chunkC, -1, stmt, addr tail)
    if rc != SQLITE_OK:
      if not stmt.isNil:
        discard sqlite3_finalize(stmt)
      raise sqlConsoleError(db, rc)
    var consumed = 0
    if tail != nil:
      consumed = cast[int](tail) - chunkPtr
    if consumed <= 0:
      if stmt.isNil:
        discard sqlite3_finalize(stmt)
        break
      consumed = chunk.len
    if not stmt.isNil:
      try:
        let colCount = int(sqlite3_column_count(stmt))
        var curCols = newSeq[SqlColumnDef](colCount)
        for i in 0 ..< colCount:
          let nm = sqlite3_column_name(stmt, cint(i))
          let dt = sqlite3_column_decltype(stmt, cint(i))
          curCols[i] = SqlColumnDef(
            name: if nm == nil: "" else: $nm,
            typeName: if dt == nil: "" else: ($dt).strip().toUpperAscii)
        var curRows: seq[seq[DbValue]] = @[]
        while true:
          let src = sqlite3_step(stmt)
          if src == SQLITE_ROW:
            if colCount > 0 and curRows.len >= maxRows:
              break
            if colCount > 0:
              var row = newSeq[DbValue](colCount)
              for i in 0 ..< colCount:
                row[i] = readColumn(stmt, cint(i))
              curRows.add row
          elif src == SQLITE_DONE:
            break
          else:
            raise sqlConsoleError(db, src)
        columns = curCols
        rows = curRows
      finally:
        discard sqlite3_finalize(stmt)
    pos += consumed
