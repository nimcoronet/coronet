## Generic event hook system.
##
## A hook holds a list of handlers sorted by priority (lower runs first, stable
## for equal priorities). Handlers receive an event that inherits from
## `HookEvent` and must call `e.next()` to continue to the next handler.
## If a handler does not call `next()`, the chain stops (and the optional
## final callback is not invoked).
##
## Tagged hooks are lightweight views over a `Hook[T]` whose handlers only run
## when the event's `tags(e)` includes at least one of the view's tags (or when
## the view has no tags at all).

type
  HookEvent* = ref object of RootObj
    nextFn*: proc () {.closure.}

  HookHandler*[T] = object
    id*: string
    priority*: int
    fn*: proc (e: T) {.closure.}

  Hook*[T] = ref object
    handlers: seq[HookHandler[T]]
    idCounter: int

  TaggedHook*[T] = object
    baseHook: Hook[T]
    tagList: seq[string]

proc newHook*[T](): Hook[T] =
  Hook[T]()

proc next*(e: HookEvent) =
  ## Calls the next handler in the chain, or is a no-op at the end.
  if e != nil and e.nextFn != nil:
    let fn = e.nextFn
    fn()

proc stableSortHandlers[T](handlers: var seq[HookHandler[T]]) =
  ## Insertion sort by priority preserving the original order of equal items.
  if handlers.len < 2:
    return
  for i in 1 ..< handlers.len:
    let cur = handlers[i]
    var j = i - 1
    while j >= 0 and handlers[j].priority > cur.priority:
      handlers[j + 1] = handlers[j]
      dec j
    handlers[j + 1] = cur

proc bindHook[T](h: Hook[T], handler: HookHandler[T]): string =
  var hd = handler
  if hd.id.len == 0:
    # Generate a unique id within this hook.
    while true:
      inc h.idCounter
      let candidate = "h" & $h.idCounter
      var duplicate = false
      for existing in h.handlers:
        if existing.id == candidate:
          duplicate = true
          break
      if not duplicate:
        hd.id = candidate
        break
    h.handlers.add hd
  else:
    var replaced = false
    for i in 0 ..< h.handlers.len:
      if h.handlers[i].id == hd.id:
        h.handlers[i] = hd
        replaced = true
        break
    if not replaced:
      h.handlers.add hd
  stableSortHandlers(h.handlers)
  result = hd.id

proc `bind`*[T](h: Hook[T], handler: HookHandler[T]): string {.discardable.} =
  ## Registers a handler. If a handler with the same non-empty id already
  ## exists it is replaced in place. Returns the handler id.
  bindHook(h, handler)

proc bindFn*[T](h: Hook[T], fn: proc (e: T)): string {.discardable.} =
  ## Registers an anonymous handler with priority 0 and returns its id.
  bindHook(h, HookHandler[T](id: "", priority: 0, fn: fn))

proc unbind*[T](h: Hook[T], ids: varargs[string]) =
  ## Removes handlers matching any of the given ids.
  if h.handlers.len == 0:
    return
  for id in ids:
    for i in countdown(h.handlers.len - 1, 0):
      if h.handlers[i].id == id:
        h.handlers.delete(i)
        break

proc unbindAll*[T](h: Hook[T]) =
  ## Removes all registered handlers.
  h.handlers.setLen(0)

proc len*[T](h: Hook[T]): int =
  ## Number of registered handlers.
  h.handlers.len

proc makeContinuation[T](ev: HookEvent, e: T,
                         fn: proc (e: T) {.closure.},
                         old: proc () {.closure.}): proc () {.closure.} =
  result = proc () =
    ev.nextFn = old
    fn(e)

proc trigger*[T: HookEvent](h: Hook[T], e: T, final: proc (e: T) = nil) =
  ## Runs the registered handlers in order. Each handler must call `e.next()`
  ## to proceed. After the last handler `final` runs (if not nil). If a
  ## handler does not call `next()`, the chain stops and `final` is not run.
  ## Exceptions propagate and `e.nextFn` is restored afterwards so nested
  ## triggers on the same event work.
  let ev = HookEvent(e)
  var chain: seq[proc (e: T) {.closure.}]
  for handler in h.handlers:
    if handler.fn != nil:
      chain.add handler.fn
  if final != nil:
    let f = final
    let finalWrapper: proc (e: T) {.closure.} = proc (e: T) =
      f(e)
    chain.add finalWrapper

  let oldNext = ev.nextFn
  ev.nextFn = nil
  try:
    # Build the continuation chain from the end towards the front.
    for idx in 0 ..< chain.len:
      let i = chain.len - 1 - idx
      let fn = chain[i]
      let old = ev.nextFn
      ev.nextFn = makeContinuation[T](ev, e, fn, old)
    next(ev)
  finally:
    ev.nextFn = oldNext

# ---------------------------------------------------------------------------
# Tagged hooks
# ---------------------------------------------------------------------------

proc tagged*[T](h: Hook[T], tags: varargs[string]): TaggedHook[T] =
  ## Creates a tagged view over `h`. Handlers bound through the view run only
  ## when the event tags contain one of `tags`, or always if `tags` is empty.
  result.baseHook = h
  for t in tags:
    result.tagList.add t

proc eventTags[T](e: T): seq[string] =
  mixin tags
  tags(e)

proc canTriggerOn[T](h: TaggedHook[T], tagsToCheck: seq[string]): bool =
  if h.tagList.len == 0:
    return true
  for t in tagsToCheck:
    for ht in h.tagList:
      if t == ht:
        return true
  false

proc wrapTagged[T](h: TaggedHook[T],
                   fn: proc (e: T) {.closure.}): proc (e: T) {.closure.} =
  let state = h
  let inner = fn
  result = proc (e: T) =
    if canTriggerOn(state, eventTags(e)):
      if inner != nil:
        inner(e)
    else:
      next(HookEvent(e))

proc `bind`*[T](h: TaggedHook[T], handler: HookHandler[T]): string {.discardable.} =
  ## Tagged variant of `bind`; the handler is only invoked when the event tags
  ## match this view's tags (otherwise `e.next()` is called).
  let wrapped = wrapTagged(h, handler.fn)
  bindHook(h.baseHook, HookHandler[T](id: handler.id,
                                      priority: handler.priority,
                                      fn: wrapped))

proc bindFn*[T](h: TaggedHook[T], fn: proc (e: T)): string {.discardable.} =
  ## Tagged variant of `bindFn`; the handler is only invoked when the event
  ## tags match this view's tags (otherwise `e.next()` is called).
  let wrapped = wrapTagged(h, fn)
  bindHook(h.baseHook, HookHandler[T](id: "", priority: 0, fn: wrapped))
