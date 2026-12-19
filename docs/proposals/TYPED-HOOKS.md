# Proposal: typed hooks for DSL collections (not built)

Status: BUILT (2026-12-18). The spec is the "Typed hooks" section of `docs/DSL-SPEC.md`; this file is kept as the design record. Changes from the proposal: after-hook changes raise `ValueError` in all builds (logged for deferred after-success hooks) instead of a debug-only assertion; the list-request and auth-flow request hooks stay untyped.

## Problem

Hooks on DSL collections are still untyped:

```nim
app.onRecordCreate.tagged("posts").bindFn(proc (e: RecordEvent) =
  if e.record.getString("slug").len == 0:
    e.record.set("slug", %e.record.getString("title").toLowerAscii)
  e.next())
```

This loses everything the DSL gives: field names are unchecked strings, values are `JsonNode`, and
a typo in `"posts"` silently binds to nothing.

## Proposed API

The `collection` macro also generates per-collection hook binders, one for each record hook in
PocketBase:

```nim
app.onPostCreate(proc (e: PostEvent) =
  if e.post.slug.len == 0:
    e.post.slug = e.post.title.toLowerAscii.replace(" ", "-")
  e.next())

app.onPostAfterCreateSuccess(proc (e: PostEvent) =
  echo "new post ", e.post.id)               # after-hooks: read-only snapshot

app.onPostCreateRequest(proc (e: PostRequestEvent) =
  if e.auth.isNil: raise forbiddenError("login first")
  e.next())
```

The generated pieces:
- **Event types:**
  - `PostEvent`: wraps the `RecordEvent`. Has `post: Post`, the underlying `record`, `app` and
    `next()`.
  - `PostRequestEvent`: the same for request hooks. Also has `auth`, `requestInfo` and the response
    helpers.
- **Binders:** `onPost{Create, Update, Delete, Validate, Enrich}`, the `…Execute` variants, the
  `…AfterXSuccess`/`…AfterXError` variants, and the `…Request` variants. Each one is a thin
  `bindFn` on the existing hook, tagged with the collection name. No new hook machinery is needed.

Semantics:
1. **Before the handler:** `e.post = toPost(e.record)`.
2. **On `next()`:** if the handler changed `e.post` (compared with the snapshot), the changes are
   applied to the record with `apply(e.record, e.post)` before the chain continues. Handlers that
   only read never write.
3. **After-success/error hooks:** the record is already saved, so changes to `e.post` are ignored.
   A debug build asserts that they weren't made.
4. **Passwords:** stay write-only. Setting `e.post.password` inside `onPostCreate` sets a new
   password, as `save` does.
5. **Priority, ids and unbinding:** work as now. The binders return the handler id and accept a
   priority.

## Alternatives considered

- **A block DSL** (`onCreate(posts): post.slug = ...` with an injected `post`). It's shorter, but
  it hides the event and `next()`, makes stopping the chain or raising errors awkward, and needs a
  macro per hook kind. The proc form above matches the existing untyped hooks one-to-one, so
  existing docs and habits carry over.
- **A generic `app.on[Post](create, …)`.** Needs a type-to-collection registry and generics over
  events. That's more compile-time machinery for little gain over generated names.

## Cost and risks

- **Code size:** about 20 small generated procs per collection, roughly the same amount as the
  current DSL output. They'll be visible with `-d:coronetDslDebug`.
- **Runtime:** one `toPost` per hook invocation, plus an object compare on `next()`. This is
  negligible next to validation and SQL.
- **Main risk: write-back on `next()`.** It must run before later handlers and before the final
  save step. That needs a test with two chained typed hooks plus one untyped hook, all modifying
  fields.

## Recommendation

Build the proc form. Generate it from the `collection` macro behind an opt-out
(`hooks = false`), and test the write-back ordering, after-hook immutability and request hooks
with auth.
