# Typed collections (DSL)
Source: `src/nimbase/dsl.nim`, `src/nimbase/tools/inflector.nim`, `src/nimbase/core/collections_db.nim`, `src/nimbase/core/records.nim`

`nimbase/dsl` is an optional module for library users. It lets you declare a collection
once in a `collection` block and, at compile time, generates a typed object, typed
record conversion/CRUD helpers, and a migration that creates or extends the collection.
Everything generated goes through the normal collection and record layer: the same
validation, normalization, hooks, file storage and API rules apply. Nothing in
`core/` or `apis/` imports the DSL.

```nim
import nimbase, nimbase/dsl
```

`nimbase/dsl` re-exports `std/options`, `std/json`, `datetime`, `multipart`, `types`,
`records` and `migrations`, plus its own public types/procs/macros listed below.

## Syntax

```nim
collection posts, base:                       # collection name, type (base | auth)
  title:     text(required = true, max = 200)
  slug:      text
  views:     number(min = 0)
  published: bool
  tags:      select(["news", "tech", "life"], maxSelect = 2)
  author:    relation(users, maxSelect = 1)
  cover:     file(maxSelect = 1, thumbs = ["100x100"])
  created:   autodate(onCreate = true)
  listRule = ""                               # collection options use `=`
  viewRule = ""

collection people, base, Person:              # optional 3rd argument: type name
  name: text
```

Body lines are either:

- **Fields:** `name: kind` or `name: kind(args)`. `name: text` is equivalent to
  `text()`. Use accent quotes for Nim keywords (`` `type`: text ``). Field names must
  be valid field names (the normal field validation still runs at migration time);
  duplicate names, two names Nim treats as the same identifier (`my_field` vs
  `myField`), `id`, and the auth system fields (`email`, `emailVisibility`, `verified`,
  `password`, `tokenKey`) in auth collections are rejected at compile time.
- **Collection options:** `option = value`. These are applied only when the collection
  is **created** (not when it already exists):
  - `listRule`, `viewRule`, `createRule`, `updateRule`, `deleteRule`: a string literal
    or `nil` (JSON null = locked; the default for a new collection). `nil` is not
    accepted as a rule string in any other context.
  - auth collections only: `authRule`, `manageRule`.
  - `indexes = ["CREATE INDEX ...", ...]`.
  - `hooks = false`: do not generate the typed hook binders (see [Typed hooks](#typed-hooks)).
  - `timestamps = false`: do not append the default `created`/`updated` autodate
    fields. Default is `true`.
- **Collection kind:** only `base` and `auth`; `view` is rejected at compile time.
  Duplicate collection declarations are rejected.

Field option values must be literals: int for int options, int or float for number
min/max, `true`/`false` for bool, a string literal (including raw/triple-quoted) for
string options, or a bracket array of string literals for string-array options.
Anything else is a compile error.

## Field kinds and options

Every kind accepts the common options `required` (bool), `hidden` (bool),
`presentable` (bool), `help` (string). Omitted options get the admin UI defaults
(`UiFieldDefaults` in `dsl.nim`, mirroring `FIELD_DEFAULTS` in the UI), applied on
top of which the declared options override:

| Kind | Positional argument | Kind-specific options | Nim type | Notes / defaults |
|---|---|---|---|---|
| `text` | — | `min`, `max` (int), `pattern`, `autogeneratePattern` (string) | `string` | `min=0, max=0`; `primaryKey` is not available in the DSL |
| `email` | — | `onlyDomains`, `exceptDomains` (string arrays) | `string` | both default `[]` |
| `url` | — | `onlyDomains`, `exceptDomains` (string arrays) | `string` | both default `[]` |
| `editor` | — | `maxSize` (int), `convertURLs` (bool) | `string` | `maxSize=0` (5 MiB), `convertURLs=false` |
| `number` | — | `min`, `max` (int or float), `onlyInt` (bool) | `float` | `min=null, max=null, onlyInt=false`; always `float` in Nim even when `onlyInt = true` |
| `bool` | — | — | `bool` | |
| `date` | — | `min`, `max` (string PB datetime) | `PbDateTime` | both default `""` |
| `autodate` | — | `onCreate`, `onUpdate` (bool) | `PbDateTime` (read-only) | defaults `onCreate=true`, `onUpdate=false` |
| `select` | values array of strings (required) | `maxSelect` (int) | `string`, or `seq[string]` when `maxSelect > 1` | `maxSelect=1` |
| `relation` | target collection (required; see below) | `maxSelect`, `minSelect` (int), `cascadeDelete` (bool) | `string` id, or `seq[string]` when `maxSelect > 1` | `maxSelect=1`, `minSelect=0`, `cascadeDelete=false` |
| `file` | — | `maxSelect`, `maxSize` (int), `mimeTypes`, `thumbs` (string arrays), `protected` (bool) | `string` filename, or `seq[string]` when `maxSelect > 1` | `maxSelect=1, maxSize=0, mimeTypes=[], thumbs=[], protected=false` |
| `json` | — | `maxSize` (int) | `JsonNode` | `maxSize=0` (1 MiB) |
| `password` | — | `min`, `max`, `cost` (int), `pattern` (string) | `string` (write-only) | `min=0, max=0, cost=0, pattern=""` |
| `geoPoint` | — | — | `GeoPoint` (`lon`, `lat: float`) | |

Non-autodate fields also default `required=false`, `help=""`; all fields default
`hidden=false`, `presentable=false`. Common options are accepted for every kind,
including autodate, although field serialization for autodate omits `required`/`help`.

Relation targets are written in one of two ways:

- **An identifier** (`relation(users)`): it must be a collection declared earlier in
  the program with `collection`, one of the system collections `users` or
  `_superusers`, or the same collection (self-relation). Otherwise compilation fails
  with a message naming the collection, field and line.
- **A string literal** (`relation("teams")`): for collections created elsewhere (admin
  UI, other migrations). It is only checked at migration time; `syncDslCollection`
  resolves the target by name and raises `ValueError` if it does not exist.

## Generated API

For `collection posts, base:` the generated type name is `Post`: the collection name
is camelized, singularized and capitalized (`ucFirst(camelize(singularize(name)))`,
e.g. `blog_posts` → `BlogPost`, `people` → `Person`), unless a third argument is
given (`collection people, base, Person:`).

```nim
type Post* = object
  id*: string
  title*: string
  ...                                   # one field per declared field
  # auth collections also get: email*: string, emailVisibility*: bool,
  #   verified*: bool, password*: string (write-only); tokenKey is never exposed.
  # When timestamps are added: created*, updated*: PbDateTime

const postsCollection*: DslCollection   # the declaration as data

proc toPost*(r: Record): Post            # raises ValueError on nil/collection mismatch
proc apply*(r: Record, p: Post)          # copies all writable fields into r
proc toRecord*(p: Post, app: App): Record   # existing record by id with p applied, or new
proc findPost*(app: App, id: string): Option[Post]
proc findPosts*(app: App, filter = "", sort = "", limit = 0, offset = 0,
                params: JsonNode = nil): seq[Post]
proc save*(app: App, p: var Post,
           uploads: openArray[(string, seq[UploadedFile])] = [])
proc delete*(app: App, p: Post)
```

- `find<CollectionName>` is `"find" & ucFirst(camelize(collectionName))`; if that would
  equal the single-record name (a collection whose name is already singular), it is
  `find<TypeName>List` instead.
- `toPost` checks the record is non-nil, has a collection, and belongs to `name`
  (otherwise `ValueError("record of collection ... used where a ... record is
  expected")` / `"nil record ..."`). It reads fields through the record accessors:
  string/float/bool, `seq[string]` for multi select/relation/file, `JsonNode` copy
  for json, `PbDateTime` parsed from string (empty/unset stays unset), `GeoPoint` from
  `{"lon","lat"}`. Password is never read (always `""`).
- `apply` runs the same collection check and writes every declared field except
  autodate fields (`created`, `updated`, any declared autodate): strings via
  `r.set(name, %value)`, floats, bools, string arrays, json nodes, `PbDateTime` (unset
  as `""`), `GeoPoint` as `{"lon","lat"}`. Password uses `dslSetPassword`, which writes
  only when non-empty (so empty means "unchanged").
- `toRecord(p, app)` finds the collection by name (raises `ValueError` if missing, e.g.
  app not bootstrapped), looks up the record by `p.id` when `p.id` is non-empty
  (`findRecordById`), otherwise creates a new record (setting the id when non-empty),
  then applies `p`. An existing record is fully overwritten by the object's writable
  fields (including zero values for fields left blank in the object).
- `save(app, p, uploads = [])`:
  1. builds the record with `toRecord`,
  2. applies `uploads`: for each `(field, files)` pair it requires an existing
     `FileField` (otherwise `ValueError("\"<field>\" is not a file field of
     \"<name>\"")`) and calls `addNewFiles(field, files, "append")` for multi-file
     fields or `"replace"` for single-file fields,
  3. calls `app.saveRecord(record)` (full validation/hooks; raises the record layer's
     `ValidationError` unchanged),
  4. copies the normalized record back into `p` with `toPost` (refreshing generated
     id, autodates, normalized values; password becomes `""`).
- `delete(app, p)` looks up the record by id; if missing raises `KeyError("no \"<name>\"
  record with id \"<id>\"")`, otherwise calls `deleteRecord` (hooks, cascades, files).
- File fields hold stored file names, not uploads. Removing a name from the object and
  saving deletes the old file through the record layer's normal diff logic. New uploads
  use the `uploads` argument.
- The collection's rules still apply to HTTP requests; the generated helpers call the
  record layer directly and perform no API rule checks, just like untyped
  `findRecordById`/`saveRecord`.

## Migration and sync

Each `collection` declaration emits a `registerMigration` call at module top level
with file name `0000000000_dsl_<NNN>_<name>_<hash>` (see [Migrations](migrations.md)).
The migration body is `syncDslCollection(app, <name>Collection)`. There is no down
migration.

`syncDslCollection(app, spec)` is exported and can also be called directly. It is
idempotent:

- **Collection does not exist** (looked up by name in the app cache):
  1. Start from `spec.optionsJson` (rules/indexes), set `name` and `type`.
  2. Add declared fields in order (building each field JSON from its `optionsJson`,
     name and kind; relation targets are resolved to collection ids, with
     self-relations filled with the new collection's id after the first save).
  3. Append the UI default autodate fields `created` (`onCreate=true`,
     `onUpdate=false`) and `updated` (`onCreate=true`, `onUpdate=true`) at the end
     unless a field with that name is declared or `timestamps = false`.
  4. Build the collection with `collectionFromJson(body)` and save through
     `saveCollection`; `saveCollection`/`normalizeCollection` adds required system
     fields (`id` first, plus auth `password`/`tokenKey`/`email`/`emailVisibility`/
     `verified` and their unique indexes) and creates the table. Self-relations are
     added in a second save at their declared position (after the previous declared
     field or after `id` when first).
  5. `ValidationError` from `saveCollection` is converted to `ValueError` beginning
     `collection "<name>" (DSL declaration) failed validation: ...` with field errors
     re-keyed by field name rather than field index.
- **Collection already exists:**
  - Its `kind` must equal `spec.kind`; otherwise
    `ValueError("collection \"<name>\" exists with type \"<existing>\" but is declared
    as \"<spec.kind>\"")`.
  - It copies the existing collection and adds each declared field whose name is
    missing (with the declared options), then saves once if anything was added.
  - A declared field whose existing type differs raises
    `ValueError("collection \"<name>\": field \"<field>\" exists with type
    \"<existing>\" but is declared as \"<declared>\"")`.
  - Existing fields, their options, rules, indexes, timestamps setup and any UI edits
    are never changed or removed.
  - Running it twice changes nothing.

Relation target resolution errors at migration time:
`ValueError("collection \"<name>\": relation field \"<field>\" targets \"<target>\",
which does not exist")`.

## Compile-time errors

The `collection` macro reports errors with the collection/field/line context:

- Collection: unknown type (message lists `base or auth`), `view` unsupported
  (`view collections are not supported by the DSL (use untyped Record access)`),
  duplicate collection name.
- Fields: unknown kind (lists all 14 kinds), unknown option for that kind, option
  given twice, wrong literal type (message names the expected literal type), missing or
  extra positional argument (select values, relation target).
- Relations: identifier target not declared earlier, not self, and not `users` or
  `_superusers`.
- Names: duplicate field name, two field names that Nim treats as the same identifier,
  declaring `id`, declaring auth system fields (`email`, `emailVisibility`,
  `verified`, `password`, `tokenKey`) in an auth collection.
- Body lines other than field declarations or the supported collection options.

Compile with `-d:nimbaseDslDebug` to print the generated code for every declaration at
compile time.

## Typed hooks

Unless a declaration sets `hooks = false`, it also generates typed binders for the record hooks
of its collection. They are thin wrappers over the untyped `app.onRecord*` hooks (see
[Hooks reference](hooks.md)), bound with `tagged(<collection name>)`, so they run in the same
chain as untyped handlers and follow the same priority rules.

```nim
import std/strutils
import nimbase, nimbase/dsl

collection posts, base:
  title: text(required = true)
  slug:  text

let app = newApp()

app.onPostCreate(proc (e: PostEvent) =
  if e.post.slug.len == 0:
    e.post.slug = e.post.title.toLowerAscii.replace(" ", "-")
  e.next()                       # writes the change back, then continues the chain
  echo "saved as ", e.post.id)   # re-read after the chain: id, autodates, later handlers' changes

app.onPostCreateRequest(proc (e: PostRequestEvent) =
  if e.auth.isNil:
    raise forbiddenError("Log in to create posts.")
  e.next(), priority = -10)
```

### Generated names

For a type `Post` (collection `posts`):

| Generated | Description |
|---|---|
| `PostEvent` | `DslEvent[Post, RecordEvent]` |
| `PostErrorEvent` | `DslEvent[Post, RecordErrorEvent]` (after-error hooks) |
| `PostEnrichEvent` | `DslEvent[Post, RecordEnrichEvent]` |
| `PostRequestEvent` | `DslEvent[Post, RecordRequestEvent]` |
| `PostAuthRequestEvent` | `DslEvent[Post, RecordAuthRequestEvent]` (auth collections only) |
| `e.post` | the typed value, `var Post`: the type name with a lowercase first letter |
| `onPost<Hook>*(app: App, fn: proc (e: DslEvent[Post, E]), priority = 0, id = ""): string` | binds `fn` on `app.onRecord<Hook>`; returns the handler id (discardable) |

| `<Hook>` | Untyped hook | Event alias | After-hook (read-only) |
|---|---|---|---|
| `Validate` | `onRecordValidate` | `PostEvent` | no |
| `Create`, `CreateExecute` | `onRecordCreate`, `onRecordCreateExecute` | `PostEvent` | no |
| `AfterCreateSuccess` | `onRecordAfterCreateSuccess` | `PostEvent` | yes |
| `AfterCreateError` | `onRecordAfterCreateError` | `PostErrorEvent` | yes |
| `Update`, `UpdateExecute` | `onRecordUpdate`, `onRecordUpdateExecute` | `PostEvent` | no |
| `AfterUpdateSuccess` | `onRecordAfterUpdateSuccess` | `PostEvent` | yes |
| `AfterUpdateError` | `onRecordAfterUpdateError` | `PostErrorEvent` | yes |
| `Delete`, `DeleteExecute` | `onRecordDelete`, `onRecordDeleteExecute` | `PostEvent` | no |
| `AfterDeleteSuccess` | `onRecordAfterDeleteSuccess` | `PostEvent` | yes |
| `AfterDeleteError` | `onRecordAfterDeleteError` | `PostErrorEvent` | yes |
| `Enrich` | `onRecordEnrich` | `PostEnrichEvent` | no |
| `ViewRequest`, `CreateRequest`, `UpdateRequest`, `DeleteRequest` | `onRecord<X>Request` | `PostRequestEvent` | no |
| `AuthRequest` (auth collections) | `onRecordAuthRequest` | `PostAuthRequestEvent` | no |

Other accessors on every typed event:

| Accessor | Type | Description |
|---|---|---|
| `e.base` | the untyped event (`E`) | e.g. `e.base.json(...)` or `e.base.collection` in request hooks |
| `e.app` | `App` | |
| `e.record` | `Record` | the underlying record |
| `e.auth` | `Record` | the authenticated record in request hooks; `nil` for guests and in model hooks |
| `e.requestInfo` | `RequestInfo` | `nil` when the event has none |
| `e.error` | `ref Exception` | error events only |
| `e.next()` | | see below |

### Semantics

1. Before the handler runs, the record is converted with `to<Type>`; passwords read as `""`.
2. `e.next()` first writes the typed value back with `apply` if it changed (autodate fields are
   ignored, an empty password means unchanged), then continues the chain. Later handlers, typed
   or untyped, and the save itself see the change.
3. When `next()` returns, the typed value is re-read from the record, so it shows the id,
   autodates and whatever later handlers changed.
4. Changes made without calling `next()` are not written back (the chain stops anyway).
5. After-success and after-error hooks are read-only: the record is already saved, so changing
   the typed value and calling `next()` raises `ValueError`. After-success hooks of a save run
   deferred after the transaction commits; their errors are logged
   (`[nimbase] transaction completion callback failed: ...`) and the save stands.
6. Handler ids and priorities work as on untyped hooks: binding again with the same `id`
   replaces the handler, and `app.onRecordCreate.unbind(id)` removes a typed `onPostCreate`
   handler.

A type name whose accessor would clash with an event accessor (`base`, `app`, `record`, `error`,
`auth`, `requestInfo`, `next`) is a compile-time error; pick another type name with the third
argument (`collection things, base, Item:`) or set `hooks = false`.

## Limits and behavior notes

- Only `base` and `auth` collections; view collections stay untyped and use
  `Record`/`collectionFromJson`.
- The DSL describes the intended shape, not a live sync: UI edits are not reflected in
  the Nim type, and fields added in the UI remain accessible through untyped `Record`
  access on the same collection.
- `number` is always Nim `float`, even with `onlyInt = true`; on save the record
  validation still rejects decimals when `onlyInt` is set.
- Collection options (rules, indexes, `timestamps`) only apply when the collection is
  first created by this migration; changing them in a later declaration does not
  modify an existing collection, although the hash change registers and runs a new
  migration that does nothing to those options.
- `save` always uses the record layer's default validation (`validate = true`).
- Autodate fields are never written by `apply`; they are refreshed from the saved
  record.
- Typed hooks cover the record model hooks and the view/create/update/delete/auth request
  hooks. The list request, the auth-flow requests (OTP, password reset, verification, email
  change, OAuth2) and file downloads stay untyped.

## Complete example

```nim
import std/[json, options, strutils]
import nimbase, nimbase/dsl

collection posts, base:
  title:     text(required = true, max = 200)
  slug:      text
  views:     number(min = 0)
  tags:      select(["news", "tech", "life"], maxSelect = 2)
  published: bool
  cover:     file(maxSelect = 1)
  created:   autodate(onCreate = true)
  listRule = ""
  viewRule = ""

collection people, base, Person:
  name: text
  parent: relation(people)
  owner: relation(users)

collection members, auth:
  displayName: text(max = 100)

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-dsl"))
app.bootstrap()   # runs the generated DSL migrations

var post = Post(title: "Hello", tags: @["news"], published: true)
app.save(post)
echo post.id, " created=", $post.created

var found = app.findPost(post.id)
if found.isSome:
  var p = found.get()
  p.title = "Updated"
  app.save(p)

let list = app.findPosts(filter = "published = true", sort = "-created", limit = 10)
echo list.len

# Files: upload via save(uploads = ...), remove by clearing the field.
app.save(post, uploads = {
  "cover": @[UploadedFile(fieldName: "cover", filename: "cover.txt",
                          contentType: "text/plain", content: "hello")]
})
echo post.cover.len

# Password fields are write-only; empty means unchanged.
var member = Member(email: "m@example.com", password: "secret123", displayName: "M")
app.save(member)
doAssert member.password == ""
echo app.findMember(member.id).get().email

app.delete(post)
app.close()
```

## See also

- [Migrations](migrations.md)
- [Working with collections](collections.md)
- [Working with records](records.md)
- [Fields (all 14 types)](../concepts/fields.md)
- [Collections concept](../concepts/collections.md)
