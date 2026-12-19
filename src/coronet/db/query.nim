## Tiny SELECT query builder and SQL quoting helpers.
##
## Mirrors the parts of PocketBase's `dbx.SelectQuery` and `dbx.DB` template
## processing that are used by the search/filter compiler. Identifiers are
## quoted with SQLite double quotes (see `quoteIdent` in db/sqlite.nim) and
## named parameters use SQLite's `:name` syntax.

import std/strutils
import ./sqlite

type
  JoinClause* = object
    kind*: string        # "LEFT JOIN", "INNER JOIN"
    table*: string       # already quoted table expression
    alias*: string       # already quoted alias or ""
    on*: string

  SelectQuery* = object
    `distinct`*: bool
    selects*: seq[string]        # raw select expressions; empty -> "*"
    fromExpr*: string            # e.g. "\"posts\""
    joins*: seq[JoinClause]
    wheres*: seq[string]         # ANDed, each wrapped in parentheses on build
    groupBy*: seq[string]
    orderBy*: seq[string]
    limit*: int                  # 0 = none
    offset*: int
    params*: Params              # named params (sqlite.nim `Params`)

# ---------------------------------------------------------------------------
# Param helpers
# ---------------------------------------------------------------------------

proc paramsSet*(p: var Params, name: string, val: DbValue) =
  for i in 0 ..< p.len:
    if p[i][0] == name:
      p[i][1] = val
      return
  p.add((name, val))

proc mergeParamsInto*(dest: var Params, src: Params) =
  for (k, v) in src:
    dest.paramsSet(k, v)

proc mergeParams*(a, b: Params): Params =
  result = @[]
  result.mergeParamsInto(a)
  result.mergeParamsInto(b)

proc paramsHas*(p: Params, name: string): bool =
  for (k, _) in p:
    if k == name:
      return true
  false

proc paramGet*(p: Params, name: string, val: var DbValue): bool =
  for (k, v) in p:
    if k == name:
      val = v
      return true
  false

proc dbValueEquals*(a, b: DbValue): bool =
  if a.kind != b.kind:
    return false
  case a.kind
  of dvNull: true
  of dvInt: a.i == b.i
  of dvFloat: a.f == b.f
  of dvText: a.s == b.s
  of dvBlob: a.b == b.b

# ---------------------------------------------------------------------------
# Identifier quoting / template marker processing
# ---------------------------------------------------------------------------

proc quoteSimpleTableName*(s: string): string =
  if s.len == 0 or s.contains('"') or s.contains('`'):
    return s
  quoteIdent(s)

proc quoteSimpleColumnName*(s: string): string =
  if s.len == 0 or s == "*" or s.contains('"') or s.contains('`'):
    return s
  quoteIdent(s)

proc quoteTableName*(s: string): string =
  ## Quotes a table name, schema.table pairs and leaves expressions untouched.
  let t = s.strip()
  if t.len == 0:
    return s
  if t.contains('(') or t.contains('"') or t.contains('`') or t.contains("{{"):
    return s
  if not t.contains('.'):
    return quoteSimpleTableName(t)
  var parts = t.split('.')
  for i in 0 ..< parts.len:
    parts[i] = quoteSimpleTableName(parts[i])
  parts.join(".")

proc quoteColumnName*(s: string): string =
  ## Quotes a column (optionally table.column) and leaves SQL expressions or
  ## already quoted identifiers untouched.
  if s.len == 0:
    return s
  if s.contains('(') or s.contains("{{") or s.contains("[[") or
     s.contains('"') or s.contains('`'):
    return s
  let t = s.strip()
  if t == "*":
    return "*"
  let pos = t.rfind('.')
  if pos >= 0:
    let prefix = quoteTableName(t[0 ..< pos]) & "."
    let col = t[pos + 1 .. ^1]
    return prefix & quoteSimpleColumnName(col)
  quoteSimpleColumnName(t)

proc isWordRuneChar(c: char): bool {.inline.} =
  c in {'a'..'z', 'A'..'Z', '0'..'9', '_'}

proc isMarkerInnerValid(s: string): bool =
  if s.len == 0:
    return false
  for c in s:
    if not (isWordRuneChar(c) or c == '-' or c == '.' or c == ' '):
      return false
  true

proc normalizeSql*(sql: string): string =
  ## Converts dbx-style template markers into plain SQLite SQL:
  ##
  ## * `{:name}` -> `:name`
  ## * `[[table.column]]` -> quoted column identifier
  ## * `{{table_alias}}` -> quoted table/alias identifier
  ##
  ## Already normalized SQL is left untouched, making this idempotent.
  result = newStringOfCap(sql.len + 16)
  var i = 0
  while i < sql.len:
    if sql[i] == '{' and i + 1 < sql.len:
      if sql[i + 1] == '{':
        let closePos = sql.find("}}", i + 2)
        if closePos >= 0:
          let inner = sql[i + 2 ..< closePos]
          if isMarkerInnerValid(inner):
            result.add quoteTableName(inner)
            i = closePos + 2
            continue
      elif sql[i + 1] == ':':
        var j = i + 2
        while j < sql.len and isWordRuneChar(sql[j]):
          inc j
        if j > i + 2 and j < sql.len and sql[j] == '}':
          result.add ':'
          result.add sql[i + 2 ..< j]
          i = j + 1
          continue
    elif sql[i] == '[' and i + 1 < sql.len and sql[i + 1] == '[':
      let closePos = sql.find("]]", i + 2)
      if closePos >= 0:
        let inner = sql[i + 2 ..< closePos]
        if isMarkerInnerValid(inner):
          result.add quoteColumnName(inner)
          i = closePos + 2
          continue
    result.add sql[i]
    inc i

# ---------------------------------------------------------------------------
# Select columns / order expressions
# ---------------------------------------------------------------------------

proc renderSelectCol(col: string): string =
  # Mirror dbx's selectRegex: `(?i:\s+as\s+|\s+)([\w\-_\.]+)$`.
  if col.len == 0:
    return col
  var suffixStart = col.len
  while suffixStart > 0:
    let c = col[suffixStart - 1]
    if isWordRuneChar(c) or c == '-' or c == '.':
      dec suffixStart
    else:
      break
  if suffixStart > 0 and suffixStart < col.len and
     col[suffixStart - 1] in {' ', '\t', '\n'}:
    var prefix = col[0 ..< suffixStart].strip(leading = false, trailing = true)
    var alias = col[suffixStart .. ^1]
    var hadAs = false
    if prefix.len >= 3 and prefix[^2 .. ^1].toLowerAscii == "as" and
       prefix[^3] in {' ', '\t', '\n'}:
      prefix = prefix[0 ..< prefix.len - 3].strip(leading = false, trailing = true)
      hadAs = true
    elif prefix.len >= 2 and prefix[^1].toLowerAscii == 's' and
         prefix[^2].toLowerAscii == 'a' and
         (prefix.len == 2 or prefix[^3] in {' ', '\t', '\n'}):
      # handled below by generic whitespace-stripping path
      discard
    if prefix.len > 0:
      discard hadAs
      return quoteColumnName(prefix) & " AS " & quoteSimpleColumnName(alias)
  quoteColumnName(col)

proc renderOrderExpr(col: string): string =
  # Mirror dbx's orderRegex: `\s+((?i)ASC|DESC)$`.
  if col.len == 0:
    return col
  var suffixStart = col.len
  while suffixStart > 0 and col[suffixStart - 1] in {'a'..'z', 'A'..'Z'}:
    dec suffixStart
  if suffixStart > 0 and suffixStart < col.len:
    let dir = col[suffixStart .. ^1]
    let upper = dir.toUpperAscii
    if (upper == "ASC" or upper == "DESC"):
      var wsEnd = suffixStart
      while wsEnd > 0 and col[wsEnd - 1] in {' ', '\t', '\n'}:
        dec wsEnd
      if wsEnd < suffixStart:
        let prefix = col[0 ..< wsEnd]
        if prefix.len > 0:
          return quoteColumnName(prefix) & " " & dir
  quoteColumnName(col)

proc renderFromExpr(fromExpr: string): string =
  let t = fromExpr.strip()
  if t.len == 0:
    return t
  if t.contains('(') or t.contains('"') or t.contains('`') or
     t.contains('{') or t.contains('[') or t.contains(':'):
    return t
  # Optional "<table> [AS] <alias>" handling.
  var idx = -1
  for i in countdown(t.len - 1, 0):
    if t[i] in {' ', '\t', '\n'}:
      idx = i
      break
  if idx > 0:
    let tablePart = t[0 ..< idx].strip()
    let aliasPart = t[idx + 1 .. ^1].strip()
    if tablePart.len > 0 and aliasPart.len > 0 and
       not aliasPart.contains(' '):
      var tbl = tablePart
      if tbl.len >= 3 and tbl[^2 .. ^1].toLowerAscii == "as" and
         tbl[^3] in {' ', '\t', '\n'}:
        tbl = tbl[0 ..< tbl.len - 3].strip()
      return quoteTableName(tbl) & " " & quoteSimpleTableName(aliasPart)
  quoteTableName(t)

proc renderWhereParts(wheres: seq[string]): string =
  var parts: seq[string]
  for w in wheres:
    if w.strip().len > 0:
      parts.add w
  if parts.len == 0:
    return ""
  result = parts[0]
  for i in 1 ..< parts.len:
    result = "(" & result & ") AND (" & parts[i] & ")"

# ---------------------------------------------------------------------------
# SelectQuery API
# ---------------------------------------------------------------------------

proc newSelect*(fromExpr: string): SelectQuery =
  SelectQuery(fromExpr: fromExpr, selects: @[], joins: @[], wheres: @[],
    groupBy: @[], orderBy: @[], `distinct`: false, limit: 0, offset: 0,
    params: @[])

proc andWhere*(q: var SelectQuery, expr: string, params: Params = @[]) =
  q.params.mergeParamsInto(params)
  q.wheres.add expr

proc addJoin*(q: var SelectQuery, kind, table, alias, on: string) =
  let jc = JoinClause(kind: kind, table: table, alias: alias, on: on)
  if alias.len > 0:
    for i in 0 ..< q.joins.len:
      if q.joins[i].alias == alias:
        q.joins[i] = jc
        return
  q.joins.add jc

proc addJoin*(q: var SelectQuery, kind, table, alias, on: string,
              params: Params) =
  q.params.mergeParamsInto(params)
  q.addJoin(kind, table, alias, on)

proc addJoin*(q: var SelectQuery, jc: JoinClause) =
  q.addJoin(jc.kind, jc.table, jc.alias, jc.on)

proc build*(q: SelectQuery): string =
  var sql = "SELECT "
  if q.`distinct`:
    sql.add "DISTINCT "
  if q.selects.len == 0:
    sql.add "*"
  else:
    var parts: seq[string]
    for s in q.selects:
      parts.add renderSelectCol(s)
    sql.add parts.join(", ")

  if q.fromExpr.len > 0:
    sql.add " FROM " & renderFromExpr(q.fromExpr)

  for j in q.joins:
    if j.kind.len > 0:
      sql.add " " & j.kind
    if j.table.len > 0:
      sql.add " " & quoteTableName(j.table)
    if j.alias.len > 0:
      sql.add " " & quoteSimpleTableName(j.alias)
    if j.on.strip().len > 0:
      sql.add " ON " & j.on

  let whereSql = renderWhereParts(q.wheres)
  if whereSql.len > 0:
    sql.add " WHERE " & whereSql

  if q.groupBy.len > 0:
    var gp: seq[string]
    for g in q.groupBy:
      gp.add quoteColumnName(g)
    sql.add " GROUP BY " & gp.join(", ")

  if q.orderBy.len > 0:
    var op: seq[string]
    for o in q.orderBy:
      op.add renderOrderExpr(o)
    sql.add " ORDER BY " & op.join(", ")

  if q.limit > 0:
    sql.add " LIMIT " & $q.limit
    if q.offset > 0:
      sql.add " OFFSET " & $q.offset
  elif q.offset > 0:
    sql.add " LIMIT -1 OFFSET " & $q.offset

  result = normalizeSql(sql)

proc countSql*(q: SelectQuery): string =
  ## Wraps the query (without ORDER BY / LIMIT / OFFSET) in
  ## `SELECT COUNT(*) FROM (...)`. DISTINCT is preserved by the subquery.
  var inner = q
  inner.orderBy = @[]
  inner.limit = 0
  inner.offset = 0
  result = "SELECT COUNT(*) FROM (" & inner.build() & ")"

# ---------------------------------------------------------------------------
# Process-unique parameter names
# ---------------------------------------------------------------------------

var globalParamCounter = 0

proc nextParamName*(prefix = "p"): string =
  inc globalParamCounter
  result = prefix & $globalParamCounter
