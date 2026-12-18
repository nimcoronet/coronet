# Queued: typed-collections DSL (user request, 2026-12-18)

Status: QUEUED. Start only after the main porting work is done
(e2e parity work, S3 phase A + B per docs/S3-SPEC.md).

The user's request, verbatim:

> Now that the PocketBase port is done, add an optional typed-collections DSL for library users.
>
> Goal: a `collection` macro in a new module `src/nimbase/dsl.nim` (core stays macro-free; nothing in core/ or apis/ may depend on it). Example usage:
>
>     import nimbase, nimbase/dsl
>
>     collection posts, base:
>       title:     text(required = true, max = 200)
>       slug:      text
>       views:     number(min = 0)
>       published: bool
>       tags:      select(["news", "tech"], maxSelect = 3)
>       author:    relation(users, maxSelect = 1)
>       cover:     file(maxSelect = 1, thumbs = ["100x100"])
>       created:   autodate(onCreate = true)
>
> From each declaration, generate at compile time:
> 1. A Nim object `Post` with typed fields (text→string, number→float, bool→bool, select with maxSelect>1 → seq[string], relation → string id or seq[string], file → string or seq[string], date/autodate → PbDateTime, json → JsonNode) plus `id`.
> 2. `toPost(r: Record): Post` and `toRecord(p: Post, app: App): Record` / `apply(r: Record, p: Post)` that go through the existing record layer (same validation, hooks and normalization; no direct SQL).
> 3. Typed helpers: `app.findPost(id)`, `app.findPosts(filter = "", sort = "", limit, offset)`, `app.save(p: var Post)`, `app.delete(p)`.
> 4. A migration proc (registered with `registerMigration`) that creates the collection with exactly those fields/options if it doesn't exist, and adds missing fields if it does (never drops fields or data). The collection must look identical in the admin UI to one created there with the same options.
> 5. Compile-time errors with clear messages for unknown field types, bad options, and relations to undeclared collections, where detectable.
>
> Constraints:
> - Plan first: write docs/DSL-SPEC.md (syntax, type mapping, generated API, migration rules, limits), log the decision in docs/DECISIONS.md, then implement.
> - Keep the macro thin and readable; generated code should be inspectable (add a `-d:nimbaseDslDebug` that prints the expanded code).
> - Untyped Record access must keep working, including for collections created in the admin UI.
> - Tests: tests/test_dsl.nim (round-trips for every field type, validation errors surface as ValidationError, migration is idempotent, typed find/save/delete) and update examples/custom to use it, plus a README section.
> - Macros are subtle: the core macro should be written or closely reviewed by the lead (Claude), not delegated blindly; minions can do the tests, docs and example.
>
> Once this works, propose typed hooks (`onCreate(posts): ...` with a typed record) as the next step, but don't build them yet.
