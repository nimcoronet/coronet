# Typed collections DSL spec (`coronet/dsl`)

An optional module for library users. It declares a collection once in Nim and gets, at compile time:
- a typed object,
- conversions to and from `Record`,
- typed find/save/delete helpers,
- a migration that creates or extends the collection.

It is purely additive:
- `core/` and `apis/` never import it.
- Everything it generates goes through the normal record and collection layer, with the same validation, hooks and normalization.
- It never writes SQL.
- Untyped `Record` access keeps working for every collection, including DSL ones and ones made in the admin UI.

## Syntax

```nim
import coronet, coronet/dsl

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

collection people, base, Person:              # optional 3rd argument: the type name
  name: text
```

Each body line is one of:
- **A field:** `name: kind` or `name: kind(args)`. A bare kind (`slug: text`) is the same as
  `text()`. Use accent quotes for Nim keywords: `` `type`: text ``.
- **A collection option:** `option = value`. These apply only when the collection is created
  (see the migration rules below):
  - `listRule`, `viewRule`, `createRule`, `updateRule`, `deleteRule`: a string, or `nil` (locked,
    the default, the same as a new collection in the UI).
  - auth only: `authRule`, `manageRule`.
  - `indexes = ["CREATE INDEX ..."]`.
  - `timestamps = false`: don't add the default `created`/`updated` fields (see below).
  - `hooks = false`: don't generate typed hook binders (see "Typed hooks").

### Field kinds and options

Every kind also accepts `required`, `hidden`, `presentable` (bool) and `help` (string).

| Kind | Positional arg | Options | Nim type |
|---|---|---|---|
| `text` | | `min`, `max` (int), `pattern`, `autogeneratePattern` (string) | `string` |
| `email`, `url` | | `onlyDomains`, `exceptDomains` (string arrays) | `string` |
| `editor` | | `maxSize` (int), `convertURLs` (bool) | `string` |
| `number` | | `min`, `max` (number), `onlyInt` (bool) | `float` |
| `bool` | | | `bool` |
| `date` | | `min`, `max` (PB datetime strings) | `PbDateTime` |
| `autodate` | | `onCreate`, `onUpdate` (bool) | `PbDateTime` (read-only) |
| `select` | values array (required) | `maxSelect` (int) | `string`, or `seq[string]` if `maxSelect > 1` |
| `relation` | target collection (required) | `maxSelect`, `minSelect` (int), `cascadeDelete` (bool) | `string` id, or `seq[string]` if `maxSelect > 1` |
| `file` | | `maxSelect`, `maxSize` (int), `mimeTypes`, `thumbs` (string arrays), `protected` (bool) | `string` name, or `seq[string]` if `maxSelect > 1` |
| `json` | | `maxSize` (int) | `JsonNode` |
| `password` | | `min`, `max`, `cost` (int), `pattern` (string) | `string` (write-only, see below) |
| `geoPoint` | | | `GeoPoint` (`lon`, `lat: float`) |

Omitted options get the admin UI's defaults for a new field of that kind (`FIELD_DEFAULTS` in
`ui/src/pages/collections/editor/utils.js`): e.g. `select`/`relation`/`file` default to
`maxSelect = 1`, and a bare `autodate` is `onCreate = true`.

Option values must be literals: int, float, bool, string, or array literals of strings.

The relation target is written one of two ways:
- **An identifier** (`relation(users)`): it must be a collection declared earlier in the program with
  `collection`, a system collection (`users`, `_superusers`), or the collection itself
  (self-relation). Otherwise compilation fails.
- **A string literal** (`relation("teams")`): for collections created elsewhere (admin UI, other
  migrations). It is only checked at migration time.

## Generated API

For `collection posts, base:` the type name is `Post`: the name is camelized, singularized and
capitalized (`blog_posts` → `BlogPost`, `people` → `Person`), or the 3rd argument when given.

```nim
type Post* = object
  id*: string
  title*: string
  ...                                   # one field per declared field
  # auth collections also get: email*: string, emailVisibility*, verified*: bool,
  #   password*: string (write-only); tokenKey is never exposed.
  # When timestamps are added automatically: created*, updated*: PbDateTime

const postsCollection*: DslCollection   # the declaration as data (name, kind, fields JSON)

proc toPost*(r: Record): Post            # raises ValueError if r is from another collection
proc apply*(r: Record, p: Post)          # copies all writable fields into r
proc toRecord*(p: Post, app: App): Record   # a new record, or the stored one (by id) with p applied
proc findPost*(app: App, id: string): Option[Post]
proc findPosts*(app: App, filter = "", sort = "", limit = 0, offset = 0,
                params: JsonNode = nil): seq[Post]
proc save*(app: App, p: var Post)        # saveRecord + refresh p (id, autodates, normalized values)
proc delete*(app: App, p: Post)          # deleteRecord (hooks, cascades, files)
```

`findPosts` is `"find" & <collection name, camelized and capitalized>`. If that equals the
single-record name (a collection named in the singular), it is `find<Type>List` instead.

Field semantics:
- **`save` on a new record:** if `p.id` is empty, a new record is created with a generated id. If
  `p.id` is set but no record with that id exists, a record with that id is created.
- **`save` on an existing record:** every writable field is overwritten from the object.
- **Autodate fields** are never written.
- **Password:** an empty value means "unchanged". A non-empty value is set as the new plain password
  (it is hashed by the record layer) and cleared from the object after `save`. Reading a password
  always gives `""`.
- **Files:** the object holds file names. Removing a name and saving deletes that file (as the
  API's `field-` does). New uploads go through
  `save(app, p, uploads = {"cover": @[uploadedFile]})`, which calls `addNewFiles`.
- **Validation failures** raise the record layer's `ValidationError`, unchanged.

## Migration

Each `collection` declaration calls `registerMigration` at module init. The migration file name
is `0000000000_dsl_<NNN>_<name>_<hash>`:
- `NNN` is the declaration order across the program, so relation targets are created first.
- `hash` hashes the declaration, so changing a declaration produces a new migration that runs once
  on the next start.
- The `0000000000_` prefix runs DSL migrations before user migrations at the same stage.

There is no down migration. It never drops anything.

The migration calls `syncDslCollection(app, postsCollection)`, which is idempotent:
- **The collection does not exist:** it is built exactly as the admin UI builds a new collection.
  1. Start from the system fields of the type (`id`; plus the auth fields for auth collections),
     as `collectionFromJson` + normalization fill them in.
  2. Add the declared fields in order.
  3. Add `created` (`onCreate`) and `updated` (`onCreate` + `onUpdate`) autodate fields at the
     end, unless they are declared or `timestamps = false`.
  4. Apply the declared rules and indexes.
  5. Save through `collectionFromJson` + `saveCollection`, the same path as `POST /api/collections`.

  Relation targets given as names are resolved to ids. A self-relation uses the collection's own id.
- **The collection exists:**
  - Its type must match, or it raises a clear error.
  - Declared fields missing from it are added with the declared options, and the collection is
    saved once.
  - A field whose existing type differs from the declared one raises a clear error naming both
    types.
  - Existing fields, options, rules and indexes are never changed or removed (edits made in the UI
    win).
- Running it twice changes nothing.

## Typed hooks

Unless the declaration sets `hooks = false`, each collection also gets typed hook binders. For
`collection posts, base:`:

```nim
app.onPostCreate(proc (e: PostEvent) =
  if e.post.slug.len == 0:
    e.post.slug = e.post.title.toLowerAscii.replace(" ", "-")
  e.next()                       # writes the change back, then continues the chain
  echo "saved as ", e.post.id)   # re-read after the chain: id, autodates, other handlers' changes

app.onPostCreateRequest(proc (e: PostRequestEvent) =
  if e.auth.isNil: raise forbiddenError("login first")
  e.next(), priority = -10)
```

### Generated names

| Generated | Meaning |
|---|---|
| `PostEvent`, `PostErrorEvent`, `PostEnrichEvent`, `PostRequestEvent` (auth collections also `…AuthRequestEvent`) | Aliases of `DslEvent[Post, E]` for the untyped events `RecordEvent`, `RecordErrorEvent`, `RecordEnrichEvent`, `RecordRequestEvent`, `RecordAuthRequestEvent` |
| `e.post` | The typed value (`var Post`): the type name with a lowercase first letter |
| `onPost<Hook>(app, fn, priority = 0, id = ""): string` | Binds `fn` on `app.onRecord<Hook>` tagged with the collection name; returns the handler id (for `unbind`); `id` replaces a handler with the same id |

`<Hook>` is one of: `Validate`, `Create`, `CreateExecute`, `AfterCreateSuccess`,
`AfterCreateError`, `Update`, `UpdateExecute`, `AfterUpdateSuccess`, `AfterUpdateError`,
`Delete`, `DeleteExecute`, `AfterDeleteSuccess`, `AfterDeleteError`, `Enrich`, `ViewRequest`,
`CreateRequest`, `UpdateRequest`, `DeleteRequest`, plus `AuthRequest` for auth collections.

Other event accessors: `e.base` (the untyped event, e.g. for `e.base.json(...)` in request
hooks), `e.app`, `e.record` (the underlying `Record`), `e.auth` (request hooks; nil for guests and
for model hooks), `e.requestInfo`, and `e.error` on error events.

### Semantics

1. Before the handler runs, the record is converted with `toPost` (passwords read as `""`).
2. `e.next()` first writes the typed value back with `apply` if it changed (autodates are ignored,
   an empty password means unchanged), then continues the chain. Later handlers, typed or untyped,
   and the save itself see the change.
3. After `next()` returns, `e.post` is re-read from the record, so it shows the id, autodates and
   whatever later handlers changed.
4. Changes made without calling `next()` are not written back (the chain stops anyway).
5. After-success and after-error hooks are read-only: the record is already saved, so changing
   `e.post` and calling `next()` raises `ValueError`. Errors in deferred after-success hooks are
   logged by the transaction layer, like any other after-hook error.
6. Request hooks that run before a record exists (none today) pass through untouched.

A type name whose accessor would clash with an event accessor (`base`, `app`, `record`, `error`,
`auth`, `requestInfo`, `next`) is a compile-time error: pick another type name or set
`hooks = false`.

## Compile-time errors

The macro rejects, with a message naming the collection, field and line:
- **Collection:** an unknown collection type, or `view`, which is not supported.
- **Field kinds and options:**
  - an unknown field kind;
  - an unknown option for a kind, or an option value of the wrong literal type;
  - a missing or extra positional argument (select values, relation target).
- **Relations:** a relation to an identifier that isn't declared earlier and isn't a system
  collection.
- **Names:**
  - duplicate field names;
  - two names that Nim treats as the same identifier (`my_field` vs `myField`);
  - declaring `id`, or auth system fields (`email`, `emailVisibility`, `verified`, `password`,
    `tokenKey`) in an auth collection;
  - a non-literal option value.

`-d:coronetDslDebug` prints the code generated for every declaration at compile time.

## Limits

- Only `base` and `auth` collections. View collections stay untyped.
- The DSL describes the collection's intended shape. It is not a two-way sync: changes made in the
  UI are not reflected back into Nim types. Fields added in the UI are still available through
  `Record`.
- `number` is always `float`, even with `onlyInt`.
- Typed hooks cover record model hooks and the view/create/update/delete/auth request hooks;
  the list request, auth-flow requests (OTP, password reset, ...) and file download hooks stay
  untyped.
