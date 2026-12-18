import std/[unittest, os, json, strutils, tables]
import nimbase/core/[types, app, collections, collections_db, records, fields, expand]

proc newTestApp(): App =
  let dir = "tmp/test_expand"
  removeDir(dir)
  result = newApp(AppConfig(dataDir: dir))
  result.bootstrap()

proc addText(c: Collection, name: string, required = false): TextField =
  result = TextField(id: "text_" & name, name: name, required: required)
  c.fields.add result

proc addRel(c: Collection, name, targetId: string, maxSelect = 1): RelationField =
  result = RelationField(id: "rel_" & name, name: name, collectionId: targetId,
                         maxSelect: maxSelect)
  c.fields.add result

suite "core/expand":
  var app: App
  var authors, books, profiles: Collection
  var mentor, author, book1, book2, profile: Record

  setup:
    app = newTestApp()
    authors = newCollection(CollectionTypeBase, "authors")
    discard addText(authors, "name")
    saveCollection(app, authors)
    authors = app.findCollection("authors")
    discard addRel(authors, "mentor", authors.id, 1)
    saveCollection(app, authors)
    authors = app.findCollection("authors")

    books = newCollection(CollectionTypeBase, "books")
    discard addText(books, "title")
    discard addRel(books, "author", authors.id, 1)
    saveCollection(app, books)
    books = app.findCollection("books")

    profiles = newCollection(CollectionTypeBase, "profiles")
    discard addText(profiles, "bio")
    discard addRel(profiles, "author", authors.id, 1)
    profiles.indexes.add "CREATE UNIQUE INDEX `idx_profiles_author_unique` ON `profiles` (`author`) WHERE `author` != ''"
    saveCollection(app, profiles)
    profiles = app.findCollection("profiles")

    mentor = newRecord(authors)
    mentor.set("name", %"Mentor")
    saveRecord(app, mentor)

    author = newRecord(authors)
    author.set("name", %"Alice")
    author.set("mentor", %mentor.id)
    saveRecord(app, author)

    book1 = newRecord(books)
    book1.set("title", %"Book One")
    book1.set("author", %author.id)
    saveRecord(app, book1)

    book2 = newRecord(books)
    book2.set("title", %"Book Two")
    book2.set("author", %author.id)
    saveRecord(app, book2)

    profile = newRecord(profiles)
    profile.set("bio", %"Bio")
    profile.set("author", %author.id)
    saveRecord(app, profile)

  teardown:
    app.close()
    removeDir("tmp/test_expand")

  test "normalizeExpands":
    check normalizeExpands(@["a.b.c", "a.b", "   test  ", "  ", "test"]) ==
      @["a.b.c", "test"]
    check normalizeExpands(@[".foo.", "bar..baz", ""]) == @["foo", "bar..baz"]
    check normalizeExpands(@["self_rel_many.", "self_rel_many"]) ==
      @["self_rel_many"]

  test "direct relation nested expansion":
    let recs = @[book1, book2]
    let failed = expandRecords(app, recs, @["author.mentor"])
    check failed.len == 0
    check not book1.expand.isNil
    check book1.expand.hasKey("author")
    check book1.expand["author"]["id"].getStr == author.id
    check book1.expand["author"]["name"].getStr == "Alice"
    check book1.expand["author"].hasKey("expand")
    check book1.expand["author"]["expand"]["mentor"]["id"].getStr == mentor.id
    check book1.expand["author"]["expand"]["mentor"]["name"].getStr == "Mentor"
    let j = recordJson(book1)
    check j.hasKey("expand")
    check j["expand"]["author"]["id"].getStr == author.id

  test "back-relations multiple and single unique":
    let f1 = expandRecords(app, @[author], @["books_via_author"])
    check f1.len == 0
    check author.expand.hasKey("books_via_author")
    check author.expand["books_via_author"].kind == JArray
    check author.expand["books_via_author"].len == 2
    var titles: seq[string] = @[]
    for item in author.expand["books_via_author"].elems:
      titles.add item["title"].getStr
    check "Book One" in titles and "Book Two" in titles

    let f2 = expandRecords(app, @[author], @["profiles_via_author"])
    check f2.len == 0
    check author.expand.hasKey("profiles_via_author")
    check author.expand["profiles_via_author"].kind == JObject
    check author.expand["profiles_via_author"]["id"].getStr == profile.id

    # old deprecated syntax is accepted too
    let f3 = expandRecords(app, @[author], @["books(author)"])
    check f3.len == 0

  test "valid expand with no related records initializes empty expand map":
    let emptyAuthor = newRecord(authors)
    emptyAuthor.set("name", %"Nobody")
    saveRecord(app, emptyAuthor)
    let failed = expandRecords(app, @[emptyAuthor], @["books_via_author"])
    check failed.len == 0
    check not emptyAuthor.expand.isNil
    check emptyAuthor.expand.kind == JObject and emptyAuthor.expand.len == 0
    let j = recordJson(emptyAuthor)
    check j.hasKey("expand")
    check j["expand"].kind == JObject and j["expand"].len == 0

  test "invalid relation fields and fetch errors":
    var failed = expandRecords(app, @[book1], @["missing"])
    check failed.len == 1 and failed.hasKey("missing")

    failed = expandRecords(app, @[book1], @["title"])
    check failed.len == 1 and failed.hasKey("title")

    failed = expandRecords(app, @[book1], @["author.nope"])
    check failed.len == 1 and failed.hasKey("author.nope")

    let errFetch = proc (relField: RelationField, ids: seq[string]): seq[Record] =
      discard relField
      discard ids
      raise newException(ValueError, "test boom")
    failed = expandRecords(app, @[book1], @["author"], errFetch)
    check failed.len == 1
    check failed["author"].contains("test boom")

  test "max nested relation depth is 6":
    # build a mentor chain of 8 authors
    var prev = mentor
    for i in 0 ..< 8:
      let n = newRecord(authors)
      n.set("name", %("Chain" & $i))
      n.set("mentor", %prev.id)
      saveRecord(app, n)
      prev = n
    var pathParts: seq[string] = @[]
    for i in 0 ..< 12:
      pathParts.add "mentor"
    let path = pathParts.join(".")
    let failed = expandRecords(app, @[prev], @[path])
    check failed.len == 0
    var depth = 0
    var cur: JsonNode = recordJson(prev)
    while cur.hasKey("expand") and cur["expand"].kind == JObject:
      let exp = cur["expand"]
      if not exp.hasKey("mentor"): break
      inc depth
      cur = exp["mentor"]
    check depth == 6
