import std/unittest
import nimbase/tools/hook
import nimbase/tools/router

type
  Ev = ref object of HookEvent
    calls: string
    value: int

proc noopStr(e: string) =
  discard

proc actStr(e: string) =
  discard

proc mkMw(id: string, pri: int): Middleware[string] =
  Middleware[string](id: id, priority: pri, fn: noopStr)

proc mwIds[T](mws: seq[Middleware[T]]): seq[string] =
  result = @[]
  for mw in mws:
    result.add mw.id

proc hasId[T](mws: seq[Middleware[T]], id: string): bool =
  for mw in mws:
    if mw.id == id:
      return true
  false

proc paramValue(m: MatchResult[string], key: string): string =
  for (k, v) in m.params:
    if k == key:
      return v
  ""

suite "router":
  test "route registration helpers and fields":
    let r = newRouter[string]()
    let g = r.group("/api")
    let rg = g.get("/a", actStr)
    check rg.httpMethod == "GET"
    check rg.pattern == "/a"
    check rg.middlewares.len == 0
    check rg.excludedMiddlewares.len == 0
    check g.post("/b", actStr).httpMethod == "POST"
    check g.patch("/c", actStr).httpMethod == "PATCH"
    check g.put("/d", actStr).httpMethod == "PUT"
    check g.delete("/e", actStr).httpMethod == "DELETE"
    check g.any("/f", actStr).httpMethod == ""
    check g.route("SEARCH", "/s", actStr).httpMethod == "SEARCH"
    check g.route("SEARCH", "/s", actStr).pattern == "/s"

  test "static beats param beats wildcard regardless of registration order":
    let r = newRouter[string]()
    let wild = r.get("/a/{rest...}", actStr)
    let param = r.get("/a/{id}", actStr)
    let stat = r.get("/a/b", actStr)

    let mStat = r.match("GET", "/a/b")
    check mStat.found
    check mStat.route == stat
    check mStat.params.len == 0

    let mParam = r.match("GET", "/a/xyz")
    check mParam.found
    check mParam.route == param
    check mParam.params == @[("id", "xyz")]

    let mWild = r.match("GET", "/a/xyz/more")
    check mWild.found
    check mWild.route == wild
    check mWild.params == @[("rest", "xyz/more")]

  test "lexicographic specificity across segments":
    let r = newRouter[string]()
    let r1 = r.get("/a/{x}/c", actStr)
    let r2 = r.get("/a/b/{y}", actStr)
    let m = r.match("GET", "/a/b/c")
    check m.found
    check m.route == r2
    check m.params == @[("y", "c")]
    discard r1

  test "param one segment, trailing slash ignored, URL-decoded no plus":
    let r = newRouter[string]()
    let rt = r.get("/users/{id}", actStr)
    let m = r.match("GET", "/users/42")
    check m.found and m.route == rt
    check m.params == @[("id", "42")]

    check not r.match("GET", "/users").found
    check not r.match("GET", "/users/42/extra").found

    let mSlash = r.match("GET", "/users/42/")
    check mSlash.found and mSlash.route == rt
    check mSlash.params == @[("id", "42")]

    let mSpace = r.match("GET", "/users/hello%20world")
    check mSpace.found and paramValue(mSpace, "id") == "hello world"
    let mPlus = r.match("GET", "/users/a+b")
    check mPlus.found and paramValue(mPlus, "id") == "a+b"
    let mEncSlash = r.match("GET", "/users/a%2Fb")
    check mEncSlash.found and paramValue(mEncSlash, "id") == "a/b"

  test "wildcard matches remainder and may be empty":
    let r = newRouter[string]()
    let rt = r.get("/files/{path...}", actStr)
    let empty1 = r.match("GET", "/files")
    check empty1.found and empty1.route == rt
    check empty1.params == @[("path", "")]
    let empty2 = r.match("GET", "/files/")
    check empty2.found and empty2.route == rt
    check empty2.params == @[("path", "")]
    let deep = r.match("GET", "/files/a/b/c")
    check deep.found and deep.route == rt
    check deep.params == @[("path", "a/b/c")]
    let decoded = r.match("GET", "/files/a%20b/c+d")
    check decoded.found
    check decoded.params == @[("path", "a b/c+d")]

  test "wildcard must be last":
    let r = newRouter[string]()
    expect ValueError:
      discard r.get("/bad/{rest...}/tail", actStr)
    expect ValueError:
      discard r.route("GET", "/bad/{rest...}/tail2", actStr)

  test "method matching, HEAD matches GET, methodMismatch":
    let r = newRouter[string]()
    let onlyGet = r.get("/only-get", actStr)
    let bothGet = r.get("/both", actStr)
    let bothPost = r.post("/both", actStr)
    let anyRt = r.any("/any", actStr)

    let m1 = r.match("POST", "/only-get")
    check not m1.found and m1.methodMismatch and m1.route.isNil

    let m2 = r.match("GET", "/missing")
    check not m2.found and not m2.methodMismatch

    let m3 = r.match("GET", "/only-get")
    check m3.found and m3.route == onlyGet and not m3.methodMismatch

    let mHead = r.match("HEAD", "/only-get")
    check mHead.found and mHead.route == onlyGet

    check r.match("GET", "/both").route == bothGet
    check r.match("POST", "/both").route == bothPost
    let mWrong = r.match("DELETE", "/both")
    check not mWrong.found and mWrong.methodMismatch

    for meth in ["GET", "POST", "PUT", "DELETE", "PATCH", "OPTIONS"]:
      let ma = r.match(meth, "/any")
      check ma.found and ma.route == anyRt

  test "group prefixes compose":
    let r = newRouter[string]()
    let api = r.group("/api")
    let v1 = api.group("/v1")
    let rt = v1.get("/items/{id}", actStr)
    let m = r.match("GET", "/api/v1/items/7")
    check m.found and m.route == rt
    check m.params == @[("id", "7")]

    let g1 = r.group("/api2/")
    let rt2 = g1.post("ping", actStr)
    let m2 = r.match("POST", "/api2/ping")
    check m2.found and m2.route == rt2

  test "root path and empty path":
    let r = newRouter[string]()
    let root = r.get("/", actStr)
    let m = r.match("GET", "/")
    check m.found and m.route == root and m.params.len == 0
    check r.match("GET", "").found

  test "middlewares flatten outer->inner->route stable priority sort":
    let r = newRouter[string]()
    r.bindMw(mkMw("root1", 1))
    r.bindMw(mkMw("root2", 0))
    let ga = r.group("/a")
    ga.bindMw(mkMw("ga1", 2))
    let ga2 = ga.bindMw(mkMw("ga2", 0))
    check ga2 == ga
    let gb = ga.group("/b")
    gb.bindMw(mkMw("gb1", 1))
    gb.bindMw(mkMw("gb2", 0))
    let rt = gb.get("/x", actStr)
    rt.bindMw(mkMw("route1", 0))
    let rt2 = rt.bindMw(mkMw("route2", 2))
    check rt2 == rt
    rt.bindMw(mkMw("route3", 1))

    let m = r.match("GET", "/a/b/x")
    check m.found and m.route == rt
    check mwIds(m.middlewares) == @[
      "root2", "ga2", "gb2", "route1",
      "root1", "gb1", "route3",
      "ga1", "route2"
    ]

  test "named child middleware replaces inherited same-id in place":
    let r = newRouter[string]()
    r.bindMw(mkMw("x", 0))
    r.bindMw(mkMw("a", 0))
    r.bindMw(mkMw("b", 0))
    let g = r.group("/g")
    let rt = g.get("/x", actStr)
    rt.bindMw(Middleware[string](id: "x", priority: 0,
      fn: proc (e: string) = discard))
    let m = r.match("GET", "/g/x")
    check m.found
    # Hook.Bind replacement keeps the original slot order for equal priorities.
    check mwIds(m.middlewares) == @["x", "a", "b"]

  test "named replacement adopts new priority and keeps anonymous distinct":
    let r = newRouter[string]()
    r.bindMw(mkMw("x", 5))
    r.bindMw(Middleware[string](id: "", priority: 0,
      fn: proc (e: string) = discard))
    r.bindMw(Middleware[string](id: "", priority: 0,
      fn: proc (e: string) = discard))
    let rt = r.get("/x", actStr)
    rt.bindMw(Middleware[string](id: "x", priority: -1,
      fn: proc (e: string) = discard))
    let m = r.match("GET", "/x")
    check m.found
    check m.middlewares.len == 3
    check m.middlewares[0].id == "x" and m.middlewares[0].priority == -1
    check m.middlewares[1].id == "" and m.middlewares[2].id == ""

  test "bindFn anonymous priority 0 and chainable returns":
    let r = newRouter[string]()
    let rt = r.get("/x", actStr)
    let rt2 = rt.bindFn(proc (e: string) = discard)
    check rt2 == rt
    check rt.middlewares.len == 1
    check rt.middlewares[0].id == ""
    check rt.middlewares[0].priority == 0
    let m = r.match("GET", "/x")
    check m.found and m.middlewares.len == 1 and m.middlewares[0].id == ""
    # anonymous middleware is not removable by unbindMw("")
    rt.unbindMw("")
    check rt.middlewares.len == 1

    let g = r.group("/g").bindFn(proc (e: string) = discard)
    check g.prefix == "/g" and g.middlewares.len == 1
    let root2 = r.bindFn(proc (e: string) = discard)
    check root2.prefix == ""

  test "excluded ids removed when unbound at any level":
    let r = newRouter[string]()
    r.bindMw(mkMw("root1", 0))
    r.bindMw(mkMw("root2", 0))
    r.bindMw(mkMw("root3", 0))
    let ga = r.group("/a")
    ga.bindMw(mkMw("ga1", 0))
    ga.bindMw(mkMw("ga2", 0))
    let gb = ga.group("/b")
    gb.bindMw(mkMw("gb1", 0))
    gb.bindMw(mkMw("gb2", 0))
    let rt = gb.get("/x", actStr)
    rt.bindMw(mkMw("route1", 0))
    rt.bindMw(mkMw("route2", 0))

    check mwIds(r.match("GET", "/a/b/x").middlewares) == @[
      "root1", "root2", "root3", "ga1", "ga2", "gb1", "gb2", "route1", "route2"
    ]

    # route unbind excludes ancestor middleware
    rt.unbindMw("root1")
    check not hasId(r.match("GET", "/a/b/x").middlewares, "root1")
    # route excludes grandparent middleware
    rt.unbindMw("ga1")
    check not hasId(r.match("GET", "/a/b/x").middlewares, "ga1")
    # route excludes own middleware
    rt.unbindMw("route2")
    check not hasId(r.match("GET", "/a/b/x").middlewares, "route2")

    # inner group excludes root middleware
    gb.unbindMw("root2")
    check not hasId(r.match("GET", "/a/b/x").middlewares, "root2")
    # group excludes own middleware and removes from children
    ga.unbindMw("ga2")
    check not hasId(r.match("GET", "/a/b/x").middlewares, "ga2")
    # root excludes child group middleware
    r.unbindMw("gb1")
    check not hasId(r.match("GET", "/a/b/x").middlewares, "gb1")
    check gb.middlewares.len == 1
    # unbind empty id is no-op
    gb.unbindMw("")
    check gb.middlewares.len == 1

    # rebinding at route level clears its own exclusion
    rt.unbindMw("route1")
    check not hasId(r.match("GET", "/a/b/x").middlewares, "route1")
    rt.bindMw(mkMw("route1", 0))
    check hasId(r.match("GET", "/a/b/x").middlewares, "route1")

  test "root unbind removes middleware from children groups and routes":
    let r = newRouter[string]()
    r.bindMw(mkMw("m", 0))
    let g = r.group("/g")
    g.bindMw(mkMw("m", 0))
    let rt = g.get("/x", actStr)
    rt.bindMw(mkMw("m", 0))
    # A child middleware with the same id replaces the inherited one (PB Hook.Bind semantics).
    check mwIds(r.match("GET", "/g/x").middlewares) == @["m"]
    r.unbindMw("m")
    check mwIds(r.match("GET", "/g/x").middlewares).len == 0

  test "runChain executes middlewares then action via e.next":
    let r = newRouter[Ev]()
    var calls = ""
    r.bindMw(Middleware[Ev](id: "root", priority: 0,
      fn: proc (e: Ev) =
        calls.add "root:"
        e.next()))
    let rt = r.post("/go", proc (e: Ev) =
      calls.add "action"
      e.value = 7)
    rt.bindFn(proc (e: Ev) =
      calls.add "route:"
      e.next())

    let ev = Ev()
    let m = r.match("POST", "/go")
    check m.found and m.route == rt
    check m.middlewares.len == 2
    runChain(ev, m.middlewares, m.route.action)
    check calls == "root:route:action"
    check ev.value == 7

  test "runChain stops when a middleware does not call next":
    var calls = ""
    let mws = @[
      Middleware[Ev](id: "1", priority: 0,
        fn: proc (e: Ev) =
          calls.add "1"
          e.next()),
      Middleware[Ev](id: "2", priority: 0,
        fn: proc (e: Ev) =
          calls.add "2"
          discard),
      Middleware[Ev](id: "3", priority: 0,
        fn: proc (e: Ev) =
          calls.add "3"
          e.next())
    ]
    runChain(Ev(), mws, proc (e: Ev) = calls.add "A")
    check calls == "12"

  test "runChain no middlewares runs action, nil action allowed":
    var calls = ""
    runChain(Ev(), newSeq[Middleware[Ev]](), proc (e: Ev) =
      calls.add "A"
      e.next())
    check calls == "A"
    runChain(Ev(), newSeq[Middleware[Ev]](), nil)
    var calls2 = ""
    let mws = @[Middleware[Ev](id: "m", priority: 0,
      fn: proc (e: Ev) =
        calls2.add "m"
        e.next())]
    runChain(Ev(), mws, nil)
    check calls2 == "m"

  test "runChain exceptions propagate and nextFn restored":
    let ev = Ev()
    var sentinelCalled = false
    ev.nextFn = proc () = sentinelCalled = true
    let mws = @[
      Middleware[Ev](id: "boom", priority: 0,
        fn: proc (e: Ev) =
          e.next()
          raise newException(ValueError, "kaboom"))
    ]
    var caught = ""
    try:
      runChain(ev, mws, proc (e: Ev) = discard)
    except ValueError as ex:
      caught = ex.msg
    check caught == "kaboom"
    check ev.nextFn != nil
    ev.next()
    check sentinelCalled

  test "nested runChain on same event resumes outer chain":
    var calls = ""
    var inNested = false
    let ev = Ev()
    let mws = @[
      Middleware[Ev](id: "a", priority: 0,
        fn: proc (e: Ev) =
          calls.add "a"
          e.next()),
      Middleware[Ev](id: "b", priority: 0,
        fn: proc (e: Ev) =
          calls.add "b"
          if not inNested:
            inNested = true
            let inner = @[
              Middleware[Ev](id: "inner", priority: 0,
                fn: proc (e2: Ev) =
                  calls.add "I"
                  e2.next())
            ]
            runChain(e, inner, proc (e2: Ev) =
              calls.add "X")
            inNested = false
          e.next())
    ]
    runChain(ev, mws, proc (e: Ev) =
      calls.add "Z")
    # inner: a b I X; outer resumes b's next -> action Z
    check calls == "abIXZ"
