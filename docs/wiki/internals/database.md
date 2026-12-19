# Database layer

Source: `src/coronet/db/sqlite.nim`, `src/coronet/db/sqlite3_ffi.nim`, `src/coronet/db/query.nim`, `src/coronet/core/tablesync.nim`, `src/coronet/core/migrations.nim`, `src/coronet/core/collections_db.nim`, `src/coronet/core/records.nim`, `src/coronet/core/settings.nim`, `src/coronet/core/logs.nim`, `src/coronet/tools/dbindex.nim`, `src/coronet/tools/search.nim`, `src/coronet/vendor/sqlite/`

Coronet uses SQLite compiled directly into the binary from the vendored amalgamation in `src/coronet/vendor/sqlite/` (version 3.55.0). The wrapper in `db/sqlite.nim` is synchronous, uses typed values and named/positional parameters, caches prepared statements, and supports nested savepoint transactions and completion callbacks. Schema state lives in two database files: `data.db` and `auxiliary.db` (logs).

## SQLite build and connection settings

`db/sqlite3_ffi.nim` compiles `src/coronet/vendor/sqlite/sqlite3.c` with:

```
-O2 -DSQLITE_DQS=0 -DSQLITE_THREADSAFE=1 -DSQLITE_DEFAULT_MEMSTATUS=0
-DSQLITE_DEFAULT_WAL_SYNCHRONOUS=1 -DSQLITE_LIKE_DOESNT_MATCH_BLOBS
-DSQLITE_ENABLE_FTS5 -DSQLITE_ENABLE_RTREE -DSQLITE_ENABLE_MATH_FUNCTIONS
-DSQLITE_ENABLE_DBSTAT_VTAB -DSQLITE_OMIT_DEPRECATED -DSQLITE_OMIT_SHARED_CACHE
-DSQLITE_USE_ALLOCA -DSQLITE_ENABLE_COLUMN_METADATA
```

and links `-lm` on non-Windows. It exposes raw bindings for open/close, exec, prepare/step/reset/finalize, bindings, column readers, changes/last insert id, autocommit, `sqlite3_interrupt`, online backup, and custom function registration. `db/sqlite.nim` also declares the C `sqlite3_progress_handler` binding used for query timeouts.

`openDb(path, pragmas = DefaultPragmas, queryTimeoutMs = 0)`:

- Creates the parent directory for file paths (not `:memory:` or `file:` URIs).
- Opens with `SQLITE_OPEN_READWRITE or SQLITE_OPEN_CREATE or SQLITE_OPEN_FULLMUTEX`.
- Configures the query timeout (`setQueryTimeout`, disabled when `queryTimeoutMs <= 0`; `app.bootstrap` passes `AppConfig.queryTimeoutMs`, which `newApp` normalizes to the PocketBase default 30000 ms when `<= 0`). When enabled, SQLite's `sqlite3_progress_handler` runs every 1000 VM opcodes; the callback checks elapsed monotonic time since `db.queryStart` and returns non-zero once `queryTimeoutMs` elapses. Each `exec`/`query`/`rows`/`execScript`/`backupTo` call resets `queryStart` before preparation/execution, so the timeout applies per statement. An interrupted statement raises `DbError` with SQLite's `SQLITE_INTERRUPT` code (9); the connection remains usable for later statements.
- Executes each pragma from `DefaultPragmas` via `execScript`; on failure closes and re-raises.
- Default pragmas:

```
journal_mode = WAL
synchronous = NORMAL
foreign_keys = ON
busy_timeout = 10000
journal_size_limit = 200000000
temp_store = MEMORY
cache_size = -32000
```

## Values, rows and conversions

Types:

```nim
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
    cols*: seq[string]
    vals*: seq[DbValue]
  Params* = seq[(string, DbValue)]  # names WITHOUT leading ':'
```

`dbValue(...)` overloads convert `int`, `int64`, `float`, `string`, `bool` (1/0 integer), `seq[byte]` (blob), `JsonNode` (JNull → null, JInt → int, JFloat → float, JString → text, JBool → int 1/0, JArray/JObject → compact JSON text), and `nil` → null. `toJson` maps blob to base64 text; `[col]` does exact name lookup (raises `KeyError` when missing), `[i]` raises `KeyError` out of range, `toJsonObject` builds a JSON object from all columns.

Lenient accessors:

| Accessor | Null | Int | Float | Text | Blob |
|---|---|---|---|---|---|
| `getStr` | `""` | decimal | decimal | text | base64 |
| `getInt` | 0 | value | truncated (safe range, NaN/out-of-range → 0) | parsed integer, then float, else 0 | 0 |
| `getFloat` | 0.0 | float | value | parsed float, else 0 | 0.0 |
| `getBool` | false | non-zero | non-zero | `1/true/t/yes/y/on` true; `0/false/f/no/n/off/""` false; otherwise parsed int non-zero else false | false |

`$` formats values (NULL text `"NULL"`, blobs base64). Errors from SQLite are wrapped as `DbError` with message `"sqlite error: <sqlite errmsg> (code <extended code>): <sql>"` and `code` set to the extended result code.

BLOB values in columns whose declared SQLite type is `JSON` are returned as `dvText` (raw UTF-8 bytes) rather than `dvBlob`, because PocketBase's Go driver stores `types.JSONRaw` values such as `_params.value` as BLOBs; real binary BLOBs in other columns stay `dvBlob`. This lets a restored PocketBase backup load settings and JSON columns correctly.

## Execution and statement cache

- `DbConn` owns the sqlite handle, a `Table[string, PStmt]` cache plus `stmtOrder` insertion queue, with a maximum of **256** cached statements (`MaxStmtCache`). When full, the oldest entry is finalized and removed. Statements are reset and bindings cleared after each run (`sqlite3_reset`, `sqlite3_clear_bindings`).
- `exec(db, sql, args...)` / `exec(db, sql, params)` prepare, bind and step through all rows until `SQLITE_DONE`, then return `sqlite3_changes64(db.db)`. Empty/whitespace SQL returns 0.
- `execScript(db, sql)` uses `sqlite3_exec` for multiple statements without parameters (used for DDL, pragmas and transaction statements).
- `query(...)` returns `seq[Row]`; `queryOne(...)` returns `Option[Row]`; `scalar(...)` returns the first column of the first row or null; `rows(db, sql, params)` iterates row by row, binding named parameters.
- Named parameter binding (`Params` names without `:`):
  - Finds `:name` with `sqlite3_bind_parameter_index`; names not present in SQL are ignored.
  - The same name appearing at multiple parameter indexes is bound at all of those indexes.
  - Every named parameter present in the SQL must be supplied; missing ones raise `DbError` with message prefixed `missing named parameter :<name>: ...`.
- `lastInsertRowId(db)` returns `sqlite3_last_insert_rowid`; `inTransaction(db)` returns `sqlite3_get_autocommit(db) == 0`.
- `tableExists(db, name)` checks `sqlite_master` type table; `tableColumns` uses `pragma_table_info(?)` ordered by `cid`; `quoteIdent(name)` wraps in double quotes and doubles embedded double quotes.
- `backupTo(db, destPath)` ensures the destination parent directory exists, opens the destination with the same flags, runs `sqlite3_backup_init`/`sqlite3_backup_step(bk, -1)` until done, finishes, checks both step and finish statuses, and closes the destination. Backups use this to copy `data.db` and `auxiliary.db` consistently.

## Transactions, savepoints and completion callbacks

`transaction(db, body)`:

- Outside a transaction (`txDepth == 0`): executes `BEGIN IMMEDIATE`, sets `txDepth = 1`; runs `body()`; executes `COMMIT`; on any exception rolls back (`ROLLBACK`), resets `txDepth = 0`, runs **all pending completion callbacks with `committed = false`**, and re-raises the original exception; after a successful commit sets `txDepth = 0` and runs all pending callbacks with `committed = true`.
- Nested (`txDepth > 0`): uses `SAVEPOINT sp<depth>` and increments `txDepth`.
  - On success, `RELEASE sp<depth>`; callbacks registered at the savepoint frame are **merged** into the parent frame in order, so they run when the outermost transaction completes.
  - On failure, `ROLLBACK TO sp<depth>` and `RELEASE sp<depth>` (errors ignored); only the callbacks registered inside that savepoint frame run immediately with `committed = false`; `txDepth` returns to the parent depth; the parent transaction continues if the caller catches the exception, otherwise it propagates.
- `DbConn` maintains `txFrames: seq[seq[TxCompleteCb]]`, one frame per open transaction nesting level (index 0 = outermost).

`onTxComplete(db, cb)` (callback receives `committed: bool`):

- Outside any transaction the callback runs immediately with `true`.
- Inside a transaction it is queued in the current depth's frame and runs in registration order when the outermost transaction completes (with `true` on commit, `false` on rollback), or immediately with `false` if its savepoint rolls back.
- Callbacks are invoked with exceptions caught and logged to stderr (`[coronet] transaction completion callback failed: ...`), so one failing callback does not stop the others.

Coronet uses `onTxComplete` for record after-success/after-error hooks and post-commit file cleanup (see [Records](../concepts/records.md) and [Hook system](hook-system.md)). This is what makes record hooks inside `POST /api/batch` or user-level `app.db.transaction` calls run only when the outermost transaction finishes. The batch API runs all sub-requests in one `transaction` and converts sub-request state into one commit/rollback.

## Query builder (`db/query.nim`)

`SelectQuery` builds SELECT statements:

- `newSelect(fromExpr)`, `andWhere(expr, params)`, `addJoin(kind, table, alias, on [, params])`, fields `distinct`, `selects` (raw select expressions; empty → `*`), `fromExpr`, `joins`, `wheres`, `groupBy`, `orderBy`, `limit` (0 = none), `offset`, `params`.
- `join`s are de-duplicated by alias (a later join with the same alias replaces the earlier one). `andWhere` merges params (new values overwrite same names) and appends a WHERE expression; rendering ANDs multiple where parts with parentheses around each.
- Identifiers are quoted with double quotes unless they look like expressions/are already quoted: select expressions support SQLite `expr AS alias` style aliasing; order expressions support trailing `ASC`/`DESC`; FROM supports `table [AS] alias`. Join table/alias/columns are quoted similarly.
- `build(q)` renders `SELECT [DISTINCT] ... FROM ... [joins] [WHERE ...] [GROUP BY ...] [ORDER BY ...] [LIMIT ... [OFFSET ...]]` (offset without limit becomes `LIMIT -1 OFFSET n`). `countSql(q)` removes ORDER BY/LIMIT/OFFSET and wraps the query in `SELECT COUNT(*) FROM (...)` (DISTINCT preserved by the subquery).
- `normalizeSql` converts dbx-style template markers into SQLite SQL: `{:name}` → `:name`, `[[table.column]]` → quoted column expression, `{{table_alias}}` → quoted table/alias. Already-normalized SQL is left unchanged (idempotent). `quoteTableName`, `quoteColumnName`, `quoteSimpleTableName`, `quoteSimpleColumnName` implement the quoting rules. `nextParamName(prefix = "p")` returns a process-unique parameter name using a global counter (`p1`, `p2`, ...).
- `tools/search.nim` compiles PocketBase filter/sort strings into SQL expressions and parameters over a `FieldResolver` and executes paginated `search(...)` queries using this builder; see [Filter syntax](../concepts/filter-syntax.md).

## Schema and system tables

System migrations live in `core/migrations.nim`. `runSystemMigrations` is called during bootstrap:

- In `auxiliary.db`: create `_logs` (DDL in `core/logs.nim`):

```sql
CREATE TABLE IF NOT EXISTS `_logs` (
  `id`      TEXT PRIMARY KEY DEFAULT ('r'||lower(hex(randomblob(7)))) NOT NULL,
  `level`   INTEGER DEFAULT 0 NOT NULL,
  `message` TEXT DEFAULT "" NOT NULL,
  `data`    JSON DEFAULT "{}" NOT NULL,
  `created` TEXT DEFAULT (strftime('%Y-%m-%d %H:%M:%fZ')) NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_logs_level on `_logs` (`level`);
CREATE INDEX IF NOT EXISTS idx_logs_message on `_logs` (`message`);
CREATE INDEX IF NOT EXISTS idx_logs_created_hour on `_logs` (strftime('%Y-%m-%d %H:00:00', `created`));
```

  Also creates `_migrations` (`file VARCHAR(255) PRIMARY KEY NOT NULL, applied INTEGER NOT NULL`) and marks `1640988000_aux_init.go`.
- In `data.db`: ensures `_migrations`; if `1640988000_init.go` is not applied, runs one transaction that creates:

```sql
CREATE TABLE `_collections` (
  `id`         TEXT PRIMARY KEY DEFAULT ('r'||lower(hex(randomblob(7)))) NOT NULL,
  `system`     BOOLEAN DEFAULT FALSE NOT NULL,
  `type`       TEXT DEFAULT "base" NOT NULL,
  `name`       TEXT UNIQUE NOT NULL,
  `fields`     JSON DEFAULT "[]" NOT NULL,
  `indexes`    JSON DEFAULT "[]" NOT NULL,
  `listRule`   TEXT DEFAULT NULL,
  `viewRule`   TEXT DEFAULT NULL,
  `createRule` TEXT DEFAULT NULL,
  `updateRule` TEXT DEFAULT NULL,
  `deleteRule` TEXT DEFAULT NULL,
  `options`    JSON DEFAULT "{}" NOT NULL,
  `created`    TEXT DEFAULT (strftime('%Y-%m-%d %H:%M:%fZ')) NOT NULL,
  `updated`    TEXT DEFAULT (strftime('%Y-%m-%d %H:%M:%fZ')) NOT NULL
);
CREATE INDEX IF NOT EXISTS idx__collections_type on `_collections` (`type`);

CREATE TABLE IF NOT EXISTS `_params` (
  `id`      TEXT PRIMARY KEY DEFAULT ('r'||lower(hex(randomblob(7)))) NOT NULL,
  `value`   JSON DEFAULT NULL,
  `created` TEXT DEFAULT (strftime('%Y-%m-%d %H:%M:%fZ')) NOT NULL,
  `updated` TEXT DEFAULT (strftime('%Y-%m-%d %H:%M:%fZ')) NOT NULL
);
```

  The `_collections.options` JSON stores auth options plus `authRule`/`manageRule` for auth collections (see `core/collections.nim`). Settings are stored in `_params` with id `settings`; `saveSettings` validates, serialises (optionally AES-256-GCM encrypted when `AppConfig.encryptionEnv` names an env var containing the key), and upserts the row; `loadSettings` reads the row, decrypts if needed, parses JSON, deep-merges over `defaultSettings`, and triggers `onSettingsReload`.
- Still in the init transaction, `createSystemCollections` creates system collections through `saveCollection`:

| Collection | Type | Notes |
|---|---|---|
| `_mfas` | base, system | `collectionRef`, `recordRef`, `method`, `created`, `updated`; `listRule`/`viewRule` = owner rule `@request.auth.id != '' && recordRef = @request.auth.id && collectionRef = @request.auth.collectionId`; index `idx_mfas_collectionRef_recordRef` |
| `_otps` | base, system | `collectionRef`, `recordRef`, hidden password field `password` (cost 8), hidden `sentTo`, autodates; owner rules; index `idx_otps_collectionRef_recordRef` |
| `_authOrigins` | base, system | `collectionRef`, `recordRef`, `fingerprint`, autodates; owner rules plus delete rule; unique index on `(collectionRef, recordRef, fingerprint)` |
| `_externalAuths` | base, system | `collectionRef`, `recordRef`, `provider`, `providerId`, autodates; owner rules plus delete rule; unique indexes on `(collectionRef, recordRef, provider)` and `(collectionRef, provider, providerId)` |
| `_superusers` | auth, system | id `pbc_3142635823` (checksum of type+name); all default auth fields marked system; `authRule = ""`; auth token duration 86400; oauth2 disabled with empty providers; autodates |
| `users` | auth, non-system | fixed id `_pb_users_auth_`; rules owner-only for list/view/update/delete (`id = @request.auth.id`) and public create (`""`); adds text `name` (max 255) and file `avatar` (maxSelect 1, image MIME list); autodates non-system; oauth2 maps `name` and `avatarURL`; default auth options elsewhere |

The init migration is recorded in `_migrations` as `1640988000_init.go` (applied value = current unix time × 1,000,000). User migrations registered via `registerMigration(file, up, down = nil)` (process-global `userMigrations` sequence) are sorted by file name and applied by `runMigrations`, each inside `app.db.transaction`, recording the file in `_migrations`. `revertMigrations(app, count = 1)` reverts the most recent applied registered migrations in reverse order, calling `down` if present (it still deletes the migration row when `down` is nil) inside transactions. There is no migration down for system migrations.

## Collections and record tables

Collection persistence (`core/collections_db.nim`):

- `reloadCollections` clears caches and reads `_collections ORDER BY rowid ASC` into `collectionsById` and `collectionsByName` (lower-cased names). `findCollection` checks id then lower-cased name; `allCollections` returns unique collections sorted by `created` then `name`.
- `saveCollection`:
  - Detects existing state by id or lower-cased name when `created` is set; `wasNew = c.created.len == 0`.
  - For new collections generates `pbc_<crc32(kind & name)>` collection ids if empty (and updates existing generated id references), sets `created`/`updated` timestamps to `$nowPb()`, otherwise keeps `created` and updates `updated`. Calls `normalizeCollection`.
  - Runs `onCollectionValidate` (final: `validateCollection`).
  - If an auth collection's `authRule` changed, regenerates `authOptions.authToken.secret` with a random 50-character string.
  - Inside `onCollectionCreate`/`onCollectionUpdate` final callback, runs a transaction:
    - View collections infer fields from `viewQuery`, drop the old view if any, normalize the view query id wrapping, and recreate the SQL view.
    - Insert or update the `_collections` row.
    - For non-view collections call `syncRecordTable(app, c, orig)`.
    Then reloads collections from DB. After success fires `onCollectionAfterCreateSuccess` or `onCollectionAfterUpdateSuccess`, and best-effort resaves dependent view collections whose inferred fields changed.
- `deleteCollection` refuses system collections (`"<name> system collections cannot be deleted"` invalid `ValueError`), requires the row to exist, refuses if any other collection has a relation field targeting it (`"... failed to delete due to existing relation references: <names>"`), and inside a transaction drops its table/view, checks that existing views still infer fields (raising a view-dependency error if not) and deletes the row; reloads cache and runs collection hooks.
- `importCollections` accepts a JSON array or `{collections: [...]}`; requires non-empty items; merges each item onto existing collections by id or name (PATCH semantics, preserving system fields and matching field ids as PocketBase import does); sorts non-view collections before views by created/updated; in one transaction deletes non-system collections not present when `deleteMissing` is true, saves imported collections (`saveCollectionImpl(validate=false)`), then validates each with `validateCollection` and wraps validation errors as `validation_collections_import_failure` under `collections`. Cache is reloaded on error too.

`core/tablesync.nim` synchronises the physical SQLite schema with collection definitions:

- **Table creation** (`createTable`): columns are sorted alphabetically by field name; each field supplies its `columnType`; table name is backtick-quoted (`qb`, doubling embedded backticks). `createRecordTable` creates the table and indexes in a transaction. View collections have no table; they are SQL views.
- **Indexes** (`createCollectionIndexes`): each SQL string is parsed by `tools/dbindex.parseIndex`, its `tableName` normalized to the current collection name, and rebuilt/executed. Invalid expressions or execution failures are collected in an `indexes` object mapping index position → `{code: "validation_invalid_index_expression", message: "Invalid CREATE INDEX expression."}` or `"Failed to create index <name> - <err>."`, raised as a `ValidationError`. Drop uses parsed index name and `DROP INDEX IF EXISTS`.
- **Sync** (`syncRecordTableImpl`, only non-view collections):
  - If no old collection or table/view doesn't exist: create table + indexes.
  - Drops indexes when the table is renamed, field JSON changed, or index JSON changed.
  - Renames the table when the name changed case-insensitively (SQLite rename updates references).
  - Drops columns for fields whose id disappeared.
  - Adds new columns under temporary names then renames them to final names (so SQLite's own name resolution does not collide); renames existing columns via temp names when the field's name changed.
  - Normalizes single↔multiple changes for select/relation/file fields: drops all views, renames the old column to a temp name, adds the new column type, copies values converting between scalar and JSON array (empty scalar → `'[]'`; array → last element using `json_extract(tmp,'$[#-1]')`), drops the temp column, and recreates the views.
  - Recreates indexes if needed, then runs `PRAGMA optimize`.
  - Errors from SQLite are converted to `ValueError` with `goSqliteError` formatting (e.g. `"SQL logic error: ... (code N)"`, `"database is locked (SQLITE_BUSY): ..."`).
- **View collections** (`saveView`): validates a single SELECT statement (strips trailing semicolons, rejects multiple statements with `"multiple statements are not supported"`), creates `CREATE VIEW "<name>" AS SELECT * FROM (<select>)`, executes `PRAGMA table_info` to verify, and drops the view on failure.
- **View field inference** (`inferViewFields`/`createViewFields`):
  - Infers fields from the source collections referenced in `FROM`/`JOIN` clauses (parsing aliases and select expressions) plus actual `table_info` of a temporary view.
  - Casts (`CAST(... AS type)`) map real/decimal/numeric → number, int/integer → integer-only number, text → text, boolean/bool → bool; `count(` → integer-only number; `total(` → number; `id` → primary-key text (or relation for a directly selected `id` of a source collection); other selected fields clone the source field definition (id prefixed `_clone_` and alias set); unknown expressions become `json` fields with maxSize 1.
  - Requires an `id` column: `"missing required id column (you can use `(ROW_NUMBER() OVER()) as id` if you don't have one)"`; wildcard `*` is rejected with `"wildcard columns (*) are not supported - manually type the collection field names you want the view query to have"`.
  - `normalizeViewQueryId` wraps queries whose `id` is not a text column in `SELECT CAST(\`id\` as TEXT) \`id\`, ... FROM (<query>)`.
  - `dryRunView`/`dryRunViewResult` create a temporary view (`temp_view_<random 5>`), validate fields, sample records (rejecting empty or duplicate ids with `"the query could return records with empty or invalid ids"` / `"the query could return records with non-unique ids"`), drop the temp view, and return `{fields, sample}`.

## Record persistence and deletion

Record saves (`core/records.nim`) run inside `app.db.transaction`:

- `performSaveExecute` marks `_superusers` records verified, runs each field's `onRecordSave` (autodate timestamps), validates primary-key changes are not allowed for updates, refreshes auth `tokenKey` when password or email changed (if tokenKey was unchanged), rejects duplicate auth record ids across auth collections (`validation_invalid_auth_id`), computes replaced file names for post-commit deletion, uploads pending `newFiles` to the configured filesystem, then executes `INSERT` (all fields, positional `?` placeholders) or `UPDATE` (all non-primary-key fields; if a collection has only a primary key it executes a no-op update to validate existence). On database or other error it deletes newly uploaded files, converts SQLite `UNIQUE constraint failed` errors mentioning known fields into `ValidationError` `validation_not_unique` ("Value must be unique."), and re-raises; after successful write and outermost commit it deletes replaced files and fires after-success hooks (or on rollback deletes uploaded files and fires after-error hooks).

`deleteRecord` refuses view collections, runs the delete hook chain, executes `DELETE FROM table WHERE id = ?` and cascades relation references in the same transaction:

- Finds all relation fields across cached collections targeting the deleted collection, sorted by referencing collection name.
- For each relation field, queries referencing rows (single column equality or `json_each` for multiple fields, up to 8000 per batch), removes the deleted id from the record's relation value, and either deletes the referencing record when `cascadeDelete` is true and no references remain, raises a `ValueError` when the relation is required and no ids remain (`"the record cannot be deleted because it is part of a required reference in record <id> (<collection> collection)"`), or saves the updated referencing record without validation. Repeats until no more rows reference the record.
- On commit deletes storage files under `<collectionId>/<recordId>` and fires after-delete-success hooks.

`truncateCollection` deletes all records in a transaction in batches of 500 via `deleteRecord` (so cascades, files and hooks run); view collections raise a `ValidationError` with the message `"view collections cannot be truncated since they don't store their own records"`.

## See also

- [Architecture](architecture.md)
- [Request pipeline](request-pipeline.md)
- [Hook system](hook-system.md)
- [Collections](../concepts/collections.md)
- [Fields (all 14 types)](../concepts/fields.md)
- [Records](../concepts/records.md)
- [Filter syntax](../concepts/filter-syntax.md)
- [Migrations](../library/migrations.md)
