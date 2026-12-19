## Hooks directory watcher for jsvm: polls the hooks directory every second
## and triggers the same restart mechanism as PocketBase when a hooks file
## (or a required local file) changes.
##
## Polling is used instead of OS file notifications because Coronet's runtime
## is a single-threaded asyncdispatch loop and the hooks directory is small.
## Only changes while the event loop runs are detected; `checkHooksWatcher`
## is exported so tests can poll deterministically without sleeping.

import std/[asyncdispatch, os, tables, times, algorithm, json]
import ./vm
import ../core/[types, app, logs]

type
  FileStamp* = object
    size*: int64
    mtime*: Time

  HooksSnapshot* = Table[string, FileStamp]

  HooksWatcher* = ref object
    hooksDir*: string
    snapshot*: HooksSnapshot
    stopped*: bool

proc collectHooksSnapshot(dir: string, snap: var HooksSnapshot) =
  if not dirExists(dir):
    return
  for kind, path in walkDir(dir):
    let name = extractFilename(path)
    if kind == pcDir:
      # Skip hidden directories and node_modules like PocketBase's watcher.
      if name.len > 0 and (name[0] == '.' or name == "node_modules"):
        continue
      collectHooksSnapshot(path, snap)
    elif kind == pcFile:
      try:
        let info = getFileInfo(path)
        snap[path] = FileStamp(size: info.size, mtime: info.lastWriteTime)
      except CatchableError:
        discard

proc snapshotHooks*(dir: string): HooksSnapshot =
  ## Takes a snapshot (relative file path -> size + mtime) of all files under
  ## `dir` recursively, excluding hidden directories and node_modules.
  result = initTable[string, FileStamp]()
  collectHooksSnapshot(dir, result)

proc newHooksWatcher*(hooksDir: string): HooksWatcher =
  ## Creates a watcher with the initial snapshot of `hooksDir`.
  HooksWatcher(hooksDir: hooksDir, snapshot: snapshotHooks(hooksDir),
               stopped: false)

proc diffSnapshots(oldSnap, newSnap: HooksSnapshot): seq[string] =
  ## Returns the changed/added/removed paths in a deterministic order.
  for path, stamp in newSnap.pairs:
    if not oldSnap.hasKey(path) or oldSnap[path] != stamp:
      result.add path
  for path in oldSnap.keys:
    if not newSnap.hasKey(path):
      result.add path
  result.sort()

proc checkHooksWatcher*(watcher: HooksWatcher): seq[string] =
  ## Re-reads the hooks directory and returns changed paths (empty when
  ## nothing changed). Updates the watcher's stored snapshot.
  if watcher.isNil or watcher.stopped:
    return @[]
  let current = snapshotHooks(watcher.hooksDir)
  result = diffSnapshots(watcher.snapshot, current)
  watcher.snapshot = current

proc stopHooksWatcher*(watcher: HooksWatcher) =
  if not watcher.isNil:
    watcher.stopped = true

proc startHooksWatch*(vm: JsVm): HooksWatcher =
  ## Starts the 1-second polling loop for `vm.app` when `hooksWatch` is on and
  ## the hooks directory exists. Binds an `onTerminate` handler that stops
  ## polling. Returns nil when watching is disabled or the dir is missing.
  if vm.isNil or vm.app.isNil or not vm.config.hooksWatch:
    return nil
  let hooksDir = vm.config.hooksDir
  if hooksDir.len == 0 or not dirExists(hooksDir):
    return nil
  let watcher = newHooksWatcher(hooksDir)
  let app = vm.app
  app.onTerminate.bindFn(proc (e: TerminateEvent) =
    watcher.stopped = true
    e.next())

  proc pollLoop() {.async.} =
    while not watcher.stopped and not vm.closed:
      await sleepAsync(1000)
      if watcher.stopped or vm.closed:
        break
      var changed: seq[string] = @[]
      try:
        changed = checkHooksWatcher(watcher)
      except CatchableError as err:
        try:
          app.logWarn("hooks watcher error", %*{"error": err.msg})
        except CatchableError:
          discard
        continue
      if changed.len > 0:
        watcher.stopped = true
        let first = changed[0]
        try:
          app.logWarn("File " & first & " changed, restarting...",
                      %*{"file": first})
        except CatchableError:
          discard
        try:
          app.store["__restartRequested"] = %true
          app.terminate(isRestart = true)
        except CatchableError as err:
          try:
            app.logError("hooks watcher restart failed", %*{"error": err.msg})
          except CatchableError:
            discard
        break
  asyncCheck pollLoop()
  result = watcher
