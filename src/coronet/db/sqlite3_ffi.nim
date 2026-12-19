## Raw bindings to the vendored SQLite amalgamation (src/coronet/vendor/sqlite).
## The amalgamation is compiled into the binary, so no system libsqlite3 is needed.

const sqliteFlags = "-O2 -DSQLITE_DQS=0 -DSQLITE_THREADSAFE=1 -DSQLITE_DEFAULT_MEMSTATUS=0 " &
  "-DSQLITE_DEFAULT_WAL_SYNCHRONOUS=1 -DSQLITE_LIKE_DOESNT_MATCH_BLOBS " &
  "-DSQLITE_ENABLE_FTS5 -DSQLITE_ENABLE_RTREE -DSQLITE_ENABLE_MATH_FUNCTIONS " &
  "-DSQLITE_ENABLE_DBSTAT_VTAB -DSQLITE_OMIT_DEPRECATED -DSQLITE_OMIT_SHARED_CACHE " &
  "-DSQLITE_USE_ALLOCA -DSQLITE_ENABLE_COLUMN_METADATA"

{.compile("../vendor/sqlite/sqlite3.c", sqliteFlags).}
when not defined(windows):
  {.passL: "-lm".}

type
  Sqlite3* = object
  PSqlite3* = ptr Sqlite3
  Stmt* = object
  PStmt* = ptr Stmt
  SqliteDestructor* = proc (p: pointer) {.cdecl.}

const
  SQLITE_OK* = 0
  SQLITE_ERROR* = 1
  SQLITE_BUSY* = 5
  SQLITE_LOCKED* = 6
  SQLITE_CONSTRAINT* = 19
  SQLITE_ROW* = 100
  SQLITE_DONE* = 101

  SQLITE_INTEGER* = 1
  SQLITE_FLOAT* = 2
  SQLITE_TEXT* = 3
  SQLITE_BLOB* = 4
  SQLITE_NULL* = 5

  SQLITE_OPEN_READONLY* = 0x00000001
  SQLITE_OPEN_READWRITE* = 0x00000002
  SQLITE_OPEN_CREATE* = 0x00000004
  SQLITE_OPEN_URI* = 0x00000040
  SQLITE_OPEN_NOMUTEX* = 0x00008000
  SQLITE_OPEN_FULLMUTEX* = 0x00010000

  SQLITE_UTF8* = 1
  SQLITE_DETERMINISTIC* = 0x000000800

let SQLITE_TRANSIENT* = cast[SqliteDestructor](-1)
let SQLITE_STATIC* = cast[SqliteDestructor](0)

{.push importc, cdecl.}
proc sqlite3_libversion*(): cstring
proc sqlite3_open_v2*(filename: cstring, ppDb: var PSqlite3, flags: cint, zVfs: cstring): cint
proc sqlite3_close_v2*(db: PSqlite3): cint
proc sqlite3_errmsg*(db: PSqlite3): cstring
proc sqlite3_errstr*(code: cint): cstring
proc sqlite3_extended_errcode*(db: PSqlite3): cint
proc sqlite3_busy_timeout*(db: PSqlite3, ms: cint): cint
proc sqlite3_exec*(db: PSqlite3, sql: cstring, cb: pointer, arg: pointer, errmsg: ptr cstring): cint
proc sqlite3_free*(p: pointer)
proc sqlite3_prepare_v2*(db: PSqlite3, sql: cstring, nByte: cint, ppStmt: var PStmt, pzTail: ptr cstring): cint
proc sqlite3_step*(s: PStmt): cint
proc sqlite3_reset*(s: PStmt): cint
proc sqlite3_clear_bindings*(s: PStmt): cint
proc sqlite3_finalize*(s: PStmt): cint
proc sqlite3_bind_parameter_count*(s: PStmt): cint
proc sqlite3_bind_parameter_index*(s: PStmt, name: cstring): cint
proc sqlite3_bind_parameter_name*(s: PStmt, idx: cint): cstring
proc sqlite3_bind_null*(s: PStmt, idx: cint): cint
proc sqlite3_bind_int64*(s: PStmt, idx: cint, v: int64): cint
proc sqlite3_bind_double*(s: PStmt, idx: cint, v: float64): cint
proc sqlite3_bind_text*(s: PStmt, idx: cint, v: cstring, n: cint, d: SqliteDestructor): cint
proc sqlite3_bind_blob*(s: PStmt, idx: cint, v: pointer, n: cint, d: SqliteDestructor): cint
proc sqlite3_column_count*(s: PStmt): cint
proc sqlite3_column_name*(s: PStmt, i: cint): cstring
proc sqlite3_column_decltype*(s: PStmt, i: cint): cstring
proc sqlite3_column_type*(s: PStmt, i: cint): cint
proc sqlite3_column_int64*(s: PStmt, i: cint): int64
proc sqlite3_column_double*(s: PStmt, i: cint): float64
proc sqlite3_column_text*(s: PStmt, i: cint): cstring
proc sqlite3_column_blob*(s: PStmt, i: cint): pointer
proc sqlite3_column_bytes*(s: PStmt, i: cint): cint
proc sqlite3_changes64*(db: PSqlite3): int64
proc sqlite3_last_insert_rowid*(db: PSqlite3): int64
proc sqlite3_get_autocommit*(db: PSqlite3): cint
proc sqlite3_interrupt*(db: PSqlite3)
proc sqlite3_backup_init*(dest: PSqlite3, destName: cstring, src: PSqlite3, srcName: cstring): pointer
proc sqlite3_backup_step*(b: pointer, n: cint): cint
proc sqlite3_backup_finish*(b: pointer): cint
proc sqlite3_create_function_v2*(db: PSqlite3, name: cstring, nArg: cint, eTextRep: cint,
  pApp: pointer, xFunc, xStep, xFinal: pointer, xDestroy: pointer): cint
proc sqlite3_value_type*(v: pointer): cint
proc sqlite3_value_text*(v: pointer): cstring
proc sqlite3_value_double*(v: pointer): float64
proc sqlite3_value_int64*(v: pointer): int64
proc sqlite3_result_null*(ctx: pointer)
proc sqlite3_result_int64*(ctx: pointer, v: int64)
proc sqlite3_result_double*(ctx: pointer, v: float64)
proc sqlite3_result_text*(ctx: pointer, v: cstring, n: cint, d: SqliteDestructor)
{.pop.}
