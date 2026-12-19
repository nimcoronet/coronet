## Generic pattern router with groups and middlewares.
##
## This module is independent of the core App types. `T` is the event type
## passed to route actions and middlewares (for `runChain`, `T` must inherit
## from `HookEvent` so middlewares can continue the chain with `e.next()`).

import std/[strutils, uri]
import ./hook
export hook

type
  Middleware*[T] = object
    id*: string
    priority*: int
    fn*: proc (e: T) {.closure.}

  Route*[T] = ref object
    httpMethod*: string
    pattern*: string
    action*: proc (e: T) {.closure.}
    middlewares*: seq[Middleware[T]]
    excludedMiddlewares*: seq[string]

  RouterGroup*[T] = ref object of RootObj
    prefix*: string
    middlewares*: seq[Middleware[T]]
    excludedMiddlewares*: seq[string]
    childRoutes: seq[Route[T]]
    childGroups: seq[RouterGroup[T]]
    childOrder: seq[tuple[kind: int, idx: int]]

  Router*[T] = ref object of RouterGroup[T]

  MatchResult*[T] = object
    found*: bool
    methodMismatch*: bool
    route*: Route[T]
    params*: seq[(string, string)]
    middlewares*: seq[Middleware[T]]

  PatternSegKind = enum
    pskStatic, pskParam, pskWildcard

  PatternSeg = object
    kind: PatternSegKind
    text: string

  PatternMatch = object
    ok: bool
    params: seq[(string, string)]
    spec: seq[int]

  Candidate[T] = object
    route: Route[T]
    params: seq[(string, string)]
    specificity: seq[int]
    methodQuality: int
    chain: seq[RouterGroup[T]]

# ---------------------------------------------------------------------------
# Path/pattern helpers
# ---------------------------------------------------------------------------

proc splitPath(path: string): seq[string] =
  var s = path
  if s.len == 0:
    return @[]
  while s.len > 1 and s[^1] == '/':
    s.setLen(s.len - 1)
  if s == "/":
    return @[]
  if s[0] == '/':
    s = s[1 .. ^1]
  if s.len == 0:
    return @[]
  result = s.split('/')

proc joinPath(prefix, suffix: string): string =
  if prefix.len == 0:
    return suffix
  if suffix.len == 0:
    return prefix
  if prefix[^1] == '/' and suffix[0] == '/':
    return prefix & suffix[1 .. ^1]
  if prefix[^1] != '/' and suffix[0] != '/':
    return prefix & "/" & suffix
  prefix & suffix

proc parsePattern(pattern: string): seq[PatternSeg] =
  let parts = splitPath(pattern)
  for i, part in parts:
    if part.len >= 2 and part[0] == '{' and part[^1] == '}':
      let inner = part[1 .. ^2]
      if inner.endsWith("..."):
        let name = if inner.len > 3: inner[0 ..< inner.len - 3] else: ""
        if i != parts.high:
          raise newException(ValueError,
            "wildcard parameter must be at the last segment: " & pattern)
        result.add PatternSeg(kind: pskWildcard, text: name)
      else:
        result.add PatternSeg(kind: pskParam, text: inner)
    else:
      result.add PatternSeg(kind: pskStatic, text: part)

proc validatePattern(pattern: string) =
  discard parsePattern(pattern)

proc matchPattern(pattern: string, pathSegs: seq[string]): PatternMatch =
  let pat = parsePattern(pattern)
  var pos = 0
  var params: seq[(string, string)] = @[]
  var spec: seq[int] = @[]
  for seg in pat:
    case seg.kind
    of pskStatic:
      if pos >= pathSegs.len or pathSegs[pos] != seg.text:
        return PatternMatch(ok: false)
      spec.add 3
      inc pos
    of pskParam:
      if pos >= pathSegs.len or pathSegs[pos].len == 0:
        return PatternMatch(ok: false)
      params.add((seg.text, pathSegs[pos]))
      spec.add 2
      inc pos
    of pskWildcard:
      if pos < pathSegs.len:
        var rest = pathSegs[pos]
        for k in pos + 1 ..< pathSegs.len:
          rest.add '/'
          rest.add pathSegs[k]
        params.add((seg.text, rest))
      else:
        params.add((seg.text, ""))
      spec.add 1
      pos = pathSegs.len
  if pos != pathSegs.len:
    return PatternMatch(ok: false)
  PatternMatch(ok: true, params: params, spec: spec)

proc specCompare(a, b: seq[int]): int =
  ## Positive when `a` is more specific than `b`, negative when `b` is more
  ## specific, zero when equal.
  let n = max(a.len, b.len)
  for i in 0 ..< n:
    let ra = if i < a.len: a[i] else: 4
    let rb = if i < b.len: b[i] else: 4
    if ra != rb:
      return cmp(ra, rb)
  0

proc methodQuality(routeMethod, requestMethod: string): int =
  ## 0 = no match, 1 = any-method route, 2 = implicit HEAD->GET,
  ## 3 = exact method match.
  if routeMethod.len == 0:
    return 1
  let rm = requestMethod.toUpperAscii
  let om = routeMethod.toUpperAscii
  if rm == om:
    return 3
  if rm == "HEAD" and om == "GET":
    return 2
  0

proc addExcluded(excl: var seq[string], id: string) =
  if id.len == 0:
    return
  for x in excl:
    if x == id:
      return
  excl.add id

proc removeExcluded(excl: var seq[string], id: string) =
  if id.len == 0:
    return
  var kept: seq[string] = @[]
  for x in excl:
    if x != id:
      kept.add x
  excl = kept

proc isExcluded(excl: seq[string], id: string): bool =
  for x in excl:
    if x == id:
      return true
  false

proc removeMwById[T](list: var seq[Middleware[T]], id: string) =
  var kept: seq[Middleware[T]] = @[]
  for mw in list:
    if mw.id != id:
      kept.add mw
  list = kept

proc bindHandler[T](all: var seq[Middleware[T]], mw: Middleware[T]) =
  ## Like PocketBase's hook.Hook.Bind: a named middleware replaces an
  ## existing middleware with the same id in place; anonymous ones append.
  if mw.id.len > 0:
    for i in 0 ..< all.len:
      if all[i].id == mw.id:
        all[i] = mw
        return
  all.add mw

proc flattenMiddlewares[T](chain: seq[RouterGroup[T]],
                           route: Route[T]): seq[Middleware[T]] =
  var all: seq[Middleware[T]] = @[]
  if chain.len > 0:
    let own = chain[^1]
    # inherited parent group middlewares
    for gi in 0 ..< chain.len - 1:
      let p = chain[gi]
      for mw in p.middlewares:
        if mw.id.len > 0 and
           (isExcluded(p.excludedMiddlewares, mw.id) or
            isExcluded(own.excludedMiddlewares, mw.id) or
            isExcluded(route.excludedMiddlewares, mw.id)):
          continue
        bindHandler(all, mw)
    # current group middlewares
    for mw in own.middlewares:
      if mw.id.len > 0 and
         (isExcluded(own.excludedMiddlewares, mw.id) or
          isExcluded(route.excludedMiddlewares, mw.id)):
        continue
      bindHandler(all, mw)
  # route middlewares
  for mw in route.middlewares:
    if mw.id.len > 0 and isExcluded(route.excludedMiddlewares, mw.id):
      continue
    bindHandler(all, mw)

  # Stable sort by priority (insertion sort preserves original order on ties).
  if all.len > 1:
    for i in 1 ..< all.len:
      let cur = all[i]
      var j = i - 1
      while j >= 0 and all[j].priority > cur.priority:
        all[j + 1] = all[j]
        dec j
      all[j + 1] = cur
  result = all

proc collectCandidates[T](g: RouterGroup[T], reqMethod: string,
                          pathSegs: seq[string], prefix: string,
                          chain: var seq[RouterGroup[T]],
                          found: var bool, best: var Candidate[T],
                          bestSpec: var seq[int],
                          sawMismatch: var bool) =
  for item in g.childOrder:
    if item.kind == 0:
      let rt = g.childRoutes[item.idx]
      let fullPath = joinPath(prefix, rt.pattern)
      let m = matchPattern(fullPath, pathSegs)
      if m.ok:
        let mq = methodQuality(rt.httpMethod, reqMethod)
        if mq > 0:
          var take = not found
          if not take:
            let sc = specCompare(m.spec, bestSpec)
            take = sc > 0 or (sc == 0 and mq > best.methodQuality)
          if take:
            best = Candidate[T](route: rt, params: m.params,
                                specificity: m.spec, methodQuality: mq,
                                chain: chain)
            bestSpec = m.spec
            found = true
        else:
          sawMismatch = true
    else:
      let grp = g.childGroups[item.idx]
      let newPrefix = joinPath(prefix, grp.prefix)
      chain.add grp
      collectCandidates(grp, reqMethod, pathSegs, newPrefix, chain,
                        found, best, bestSpec, sawMismatch)
      chain.setLen(chain.len - 1)

# ---------------------------------------------------------------------------
# Public construction / middleware binding
# ---------------------------------------------------------------------------

proc newRouter*[T](): Router[T] =
  Router[T]()

proc group*[T](g: RouterGroup[T], prefix: string): RouterGroup[T] {.discardable.} =
  let ng = RouterGroup[T](prefix: prefix)
  let idx = g.childGroups.len
  g.childGroups.add ng
  g.childOrder.add((kind: 1, idx: idx))
  ng

proc route*[T](g: RouterGroup[T], httpMethod, pattern: string,
               action: proc (e: T)): Route[T] {.discardable.} =
  validatePattern(pattern)
  let rt = Route[T](httpMethod: httpMethod, pattern: pattern, action: action)
  let idx = g.childRoutes.len
  g.childRoutes.add rt
  g.childOrder.add((kind: 0, idx: idx))
  rt

proc get*[T](g: RouterGroup[T], pattern: string,
             action: proc (e: T)): Route[T] {.discardable.} =
  route(g, "GET", pattern, action)

proc post*[T](g: RouterGroup[T], pattern: string,
              action: proc (e: T)): Route[T] {.discardable.} =
  route(g, "POST", pattern, action)

proc patch*[T](g: RouterGroup[T], pattern: string,
               action: proc (e: T)): Route[T] {.discardable.} =
  route(g, "PATCH", pattern, action)

proc put*[T](g: RouterGroup[T], pattern: string,
             action: proc (e: T)): Route[T] {.discardable.} =
  route(g, "PUT", pattern, action)

proc delete*[T](g: RouterGroup[T], pattern: string,
                action: proc (e: T)): Route[T] {.discardable.} =
  route(g, "DELETE", pattern, action)

proc any*[T](g: RouterGroup[T], pattern: string,
             action: proc (e: T)): Route[T] {.discardable.} =
  route(g, "", pattern, action)

proc head*[T](g: RouterGroup[T], pattern: string,
              action: proc (e: T)): Route[T] {.discardable.} =
  route(g, "HEAD", pattern, action)

proc options*[T](g: RouterGroup[T], pattern: string,
                 action: proc (e: T)): Route[T] {.discardable.} =
  route(g, "OPTIONS", pattern, action)

proc search*[T](g: RouterGroup[T], pattern: string,
                action: proc (e: T)): Route[T] {.discardable.} =
  route(g, "SEARCH", pattern, action)

proc bindMw*[T](g: RouterGroup[T], mw: Middleware[T]): RouterGroup[T] {.discardable.} =
  g.middlewares.add mw
  removeExcluded(g.excludedMiddlewares, mw.id)
  g

proc bindMw*[T](r: Route[T], mw: Middleware[T]): Route[T] {.discardable.} =
  r.middlewares.add mw
  removeExcluded(r.excludedMiddlewares, mw.id)
  r

proc bindMw*[T](r: Router[T], mw: Middleware[T]): Router[T] {.discardable.} =
  r.middlewares.add mw
  removeExcluded(r.excludedMiddlewares, mw.id)
  r

proc bindFn*[T](g: RouterGroup[T], fn: proc (e: T)): RouterGroup[T] {.discardable.} =
  bindMw(g, Middleware[T](id: "", priority: 0, fn: fn))

proc bindFn*[T](r: Route[T], fn: proc (e: T)): Route[T] {.discardable.} =
  bindMw(r, Middleware[T](id: "", priority: 0, fn: fn))

proc bindFn*[T](r: Router[T], fn: proc (e: T)): Router[T] {.discardable.} =
  bindMw(r, Middleware[T](id: "", priority: 0, fn: fn))

proc unbindGroup[T](g: RouterGroup[T], id: string) =
  if id.len == 0:
    return
  removeMwById(g.middlewares, id)
  for child in g.childGroups:
    unbindGroup(child, id)
  for rt in g.childRoutes:
    removeMwById(rt.middlewares, id)
    addExcluded(rt.excludedMiddlewares, id)
  addExcluded(g.excludedMiddlewares, id)

proc unbindMw*[T](g: RouterGroup[T], id: string): RouterGroup[T] {.discardable.} =
  unbindGroup(g, id)
  g

proc unbindMw*[T](r: Route[T], id: string): Route[T] {.discardable.} =
  if id.len == 0:
    return r
  removeMwById(r.middlewares, id)
  addExcluded(r.excludedMiddlewares, id)
  r

proc unbindMw*[T](r: Router[T], id: string): Router[T] {.discardable.} =
  unbindGroup(r, id)
  r

# ---------------------------------------------------------------------------
# Matching
# ---------------------------------------------------------------------------

proc match*[T](r: Router[T], httpMethod, path: string): MatchResult[T] =
  result = MatchResult[T]()
  let rawSegs = splitPath(path)
  var pathSegs = newSeq[string](rawSegs.len)
  for i, seg in rawSegs:
    pathSegs[i] = decodeUrl(seg, decodePlus = false)

  var found = false
  var best = Candidate[T]()
  var bestSpec: seq[int] = @[]
  var sawMismatch = false
  var chain: seq[RouterGroup[T]] = @[]
  let root: RouterGroup[T] = r
  chain.add root

  collectCandidates[T](root, httpMethod, pathSegs, root.prefix, chain,
                       found, best, bestSpec, sawMismatch)

  if found:
    result.found = true
    result.route = best.route
    result.params = best.params
    result.middlewares = flattenMiddlewares(best.chain, best.route)
  elif sawMismatch:
    result.methodMismatch = true

# ---------------------------------------------------------------------------
# Middleware chain runner (events must inherit HookEvent)
# ---------------------------------------------------------------------------

proc makeRouterContinuation[T: HookEvent](
    e: T, fn: proc (ev: T) {.closure.},
    old: proc () {.closure.}): proc () {.closure.} =
  result = proc () =
    e.nextFn = old
    fn(e)

proc runChain*[T: HookEvent](e: T, middlewares: seq[Middleware[T]],
                             action: proc (e: T)) =
  ## Runs `middlewares` in the given order and then `action`, using the same
  ## `e.next()` chaining semantics as hooks. A middleware that does not call
  ## `e.next()` stops the chain (action is not run). Exceptions propagate and
  ## `e.nextFn` is restored afterward so nested chains work.
  var chain: seq[proc (ev: T) {.closure.}]
  for mw in middlewares:
    if mw.fn != nil:
      chain.add mw.fn
  if action != nil:
    chain.add action

  let oldNext = e.nextFn
  e.nextFn = nil
  try:
    for idx in 0 ..< chain.len:
      let i = chain.len - 1 - idx
      let fn = chain[i]
      let old = e.nextFn
      e.nextFn = makeRouterContinuation[T](e, fn, old)
    hook.next(e)
  finally:
    e.nextFn = oldNext
