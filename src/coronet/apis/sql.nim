## Superuser SQL console endpoint (port of PocketBase `apis/sql.go`).
##
## `POST /api/sql` accepts `{"query": "..."}` (JSON, form-urlencoded or
## multipart form), runs the query against `data.db` and returns
## `{"execTime": ms, "affectedRows": n, "columns": [...], "rows": [[...]]}`.
## Writes (queries starting with INSERT/CREATE/UPDATE/DELETE/DROP/DETACH/ALTER/
## REPLACE) run in one transaction; everything else returns the result of the
## last statement (up to 1000 rows), with every value as a JSON string or null.
## Changes bypass hooks and collection caches.

import std/[json, strutils, monotimes, times, math]
import ../core/[types, request]
import ../db/sqlite
import ../tools/[multipart]
import ./middlewares

const
  RunSqlMaxRows* = 1000
  RunSqlMaxTimeoutMs* = 3 * 60 * 1000
  RunSqlKnownWritePrefixes = [
    "INSERT", "CREATE", "UPDATE", "DELETE",
    "DROP", "DETACH", "ALTER", "REPLACE"
  ]

# ---------------------------------------------------------------------------
# Formatting helpers matching Go's database/sql scan + encoding/json
# ---------------------------------------------------------------------------

proc sanitizeUtf8(s: string): string =
  ## Replaces invalid UTF-8 bytes with U+FFFD like Go's JSON encoder.
  var i = 0
  while i < s.len:
    let b = ord(s[i])
    var n = 0
    if b < 0x80:
      n = 1
    elif b >= 0xC2 and b <= 0xDF:
      if i + 1 < s.len and (ord(s[i + 1]) and 0xC0) == 0x80:
        n = 2
    elif b == 0xE0:
      if i + 2 < s.len and ord(s[i + 1]) >= 0xA0 and ord(s[i + 1]) <= 0xBF and
         (ord(s[i + 2]) and 0xC0) == 0x80:
        n = 3
    elif (b >= 0xE1 and b <= 0xEC) or b == 0xEE or b == 0xEF:
      if i + 2 < s.len and (ord(s[i + 1]) and 0xC0) == 0x80 and
         (ord(s[i + 2]) and 0xC0) == 0x80:
        n = 3
    elif b == 0xED:
      if i + 2 < s.len and ord(s[i + 1]) >= 0x80 and ord(s[i + 1]) <= 0x9F and
         (ord(s[i + 2]) and 0xC0) == 0x80:
        n = 3
    elif b == 0xF0:
      if i + 3 < s.len and ord(s[i + 1]) >= 0x90 and ord(s[i + 1]) <= 0xBF and
         (ord(s[i + 2]) and 0xC0) == 0x80 and (ord(s[i + 3]) and 0xC0) == 0x80:
        n = 4
    elif b >= 0xF1 and b <= 0xF3:
      if i + 3 < s.len and (ord(s[i + 1]) and 0xC0) == 0x80 and
         (ord(s[i + 2]) and 0xC0) == 0x80 and (ord(s[i + 3]) and 0xC0) == 0x80:
        n = 4
    elif b == 0xF4:
      if i + 3 < s.len and ord(s[i + 1]) >= 0x80 and ord(s[i + 1]) <= 0x8F and
         (ord(s[i + 2]) and 0xC0) == 0x80 and (ord(s[i + 3]) and 0xC0) == 0x80:
        n = 4
    if n > 0:
      result.add s[i ..< i + n]
      i += n
    else:
      result.add "\xEF\xBF\xBD"
      inc i

proc pad2(n: int): string =
  if n < 10: "0" & $n else: $n

proc goFloatStr(f: float64): string =
  ## Go's strconv.FormatFloat(f, 'g', -1, 64) (shortest, scientific when
  ## decimal exponent < -4 or >= 6).
  if f != f: return "NaN"
  if f == Inf: return "+Inf"
  if f == NegInf: return "-Inf"

  var s = $f
  var neg = false
  if s.len > 0 and s[0] == '-':
    neg = true
    s = s[1 .. ^1]

  var epos = s.find('e')
  if epos < 0: epos = s.find('E')
  if epos >= 0:
    var mant = s[0 ..< epos]
    let expStr = s[epos + 1 .. ^1]
    if mant.endsWith(".0"):
      mant.setLen(mant.len - 2)
    let expVal = parseInt(expStr)
    result = (if neg: "-" else: "") & mant & "e" &
      (if expVal < 0: "-" else: "+") & pad2(abs(expVal))
    return

  if s.endsWith(".0"):
    s.setLen(s.len - 2)

  var digits: string
  var exp10: int
  let dot = s.find('.')
  if dot < 0:
    var ds = s
    var lead = 0
    while lead < ds.len - 1 and ds[lead] == '0':
      inc lead
    ds = ds[lead .. ^1]
    digits = ds
    exp10 = ds.len - 1
  else:
    let intPart = s[0 ..< dot]
    let fracPart = s[dot + 1 .. ^1]
    let combined = intPart & fracPart
    var lead = 0
    while lead < combined.len and combined[lead] == '0':
      inc lead
    if lead == combined.len:
      return if neg: "-0" else: "0"
    exp10 = intPart.len - 1 - lead
    digits = combined[lead .. ^1]

  var dlen = digits.len
  while dlen > 1 and digits[dlen - 1] == '0':
    dec dlen
  digits.setLen(dlen)

  if exp10 < -4 or exp10 >= 6:
    var mant = $digits[0]
    if digits.len > 1:
      mant.add "." & digits[1 .. ^1]
    let sign = if exp10 < 0: "-" else: "+"
    result = (if neg: "-" else: "") & mant & "e" & sign &
      pad2(abs(exp10))
  else:
    if exp10 >= 0:
      if digits.len <= exp10 + 1:
        result = digits & repeat('0', exp10 + 1 - digits.len)
      else:
        result = digits[0 .. exp10] & "." & digits[exp10 + 1 .. ^1]
    else:
      result = "0." & repeat('0', -exp10 - 1) & digits
    if neg:
      result = "-" & result

proc bytesToString(b: seq[byte]): string =
  result = newString(b.len)
  for i, x in b:
    result[i] = char(x)

proc valueToJson(v: DbValue): JsonNode =
  case v.kind
  of dvNull: newJNull()
  of dvInt: newJString($v.i)
  of dvFloat: newJString(goFloatStr(v.f))
  of dvText: newJString(sanitizeUtf8(v.s))
  of dvBlob: newJString(sanitizeUtf8(bytesToString(v.b)))

# ---------------------------------------------------------------------------
# Body parsing (mirrors Go's BindBody into runSQLForm)
# ---------------------------------------------------------------------------

proc loadError(): ref ApiError =
  badRequestError("An error occurred while loading the submitted data.")

proc skipWs(s: string, i: int): int =
  result = i
  while result < s.len and s[result] in {' ', '\t', '\n', '\r'}:
    inc result

proc scanJsonString(s: string, start: int): int =
  ## `start` points at the opening quote; returns index after closing quote.
  var i = start + 1
  while i < s.len:
    let c = s[i]
    if c == '\\':
      i += 2
    elif c == '"':
      return i + 1
    else:
      inc i
  -1

proc firstJsonValueEnd(s: string): int =
  ## End index of the first JSON value (Go's Decoder.Decode ignores trailing
  ## data after the first value).
  var i = skipWs(s, 0)
  if i >= s.len:
    return -1
  case s[i]
  of '{', '[':
    var depth = 0
    while i < s.len:
      case s[i]
      of '"':
        let j = scanJsonString(s, i)
        if j < 0: return -1
        i = j
      of '{', '[':
        inc depth
        inc i
      of '}', ']':
        dec depth
        inc i
        if depth == 0:
          return i
      else:
        inc i
    -1
  of '"':
    scanJsonString(s, i)
  else:
    let start = i
    while i < s.len and s[i] notin {' ', '\t', '\n', '\r', ',', ']', '}'}:
      inc i
    if i == start: -1 else: i

proc parseRunSqlBody(e: RequestEvent): string =
  let body = e.request.body
  if body.len == 0:
    return ""
  let rawCt = e.header("Content-Type")
  if rawCt.startsWith("application/json"):
    let endIdx = firstJsonValueEnd(body)
    if endIdx < 0:
      raise loadError()
    var node: JsonNode
    try:
      node = parseJson(body[0 ..< endIdx])
    except CatchableError:
      raise loadError()
    if node.kind == JNull:
      return ""
    if node.kind != JObject:
      raise loadError()
    if node.hasKey("query"):
      let q = node["query"]
      case q.kind
      of JString: return q.str
      of JNull: return ""
      else: raise loadError()
    return ""
  elif rawCt.startsWith("multipart/form-data"):
    let boundary = boundaryFromContentType(rawCt)
    var form: FormData
    try:
      form = parseMultipart(body, boundary)
    except CatchableError:
      raise loadError()
    for (k, v) in form.values:
      if k == "query":
        return v
    return ""
  elif rawCt.startsWith("application/x-www-form-urlencoded"):
    for (k, v) in parseUrlEncoded(body):
      if k == "query":
        return v
    return ""
  elif rawCt.startsWith("text/xml") or rawCt.startsWith("application/xml"):
    # Go's XML decoder has no matching field for runSQLForm.Query (no xml tag).
    return ""
  else:
    raise badRequestError("Unsupported Content-Type.")

# ---------------------------------------------------------------------------
# Handler
# ---------------------------------------------------------------------------

proc executeQuery(app: App, query: string): JsonNode =
  let trimmed = query.strip()
  if trimmed.len == 0:
    raise badRequestError("Failed to execute query. Raw error:\nempty query.")

  var isWrite = false
  let upper = trimmed.toUpperAscii()
  if not upper.startsWith("SELECT"):
    for prefix in RunSqlKnownWritePrefixes:
      if upper.startsWith(prefix):
        isWrite = true
        break

  let start = getMonoTime()
  var affectedRows = 0'i64
  var columns: seq[SqlColumnDef] = @[]
  var rows: seq[seq[DbValue]] = @[]

  let savedTimeout = app.config.queryTimeoutMs
  app.db.setQueryTimeout(RunSqlMaxTimeoutMs)
  try:
    if isWrite:
      try:
        app.db.transaction(proc () =
          affectedRows = execAllStatements(app.db, trimmed))
      except DbError as err:
        raise badRequestError("Failed to execute query. Raw error:\n" & err.msg)
    else:
      try:
        queryAllStatements(app.db, trimmed, RunSqlMaxRows, columns, rows)
      except DbError as err:
        raise badRequestError("Failed to execute query. Raw error:\n" & err.msg)
  finally:
    app.db.setQueryTimeout(savedTimeout)

  let execTime = (getMonoTime() - start).inMilliseconds

  var columnsNode = newJArray()
  for c in columns:
    var item = newJObject()
    item["name"] = %c.name
    item["type"] = %c.typeName
    item["nullable"] = %true
    columnsNode.add item

  var rowsNode = newJArray()
  for row in rows:
    var arr = newJArray()
    for v in row:
      arr.add valueToJson(v)
    rowsNode.add arr

  result = newJObject()
  result["execTime"] = %execTime
  result["affectedRows"] = %affectedRows
  result["columns"] = columnsNode
  result["rows"] = rowsNode

proc runSql(e: RequestEvent) =
  # extra precaution in case invoked directly, like PocketBase's runSQL
  if e.auth.isNil or not e.auth.isSuperuser:
    raise forbiddenError("")

  let query = parseRunSqlBody(e)

  if query.len == 0:
    let errs = %*{"query": {"code": "validation_required",
      "message": "Cannot be blank."}}
    raise badRequestError(
      "An error occurred while validating the submitted data.", errs)
  if query.len > 5000:   # ozzo Length counts bytes (RuneLength would count runes)
    let errs = %*{"query": {
      "code": "validation_length_too_long",
      "message": "The length must be no more than 5000.",
      "params": {"max": 5000, "min": 0}
    }}
    raise badRequestError(
      "An error occurred while validating the submitted data.", errs)

  let result = executeQuery(e.app, query)
  e.json(200, result)

proc bindSqlApi*(app: App, api: RouterGroup[RequestEvent]) =
  ## Registers `POST /api/sql` on the `/api` group (superuser only).
  let group = api.group("/sql")
  discard group.bindMw(requireSuperuserAuth())
  discard group.post("", runSql)
