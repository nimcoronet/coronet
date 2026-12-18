## Crons REST API (port of PocketBase `apis/cron.go`).
##
## All routes require a superuser auth record.

import std/[json, strutils, algorithm]
import ../tools/cron
import ../core/[types, request]
from ../core/app import App

export request

proc requireSuperuser(e: RequestEvent) =
  if e.auth.isNil:
    raise newApiError(401, "Missing or invalid authentication.")
  if not e.auth.isSuperuser:
    raise newApiError(403, "You are not allowed to perform this request.")
  e.next()

proc cronsList(e: RequestEvent) =
  var jobs = e.app.cron.jobs()

  proc cmpJob(a, b: (string, string)): int =
    let ap = a[0].startsWith("__pb")
    let bp = b[0].startsWith("__pb")
    if ap != bp:
      return if ap: 1 else: -1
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

  try:
    e.app.cron.run(cronId)
  except KeyError:
    raise newApiError(404, "Missing or invalid cron job.")
  except CatchableError:
    discard
  e.noContent(204)

proc bindCronsApi*(app: App, api: RouterGroup[RequestEvent]) =
  ## Registers the `/api/crons` routes on the `/api` group.
  let group = api.group("/crons")
  group.bindMw(Middleware[RequestEvent](
    id: "nimbaseRequireSuperuserAuthCrons",
    priority: 0,
    fn: requireSuperuser))
  group.get("", cronsList)
  group.post("/{id}", cronRun)
