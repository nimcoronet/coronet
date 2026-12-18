# Migrations
Source: `src/nimbase/core/migrations.nim`, `src/nimbase/core/app.nim`, `src/nimbase/cli.nim`, `src/nimbase/dsl.nim`, `src/nimbase/core/collections_db.nim`

NimBase has two migration layers:

1. **System migrations** in `_migrations` (one table in `data.db`, one in
   `auxiliary.db`) that create the system tables and collections on a fresh database.
2. **User migrations** registered with `registerMigration` and applied in file-name
   order by `runMigrations` (also called automatically by `bootstrap`). The optional
   DSL registers one user migration per `collection` declaration.

## Types and registry

```nim
type
  Migration* = object
    file*: string
    up*: proc (app: App) {.closure.}
    down*: proc (app: App) {.closure.}

proc registerMigration*(file: string, up: proc (app: App),
                        down: proc (app: App) = nil)
proc registeredMigrations*(): seq[Migration]
proc runMigrations*(app: App): seq[string]
proc revertMigrations*(app: App, count = 1): seq[string]
proc runSystemMigrations*(app: App)
```

- The registry is a `threadvar` (`userMigrations`): register migrations on the thread
  that calls `bootstrap`/`runMigrations` (normally the main thread, at module
  initialization).
- `registerMigration` appends an entry; it does not deduplicate file names. Both
  `up` and `down` may be `nil`.
- `registeredMigrations` returns a copy sorted lexicographically by `file` (`cmp` on
  strings, i.e. byte/ASCII order of the file names).

## Bootstrap and running migrations

`bootstrap` calls `runSystemMigrations(app)` first, then, after loading settings,
reloading collections, setting up the filesystem and registering system cron jobs,
calls `discard runMigrations(app)`. Any exception from a user migration propagates out of
`bootstrap`; see [App lifecycle](app-lifecycle.md) for the full bootstrap order.

`runSystemMigrations(app)`:

- Always ensures `_logs` and `_migrations` exist in `auxiliary.db` and that
  `1640988000_aux_init.go` is marked applied.
- Always ensures `_migrations` exists in `data.db`. If `1640988000_init.go` is not
  applied, one transaction creates `_collections`, creates `_params`, reloads
  collections, creates the system collections (`_mfas`, `_otps`, `_authOrigins`,
  `_externalAuths`, `_superusers`, `users`) and marks `1640988000_init.go` applied.
  If the init row already exists it returns without re-running the collection setup.

`runMigrations(app)`:

- Iterates `registeredMigrations()` in sorted file order; skips any file already
  present in `data.db._migrations`.
- For each pending migration, opens `app.db.transaction`: calls `up(app)` if non-nil,
  then inserts/replaces `(file, applied)` with `applied = getTime().toUnix *
  1_000_000` (microseconds). If `up` raises, the transaction rolls back, the file is
  not recorded, and the exception propagates.
- Returns the list of files applied in this call (in order). Calling it again after a
  successful run returns an empty sequence.

`_migrations` DDL: `CREATE TABLE IF NOT EXISTS \`_migrations\` (file VARCHAR(255) PRIMARY
KEY NOT NULL, applied INTEGER NOT NULL)`.

## Reverting

```nim
proc revertMigrations*(app: App, count = 1): seq[string]
```

- Collects all *registered* migrations that are marked applied, in sorted file order,
  reverses that list, and processes at most `count` entries (from newest file name
  backwards).
- Each revert runs inside `app.db.transaction`: if `down` is non-nil it is called
  (errors roll back and propagate), then the `_migrations` row is deleted. The file
  name is added to the result.
- **Important:** despite the source comment saying "that have a down proc", the code
  does **not** skip migrations with `down = nil`, matching PocketBase `MigrationsRunner.Down`
  (which ignores an empty `Down` action but still saves the reverted migration entry).
  Such a migration is still removed from `_migrations` (with no schema/data changes),
  so it would be re-applied on the next `runMigrations`.
- Migrations recorded in `_migrations` but no longer registered in the running
  program are ignored by `revertMigrations` (it only iterates registered migrations).

CLI `nimbase migrate`:

- `migrate up` (default): calls `app.bootstrap()` first (which already applies
  pending migrations), then `runMigrations(app)` and prints `No new migrations to
  apply.` or one `Applied <file>` line per file.
- `migrate down [N]` (default `N = 1`): calls `app.bootstrap()` first, then
  `revertMigrations(app, N)` and prints `Reverted <file>` per reverted entry. Because
  bootstrap runs first, pending migrations are applied before N are reverted.
- `migrate history`: bootstraps, then prints `file` of every `_migrations` row ordered
  by `applied, file` (no timestamps printed).
- Invalid action: `Error: unknown migrate action <action>` on stderr, exit 1.

## Writing a migration

You can do anything with `app` inside a migration (create/save/delete collections,
run SQL through `app.db`, update settings via `saveSettings`, ...). `app` is already
bootstrapped when user migrations run. Because each migration runs inside
`app.db.transaction`, nested transactions use SQLite savepoints, and collection hooks
run as usual through `saveCollection`/`deleteCollection`.

```nim
import std/[json, options]
import nimbase

registerMigration("20261218000000_create_posts",
  up = proc (app: App) =
    if app.findCollection("posts") == nil:
      let c = newCollection(CollectionTypeBase, "posts")
      c.addField(TextField(name: "title", required: true, max: 200))
      c.listRule = some("")
      app.saveCollection(c),
  down = proc (app: App) =
    let c = app.findCollection("posts")
    if c != nil:
      app.deleteCollection(c))

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-migrations"))
app.bootstrap()                 # applies pending migrations
echo runMigrations(app).len     # 0: already applied by bootstrap
echo revertMigrations(app, 1)   # @["20261218000000_create_posts"]
app.close()
```

File names are free-form strings; sort order is plain string comparison, so choose a
sortable prefix (`YYYYMMDDHHMMSS_...` or a numeric prefix). `_migrations.file` is
`VARCHAR(255)`.

## DSL-generated migrations

`import nimbase/dsl` and each `collection` declaration at module top level emit:

```nim
registerMigration("0000000000_dsl_<NNN>_<collection>_<hash>",
  proc (app: App) = syncDslCollection(app, <collection>Collection))
```

- `<NNN>` is the 1-based declaration counter across the compilation (`001`, `002`,
  ...), padded to 3 digits; `<hash>` is the lower-case 8-hex-digit 32-bit Nim hash of
  the declaration text (name, kind, collection options, timestamps and each field's
  name/kind/options/relation target). Changing a declaration changes the hash and
  therefore registers a new migration name that runs once; the old migration stays
  applied in `_migrations`.
- The `0000000000_` prefix makes DSL migrations sort before typical timestamped user
  migrations. Other user migrations sharing the prefix sort lexicographically by their
  remaining name (for example `0000000000_aaa_teams` sorts before
  `0000000000_dsl_001_...` because `a` < `d`), which the DSL tests use to create a
  string-target collection before a DSL collection.
- There is no down migration (`down = nil`), so `revertMigrations` only removes the
  `_migrations` row and leaves the collection/table in place; re-running applies
  `syncDslCollection` again, which is idempotent.
- `syncDslCollection` is described in [Typed collections (DSL)](dsl.md): for a new
  collection it builds the collection through `collectionFromJson` and `saveCollection`
  (with `created`/`updated` autodates unless declared or `timestamps = false`); for an
  existing collection it requires the same kind, adds missing declared fields and
  leaves existing fields, rules, indexes and options untouched; a declared field with
  a different existing type raises `ValueError`. Validation failures are re-raised as
  `ValueError` with field errors keyed by field name.

## See also

- [App lifecycle](app-lifecycle.md)
- [Working with collections](collections.md)
- [Typed collections (DSL)](dsl.md)
- [Command line](../getting-started/cli.md)
- [Database layer (internals)](../internals/database.md)
