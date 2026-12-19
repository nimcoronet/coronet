## Port of PocketBase's `tools/search` package (filter/sort -> SQL compiler).
##
## Faithfully follows filter.go, sort.go, provider.go, identifier_macros.go,
## token_functions.go, multi_match_subquery.go and simple_field_resolver.go.
## Identifiers emitted by resolvers may use dbx-style `[[alias.column]]` markers;
## they are normalized to SQLite double-quoted identifiers at build boundaries.
## Named parameters use SQLite's `:name` syntax and the `sqlite.Params` type.

import std/[times, strutils, tables, json, math, unicode, algorithm]
import regex
import ../db/[sqlite, query]
import ../tools/[fexpr, inflector, security, datetime]

export sqlite.Params, sqlite.DbValue, sqlite.Row, sqlite.DbConn
export query.SelectQuery, query.JoinClause, query.newSelect, query.andWhere,
  query.addJoin, query.build, query.countSql, query.nextParamName,
  query.mergeParams, query.mergeParamsInto, query.paramsSet, query.normalizeSql

# ---------------------------------------------------------------------------
# Constants / errors
# ---------------------------------------------------------------------------

const
  DefaultPerPage* = 30
  DefaultFilterExprLimit* = 200
  DefaultSortExprLimit* = 8
  MaxPerPage* = 1000
  MaxFilterLength* = 3500
  MaxSortFieldLength* = 255
  SortAsc* = "ASC"
  SortDesc* = "DESC"
  RandomSortKey* = "@random"
  RowidSortKey* = "@rowid"

# ---------------------------------------------------------------------------
# Resolver types
# ---------------------------------------------------------------------------

type
  NullFallbackPreference* = enum
    NullFallbackAuto = 0,
    NullFallbackDisabled = 1,
    NullFallbackEnforced = 2

  Join* = object
    tableName*: string
    tableAlias*: string
    on*: string
    params*: Params

  MultiMatchSubquery* = object
    targetTableAlias*: string
    fromTableName*: string
    fromTableAlias*: string
    valueIdentifier*: string
    joins*: seq[Join]
    params*: Params

  ResolverResult* = object
    identifier*: string
    nullFallback*: NullFallbackPreference
    noCoalesce*: bool        # compatibility alias: true => NullFallbackDisabled
    params*: Params
    multiMatchSubquery*: ref MultiMatchSubquery
    afterBuild*: proc (expr: string): string

  FieldResolver* = ref object of RootObj
  SimpleFieldResolver* = ref object of FieldResolver
    allowedFields*: seq[string]

  SortField* = object
    name*: string
    direction*: string

  SearchResult* = object
    page*, perPage*, totalItems*, totalPages*: int
    rows*: seq[Row]

  TokenResolverFn* = proc (tok: Token): ResolverResult
  TokenFunction* = proc (argResolver: TokenResolverFn,
                         args: seq[Token]): ResolverResult

# ---------------------------------------------------------------------------
# Small value helpers
# ---------------------------------------------------------------------------

proc floatToGoString(f: float64): string =
  if f == 0.0:
    return "0"
  if f == f and abs(f) < 9.0e18 and f == trunc(f):
    return $int64(f)
  $f

proc dbValueToCastString(v: DbValue): string =
  case v.kind
  of dvNull: ""
  of dvInt: $v.i
  of dvFloat: floatToGoString(v.f)
  of dvText: v.s
  of dvBlob: ""

proc dbValueEq(a, b: DbValue): bool =
  dbValueEquals(a, b)

proc boolTrue(): DbValue = dbValue(true)
proc boolFalse(): DbValue = dbValue(false)

# ---------------------------------------------------------------------------
# Identifier macros
# ---------------------------------------------------------------------------

var macroTimeNow*: proc (): Time = proc (): Time = getTime()

proc formatPbTime(t: Time): string =
  $(PbDateTime(t: t, isSet: true))

proc makeUtcTime(year, month, day: int, hour = 0, minute = 0, second = 0,
                 nano = 0): Time =
  dateTime(year, Month(month), MonthdayRange(day), HourRange(hour),
    MinuteRange(minute), SecondRange(second), NanosecondRange(nano),
    utc()).toTime()

proc identifierMacros*(): OrderedTable[string, proc (): DbValue] =
  ## Returns the 16 identifier macros (`@now`, `@second`, ...) as thunks.
  ## Values are computed from `macroTimeNow().utc` (overridable in tests).
  result = initOrderedTable[string, proc (): DbValue]()
  result["@now"] = proc (): DbValue =
    let dt = macroTimeNow().utc
    dbValue(formatPbTime(makeUtcTime(dt.year, int(dt.month), dt.monthday,
      dt.hour, dt.minute, dt.second, dt.nanosecond)))
  result["@yesterday"] = proc (): DbValue =
    let t = macroTimeNow()
    dbValue(formatPbTime(t - initDuration(days = 1)))
  result["@tomorrow"] = proc (): DbValue =
    let t = macroTimeNow()
    dbValue(formatPbTime(t + initDuration(days = 1)))
  result["@second"] = proc (): DbValue =
    dbValue(macroTimeNow().utc.second)
  result["@minute"] = proc (): DbValue =
    dbValue(macroTimeNow().utc.minute)
  result["@hour"] = proc (): DbValue =
    dbValue(macroTimeNow().utc.hour)
  result["@day"] = proc (): DbValue =
    dbValue(macroTimeNow().utc.monthday)
  result["@month"] = proc (): DbValue =
    dbValue(int(macroTimeNow().utc.month))
  result["@weekday"] = proc (): DbValue =
    # Go Weekday: Sunday=0 .. Saturday=6; Nim Weekday: Monday=0 .. Sunday=6.
    let dt = macroTimeNow().utc
    dbValue((int(dt.weekday) + 1) mod 7)
  result["@year"] = proc (): DbValue =
    dbValue(macroTimeNow().utc.year)
  result["@todayStart"] = proc (): DbValue =
    let dt = macroTimeNow().utc
    let t = makeUtcTime(dt.year, int(dt.month), dt.monthday, 0, 0, 0, 0)
    dbValue(formatPbTime(t))
  result["@todayEnd"] = proc (): DbValue =
    let dt = macroTimeNow().utc
    let t = makeUtcTime(dt.year, int(dt.month), dt.monthday, 23, 59, 59,
      999999999)
    dbValue(formatPbTime(t))
  result["@monthStart"] = proc (): DbValue =
    let dt = macroTimeNow().utc
    let t = makeUtcTime(dt.year, int(dt.month), 1, 0, 0, 0, 0)
    dbValue(formatPbTime(t))
  result["@monthEnd"] = proc (): DbValue =
    let dt = macroTimeNow().utc
    var y = dt.year
    var m = int(dt.month) + 1
    if m > 12:
      m = 1
      inc y
    let nextFirst = makeUtcTime(y, m, 1, 0, 0, 0, 0)
    let t = nextFirst - initDuration(nanoseconds = 1)
    dbValue(formatPbTime(t))
  result["@yearStart"] = proc (): DbValue =
    let dt = macroTimeNow().utc
    let t = makeUtcTime(dt.year, 1, 1, 0, 0, 0, 0)
    dbValue(formatPbTime(t))
  result["@yearEnd"] = proc (): DbValue =
    let dt = macroTimeNow().utc
    let t = makeUtcTime(dt.year, 12, 31, 23, 59, 59, 999999999)
    dbValue(formatPbTime(t))

# ---------------------------------------------------------------------------
# MultiMatchSubquery
# ---------------------------------------------------------------------------

proc notAfterBuild(expr: string): string =
  if expr.len == 0:
    return ""
  "NOT (" & expr & ")"

proc buildMultiMatchRaw(m: MultiMatchSubquery, params: var Params): string =
  if m.targetTableAlias.len == 0 or m.fromTableName.len == 0 or
     m.fromTableAlias.len == 0:
    return "0=1"
  params.mergeParamsInto(m.params)
  var mergedJoins = ""
  for i, j in m.joins:
    if i > 0:
      mergedJoins.add " "
    mergedJoins.add "LEFT JOIN "
    mergedJoins.add quoteTableName(j.tableName)
    mergedJoins.add " "
    mergedJoins.add quoteTableName(j.tableAlias)
    if j.on.strip().len > 0 or j.params.len > 0:
      params.mergeParamsInto(j.params)
      if j.on.strip().len > 0:
        mergedJoins.add " ON "
        mergedJoins.add j.on
  result = "SELECT " & quoteColumnName(m.valueIdentifier) &
    " as " & quoteIdent("multiMatchValue") &
    " FROM " & quoteTableName(m.fromTableName) & " " &
    quoteTableName(m.fromTableAlias) & " " & mergedJoins &
    " WHERE " & quoteColumnName(m.fromTableAlias & ".id") & " = " &
    quoteColumnName(m.targetTableAlias & ".id")

proc build*(m: MultiMatchSubquery, params: var Params): string =
  normalizeSql(buildMultiMatchRaw(m, params))

proc build*(m: MultiMatchSubquery): string =
  var params: Params = @[]
  result = build(m, params)

# ---------------------------------------------------------------------------
# Token functions
# ---------------------------------------------------------------------------

proc geoDistanceFunction*(argResolver: TokenResolverFn,
                          args: seq[Token]): ResolverResult =
  if args.len != 4:
    raise newException(ValueError,
      "[geoDistance] expected 4 arguments, got " & $args.len)
  var resolvedArgs: seq[ResolverResult] = @[]
  for i, arg in args:
    if arg.kind != tkIdentifier and arg.kind != tkNumber:
      raise newException(ValueError,
        "[geoDistance] argument " & $i & " must be an identifier or number")
    var r: ResolverResult
    try:
      r = argResolver(arg)
    except ValueError as e:
      raise newException(ValueError,
        "[geoDistance] failed to resolve argument " & $i & ": " & e.msg)
    resolvedArgs.add r
  let lonA = resolvedArgs[0].identifier
  let latA = resolvedArgs[1].identifier
  let lonB = resolvedArgs[2].identifier
  let latB = resolvedArgs[3].identifier
  result = ResolverResult(
    nullFallback: NullFallbackDisabled,
    noCoalesce: true,
    identifier: "(6371 * acos(min(1, max(-1, " &
      "cos(radians(" & latA & ")) * cos(radians(" & latB & ")) * " &
      "cos(radians(" & lonB & ") - radians(" & lonA & ")) + " &
      "sin(radians(" & latA & ")) * sin(radians(" & latB & "))" &
      "))))",
    params: mergeParams(mergeParams(resolvedArgs[0].params,
                                    resolvedArgs[1].params),
                        mergeParams(resolvedArgs[2].params,
                                    resolvedArgs[3].params)))

proc concatUniqueParams(dest: var Params, newParams: Params) =
  for (k, v) in newParams:
    var found: DbValue
    if dest.paramGet(k, found):
      if not dbValueEq(found, v):
        raise newException(ValueError, "conflicting param key " & k)
      continue
    dest.add((k, v))

proc strftimeFunction*(argResolver: TokenResolverFn,
                       args: seq[Token]): ResolverResult =
  let totalArgs = args.len
  if totalArgs < 1:
    raise newException(ValueError,
      "[strftime] expected at least 1 arguments, got " & $totalArgs)
  if totalArgs > 10:
    raise newException(ValueError,
      "[strftime] too many arguments (max allowed 10, got " & $totalArgs & ")")

  if args[0].kind != tkText:
    raise newException(ValueError,
      "[strftime] expects the first argument to be a format string")

  var formatArgResult: ResolverResult
  try:
    formatArgResult = argResolver(args[0])
  except ValueError as e:
    raise newException(ValueError,
      "[strftime] failed to resolve format argument: " & e.msg)

  if totalArgs == 1:
    formatArgResult.nullFallback = NullFallbackEnforced
    formatArgResult.identifier = "strftime(" & formatArgResult.identifier & ")"
    return formatArgResult

  if args[1].kind != tkText and args[1].kind != tkIdentifier and
     args[1].kind != tkNumber:
    raise newException(ValueError,
      "[strftime] expects the second argument to be of a valid time-value type")

  var timeValueArgResult: ResolverResult
  try:
    timeValueArgResult = argResolver(args[1])
  except ValueError as e:
    raise newException(ValueError,
      "[strftime] failed to resolve time-value argument: " & e.msg)

  var resolvedModifierArgs: seq[ResolverResult] = @[]
  for i in 2 ..< totalArgs:
    let arg = args[i]
    if arg.kind != tkText:
      raise newException(ValueError,
        "[strftime] invalid modifier argument " & $(i - 2) &
        " - can be only string")
    var r: ResolverResult
    try:
      r = argResolver(arg)
    except ValueError as e:
      raise newException(ValueError,
        "[strftime] failed to resolve modifier argument " & $(i - 2) &
        ": " & e.msg)
    resolvedModifierArgs.add r

  result = ResolverResult(nullFallback: NullFallbackEnforced, params: @[])
  var identifiers: seq[string] = @[]

  identifiers.add formatArgResult.identifier
  concatUniqueParams(result.params, formatArgResult.params)

  identifiers.add timeValueArgResult.identifier
  concatUniqueParams(result.params, timeValueArgResult.params)

  for m in resolvedModifierArgs:
    identifiers.add m.identifier
    concatUniqueParams(result.params, m.params)

  result.identifier = "strftime(" & identifiers.join(",") & ")"

  if timeValueArgResult.multiMatchSubquery != nil:
    identifiers[1] = timeValueArgResult.multiMatchSubquery.valueIdentifier
    result.multiMatchSubquery = timeValueArgResult.multiMatchSubquery
    result.multiMatchSubquery.valueIdentifier =
      "strftime(" & identifiers.join(",") & ")"
    concatUniqueParams(result.multiMatchSubquery.params, result.params)

proc tokenFunctions*(): Table[string, TokenFunction] =
  result = initTable[string, TokenFunction]()
  result["geoDistance"] = geoDistanceFunction
  result["strftime"] = strftimeFunction

# ---------------------------------------------------------------------------
# Field resolvers
# ---------------------------------------------------------------------------

method resolve*(r: FieldResolver, field: string): ResolverResult {.base.} =
  raise newException(ValueError, "failed to resolve field " & goQuote(field))

method updateQuery*(r: FieldResolver, q: var SelectQuery) {.base.} =
  discard

proc newSimpleFieldResolver*(allowedFields: varargs[string]):
    SimpleFieldResolver =
  SimpleFieldResolver(allowedFields: @allowedFields)

proc newSimpleFieldResolver*(allowedFields: seq[string]):
    SimpleFieldResolver =
  SimpleFieldResolver(allowedFields: allowedFields)

proc existInSliceWithRegex(field: string, allowed: seq[string]): bool =
  if allowed.len == 0:
    return true
  for pattern in allowed:
    if pattern.len >= 2 and pattern[0] == '^' and pattern[^1] == '$':
      try:
        let re = re2(pattern)
        if contains(field, re):
          return true
      except RegexError:
        discard
    else:
      if field == pattern:
        return true
  false

proc isGoAtoi(s: string): bool =
  if s.len == 0:
    return false
  var i = 0
  if s[0] == '+' or s[0] == '-':
    i = 1
  if i >= s.len:
    return false
  while i < s.len:
    if s[i] < '0' or s[i] > '9':
      return false
    inc i
  try:
    discard parseBiggestInt(s)
    true
  except ValueError:
    false

method resolve*(r: SimpleFieldResolver, field: string): ResolverResult =
  if not existInSliceWithRegex(field, r.allowedFields):
    raise newException(ValueError, "failed to resolve field " & goQuote(field))
  let parts = field.split('.')
  if parts.len == 1:
    return ResolverResult(identifier: "[[" & columnify(parts[0]) & "]]",
      nullFallback: NullFallbackAuto)
  var jsonPath = "$"
  for i in 1 ..< parts.len:
    let part = parts[i]
    if isGoAtoi(part):
      jsonPath.add "[" & columnify(part) & "]"
    else:
      jsonPath.add "." & columnify(part)
  result = ResolverResult(
    nullFallback: NullFallbackDisabled,
    noCoalesce: true,
    identifier: "JSON_EXTRACT([[" & columnify(parts[0]) & "]], '" &
      jsonPath & "')")

method updateQuery*(r: SimpleFieldResolver, q: var SelectQuery) =
  discard

# ---------------------------------------------------------------------------
# Filter compilation
# ---------------------------------------------------------------------------

proc effectiveFallback(res: ResolverResult): NullFallbackPreference =
  if res.nullFallback != NullFallbackAuto:
    res.nullFallback
  elif res.noCoalesce:
    NullFallbackDisabled
  else:
    NullFallbackAuto

proc mergeLR(params: var Params, left, right: ResolverResult) =
  params.mergeParamsInto(left.params)
  params.mergeParamsInto(right.params)

proc hasEmptyParamValue(res: ResolverResult): bool =
  for (_, v) in res.params:
    case v.kind
    of dvNull: return true
    of dvText:
      if v.s.len == 0:
        return true
    else: discard
  false

proc isEmptyIdentifier(res: ResolverResult): bool =
  let low = res.identifier.toLowerAscii()
  low == "" or low == "null" or low == "''" or low == "\"\"" or low == "``"

proc isKnownNonEmptyIdentifier(res: ResolverResult): bool =
  if effectiveFallback(res) == NullFallbackEnforced:
    return false
  let low = res.identifier.toLowerAscii()
  if low == "1" or low == "0" or low == "false" or low == "true":
    return true
  res.params.len > 0 and not hasEmptyParamValue(res) and
    not isEmptyIdentifier(res)

proc resolveEqualExpr(equal: bool, left, right: ResolverResult,
                      params: var Params): string =
  var equalOp = "="
  var nullEqualOp = "IS"
  var concatOp = "OR"
  var nullExpr = "IS NULL"
  if not equal:
    equalOp = "IS NOT"
    nullEqualOp = equalOp
    concatOp = "AND"
    nullExpr = "IS NOT NULL"

  if effectiveFallback(left) == NullFallbackDisabled or
     effectiveFallback(right) == NullFallbackDisabled:
    mergeLR(params, left, right)
    return left.identifier & " " & nullEqualOp & " " & right.identifier

  let isLeftEmpty = isEmptyIdentifier(left) or
    (effectiveFallback(left) == NullFallbackAuto and left.params.len == 1 and
     hasEmptyParamValue(left))
  let isRightEmpty = isEmptyIdentifier(right) or
    (effectiveFallback(right) == NullFallbackAuto and right.params.len == 1 and
     hasEmptyParamValue(right))

  mergeLR(params, left, right)

  if isLeftEmpty and isRightEmpty:
    return "'' " & equalOp & " ''"

  if isKnownNonEmptyIdentifier(left) or isKnownNonEmptyIdentifier(right):
    let leftIdent = if isLeftEmpty: "''" else: left.identifier
    let rightIdent = if isRightEmpty: "''" else: right.identifier
    return leftIdent & " " & equalOp & " " & rightIdent

  if isLeftEmpty:
    return "('' " & equalOp & " " & right.identifier & " " & concatOp & " " &
      right.identifier & " " & nullExpr & ")"

  if isRightEmpty:
    return "(" & left.identifier & " " & equalOp & " '' " & concatOp & " " &
      left.identifier & " " & nullExpr & ")"

  "COALESCE(" & left.identifier & ", '') " & equalOp & " COALESCE(" &
    right.identifier & ", '')"

proc isAnyMatchOp(op: SignOp): bool =
  case op
  of signAnyEq, signAnyNeq, signAnyLike, signAnyNlike,
     signAnyLt, signAnyLte, signAnyGt, signAnyGte:
    true
  else:
    false

proc containsUnescapedChar(str: string, ch: Rune): bool =
  var prev = Rune(0)
  let backslash = Rune(ord('\\'))
  for c in toRunes(str):
    if c == ch and prev != backslash:
      return true
    if c == backslash and prev == backslash:
      prev = Rune(0)
    else:
      prev = c
  false

proc escapeUnescapedChars(str: string, escapeChars: seq[Rune]): string =
  let rs = toRunes(str)
  let total = rs.len
  var reversed: seq[Rune] = @[]
  var match = false
  for i in countdown(total - 1, 0):
    if match:
      if rs[i] != Rune(ord('\\')):
        reversed.add Rune(ord('\\'))
      match = false
    else:
      for ec in escapeChars:
        if rs[i] == ec:
          match = true
          break
    reversed.add rs[i]
    if i == 0 and match:
      reversed.add Rune(ord('\\'))
  var l = 0
  var r = reversed.len - 1
  while l < r:
    swap(reversed[l], reversed[r])
    inc l
    dec r
  result = ""
  for item in reversed:
    result.add toUTF8(item)

proc wrapLikeParams(params: Params): Params =
  result = @[]
  let esc = @[Rune(ord('\\')), Rune(ord('%')), Rune(ord('_'))]
  let pct = Rune(ord('%'))
  for (k, v) in params:
    var vStr = dbValueToCastString(v)
    if not containsUnescapedChar(vStr, pct):
      vStr = escapeUnescapedChars(vStr, esc)
      vStr = "%" & vStr & "%"
    result.add((k, dbValue(vStr)))

proc buildResolversExpr(left: ResolverResult, op: SignOp,
                        right: ResolverResult, params: var Params): string

proc buildManyVsMany(left: ResolverResult, op: SignOp,
                     right: ResolverResult, params: var Params): string =
  if left.multiMatchSubquery == nil or right.multiMatchSubquery == nil:
    return "0=1"
  let lAlias = "__ml" & pseudorandomString(8)
  let rAlias = "__mr" & pseudorandomString(8)
  let lRes = ResolverResult(
    nullFallback: effectiveFallback(left),
    identifier: "[[" & lAlias & ".multiMatchValue]]")
  var rRes = ResolverResult(
    nullFallback: effectiveFallback(right),
    identifier: "[[" & rAlias & ".multiMatchValue]]")
  rRes.afterBuild = proc (expr: string): string = notAfterBuild(expr)
  let whereExpr = buildResolversExpr(lRes, op, rRes, params)
  let leftSql = buildMultiMatchRaw(left.multiMatchSubquery[], params)
  let rightSql = buildMultiMatchRaw(right.multiMatchSubquery[], params)
  result = "NOT EXISTS (SELECT 1 FROM (" & leftSql & ") {{" & lAlias &
    "}} LEFT JOIN (" & rightSql & ") {{" & rAlias & "}} WHERE " &
    whereExpr & ")"

proc buildManyVsOne(nullFallback: NullFallbackPreference,
                    subQuery: ref MultiMatchSubquery,
                    op: SignOp, otherOperand: ResolverResult,
                    inverse: bool, params: var Params): string =
  if subQuery == nil:
    return "0=1"
  let alias = "__sm" & pseudorandomString(8)
  var r1 = ResolverResult(
    nullFallback: nullFallback,
    identifier: "[[" & alias & ".multiMatchValue]]")
  r1.afterBuild = proc (expr: string): string = notAfterBuild(expr)
  let r2 = ResolverResult(
    identifier: otherOperand.identifier,
    params: otherOperand.params)
  var whereExpr: string
  if inverse:
    whereExpr = buildResolversExpr(r2, op, r1, params)
  else:
    whereExpr = buildResolversExpr(r1, op, r2, params)
  let subSql = buildMultiMatchRaw(subQuery[], params)
  result = "NOT EXISTS (SELECT 1 FROM (" & subSql & ") {{" & alias &
    "}} WHERE " & whereExpr & ")"

proc buildResolversExpr(left: ResolverResult, op: SignOp,
                        right: ResolverResult, params: var Params): string =
  var expr = ""
  case op
  of signEq, signAnyEq:
    expr = resolveEqualExpr(true, left, right, params)
  of signNeq, signAnyNeq:
    expr = resolveEqualExpr(false, left, right, params)
  of signLike, signAnyLike:
    if right.params.len == 0:
      expr = left.identifier & " LIKE ('%' || " & right.identifier &
        " || '%') ESCAPE '\\'"
      params.mergeParamsInto(left.params)
    else:
      expr = left.identifier & " LIKE " & right.identifier & " ESCAPE '\\'"
      params.mergeParamsInto(left.params)
      params.mergeParamsInto(wrapLikeParams(right.params))
  of signNlike, signAnyNlike:
    if right.params.len == 0:
      expr = left.identifier & " NOT LIKE ('%' || " & right.identifier &
        " || '%') ESCAPE '\\'"
      params.mergeParamsInto(left.params)
    else:
      expr = left.identifier & " NOT LIKE " & right.identifier & " ESCAPE '\\'"
      params.mergeParamsInto(left.params)
      params.mergeParamsInto(wrapLikeParams(right.params))
  of signLt, signAnyLt:
    expr = left.identifier & " < " & right.identifier
    mergeLR(params, left, right)
  of signLte, signAnyLte:
    expr = left.identifier & " <= " & right.identifier
    mergeLR(params, left, right)
  of signGt, signAnyGt:
    expr = left.identifier & " > " & right.identifier
    mergeLR(params, left, right)
  of signGte, signAnyGte:
    expr = left.identifier & " >= " & right.identifier
    mergeLR(params, left, right)

  if not isAnyMatchOp(op):
    if left.multiMatchSubquery != nil and right.multiMatchSubquery != nil:
      let mm = buildManyVsMany(left, op, right, params)
      expr = "((" & expr & ") AND (" & mm & "))"
    elif left.multiMatchSubquery != nil:
      let mm = buildManyVsOne(effectiveFallback(left),
        left.multiMatchSubquery, op, right, false, params)
      expr = "((" & expr & ") AND (" & mm & "))"
    elif right.multiMatchSubquery != nil:
      let mm = buildManyVsOne(effectiveFallback(right),
        right.multiMatchSubquery, op, left, true, params)
      expr = "((" & expr & ") AND (" & mm & "))"

  if left.afterBuild != nil:
    expr = left.afterBuild(expr)
  if right.afterBuild != nil:
    expr = right.afterBuild(expr)
  expr

proc resolveToken(token: Token, fieldResolver: FieldResolver): ResolverResult

proc resolveTokenizedExpr(left: Token, op: SignOp, right: Token,
                          fieldResolver: FieldResolver,
                          params: var Params): string =
  var lResult: ResolverResult
  try:
    lResult = resolveToken(left, fieldResolver)
  except ValueError as e:
    raise newException(ValueError,
      "invalid left operand " & goQuote(left.literal) & " - " & e.msg)
  if lResult.identifier.len == 0:
    raise newException(ValueError,
      "invalid left operand " & goQuote(left.literal) & " - <nil>")

  var rResult: ResolverResult
  try:
    rResult = resolveToken(right, fieldResolver)
  except ValueError as e:
    raise newException(ValueError,
      "invalid right operand " & goQuote(right.literal) & " - " & e.msg)
  if rResult.identifier.len == 0:
    raise newException(ValueError,
      "invalid right operand " & goQuote(right.literal) & " - <nil>")

  buildResolversExpr(lResult, op, rResult, params)

proc resolveToken(token: Token, fieldResolver: FieldResolver): ResolverResult =
  case token.kind
  of tkIdentifier:
    let macros = identifierMacros()
    if macros.hasKey(token.literal):
      let placeholder = "t" & pseudorandomString(8)
      var macroValue: DbValue
      try:
        macroValue = macros[token.literal]()
      except ValueError as e:
        raise newException(ValueError, token.literal & ": " & e.msg)
      return ResolverResult(
        identifier: ":" & placeholder,
        params: @[(placeholder, macroValue)])

    var resolverErr = ""
    var res: ResolverResult
    try:
      res = fieldResolver.resolve(token.literal)
    except ValueError as e:
      resolverErr = e.msg
    if resolverErr.len > 0 or res.identifier.len == 0:
      let low = token.literal.toLowerAscii()
      if low == "null":
        return ResolverResult(identifier: "NULL")
      if low == "true":
        return ResolverResult(identifier: "1")
      if low == "false":
        return ResolverResult(identifier: "0")
      if resolverErr.len > 0:
        raise newException(ValueError, resolverErr)
      return res
    return res

  of tkText:
    let placeholder = "t" & pseudorandomString(8)
    return ResolverResult(
      identifier: ":" & placeholder,
      params: @[(placeholder, dbValue(token.literal))])

  of tkNumber:
    let placeholder = "t" & pseudorandomString(8)
    var f = 0.0
    try:
      f = parseFloat(token.literal)
    except ValueError:
      f = 0.0
    return ResolverResult(
      identifier: ":" & placeholder,
      params: @[(placeholder, dbValue(f))])

  of tkFunction:
    let fns = tokenFunctions()
    if not fns.hasKey(token.literal):
      raise newException(ValueError,
        "unknown function " & goQuote(token.literal))
    let fn = fns[token.literal]
    let argResolver: TokenResolverFn = proc (tok: Token): ResolverResult =
      resolveToken(tok, fieldResolver)
    return fn(argResolver, token.args)

  else:
    raise newException(ValueError,
      "unsupported token type " & goQuote($token.kind))

# ---------------------------------------------------------------------------
# Placeholder replacement / serialization
# ---------------------------------------------------------------------------

proc detJson(node: JsonNode): string =
  if node.isNil:
    return "null"
  case node.kind
  of JNull: "null"
  of JBool: (if node.getBool(): "true" else: "false")
  of JInt: $node.getBiggestInt()
  of JFloat: floatToGoString(node.getFloat())
  of JString: $node
  of JArray:
    var parts: seq[string] = @[]
    for item in node:
      parts.add detJson(item)
    "[" & parts.join(",") & "]"
  of JObject:
    var keys: seq[string] = @[]
    for k, _ in node:
      keys.add k
    keys.sort()
    var parts: seq[string] = @[]
    for k in keys:
      parts.add ($newJString(k) & ":" & detJson(node[k]))
    "{" & parts.join(",") & "}"

proc serializePlaceholderValue(v: DbValue): string =
  case v.kind
  of dvNull: "null"
  of dvInt: $v.i
  of dvFloat: floatToGoString(v.f)
  of dvText: goQuote(v.s)
  of dvBlob: goQuote("")

proc serializePlaceholderValue(v: JsonNode): string =
  if v.isNil:
    return "null"
  case v.kind
  of JNull: "null"
  of JBool: (if v.getBool(): "true" else: "false")
  of JInt: $v.getBiggestInt()
  of JFloat: floatToGoString(v.getFloat())
  of JString: goQuote(v.getStr())
  of JArray, JObject: goQuote(detJson(v))

proc replaceWithPairs(raw: string, pairs: seq[(string, string)]): string =
  if pairs.len == 0:
    return raw
  result = newStringOfCap(raw.len + 32)
  var i = 0
  while i < raw.len:
    var matched = false
    for (old, repl) in pairs:
      if old.len > 0 and i + old.len <= raw.len and
         raw[i ..< i + old.len] == old:
        result.add repl
        i += old.len
        matched = true
        break
    if not matched:
      result.add raw[i]
      inc i

proc replacePlaceholders*(raw: string, replacements: Params): string =
  var pairs: seq[(string, string)] = @[]
  for (k, v) in replacements:
    pairs.add(("{:" & k & "}", serializePlaceholderValue(v)))
  replaceWithPairs(raw, pairs)

proc replacePlaceholders*(raw: string, replacements: JsonNode): string =
  if replacements.isNil:
    return raw
  var pairs: seq[(string, string)] = @[]
  case replacements.kind
  of JObject:
    for k, v in replacements:
      pairs.add(("{:" & k & "}", serializePlaceholderValue(v)))
  of JArray:
    # Not used by Go, but accept an array of {key,value} objects gracefully.
    for item in replacements:
      if item.kind == JObject and item.hasKey("key") and item.hasKey("value"):
        pairs.add(("{:" & item["key"].getStr() & "}",
          serializePlaceholderValue(item["value"])))
  else:
    discard
  replaceWithPairs(raw, pairs)

# ---------------------------------------------------------------------------
# AST -> SQL
# ---------------------------------------------------------------------------

proc buildParsedFilterExpr(data: seq[ExprGroup], fieldResolver: FieldResolver,
                           maxExpressions: var int,
                           params: var Params): string =
  if data.len == 0:
    raise newException(ValueError, "empty filter expression")
  var parts: seq[string] = @[]
  for group in data:
    var expr = ""
    case group.kind
    of ekExpr:
      if maxExpressions <= 0:
        raise newException(ValueError, "max filter expressions limit reached")
      dec maxExpressions
      expr = resolveTokenizedExpr(group.left, group.op, group.right,
        fieldResolver, params)
    of ekGroup:
      expr = buildParsedFilterExpr(group.items, fieldResolver, maxExpressions,
        params)
    if parts.len > 0:
      let op = if group.join == joinOr: "OR" else: "AND"
      parts.add op
    parts.add expr

  var stringParts: seq[string] = @[]
  for p in parts:
    if p.len > 0:
      stringParts.add p
  if stringParts.len == 0:
    return ""
  if stringParts.len == 1:
    let upper = stringParts[0].toUpperAscii()
    if not upper.contains(" AND ") and not upper.contains(" OR "):
      return stringParts[0]
  "(" & stringParts.join(" ") & ")"

proc buildFilterExprWithLimit*(filter: string, resolver: FieldResolver,
                               maxExpressions: int,
                               replacements: Params): (string, Params) =
  var raw = filter
  if replacements.len > 0:
    raw = replacePlaceholders(raw, replacements)
  let data = parse(raw)
  var params: Params = @[]
  var maxExpr = maxExpressions
  let sql = buildParsedFilterExpr(data, resolver, maxExpr, params)
  (normalizeSql(sql), params)

proc buildFilterExprWithLimit*(filter: string, resolver: FieldResolver,
                               maxExpressions: int): (string, Params) =
  buildFilterExprWithLimit(filter, resolver, maxExpressions, Params(@[]))

proc buildFilterExprWithLimit*(filter: string, resolver: FieldResolver,
                               maxExpressions: int,
                               replacements: JsonNode): (string, Params) =
  var raw = filter
  if not replacements.isNil:
    raw = replacePlaceholders(raw, replacements)
  let data = parse(raw)
  var params: Params = @[]
  var maxExpr = maxExpressions
  let sql = buildParsedFilterExpr(data, resolver, maxExpr, params)
  (normalizeSql(sql), params)

proc buildFilterExpr*(filter: string, resolver: FieldResolver):
    (string, Params) =
  buildFilterExprWithLimit(filter, resolver, DefaultFilterExprLimit)

proc buildFilterExpr*(filter: string, resolver: FieldResolver,
                      replacements: Params): (string, Params) =
  buildFilterExprWithLimit(filter, resolver, DefaultFilterExprLimit,
    replacements)

proc buildFilterExpr*(filter: string, resolver: FieldResolver,
                      replacements: JsonNode): (string, Params) =
  buildFilterExprWithLimit(filter, resolver, DefaultFilterExprLimit,
    replacements)

# ---------------------------------------------------------------------------
# Sort
# ---------------------------------------------------------------------------

proc parseSortFromString*(s: string): seq[SortField] =
  result = @[]
  let data = s.split(',')
  for field in data:
    let f = field.strip()
    if f.startsWith("-"):
      result.add SortField(name: f[1 .. ^1], direction: SortDesc)
    else:
      let name = if f.startsWith("+"): f[1 .. ^1] else: f
      result.add SortField(name: name, direction: SortAsc)

proc buildSortExpr*(f: SortField, resolver: FieldResolver): string =
  if f.name == RandomSortKey:
    return "RANDOM()"
  if f.name == RowidSortKey:
    return "[[" & "_rowid_" & "]] " & f.direction
  var res: ResolverResult
  var failed = false
  try:
    res = resolver.resolve(f.name)
  except ValueError:
    failed = true
  if failed or res.params.len > 0 or res.identifier.len == 0 or
     res.identifier.toLowerAscii() == "null":
    raise newException(ValueError, "invalid sort field " & goQuote(f.name))
  res.identifier & " " & f.direction

# ---------------------------------------------------------------------------
# Provider / search execution
# ---------------------------------------------------------------------------

proc aliasOrIdentifier*(s: string): string =
  ## Approximates dbutils.AliasOrIdentifier: extracts the trailing alias of a
  ## table expression if present, else returns the identifier unchanged.
  let t = s.strip()
  if t.len == 0:
    return t
  # Find last whitespace outside of quotes/parentheses.
  var inSingle = false
  var inDouble = false
  var depth = 0
  var lastWs = -1
  for i, c in t:
    if c == '\'' and not inDouble:
      inSingle = not inSingle
    elif c == '"' and not inSingle:
      inDouble = not inDouble
    elif not inSingle and not inDouble:
      if c == '(': inc depth
      elif c == ')': dec depth
      elif (c == ' ' or c == '\t' or c == '\n') and depth == 0:
        lastWs = i
  if lastWs < 0:
    return t
  var alias = t[lastWs + 1 .. ^1].strip()
  if alias.len == 0:
    return t
  if alias.len >= 2 and alias[0] == '"' and alias[^1] == '"':
    alias = alias[1 .. ^2]
  elif alias.len >= 2 and alias[0] == '`' and alias[^1] == '`':
    alias = alias[1 .. ^2]
  # If the token before alias is "as" (or there is just whitespace), alias is valid.
  let before = t[0 ..< lastWs].strip()
  if before.len == 0:
    return t
  if before.toLowerAscii().endsWith(" as"):
    return alias
  # Table expression followed by plain alias.
  if not before.contains(' '):
    return alias
  # Fall back to the alias for expressions like `json_each(...) alias` too.
  t

proc normalizePerPage(perPage, maxPerPage, defaultPerPage: int): int =
  if perPage <= 0:
    defaultPerPage
  elif perPage > maxPerPage:
    maxPerPage
  else:
    perPage

proc execSearch*(db: DbConn, baseQuery: SelectQuery, resolver: FieldResolver,
                 filters: seq[string], sorts: seq[SortField],
                 page, perPage: int, skipTotal: bool,
                 maxPerPage = MaxPerPage,
                 defaultPerPage = DefaultPerPage,
                 maxFilterExprLimit = DefaultFilterExprLimit,
                 maxSortExprLimit = DefaultSortExprLimit,
                 countCol = "id"): SearchResult =
  var modelsQuery = baseQuery
  for f in filters:
    if f.len > MaxFilterLength:
      raise newException(ValueError, "max filter length limit reached")
    let (expr, fparams) = buildFilterExprWithLimit(f, resolver,
      maxFilterExprLimit)
    if expr.len > 0:
      modelsQuery.andWhere(expr, fparams)

  if sorts.len > maxSortExprLimit:
    raise newException(ValueError, "max sort expressions limit reached")
  for sortField in sorts:
    if sortField.name.len > MaxSortFieldLength:
      raise newException(ValueError, "max sort field length limit reached")
    var expr = buildSortExpr(sortField, resolver)
    if expr.len > 0:
      if sortField.name == RowidSortKey and not expr.contains("."):
        if modelsQuery.fromExpr.len > 0:
          let fromCol = columnify(aliasOrIdentifier(modelsQuery.fromExpr))
          expr = quoteIdent(fromCol) & "." & expr
      modelsQuery.orderBy.add expr

  resolver.updateQuery(modelsQuery)

  var pageVal = page
  var perPageVal = perPage
  if pageVal <= 0:
    pageVal = 1
  perPageVal = normalizePerPage(perPageVal, maxPerPage, defaultPerPage)

  var totalCount = -1
  var totalPages = -1

  if not skipTotal:
    var countQuery = modelsQuery
    var col = countCol
    if countQuery.fromExpr.len > 0:
      let firstFrom = aliasOrIdentifier(countQuery.fromExpr)
      col = firstFrom & "." & col
    countQuery.`distinct` = false
    countQuery.selects = @["COUNT(DISTINCT " & quoteColumnName(col) & ")"]
    countQuery.groupBy = @[]
    countQuery.orderBy = @[]
    let countSqlStr = countQuery.build()
    let countVal = db.scalar(countSqlStr, countQuery.params)
    totalCount = int(countVal.getInt())
    if totalCount == 0:
      totalPages = 0
    else:
      totalPages = int(ceil(float64(totalCount) / float64(perPageVal)))

  modelsQuery.limit = perPageVal
  modelsQuery.offset = perPageVal * (pageVal - 1)
  let rows = db.query(modelsQuery.build(), modelsQuery.params)

  SearchResult(page: pageVal, perPage: perPageVal, totalItems: totalCount,
    totalPages: totalPages, rows: rows)

proc search*(db: DbConn, q: SelectQuery, resolver: FieldResolver,
             page, perPage: int, filter: string, sort: string,
             skipTotal: bool, maxPerPage = 1000, defaultPerPage = 30,
             maxFilterExprLimit = DefaultFilterExprLimit,
             maxSortExprLimit = DefaultSortExprLimit,
             countCol = "id"): SearchResult =
  var filters: seq[string] = @[]
  if filter.len > 0:
    filters.add filter
  var sorts: seq[SortField] = @[]
  if sort.len > 0:
    sorts = parseSortFromString(sort)
  execSearch(db, q, resolver, filters, sorts, page, perPage, skipTotal,
    maxPerPage, defaultPerPage, maxFilterExprLimit, maxSortExprLimit, countCol)

# ---------------------------------------------------------------------------
# Provider (URL params parsing + execution, mirrors provider.go)
# ---------------------------------------------------------------------------

type
  Provider* = ref object
    fieldResolver*: FieldResolver
    query*: SelectQuery
    hasQuery*: bool
    countCol*: string
    sorts*: seq[SortField]
    filters*: seq[string]
    page*: int
    perPage*: int
    skipTotal*: bool
    maxFilterExprLimit*: int
    maxSortExprLimit*: int

proc newProvider*(fieldResolver: FieldResolver): Provider =
  Provider(fieldResolver: fieldResolver, hasQuery: false, countCol: "id",
    sorts: @[], filters: @[], page: 1, perPage: DefaultPerPage,
    skipTotal: false, maxFilterExprLimit: DefaultFilterExprLimit,
    maxSortExprLimit: DefaultSortExprLimit)

proc withMaxFilterExprLimit*(p: Provider, max: int): Provider =
  p.maxFilterExprLimit = max
  p

proc withMaxSortExprLimit*(p: Provider, max: int): Provider =
  p.maxSortExprLimit = max
  p

proc withQuery*(p: Provider, q: SelectQuery): Provider =
  p.query = q
  p.hasQuery = true
  p

proc withoutQuery*(p: Provider): Provider =
  p.hasQuery = false
  p

proc withSkipTotal*(p: Provider, skipTotal: bool): Provider =
  p.skipTotal = skipTotal
  p

proc withCountCol*(p: Provider, name: string): Provider =
  p.countCol = name
  p

proc withPage*(p: Provider, page: int): Provider =
  p.page = page
  p

proc withPerPage*(p: Provider, perPage: int): Provider =
  p.perPage = perPage
  p

proc withSort*(p: Provider, sort: seq[SortField]): Provider =
  p.sorts = sort
  p

proc addSort*(p: Provider, field: SortField): Provider =
  p.sorts.add field
  p

proc withFilter*(p: Provider, filter: seq[string]): Provider =
  p.filters = filter
  p

proc addFilter*(p: Provider, filter: string): Provider =
  if filter.len > 0:
    p.filters.add filter
  p

proc parseGoBool(raw: string): bool =
  case raw
  of "1", "t", "T", "TRUE", "true", "True": true
  of "0", "f", "F", "FALSE", "false", "False": false
  else:
    raise newException(ValueError, "invalid bool value: " & raw)

proc parseGoInt(raw: string): int =
  if raw.len == 0:
    raise newException(ValueError, "invalid int value: " & raw)
  var i = 0
  if raw[0] == '+' or raw[0] == '-':
    i = 1
  if i >= raw.len:
    raise newException(ValueError, "invalid int value: " & raw)
  while i < raw.len:
    if raw[i] < '0' or raw[i] > '9':
      raise newException(ValueError, "invalid int value: " & raw)
    inc i
  try:
    result = parseInt(raw)
  except ValueError:
    raise newException(ValueError, "invalid int value: " & raw)

proc hexVal(c: char): int =
  if c >= '0' and c <= '9': ord(c) - ord('0')
  elif c >= 'a' and c <= 'f': ord(c) - ord('a') + 10
  elif c >= 'A' and c <= 'F': ord(c) - ord('A') + 10
  else: -1

proc percentDecode(raw: string): string =
  result = newStringOfCap(raw.len)
  var i = 0
  while i < raw.len:
    let c = raw[i]
    if c == '+':
      result.add ' '
      inc i
    elif c == '%':
      if i + 2 >= raw.len:
        raise newException(ValueError, "invalid URL escape")
      let h1 = hexVal(raw[i + 1])
      let h2 = hexVal(raw[i + 2])
      if h1 < 0 or h2 < 0:
        raise newException(ValueError, "invalid URL escape")
      result.add char((h1 shl 4) or h2)
      i += 3
    else:
      result.add c
      inc i

proc parseRawQuery(q: string): seq[(string, string)] =
  result = @[]
  if q.len == 0:
    return
  if q.contains(';'):
    raise newException(ValueError, "invalid semicolon separator in query")
  for part in q.split('&'):
    if part.len == 0:
      continue
    let eq = part.find('=')
    var key, value: string
    if eq >= 0:
      key = part[0 ..< eq]
      value = part[eq + 1 .. ^1]
    else:
      key = part
      value = ""
    let dk = percentDecode(key)
    let dv = percentDecode(value)
    if dk.len == 0 and dv.len == 0:
      continue
    result.add((dk, dv))

proc firstQueryParam(params: seq[(string, string)], key: string): string =
  for (k, v) in params:
    if k == key:
      return v
  ""

proc parse*(p: Provider, urlQuery: string) =
  let params = parseRawQuery(urlQuery)

  let rawSkip = firstQueryParam(params, "skipTotal")
  if rawSkip.len > 0:
    p.skipTotal = parseGoBool(rawSkip)

  let rawPage = firstQueryParam(params, "page")
  if rawPage.len > 0:
    p.page = parseGoInt(rawPage)

  let rawPerPage = firstQueryParam(params, "perPage")
  if rawPerPage.len > 0:
    p.perPage = parseGoInt(rawPerPage)

  let rawSort = firstQueryParam(params, "sort")
  if rawSort.len > 0:
    for sf in parseSortFromString(rawSort):
      discard p.addSort(sf)

  let rawFilter = firstQueryParam(params, "filter")
  if rawFilter.len > 0:
    discard p.addFilter(rawFilter)

proc exec*(p: Provider, db: DbConn): SearchResult =
  if not p.hasQuery:
    raise newException(ValueError, "search query is not set")
  execSearch(db, p.query, p.fieldResolver, p.filters, p.sorts, p.page,
    p.perPage, p.skipTotal, MaxPerPage, DefaultPerPage,
    p.maxFilterExprLimit, p.maxSortExprLimit, p.countCol)

proc parseAndExec*(p: Provider, db: DbConn, urlQuery: string): SearchResult =
  p.parse(urlQuery)
  p.exec(db)
