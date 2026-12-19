import std/[unittest, os, json, options, strutils, tables]
import coronet/core/[types, app, collections, collections_db, records]

proc newModelApp(dir = "tmp/test_model_hooks"): App =
  removeDir(dir)
  result = newApp(AppConfig(dataDir: dir))
  result.bootstrap()

proc bindRecordModelLog(app: App, log: ref seq[string]) =
  app.onModelCreate.bindFn(proc (e: ModelEvent) =
    log[].add "modelCreate"
    e.next())
  app.onModelCreateExecute.bindFn(proc (e: ModelEvent) =
    log[].add "modelCreateExecute"
    e.next())
  app.onModelAfterCreateSuccess.bindFn(proc (e: ModelEvent) =
    log[].add "modelAfterCreateSuccess"
    e.next())
  app.onModelAfterCreateError.bindFn(proc (e: ModelErrorEvent) =
    log[].add "modelAfterCreateError"
    e.next())
  app.onModelUpdate.bindFn(proc (e: ModelEvent) =
    log[].add "modelUpdate"
    e.next())
  app.onModelUpdateExecute.bindFn(proc (e: ModelEvent) =
    log[].add "modelUpdateExecute"
    e.next())
  app.onModelAfterUpdateSuccess.bindFn(proc (e: ModelEvent) =
    log[].add "modelAfterUpdateSuccess"
    e.next())
  app.onModelAfterUpdateError.bindFn(proc (e: ModelErrorEvent) =
    log[].add "modelAfterUpdateError"
    e.next())
  app.onModelDelete.bindFn(proc (e: ModelEvent) =
    log[].add "modelDelete"
    e.next())
  app.onModelDeleteExecute.bindFn(proc (e: ModelEvent) =
    log[].add "modelDeleteExecute"
    e.next())
  app.onModelAfterDeleteSuccess.bindFn(proc (e: ModelEvent) =
    log[].add "modelAfterDeleteSuccess"
    e.next())
  app.onModelAfterDeleteError.bindFn(proc (e: ModelErrorEvent) =
    log[].add "modelAfterDeleteError"
    e.next())
  app.onModelValidate.bindFn(proc (e: ModelEvent) =
    log[].add "modelValidate"
    e.next())

  app.onRecordCreate.bindFn(proc (e: RecordEvent) =
    log[].add "recordCreate"
    e.next())
  app.onRecordCreateExecute.bindFn(proc (e: RecordEvent) =
    log[].add "recordCreateExecute"
    e.next())
  app.onRecordAfterCreateSuccess.bindFn(proc (e: RecordEvent) =
    log[].add "recordAfterCreateSuccess"
    e.next())
  app.onRecordAfterCreateError.bindFn(proc (e: RecordErrorEvent) =
    log[].add "recordAfterCreateError"
    e.next())
  app.onRecordUpdate.bindFn(proc (e: RecordEvent) =
    log[].add "recordUpdate"
    e.next())
  app.onRecordUpdateExecute.bindFn(proc (e: RecordEvent) =
    log[].add "recordUpdateExecute"
    e.next())
  app.onRecordAfterUpdateSuccess.bindFn(proc (e: RecordEvent) =
    log[].add "recordAfterUpdateSuccess"
    e.next())
  app.onRecordAfterUpdateError.bindFn(proc (e: RecordErrorEvent) =
    log[].add "recordAfterUpdateError"
    e.next())
  app.onRecordDelete.bindFn(proc (e: RecordEvent) =
    log[].add "recordDelete"
    e.next())
  app.onRecordDeleteExecute.bindFn(proc (e: RecordEvent) =
    log[].add "recordDeleteExecute"
    e.next())
  app.onRecordAfterDeleteSuccess.bindFn(proc (e: RecordEvent) =
    log[].add "recordAfterDeleteSuccess"
    e.next())
  app.onRecordAfterDeleteError.bindFn(proc (e: RecordErrorEvent) =
    log[].add "recordAfterDeleteError"
    e.next())
  app.onRecordValidate.bindFn(proc (e: RecordEvent) =
    log[].add "recordValidate"
    e.next())

proc bindCollectionModelLog(app: App, log: ref seq[string]) =
  app.onModelValidate.bindFn(proc (e: ModelEvent) =
    log[].add "modelValidate"
    e.next())
  app.onModelCreate.bindFn(proc (e: ModelEvent) =
    log[].add "modelCreate"
    e.next())
  app.onModelCreateExecute.bindFn(proc (e: ModelEvent) =
    log[].add "modelCreateExecute"
    e.next())
  app.onModelAfterCreateSuccess.bindFn(proc (e: ModelEvent) =
    log[].add "modelAfterCreateSuccess"
    e.next())
  app.onModelAfterCreateError.bindFn(proc (e: ModelErrorEvent) =
    log[].add "modelAfterCreateError"
    e.next())
  app.onModelUpdate.bindFn(proc (e: ModelEvent) =
    log[].add "modelUpdate"
    e.next())
  app.onModelUpdateExecute.bindFn(proc (e: ModelEvent) =
    log[].add "modelUpdateExecute"
    e.next())
  app.onModelAfterUpdateSuccess.bindFn(proc (e: ModelEvent) =
    log[].add "modelAfterUpdateSuccess"
    e.next())
  app.onModelAfterUpdateError.bindFn(proc (e: ModelErrorEvent) =
    log[].add "modelAfterUpdateError"
    e.next())
  app.onModelDelete.bindFn(proc (e: ModelEvent) =
    log[].add "modelDelete"
    e.next())
  app.onModelDeleteExecute.bindFn(proc (e: ModelEvent) =
    log[].add "modelDeleteExecute"
    e.next())
  app.onModelAfterDeleteSuccess.bindFn(proc (e: ModelEvent) =
    log[].add "modelAfterDeleteSuccess"
    e.next())
  app.onModelAfterDeleteError.bindFn(proc (e: ModelErrorEvent) =
    log[].add "modelAfterDeleteError"
    e.next())
  app.onCollectionValidate.bindFn(proc (e: CollectionEvent) =
    log[].add "collectionValidate"
    e.next())
  app.onCollectionCreate.bindFn(proc (e: CollectionEvent) =
    log[].add "collectionCreate"
    e.next())
  app.onCollectionAfterCreateSuccess.bindFn(proc (e: CollectionEvent) =
    log[].add "collectionAfterCreateSuccess"
    e.next())
  app.onCollectionUpdate.bindFn(proc (e: CollectionEvent) =
    log[].add "collectionUpdate"
    e.next())
  app.onCollectionAfterUpdateSuccess.bindFn(proc (e: CollectionEvent) =
    log[].add "collectionAfterUpdateSuccess"
    e.next())
  app.onCollectionDelete.bindFn(proc (e: CollectionEvent) =
    log[].add "collectionDelete"
    e.next())
  app.onCollectionAfterDeleteSuccess.bindFn(proc (e: CollectionEvent) =
    log[].add "collectionAfterDeleteSuccess"
    e.next())

proc makePosts(app: App): Collection =
  result = newCollection(CollectionTypeBase, "posts")
  result.fields.add TextField(name: "title", required: true)
  result.fields.add TextField(name: "slug")
  result.fields.add TextField(name: "extra")
  result.indexes.add "CREATE UNIQUE INDEX `idx_posts_slug` ON `posts` (`slug`)"
  app.saveCollection(result)

proc makePost(app: App, c: Collection, title, slug: string): Record =
  result = newRecord(c)
  result.set("title", newJString(title))
  result.set("slug", newJString(slug))
  app.saveRecord(result)

suite "generic model hooks":
  const dir = "tmp/test_model_hooks"
  var app: App

  setup:
    app = newModelApp(dir)

  teardown:
    if not app.isNil:
      app.close()
    removeDir(dir)

  test "record create/update/delete order on success":
    let posts = makePosts(app)
    let log = new(seq[string])
    bindRecordModelLog(app, log)

    let r = newRecord(posts)
    r.set("title", newJString("hello"))
    r.set("slug", newJString("hello"))
    app.saveRecord(r)
    check log[] == @[
      "modelCreate", "recordCreate", "modelValidate", "recordValidate",
      "modelCreateExecute", "recordCreateExecute",
      "modelAfterCreateSuccess", "recordAfterCreateSuccess"]

    log[].setLen(0)
    r.set("title", newJString("hello 2"))
    app.saveRecord(r)
    check log[] == @[
      "modelUpdate", "recordUpdate", "modelValidate", "recordValidate",
      "modelUpdateExecute", "recordUpdateExecute",
      "modelAfterUpdateSuccess", "recordAfterUpdateSuccess"]

    log[].setLen(0)
    app.deleteRecord(r)
    check log[] == @[
      "modelDelete", "recordDelete", "modelDeleteExecute",
      "recordDeleteExecute",
      "modelAfterDeleteSuccess", "recordAfterDeleteSuccess"]
    check app.countRecords(posts) == 0

  test "record create/update failure order (validation and execute errors)":
    let posts = makePosts(app)
    let log = new(seq[string])
    bindRecordModelLog(app, log)

    var sawErr = false
    discard app.onModelAfterCreateError.bindFn(proc (e: ModelErrorEvent) =
      check e.model.kind == mkRecord
      check not e.model.record.isNil
      check not e.error.isNil
      check e.error of ValidationError
      sawErr = true
      e.next())

    # validation error: required title missing
    let bad = newRecord(posts)
    bad.set("slug", newJString("bad"))
    expect ValidationError:
      app.saveRecord(bad)
    check log[] == @[
      "modelCreate", "recordCreate", "modelValidate", "recordValidate",
      "modelAfterCreateError", "recordAfterCreateError"]
    check sawErr
    check app.countRecords(posts) == 0

    # execute error: unique slug violation during INSERT
    log[].setLen(0)
    discard makePost(app, posts, "first", "dup")
    log[].setLen(0)
    let dup = newRecord(posts)
    dup.set("title", newJString("second"))
    dup.set("slug", newJString("dup"))
    expect ValidationError:
      app.saveRecord(dup)
    check log[] == @[
      "modelCreate", "recordCreate", "modelValidate", "recordValidate",
      "modelCreateExecute", "recordCreateExecute",
      "modelAfterCreateError", "recordAfterCreateError"]

    # update validation error
    let ok = app.findFirstRecordByData(posts.name, "slug", newJString("dup"))
    check not ok.isNil
    log[].setLen(0)
    ok.set("title", newJString(""))
    expect ValidationError:
      app.saveRecord(ok)
    check log[] == @[
      "modelUpdate", "recordUpdate", "modelValidate", "recordValidate",
      "modelAfterUpdateError", "recordAfterUpdateError"]

    # update execute error (duplicate slug)
    let other = makePost(app, posts, "other", "other")
    log[].setLen(0)
    other.set("slug", newJString("dup"))
    expect ValidationError:
      app.saveRecord(other)
    check log[] == @[
      "modelUpdate", "recordUpdate", "modelValidate", "recordValidate",
      "modelUpdateExecute", "recordUpdateExecute",
      "modelAfterUpdateError", "recordAfterUpdateError"]

    # delete error on an unsaved record (existence check after record delete hook)
    log[].setLen(0)
    let fresh = newRecord(posts)
    expect ValueError:
      app.deleteRecord(fresh)
    check log[] == @[
      "modelDelete", "recordDelete",
      "modelAfterDeleteError", "recordAfterDeleteError"]

  test "collection create/update/delete order on success":
    let log = new(seq[string])
    bindCollectionModelLog(app, log)

    let c = newCollection(CollectionTypeBase, "notes")
    c.fields.add TextField(name: "title")
    app.saveCollection(c)
    check log[] == @[
      "modelValidate", "collectionValidate",
      "modelCreate", "collectionCreate", "modelCreateExecute",
      "modelAfterCreateSuccess", "collectionAfterCreateSuccess"]

    log[].setLen(0)
    c.fields.add TextField(name: "body")
    app.saveCollection(c)
    check log[] == @[
      "modelValidate", "collectionValidate",
      "modelUpdate", "collectionUpdate", "modelUpdateExecute",
      "modelAfterUpdateSuccess", "collectionAfterUpdateSuccess"]

    log[].setLen(0)
    app.deleteCollection(c)
    check log[] == @[
      "modelDelete", "collectionDelete", "modelDeleteExecute",
      "modelAfterDeleteSuccess", "collectionAfterDeleteSuccess"]

  test "collection failure order (validation and delete execute errors)":
    let log = new(seq[string])
    bindCollectionModelLog(app, log)
    var sawErr = false
    discard app.onModelAfterCreateError.bindFn(proc (e: ModelErrorEvent) =
      check e.model.kind == mkCollection
      check not e.model.collection.isNil
      check not e.error.isNil
      sawErr = true
      e.next())

    let existing = newCollection(CollectionTypeBase, "dup_coll")
    app.saveCollection(existing)
    log[].setLen(0)
    let bad = newCollection(CollectionTypeBase, "dup_coll")
    expect ValidationError:
      app.saveCollection(bad)
    check log[] == @[
      "modelValidate", "collectionValidate", "modelAfterCreateError"]
    check sawErr

    # update validation error: rename to existing collection's name
    let second = newCollection(CollectionTypeBase, "other_coll")
    app.saveCollection(second)
    log[].setLen(0)
    second.name = "dup_coll"
    expect ValidationError:
      app.saveCollection(second)
    check log[] == @[
      "modelValidate", "collectionValidate", "modelAfterUpdateError"]

    # delete execute error: view dependency fails inside doDelete
    let source = newCollection(CollectionTypeBase, "source")
    source.fields.add TextField(name: "title")
    app.saveCollection(source)
    let view = newCollection(CollectionTypeView, "source_view")
    view.viewQuery = "select id, title from source"
    app.saveCollection(view)
    log[].setLen(0)
    expect ValueError:
      app.deleteCollection(source)
    check log[] == @[
      "modelDelete", "collectionDelete", "modelDeleteExecute",
      "modelAfterDeleteError"]

  test "tagged model hooks by collection name, id and _collections":
    let posts = makePosts(app)
    let other = newCollection(CollectionTypeBase, "other")
    other.fields.add TextField(name: "title")
    app.saveCollection(other)
    let log = new(seq[string])

    discard app.onModelCreate.tagged("posts").bindFn(proc (e: ModelEvent) =
      log[].add "postsByName"
      e.next())
    discard app.onModelCreate.tagged(posts.id).bindFn(proc (e: ModelEvent) =
      log[].add "postsById"
      e.next())
    discard app.onModelCreate.tagged("other").bindFn(proc (e: ModelEvent) =
      log[].add "other"
      e.next())
    discard app.onModelCreate.tagged("_collections").bindFn(proc (e: ModelEvent) =
      log[].add "collections"
      e.next())

    var seenTags: seq[string]
    discard app.onModelCreate.bindFn(proc (e: ModelEvent) =
      if e.model.kind == mkRecord and e.model.record.collection.name == "posts":
        seenTags = tags(e)
      e.next())

    discard makePost(app, posts, "a", "a")
    check log[] == @["postsByName", "postsById"]
    check seenTags == @[posts.id, "posts"]

    log[].setLen(0)
    discard makePost(app, other, "b", "b")
    check log[] == @["other"]

    log[].setLen(0)
    let extra = newCollection(CollectionTypeBase, "extra")
    extra.fields.add TextField(name: "title")
    app.saveCollection(extra)
    check log[] == @["collections"]

  test "a model handler that does not call next stops the chain and prevents insert":
    let posts = makePosts(app)
    let log = new(seq[string])
    discard app.onModelCreate.bindFn(proc (e: ModelEvent) =
      log[].add "stopCreate")
    let r = newRecord(posts)
    r.set("title", newJString("blocked"))
    r.set("slug", newJString("blocked"))
    app.saveRecord(r)
    check log[] == @["stopCreate"]
    check app.countRecords(posts) == 0

    # also a createExecute handler can skip the actual write
    app.onModelCreate.unbindAll()
    log[].setLen(0)
    discard app.onModelCreateExecute.bindFn(proc (e: ModelEvent) =
      log[].add "stopExecute")
    let r2 = newRecord(posts)
    r2.set("title", newJString("blocked2"))
    r2.set("slug", newJString("blocked2"))
    app.saveRecord(r2)
    check log[] == @["stopExecute"]
    check app.countRecords(posts) == 0

  test "mutations through model events persist":
    let posts = makePosts(app)
    discard app.onModelCreate.bindFn(proc (e: ModelEvent) =
      if e.model.kind == mkRecord:
        e.model.record.set("title", newJString("from model create"))
      e.next())
    discard app.onModelUpdate.bindFn(proc (e: ModelEvent) =
      if e.model.kind == mkRecord:
        e.model.record.set("title", newJString("from model update"))
      e.next())

    let r = newRecord(posts)
    r.set("title", newJString("original"))
    r.set("slug", newJString("mut"))
    app.saveRecord(r)
    let loaded = app.findRecordById(posts.name, r.id)
    check not loaded.isNil
    check loaded.getString("title") == "from model create"

    loaded.set("title", newJString("client update"))
    app.saveRecord(loaded)
    let loaded2 = app.findRecordById(posts.name, r.id)
    check loaded2.getString("title") == "from model update"

  test "SaveNoValidate fires create/update model hooks but not validate":
    let posts = makePosts(app)
    let log = new(seq[string])
    bindRecordModelLog(app, log)

    let r = newRecord(posts)
    r.set("slug", newJString("novalidate"))
    app.saveRecord(r, validate = false)
    check r.id.len > 0
    check log[] == @[
      "modelCreate", "recordCreate", "modelCreateExecute",
      "recordCreateExecute", "modelAfterCreateSuccess",
      "recordAfterCreateSuccess"]

    log[].setLen(0)
    r.set("title", newJString("now set"))
    app.saveRecord(r, validate = false)
    check log[] == @[
      "modelUpdate", "recordUpdate", "modelUpdateExecute",
      "recordUpdateExecute", "modelAfterUpdateSuccess",
      "recordAfterUpdateSuccess"]

  test "cascade deletes and relation cleanup fire model hooks":
    let posts = makePosts(app)
    let comments = newCollection(CollectionTypeBase, "comments")
    comments.fields.add TextField(name: "body")
    comments.fields.add RelationField(name: "post", collectionId: posts.id,
      maxSelect: 1, cascadeDelete: true)
    app.saveCollection(comments)
    let notes = newCollection(CollectionTypeBase, "notes")
    notes.fields.add TextField(name: "body")
    notes.fields.add RelationField(name: "post", collectionId: posts.id,
      maxSelect: 1, cascadeDelete: false)
    app.saveCollection(notes)

    let post = makePost(app, posts, "target", "target")
    let comment = newRecord(comments)
    comment.set("body", newJString("c"))
    comment.set("post", newJString(post.id))
    app.saveRecord(comment)
    let note = newRecord(notes)
    note.set("body", newJString("n"))
    note.set("post", newJString(post.id))
    app.saveRecord(note)

    let log = new(seq[string])
    discard app.onModelDelete.bindFn(proc (e: ModelEvent) =
      log[].add "delete:" & e.model.record.collection.name
      e.next())
    discard app.onModelUpdate.bindFn(proc (e: ModelEvent) =
      log[].add "update:" & e.model.record.collection.name
      e.next())

    app.deleteRecord(post)
    check "delete:posts" in log[]
    check "delete:comments" in log[]
    check "update:notes" in log[]
    check app.findRecordById(comments.name, comment.id).isNil
    check app.findRecordById(notes.name, note.id).getString("post") == ""

  test "no model handlers: saves and deletes behave unchanged":
    for h in [app.onModelValidate, app.onModelCreate, app.onModelCreateExecute,
              app.onModelAfterCreateSuccess, app.onModelUpdate,
              app.onModelUpdateExecute, app.onModelAfterUpdateSuccess,
              app.onModelDelete, app.onModelDeleteExecute,
              app.onModelAfterDeleteSuccess]:
      check h.len == 0

    let posts = makePosts(app)
    let r = makePost(app, posts, "plain", "plain")
    check r.id.len > 0
    let loaded = app.findRecordById(posts.name, r.id)
    check not loaded.isNil
    check loaded.getString("title") == "plain"
    loaded.set("title", newJString("changed"))
    app.saveRecord(loaded)
    check app.findRecordById(posts.name, r.id).getString("title") == "changed"
    app.deleteRecord(loaded)
    check app.findRecordById(posts.name, r.id).isNil
    check app.countRecords(posts) == 0
