## Logs REST API (port of PocketBase `apis/logs.go`).
##
## Logs live in the auxiliary database (`_logs` table). All routes require a
## superuser auth record.

import std/[json, options]
import ../db/sqlite
import ../core/[types, request]
from ../core/app import App
from ../core/logs import flushLogs
import ../tools/[search, datetime]
import ./middlewares

export request

# ---------------------------------------------------------------------------
# Local helpers
# ---------------------------------------------------------------------------

proc inherit[T: RequestEvent](e: RequestEvent, ev: T): T =
  ev.app = e.app
  ev.request = e.request
  ev.response = e.response
  ev.auth = e.auth
  ev.bodyData = e.bodyData
  ev.bodyFiles = e.bodyFiles
  ev.parsedBodyFlag = e.parsedBodyFlag
  ev.store = e.store
  ev

proc requireSuperuser(e: RequestEvent) =
  if e.auth.isNil:
    raise newApiError(401, "The request requires valid record authorization token.")
  if not e.auth.isSuperuser:
    raise newApiError(403, "The authorized record is not allowed to perform this action.")
  e.next()

const LogFilterFields = [
  "id", "created", "level", "message", "data",
  r"^data\.[\w\.\:]*\w+$"
]

proc parseLogData(raw: DbValue): JsonNode =
  if raw.kind != dvText or raw.s.len == 0:
    return newJObject()
  try:
    let n = parseJson(raw.s)
    if n.kind == JObject: n else: newJObject()
  except CatchableError:
    newJObject()

proc logRowToJson(row: Row): JsonNode =
  result = newJObject()
  result["id"] = newJString(row["id"].getStr)
  result["created"] = newJString(row["created"].getStr)
  result["data"] = parseLogData(row["data"])
  result["message"] = newJString(row["message"].getStr)
  result["level"] = newJInt(BiggestInt(row["level"].getInt))

# ---------------------------------------------------------------------------
# Handlers
# ---------------------------------------------------------------------------

proc logsList(e: RequestEvent) =
  flushLogs(e.app)
  let resolver = newSimpleFieldResolver(LogFilterFields)
  var res: SearchResult
  try:
    let q = newSelect(quoteIdent("_logs"))
    res = newProvider(resolver).withQuery(q).parseAndExec(
      e.app.auxDb, e.request.rawQuery)
  except CatchableError:
    raise badRequestError("Something went wrong while processing your request.")

  let items = newJArray()
  for row in res.rows:
    items.add logRowToJson(row)

  var outNode = newJObject()
  outNode["items"] = items
  outNode["page"] = newJInt(BiggestInt(res.page))
  outNode["perPage"] = newJInt(BiggestInt(res.perPage))
  outNode["totalItems"] = newJInt(BiggestInt(res.totalItems))
  outNode["totalPages"] = newJInt(BiggestInt(res.totalPages))
  e.json(200, outNode)

proc logsStats(e: RequestEvent) =
  flushLogs(e.app)
  let filter = e.queryParam("filter")
  var expr = ""
  var params: Params = @[]
  if filter.len > 0:
    let resolver = newSimpleFieldResolver(LogFilterFields)
    try:
      (expr, params) = buildFilterExpr(filter, resolver)
    except CatchableError:
      raise badRequestError("Invalid filter format.")

  var sql = "SELECT count(id) as total, " &
    "strftime('%Y-%m-%d %H:00:00', created) as date FROM `_logs`"
  if expr.len > 0:
    sql.add " WHERE " & expr
  sql.add " GROUP BY date"

  var rows: seq[Row]
  try:
    rows = e.app.auxDb.query(sql, params)
  except CatchableError:
    raise badRequestError("Failed to generate logs stats.")

  let arr = newJArray()
  for row in rows:
    var dateVal = row["date"].getStr
    if dateVal.len > 0:
      try:
        let d = parsePbDate(dateVal)
        if d.isSet: dateVal = $d
      except ValueError:
        discard
    var item = newJObject()
    item["date"] = newJString(dateVal)
    item["total"] = newJInt(BiggestInt(row["total"].getInt))
    arr.add item
  e.json(200, arr)

proc logsView(e: RequestEvent) =
  flushLogs(e.app)
  let id = e.pathParam("id")
  if id.len == 0:
    raise notFoundError()
  var rowOpt: Option[Row]
  try:
    rowOpt = e.app.auxDb.queryOne(
      "SELECT * FROM `_logs` WHERE `id` = ? LIMIT 1", dbValue(id))
  except CatchableError:
    raise notFoundError()
  if rowOpt.isNone:
    raise notFoundError()
  e.json(200, logRowToJson(rowOpt.get))

proc logsTruncate(e: RequestEvent) =
  flushLogs(e.app)
  try:
    discard e.app.auxDb.exec("DELETE FROM `_logs`")
  except CatchableError:
    raise newApiError(500, "Failed to truncate all logs.")
  try:
    e.app.auxDb.execScript("VACUUM")
  except CatchableError:
    discard
  e.noContent(204)

# ---------------------------------------------------------------------------
# Registration
# ---------------------------------------------------------------------------

proc bindLogsApi*(app: App, api: RouterGroup[RequestEvent]) =
  ## Registers the `/api/logs` routes on the `/api` group.
  let group = api.group("/logs")
  group.bindMw(Middleware[RequestEvent](
    id: "coronetRequireSuperuserAuthLogs",
    priority: 0,
    fn: requireSuperuser))
  group.bindMw(skipSuccessActivityLog())
  group.get("", logsList)
  group.delete("", logsTruncate)
  group.get("/stats", logsStats)
  group.get("/{id}", logsView)
