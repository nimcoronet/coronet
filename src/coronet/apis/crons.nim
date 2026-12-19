## Crons REST API (port of PocketBase `apis/cron.go`).
##
## All routes require a superuser auth record.

import std/[json, strutils, algorithm, asyncdispatch]
import ../tools/cron
import ../core/[types, request]
import ../core/logs
from ../core/app import App

export request

proc requireSuperuser(e: RequestEvent) =
  if e.auth.isNil:
    raise newApiError(401, "The request requires valid record authorization token.")
  if not e.auth.isSuperuser:
    raise newApiError(403, "The authorized record is not allowed to perform this action.")
  e.next()

proc cronsList(e: RequestEvent) =
  var jobs = e.app.cron.jobs()

  proc pbRank(id: string): int =
    case id
    of "__pbDBOptimize__": 0
    of "__pbMFACleanup__": 1
    of "__pbOTPCleanup__": 2
    of "__pbLogsCleanup__": 3
    else: 100

  proc cmpJob(a, b: (string, string)): int =
    let ap = a[0].startsWith("__pb")
    let bp = b[0].startsWith("__pb")
    if ap != bp:
      return if ap: 1 else: -1
    if ap and bp:
      let ra = pbRank(a[0])
      let rb = pbRank(b[0])
      if ra != rb: return cmp(ra, rb)
      return cmp(a[0], b[0])
    cmp(a[0], b[0])

  jobs.sort(cmpJob)

  let arr = newJArray()
  for (id, expression) in jobs:
    var item = newJObject()
    item["id"] = newJString(id)
    item["expression"] = newJString(expression)
    arr.add item
  e.json(200, arr)

proc cronRun(e: RequestEvent) =
  let cronId = e.pathParam("id")
  var found = false
  for (id, _) in e.app.cron.jobs():
    if id == cronId:
      found = true
      break
  if not found:
    raise newApiError(404, "Missing or invalid cron job.")

  # PocketBase runs the job fire-and-forget in a goroutine and answers 204
  # immediately. In our single-threaded async model schedule it after the
  # response is produced; errors are logged instead of propagated.
  e.noContent(204)
  let app = e.app
  let jobId = cronId
  callSoon(proc () {.gcsafe.} =
    {.cast(gcsafe).}:
      try:
        app.cron.run(jobId)
      except CatchableError as ex:
        app.logError("Cron job \"" & jobId & "\" failed",
          %*{"id": jobId, "error": ex.msg})
      except Defect as ex:
        app.logError("Cron job \"" & jobId & "\" failed",
          %*{"id": jobId, "error": ex.msg})
  )

proc bindCronsApi*(app: App, api: RouterGroup[RequestEvent]) =
  ## Registers the `/api/crons` routes on the `/api` group.
  let group = api.group("/crons")
  group.bindMw(Middleware[RequestEvent](
    id: "nimbaseRequireSuperuserAuthCrons",
    priority: 0,
    fn: requireSuperuser))
  group.get("", cronsList)
  group.post("/{id}", cronRun)
