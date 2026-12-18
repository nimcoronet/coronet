import std/[unittest, strutils, tables, json, times]
import regex
import nimbase/db/sqlite
import nimbase/db/query
import nimbase/tools/[fexpr, search]

proc escapeRegex(s: string): string =
  for c in s:
    if c in {'\\', '^', '$', '.', '|', '?', '*', '+', '(', ')', '[', ']',
             '{', '}'}:
      result.add '\\'
    result.add c

proc sqlMatches(actual, expectedPattern: string): bool =
  let pat = "^" & escapeRegex(expectedPattern).replace("TEST", "\\w+") & "$"
  contains(actual, re2(pat))

proc expectSql(actual, expectedPattern: string) =
  if not sqlMatches(actual, expectedPattern):
    checkpoint("expected pattern: " & expectedPattern & "\nactual:   " & actual)
  check sqlMatches(actual, expectedPattern)

proc paramValues(params: Params): seq[string] =
  for (_, v) in params:
    result.add $v

proc findParam(params: Params, name: string): DbValue =
  for (k, v) in params:
    if k == name:
      return v
  DbValue(kind: dvNull)

proc parseJson(s: string): JsonNode =
  parseJson(s)

type TableResolver = ref object of FieldResolver
  updateCalls*: int
  resolveCalls*: int

method resolve(r: TableResolver, field: string): ResolverResult =
  inc r.resolveCalls
  if field == "unknown":
    raise newException(ValueError, "test error")
  ResolverResult(identifier: field)

method updateQuery(r: TableResolver, q: var SelectQuery) =
  inc r.updateCalls

type TagsResolver = ref object of FieldResolver
  added*: bool

method resolve(r: TagsResolver, field: string): ResolverResult =
  if field != "tags":
    raise newException(ValueError, "failed to resolve field " & goQuote(field))
  var mm = new(MultiMatchSubquery)
  mm.targetTableAlias = "items"
  mm.fromTableName = "items"
  mm.fromTableAlias = "__mm-items"
  mm.valueIdentifier = "[[__mm-items-tags.value]]"
  mm.joins = @[Join(tableName: "json_each(\"items\".\"tags\")",
    tableAlias: "__mm-items-tags")]
  ResolverResult(identifier: "[[__je-items-tags.value]]",
    multiMatchSubquery: mm)

method updateQuery(r: TagsResolver, q: var SelectQuery) =
  q.addJoin("LEFT JOIN", "json_each(\"items\".\"tags\")",
    "__je-items-tags", "")

type
  MmResolver = ref object of FieldResolver
  AfterResolver = ref object of FieldResolver
  NoCoalesceResolver = ref object of FieldResolver

method resolve(r: MmResolver, field: string): ResolverResult =
  if field != "a" and field != "b":
    raise newException(ValueError, "failed to resolve field " & goQuote(field))
  var mm = new(MultiMatchSubquery)
  mm.targetTableAlias = "t"
  mm.fromTableName = "t"
  mm.fromTableAlias = "__mm-t"
  mm.valueIdentifier = "[[__mm-t." & field & "]]"
  result = ResolverResult(identifier: "[[mm_" & field & "]]",
    multiMatchSubquery: mm)

method updateQuery(r: MmResolver, q: var SelectQuery) = discard

method resolve(r: AfterResolver, field: string): ResolverResult =
  if field != "x":
    raise newException(ValueError, "failed to resolve field " & goQuote(field))
  var res = ResolverResult(identifier: "[[x]]")
  res.afterBuild = proc (expr: string): string =
    "((" & expr & ") AND [[emailVisibility]] = TRUE)"
  res

method updateQuery(r: AfterResolver, q: var SelectQuery) = discard

method resolve(r: NoCoalesceResolver, field: string): ResolverResult =
  if field != "json_x":
    raise newException(ValueError, "failed to resolve field " & goQuote(field))
  ResolverResult(identifier: "[[json_x]]", noCoalesce: true)

method updateQuery(r: NoCoalesceResolver, q: var SelectQuery) = discard

suite "simple field resolver":
  test "updateQuery is a no-op":
    let r = newSimpleFieldResolver("test")
    for field in ["", "unknown", "test"]:
      try:
        discard r.resolve(field)
      except ValueError:
        discard
      var q = newSelect("\"test\"")
      q.selects = @["id"]
      r.updateQuery(q)
      check q.build() == "SELECT \"id\" FROM \"test\""

  test "resolve scenarios":
    let r = newSimpleFieldResolver("test", r"^test_regex\d+$",
      "Test columnify!", "data.test")
    type Scenario = tuple[field: string, expectError: bool, expectName: string]
    let scenarios: seq[Scenario] = @[
      ("", true, ""),
      (" ", true, ""),
      ("unknown", true, ""),
      ("test", false, "[[test]]"),
      ("test.sub", true, ""),
      ("test_regex", true, ""),
      ("test_regex1", false, "[[test_regex1]]"),
      ("Test columnify!", false, "[[Testcolumnify]]"),
      ("data.test", false, "JSON_EXTRACT([[data]], '$.test')"),
    ]
    for sc in scenarios:
      var hadErr = false
      var res: ResolverResult
      try:
        res = r.resolve(sc.field)
      except ValueError:
        hadErr = true
      check hadErr == sc.expectError
      if not hadErr:
        check res.identifier == sc.expectName
        check res.params.len == 0
    # JSON path resolver disables null fallback; plain column uses auto.
    check r.resolve("data.test").nullFallback == NullFallbackDisabled
    check r.resolve("test").nullFallback == NullFallbackAuto
    # Numeric path parts are emitted as JSON array indexes.
    let r2 = newSimpleFieldResolver("data", r"^data\..+$")
    check r2.resolve("data.0.a").identifier ==
      "JSON_EXTRACT([[data]], '$[0].a')"
    # Empty allowed list means no filtering.
    let rAll = newSimpleFieldResolver()
    check rAll.resolve("anything").identifier == "[[anything]]"

suite "filter compilation":
  test "filter scenarios (adapted filter_test.go)":
    let resolver = newSimpleFieldResolver("test1", "test2", "test3",
      r"^test4_\w+$", r"^test5\.[\w\.\:]*\w+$")
    type Scenario = tuple[name: string, filter: string,
                          expectError: bool, expectPattern: string]
    let scenarios: seq[Scenario] = @[
      ("empty", "", true, ""),
      ("invalid format", "(test1 > 1", true, ""),
      ("invalid operator", "test1 + 123", true, ""),
      ("unknown field", "test1 = 'example' && unknown > 1", true, ""),
      ("simple expression", "test1 > 1", false, "\"test1\" > :TEST"),
      ("empty string vs null", "'' = null && null != ''", false,
        "('' = '' AND '' IS NOT '')"),
      ("like with 2 columns", "test1 ~ test2", false,
        "\"test1\" LIKE ('%' || \"test2\" || '%') ESCAPE '\\'"),
      ("like with right column operand", "'lorem' ~ test1", false,
        ":TEST LIKE ('%' || \"test1\" || '%') ESCAPE '\\'"),
      ("like with left column operand and text as right operand",
        "test1 ~ 'lorem'", false,
        "\"test1\" LIKE :TEST ESCAPE '\\'"),
      ("not like with 2 columns", "test1 !~ test2", false,
        "\"test1\" NOT LIKE ('%' || \"test2\" || '%') ESCAPE '\\'"),
      ("not like with right column operand", "'lorem' !~ test1", false,
        ":TEST NOT LIKE ('%' || \"test1\" || '%') ESCAPE '\\'"),
      ("not like with left column operand and text as right operand",
        "test1 !~ 'lorem'", false,
        "\"test1\" NOT LIKE :TEST ESCAPE '\\'"),
      ("nested json no coalesce",
        "test5.a = test5.b || test5.c != test5.d", false,
        "(JSON_EXTRACT(\"test5\", '$.a') IS JSON_EXTRACT(\"test5\", '$.b') OR " &
        "JSON_EXTRACT(\"test5\", '$.c') IS NOT JSON_EXTRACT(\"test5\", '$.d'))"),
      ("macros", """
        test4_1 > @now &&
        test4_2 > @second &&
        test4_3 > @minute &&
        test4_4 > @hour &&
        test4_5 > @day &&
        test4_6 > @year &&
        test4_7 > @month &&
        test4_9 > @weekday &&
        test4_9 > @todayStart &&
        test4_10 > @todayEnd &&
        test4_11 > @monthStart &&
        test4_12 > @monthEnd &&
        test4_13 > @yearStart &&
        test4_14 > @yearEnd
      """, false,
        "(\"test4_1\" > :TEST AND \"test4_2\" > :TEST AND \"test4_3\" > :TEST " &
        "AND \"test4_4\" > :TEST AND \"test4_5\" > :TEST AND \"test4_6\" > :TEST " &
        "AND \"test4_7\" > :TEST AND \"test4_9\" > :TEST AND \"test4_9\" > :TEST " &
        "AND \"test4_10\" > :TEST AND \"test4_11\" > :TEST AND \"test4_12\" > :TEST " &
        "AND \"test4_13\" > :TEST AND \"test4_14\" > :TEST)"),
      ("complex expression",
        "((test1 > 1) || (test2 != 2)) && test3 ~ '%%example' && test4_sub = null",
        false,
        "((\"test1\" > :TEST OR \"test2\" IS NOT :TEST) AND " &
        "\"test3\" LIKE :TEST ESCAPE '\\' AND " &
        "(\"test4_sub\" = '' OR \"test4_sub\" IS NULL))"),
      ("combination of special literals (null, true, false)",
        "test1=true && test2 != false && null = test3 || null != test4_sub",
        false,
        "(\"test1\" = 1 AND \"test2\" IS NOT 0 AND " &
        "('' = \"test3\" OR \"test3\" IS NULL) OR " &
        "('' IS NOT \"test4_sub\" AND \"test4_sub\" IS NOT NULL))"),
      ("all operators",
        "(test1 = test2 || test2 != test3) && (test2 ~ 'example' || test2 !~ '%%abc') " &
        "&& 'switch1%%' ~ test1 && 'switch2' !~ test2 && test3 > 1 && " &
        "test3 >= 0 && test3 <= 4 && 2 < 5",
        false,
        "((COALESCE(\"test1\", '') = COALESCE(\"test2\", '') OR " &
        "COALESCE(\"test2\", '') IS NOT COALESCE(\"test3\", '')) AND " &
        "(\"test2\" LIKE :TEST ESCAPE '\\' OR \"test2\" NOT LIKE :TEST ESCAPE '\\') " &
        "AND :TEST LIKE ('%' || \"test1\" || '%') ESCAPE '\\' AND " &
        ":TEST NOT LIKE ('%' || \"test2\" || '%') ESCAPE '\\' AND " &
        "\"test3\" > :TEST AND \"test3\" >= :TEST AND \"test3\" <= :TEST AND " &
        ":TEST < :TEST)"),
      ("geoDistance function", "geoDistance(1,2,3,4) < 567", false,
        "(6371 * acos(min(1, max(-1, cos(radians(:TEST)) * cos(radians(:TEST)) * " &
        "cos(radians(:TEST) - radians(:TEST)) + sin(radians(:TEST)) * " &
        "sin(radians(:TEST)))))) < :TEST"),
    ]
    for sc in scenarios:
      var hadErr = false
      var sql = ""
      var params: Params
      try:
        (sql, params) = buildFilterExpr(sc.filter, resolver)
      except ValueError:
        hadErr = true
      check hadErr == sc.expectError
      if not hadErr:
        if not sqlMatches(sql, sc.expectPattern):
          checkpoint("[" & sc.name & "]\nexpected: " & sc.expectPattern &
            "\nactual:   " & sql)
        check sqlMatches(sql, sc.expectPattern)

  test "filter expressions limit":
    let resolver = newSimpleFieldResolver(r"^\w+$")
    type Scenario = tuple[limit: int, filter: string, expectError: bool]
    let scenarios: seq[Scenario] = @[
      (1, "1 = 1", false),
      (0, "1 = 1", true),
      (2, "1 = 1 || 1 = 1", false),
      (1, "1 = 1 || 1 = 1", true),
      (3, "1 = 1 || 1 = 1", false),
      (6, "(1=1 || 1=1) && (1=1 || (1=1 || 1=1)) && (1=1)", false),
      (5, "(1=1 || 1=1) && (1=1 || (1=1 || 1=1)) && (1=1)", true),
    ]
    for sc in scenarios:
      var hadErr = false
      try:
        discard buildFilterExprWithLimit(sc.filter, resolver, sc.limit)
      except ValueError:
        hadErr = true
      check hadErr == sc.expectError

  test "placeholder replacements and serialization":
    let resolver = newSimpleFieldResolver(r"^test\w+$")
    let filter = """
      test1 = {:test1} ||
      test2 = {:test2} ||
      test3 = {:test3} ||
      test4 = {:test4} ||
      test5 = {:test5} ||
      test6 = {:test6} ||
      test7 = {:test7} ||
      test8 = {:test8} ||
      test9 = {:test9} ||
      test10 = {:test10}
    """
    let replacements = %*{
      "test1": true,
      "test2": false,
      "test3": 123.456,
      "test4": newJNull(),
      "test5": "",
      "test6": "simple",
      "test7": "'single_quotes'",
      "test8": "\"double_quotes\"",
      "test9": "'\"quote_with_backslash\\",
      "test10": "a\nb",
    }
    let (sql, params) = buildFilterExpr(filter, resolver, replacements)
    # Booleans/null become normalized SQL literals; strings/numbers are bound.
    check sql.contains("\"test1\" = 1")
    check sql.contains("\"test2\" = 0")
    check sql.contains("(\"test4\" = '' OR \"test4\" IS NULL)")
    check sql.contains("(\"test5\" = '' OR \"test5\" IS NULL)")
    check sql.contains("\"test6\" = :")
    check params.len == 7
    var found123 = false
    var foundSimple = false
    var foundQuotes = false
    var foundDouble = false
    var foundBackslash = false
    var foundNewline = false
    for (_, v) in params:
      if v.kind == dvFloat and v.f == 123.456: found123 = true
      if v.kind == dvText and v.s == "simple": foundSimple = true
      if v.kind == dvText and v.s == "'single_quotes'": foundQuotes = true
      if v.kind == dvText and v.s == "\"double_quotes\"": foundDouble = true
      if v.kind == dvText and v.s == "'\"quote_with_backslash\\":
        foundBackslash = true
      if v.kind == dvText and v.s == "a\nb": foundNewline = true
    check found123 and foundSimple and foundQuotes and foundDouble and
      foundBackslash and foundNewline

    # Params overload with DbValue primitives.
    let (sql2, params2) = buildFilterExpr("test1 = {:x}", resolver,
      @[("x", dbValue("a\nb"))])
    check sql2.contains("\"test1\" = :")
    check params2.len == 1
    check params2[0][1].kind == dvText and params2[0][1].s == "a\nb"

    # Array / object replacements serialize to deterministic JSON strings.
    let arrParams = %*{"x": ["a", "'quote", "\"quote"]}
    let (_, paramsArr) = buildFilterExpr("test1 = {:x}", resolver, arrParams)
    check paramsArr[0][1].s == "[\"a\",\"'quote\",\"\\\"quote\"]"
    let objParams = %*{"x": {"b": "quote\"", "a": 123}}
    let (_, paramsObj) = buildFilterExpr("test1 = {:x}", resolver, objParams)
    check paramsObj[0][1].s == "{\"a\":123,\"b\":\"quote\\\"\"}"

  test "LIKE parameter wrapping (adapted filter_test.go)":
    let resolver = newSimpleFieldResolver(r"^test\w+$")
    let filter = """
      test1 ~ {:p1} || test2 ~ {:p2} || test3 ~ {:p3} || test4 ~ {:p4} ||
      test5 ~ {:p5} || test6 ~ {:p6} || test7 ~ {:p7} || test8 ~ {:p8} ||
      test9 ~ {:p9} || test10 ~ {:p10} || test11 ~ {:p11} || test12 ~ {:p12} ||
      test13 ~ {:p13}
    """
    let userVals = @[
      "abc", "ab%c", "ab\\%c", "%ab\\%c", "ab\\\\%c", "ab\\\\\\%c",
      "ab_c", "ab\\_c", "%ab_c", "ab\\c", "_ab\\c_", "ab\\c%", "a\nb\\"
    ]
    let expected = @[
      "%abc%", "ab%c", "%ab\\%c%", "%ab\\%c", "ab\\\\%c", "%ab\\\\\\%c%",
      "%ab\\_c%", "%ab\\_c%", "%ab_c", "%ab\\\\c%", "%\\_ab\\\\c\\_%",
      "ab\\c%", "%a\nb\\\\%"
    ]
    var repl: Params = @[]
    for i, v in userVals:
      repl.add(("p" & $(i + 1), dbValue(v)))
    let (sql, params) = buildFilterExpr(filter, resolver, repl)
    check sqlMatches(sql, "(\"test1\" LIKE :TEST ESCAPE '\\' OR " &
      "\"test2\" LIKE :TEST ESCAPE '\\' OR \"test3\" LIKE :TEST ESCAPE '\\' OR " &
      "\"test4\" LIKE :TEST ESCAPE '\\' OR \"test5\" LIKE :TEST ESCAPE '\\' OR " &
      "\"test6\" LIKE :TEST ESCAPE '\\' OR \"test7\" LIKE :TEST ESCAPE '\\' OR " &
      "\"test8\" LIKE :TEST ESCAPE '\\' OR \"test9\" LIKE :TEST ESCAPE '\\' OR " &
      "\"test10\" LIKE :TEST ESCAPE '\\' OR \"test11\" LIKE :TEST ESCAPE '\\' OR " &
      "\"test12\" LIKE :TEST ESCAPE '\\' OR \"test13\" LIKE :TEST ESCAPE '\\')")
    check params.len == 13
    # Order of param entries follows the left-to-right expression build.
    for i, exp in expected:
      check params[i][1].s == exp

  test "multi-match operators, afterBuild and noCoalesce":
    let mm = MmResolver()
    let (eqSql, _) = buildFilterExpr("a = b", mm)
    check eqSql.startsWith(
      "(((COALESCE(\"mm_a\", '') = COALESCE(\"mm_b\", '')) AND " &
      "(NOT EXISTS (SELECT 1 FROM (SELECT \"__mm-t\".\"a\" as " &
      "\"multiMatchValue\" FROM \"t\" \"__mm-t\"  WHERE \"__mm-t\".\"id\" " &
      "= \"t\".\"id\") \"__ml")
    check eqSql.contains("\" LEFT JOIN (SELECT \"__mm-t\".\"b\" as ")
    check eqSql.contains(") \"__mr")
    check eqSql.contains("WHERE NOT (COALESCE(\"__ml")
    check eqSql.contains("\".\"multiMatchValue\", '') = COALESCE(\"__mr")
    let (anySql, _) = buildFilterExpr("a ?= b", mm)
    expectSql(anySql,
      "COALESCE(\"mm_a\", '') = COALESCE(\"mm_b\", '')")
    let (neqSql, _) = buildFilterExpr("a != b", mm)
    check neqSql.contains("NOT EXISTS")
    check neqSql.contains("IS NOT")

    let (afterSql, _) = buildFilterExpr("x = 1", AfterResolver())
    expectSql(afterSql,
      "(((\"x\" = :TEST) AND \"emailVisibility\" = TRUE))")

    let (ncSql, _) = buildFilterExpr("json_x = 'v'", NoCoalesceResolver())
    expectSql(ncSql, "\"json_x\" IS :TEST")
    let (ncNullSql, _) = buildFilterExpr("json_x = null", NoCoalesceResolver())
    expectSql(ncNullSql, "\"json_x\" IS NULL")

  test "null/empty equality and inequality normalization":
    let resolver = newSimpleFieldResolver("a", "b")
    let cases = @[
      ("a = b", "COALESCE(\"a\", '') = COALESCE(\"b\", '')"),
      ("a != b", "COALESCE(\"a\", '') IS NOT COALESCE(\"b\", '')"),
      ("a = null", "((\"a\" = '' OR \"a\" IS NULL))"),
      ("a != null", "((\"a\" IS NOT '' AND \"a\" IS NOT NULL))"),
      ("null = a", "(('' = \"a\" OR \"a\" IS NULL))"),
      ("null != a", "(('' IS NOT \"a\" AND \"a\" IS NOT NULL))"),
      ("a = true", "\"a\" = 1"),
      ("a != false", "\"a\" IS NOT 0"),
      ("null = null", "'' = ''"),
      ("'' = ''", "'' = ''"),
    ]
    for (filt, exp) in cases:
      let (sql, _) = buildFilterExpr(filt, resolver)
      check sql == exp

  test "parse errors and unknown functions":
    let resolver = newSimpleFieldResolver("test")
    expect ValueError:
      discard buildFilterExpr("", resolver)
    expect ValueError:
      discard buildFilterExpr("test = nope(1)", resolver)
    try:
      discard buildFilterExpr("test = nope(1)", resolver)
    except ValueError as e:
      check e.msg == "invalid right operand \"nope\" - unknown function \"nope\""
    try:
      discard buildFilterExpr("unknown = 1", resolver)
    except ValueError as e:
      check e.msg.startsWith("invalid left operand \"unknown\" - ")

suite "sort":
  test "SortField buildExpr scenarios (adapted sort_test.go)":
    let resolver = newSimpleFieldResolver("test1", "test2", "test3", "test4.sub")
    type Scenario = tuple[sf: SortField, expectError: bool, expectExpr: string]
    let scenarios: seq[Scenario] = @[
      (SortField(name: "", direction: SortDesc), true, ""),
      (SortField(name: "unknown", direction: SortAsc), true, ""),
      (SortField(name: "'test'", direction: SortAsc), true, ""),
      (SortField(name: "null", direction: SortAsc), true, ""),
      (SortField(name: "test1", direction: SortAsc), false, "[[test1]] ASC"),
      (SortField(name: "test1", direction: SortDesc), false, "[[test1]] DESC"),
      (SortField(name: "@random", direction: SortDesc), false, "RANDOM()"),
      (SortField(name: "@rowid", direction: SortDesc), false, "[[_rowid_]] DESC"),
    ]
    for sc in scenarios:
      var hadErr = false
      var outStr = ""
      try:
        outStr = buildSortExpr(sc.sf, resolver)
      except ValueError:
        hadErr = true
      check hadErr == sc.expectError
      if not hadErr:
        check outStr == sc.expectExpr

  test "ParseSortFromString scenarios":
    check parseSortFromString("") == @[SortField(name: "", direction: "ASC")]
    check parseSortFromString("test") == @[SortField(name: "test", direction: "ASC")]
    check parseSortFromString("+test") == @[SortField(name: "test", direction: "ASC")]
    check parseSortFromString("-test") == @[SortField(name: "test", direction: "DESC")]
    check parseSortFromString("test1,-test2,+test3") == @[
      SortField(name: "test1", direction: "ASC"),
      SortField(name: "test2", direction: "DESC"),
      SortField(name: "test3", direction: "ASC")]
    check parseSortFromString("@random,-test") == @[
      SortField(name: "@random", direction: "ASC"),
      SortField(name: "test", direction: "DESC")]
    check parseSortFromString("-@rowid,-test") == @[
      SortField(name: "@rowid", direction: "DESC"),
      SortField(name: "test", direction: "DESC")]

suite "identifier macros":
  test "all 16 macros with fixed time (adapted identifier_macros_test.go)":
    let original = macroTimeNow
    macroTimeNow = proc (): Time =
      dateTime(2023, mFeb, 3, 4, 5, 6, 7, utc()).toTime()
    defer: macroTimeNow = original

    let expected = {
      "@now": "2023-02-03 04:05:06.000Z",
      "@yesterday": "2023-02-02 04:05:06.000Z",
      "@tomorrow": "2023-02-04 04:05:06.000Z",
      "@second": "6",
      "@minute": "5",
      "@hour": "4",
      "@day": "3",
      "@month": "2",
      "@weekday": "5",
      "@year": "2023",
      "@todayStart": "2023-02-03 00:00:00.000Z",
      "@todayEnd": "2023-02-03 23:59:59.999Z",
      "@monthStart": "2023-02-01 00:00:00.000Z",
      "@monthEnd": "2023-02-28 23:59:59.999Z",
      "@yearStart": "2023-01-01 00:00:00.000Z",
      "@yearEnd": "2023-12-31 23:59:59.999Z",
    }.toTable
    let macros = identifierMacros()
    check macros.len == expected.len
    for k, exp in expected:
      check macros.hasKey(k)
      let v = macros[k]()
      check $v == exp

    # Macros resolve to placeholder params in filters.
    let resolver = newSimpleFieldResolver("created")
    let (sql, params) = buildFilterExpr("created > @now", resolver)
    expectSql(sql, "\"created\" > :TEST")
    check params.len == 1
    check params[0][1].getStr == "2023-02-03 04:05:06.000Z"

suite "token functions":
  proc indexedResolver(keys: seq[string]): TokenResolverFn =
    var idx = 0
    return proc (tok: Token): ResolverResult =
      let key = keys[idx]
      inc idx
      ResolverResult(identifier: ":" & key,
        params: @[(key, dbValue(tok.literal))])

  test "geoDistance direct scenarios":
    let fn = tokenFunctions()["geoDistance"]
    proc errCase(args: seq[Token], resolver: TokenResolverFn): string =
      try:
        discard fn(resolver, args)
        ""
      except ValueError as e:
        e.msg

    let validArgs = @[
      Token(kind: tkNumber, literal: "1"),
      Token(kind: tkNumber, literal: "2"),
      Token(kind: tkNumber, literal: "3"),
      Token(kind: tkNumber, literal: "4"),
    ]
    proc base(): TokenResolverFn =
      indexedResolver(@["lonA", "latA", "lonB", "latB"])
    check errCase(@[], base()) == "[geoDistance] expected 4 arguments, got 0"
    check errCase(validArgs[0..2], base()) ==
      "[geoDistance] expected 4 arguments, got 3"
    var five = validArgs
    five.add Token(kind: tkNumber, literal: "5")
    check errCase(five, base()) == "[geoDistance] expected 4 arguments, got 5"

    var badFn = validArgs
    badFn[0] = Token(kind: tkFunction, literal: "1")
    check errCase(badFn, base()) ==
      "[geoDistance] argument 0 must be an identifier or number"
    var badText = validArgs
    badText[0] = Token(kind: tkText, literal: "1")
    check errCase(badText, base()) ==
      "[geoDistance] argument 0 must be an identifier or number"
    let errResolver: TokenResolverFn = proc (tok: Token): ResolverResult =
      raise newException(ValueError, "test")
    check errCase(validArgs, errResolver) ==
      "[geoDistance] failed to resolve argument 0: test"

    let res = fn(base(), validArgs)
    check res.nullFallback == NullFallbackDisabled
    check res.identifier ==
      "(6371 * acos(min(1, max(-1, cos(radians(:latA)) * cos(radians(:latB)) * " &
      "cos(radians(:lonB) - radians(:lonA)) + sin(radians(:latA)) * " &
      "sin(radians(:latB))))))"
    check res.params.len == 4
    check findParam(res.params, "lonA").getStr == "1"
    check findParam(res.params, "latA").getStr == "2"
    check findParam(res.params, "lonB").getStr == "3"
    check findParam(res.params, "latB").getStr == "4"

    # Mixed identifier/number arguments.
    let mixedArgs = @[
      Token(kind: tkIdentifier, literal: "null"),
      Token(kind: tkNumber, literal: "2"),
      Token(kind: tkIdentifier, literal: "false"),
      Token(kind: tkNumber, literal: "4"),
    ]
    let mixed = fn(base(), mixedArgs)
    check mixed.identifier.contains("cos(radians(:latB))")
    check findParam(mixed.params, "lonA").getStr == "null"
    check findParam(mixed.params, "lonB").getStr == "false"

  test "geoDistance execution":
    let fn = tokenFunctions()["geoDistance"]
    let db = openDb(":memory:")
    defer: close(db)
    let coords = [
      @["23.23033854945808", "42.713146090563384",
        "23.44920680886216", "42.7078484153991"],
      @["0", "8", "0", "8"],
      @["0", "45", "0", "45"],
    ]
    let expected = @["17.89", "0.00", "0.00"]
    var counter = 0
    let resolver: TokenResolverFn = proc (tok: Token): ResolverResult =
      let placeholder = "t" & $counter
      inc counter
      var f = 0.0
      try: f = parseFloat(tok.literal)
      except ValueError: f = 0.0
      ResolverResult(identifier: ":" & placeholder,
        params: @[(placeholder, dbValue(f))])
    for i, coord in coords:
      var args: seq[Token] = @[]
      for c in coord:
        args.add Token(kind: tkNumber, literal: c)
      let res = fn(resolver, args)
      let value = db.scalar("SELECT " & res.identifier, res.params).getFloat()
      check formatFloat(value, ffDecimal, 2) == expected[i]

  test "strftime direct scenarios":
    let fn = tokenFunctions()["strftime"]
    proc errCase(args: seq[Token], resolver: TokenResolverFn): string =
      try:
        discard fn(resolver, args)
        ""
      except ValueError as e:
        e.msg
    let keys = @["format", "time", "m1", "m2", "m3", "m4", "m5", "m6",
                 "m7", "m8"]
    proc base(): TokenResolverFn = indexedResolver(keys)
    proc baseFor(count: int): TokenResolverFn =
      indexedResolver(keys[0 ..< count])

    check errCase(@[], base()) ==
      "[strftime] expected at least 1 arguments, got 0"
    for kind in [tkFunction, tkWS, tkNumber, tkIdentifier]:
      check errCase(@[Token(kind: kind, literal: "abc")], base()) ==
        "[strftime] expects the first argument to be a format string"
    let formatOk = fn(base(), @[Token(kind: tkText, literal: "abc")])
    check formatOk.nullFallback == NullFallbackEnforced
    check formatOk.identifier == "strftime(:format)"
    check formatOk.params.len == 1
    check findParam(formatOk.params, "format").getStr == "abc"

    for kind in [tkFunction, tkWS]:
      check errCase(@[Token(kind: tkText, literal: "1"),
        Token(kind: kind, literal: "2")], baseFor(2)) ==
        "[strftime] expects the second argument to be of a valid time-value type"
    for kind in [tkNumber, tkIdentifier, tkText]:
      let res = fn(baseFor(2),
        @[Token(kind: tkText, literal: "1"), Token(kind: kind, literal: "2")])
      check res.nullFallback == NullFallbackEnforced
      check res.identifier == "strftime(:format,:time)"
      check findParam(res.params, "format").getStr == "1"
      check findParam(res.params, "time").getStr == "2"

    for kind in [tkFunction, tkWS, tkNumber, tkIdentifier]:
      check errCase(@[Token(kind: tkText, literal: "1"),
        Token(kind: tkText, literal: "2"),
        Token(kind: tkText, literal: "3"),
        Token(kind: kind, literal: "4")], baseFor(4)) ==
        "[strftime] invalid modifier argument 1 - can be only string"
    let modOk = fn(baseFor(4), @[
      Token(kind: tkText, literal: "1"),
      Token(kind: tkText, literal: "2"),
      Token(kind: tkText, literal: "3"),
      Token(kind: tkText, literal: "4"),
    ])
    check modOk.nullFallback == NullFallbackEnforced
    check modOk.identifier == "strftime(:format,:time,:m1,:m2)"
    check modOk.params.len == 4
    check findParam(modOk.params, "m2").getStr == "4"

    # 10 args limit.
    var tenArgs: seq[Token] = @[]
    for i in 1..10:
      tenArgs.add Token(kind: tkText, literal: $i)
    let ten = fn(baseFor(10), tenArgs)
    check ten.identifier ==
      "strftime(:format,:time,:m1,:m2,:m3,:m4,:m5,:m6,:m7,:m8)"
    check ten.params.len == 10
    var elevenArgs = tenArgs
    elevenArgs.add Token(kind: tkText, literal: "11")
    check errCase(elevenArgs, base()) ==
      "[strftime] too many arguments (max allowed 10, got 11)"

    let errResolver: TokenResolverFn = proc (tok: Token): ResolverResult =
      raise newException(ValueError, "test")
    check errCase(@[Token(kind: tkText, literal: "1")], errResolver) ==
      "[strftime] failed to resolve format argument: test"
    proc failAfter(okCount: int): TokenResolverFn =
      var n = 0
      return proc (tok: Token): ResolverResult =
        inc n
        if n > okCount:
          raise newException(ValueError, "test")
        ResolverResult(identifier: ":ok" & $n)
    check errCase(@[Token(kind: tkText, literal: "1"),
      Token(kind: tkText, literal: "2")], failAfter(1)) ==
      "[strftime] failed to resolve time-value argument: test"
    check errCase(@[Token(kind: tkText, literal: "1"),
      Token(kind: tkText, literal: "2"),
      Token(kind: tkText, literal: "3")], failAfter(2)) ==
      "[strftime] failed to resolve modifier argument 0: test"

  test "strftime conflicting params":
    let fn = tokenFunctions()["strftime"]
    let conflictResolver: TokenResolverFn = proc (tok: Token): ResolverResult =
      ResolverResult(identifier: ":same",
        params: @[("same", dbValue(tok.literal))])
    try:
      discard fn(conflictResolver, @[
        Token(kind: tkText, literal: "a"),
        Token(kind: tkText, literal: "b")])
      fail()
    except ValueError as e:
      check e.msg == "conflicting param key same"

  test "strftime multi-match propagation":
    let fn = tokenFunctions()["strftime"]
    var mm = new(MultiMatchSubquery)
    mm.valueIdentifier = "[[rel_many.created]]"
    var idx = 0
    let resolver: TokenResolverFn = proc (tok: Token): ResolverResult =
      let key = if idx == 0: "format" else: "time"
      inc idx
      if key == "time":
        result = ResolverResult(identifier: "[[rel_many.created]]",
          params: @[("time", dbValue(tok.literal))],
          multiMatchSubquery: mm)
      else:
        result = ResolverResult(identifier: ":" & key,
          params: @[(key, dbValue(tok.literal))])
    let res = fn(resolver, @[
      Token(kind: tkText, literal: "%Y-%m"),
      Token(kind: tkIdentifier, literal: "rel_many.created"),
    ])
    check res.identifier == "strftime(:format,[[rel_many.created]])"
    check res.multiMatchSubquery != nil
    check res.multiMatchSubquery == mm
    check mm.valueIdentifier == "strftime(:format,[[rel_many.created]])"
    check findParam(mm.params, "format").getStr == "%Y-%m"
    check findParam(mm.params, "time").getStr == "rel_many.created"

  test "strftime execution":
    let fn = tokenFunctions()["strftime"]
    let db = openDb(":memory:")
    defer: close(db)
    var idx = 0
    let resolver: TokenResolverFn = proc (tok: Token): ResolverResult =
      let placeholder = "t" & $idx
      inc idx
      ResolverResult(identifier: ":" & placeholder,
        params: @[(placeholder, dbValue(tok.literal))])
    let res = fn(resolver, @[
      Token(kind: tkText, literal: "%Y-%m"),
      Token(kind: tkText, literal: "2026-01-02 01:02:03.456Z"),
      Token(kind: tkText, literal: "+1 years"),
      Token(kind: tkText, literal: "+5 months"),
    ])
    let val = db.scalar("SELECT " & res.identifier, res.params).getStr()
    check val == "2027-06"

suite "multi-match subquery":
  test "MultiMatchSubquery Build (adapted test)":
    var mm = MultiMatchSubquery(
      targetTableAlias: "test_TargetTableAlias",
      fromTableName: "test_FromTableName",
      fromTableAlias: "test_FromTableAlias",
      valueIdentifier: "({:mm},{:external})",
      joins: @[
        Join(tableName: "join_table1", tableAlias: "join_alias1"),
        Join(tableName: "join_table2", tableAlias: "join_alias2",
          on: "123={:join}",
          params: @[("join", dbValue("test_join"))]),
      ],
      params: @[("mm", dbValue("test_mm"))],
    )
    var params: Params = @[("external", dbValue("test_external"))]
    let built = mm.build(params)
    check built ==
      "SELECT (:mm,:external) as \"multiMatchValue\" FROM " &
      "\"test_FromTableName\" \"test_FromTableAlias\" " &
      "LEFT JOIN \"join_table1\" \"join_alias1\" " &
      "LEFT JOIN \"join_table2\" \"join_alias2\" ON 123=:join " &
      "WHERE \"test_FromTableAlias\".\"id\" = \"test_TargetTableAlias\".\"id\""
    check params.len == 3
    check findParam(params, "external").getStr == "test_external"
    check findParam(params, "mm").getStr == "test_mm"
    check findParam(params, "join").getStr == "test_join"

    let invalid = MultiMatchSubquery(valueIdentifier: "x")
    check invalid.build() == "0=1"

suite "provider / search execution":
  proc createTestDb(): DbConn =
    result = openDb(":memory:")
    result.execScript(
      "CREATE TABLE test (id int default 0, test1 int default 0, " &
      "test2 text default '', test3 text default '', " &
      quoteIdent("a".repeat(MaxSortFieldLength)) & " text default '', " &
      quoteIdent("b".repeat(MaxSortFieldLength + 1)) & " text default '');")
    result.execScript(
      "CREATE TABLE test_other (id int default 0, label text default '');")
    discard result.exec("INSERT INTO test_other (id, label) VALUES (?, ?)",
      dbValue(1), dbValue("one"))
    discard result.exec("INSERT INTO test_other (id, label) VALUES (?, ?)",
      dbValue(2), dbValue("two"))
    discard result.exec("INSERT INTO test (id, test1, test2) VALUES (?, ?, ?)",
      dbValue(1), dbValue(1), dbValue("test2.1"))
    discard result.exec("INSERT INTO test (id, test1, test2) VALUES (?, ?, ?)",
      dbValue(2), dbValue(2), dbValue("test2.2"))

  proc baseQuery(): SelectQuery =
    result = newSelect(quoteIdent("test"))
    result.selects = @["*"]
    result.andWhere("NOT (\"test1\" IS NULL)")
    result.orderBy = @["test1 ASC"]

  test "provider defaults and setters":
    let resolver = TableResolver()
    let p = newProvider(resolver)
    check p.page == 1
    check p.perPage == DefaultPerPage
    check p.maxFilterExprLimit == DefaultFilterExprLimit
    check p.maxSortExprLimit == DefaultSortExprLimit
    check p.countCol == "id"
    check p.skipTotal == false
    discard p.withMaxFilterExprLimit(10)
    check p.maxFilterExprLimit == 10
    discard p.withMaxSortExprLimit(-10)
    check p.maxSortExprLimit == -10
    discard p.withPage(10)
    check p.page == 10
    discard p.withPerPage(456)
    check p.perPage == 456
    var q = baseQuery()
    discard p.withQuery(q)
    check p.hasQuery
    check p.query.build() == q.build()
    discard p.withSort(@[SortField(name: "test1", direction: SortAsc),
      SortField(name: "test2", direction: SortAsc)])
    discard p.addSort(SortField(name: "test3", direction: SortDesc))
    check p.sorts.len == 3
    check p.sorts[2].name == "test3"
    discard p.withFilter(@["test1", "test2"])
    discard p.addFilter("test3")
    discard p.addFilter("")
    check p.filters == @["test1", "test2", "test3"]

  test "provider parse scenarios (adapted provider_test.go)":
    type Scenario = tuple[query: string, expectError: bool,
                          expectPage, expectPerPage: int,
                          expectSort: seq[SortField],
                          expectFilter: seq[string]]
    let initialSort = @[SortField(name: "test1", direction: SortAsc),
      SortField(name: "test2", direction: SortAsc)]
    let initialFilter = @["test1", "test2"]
    let scenarios: seq[Scenario] = @[
      ("", false, 2, 123, initialSort, initialFilter),
      ("invalid;", true, 2, 123, initialSort, initialFilter),
      ("page=a", true, 2, 123, initialSort, initialFilter),
      ("perPage=a", true, 2, 123, initialSort, initialFilter),
      ("skipTotal=a", true, 2, 123, initialSort, initialFilter),
      ("page=3&perPage=456&filter=test3&sort=-a,b,+c&other=123", false, 3,
        456,
        @[SortField(name: "test1", direction: SortAsc),
          SortField(name: "test2", direction: SortAsc),
          SortField(name: "a", direction: SortDesc),
          SortField(name: "b", direction: SortAsc),
          SortField(name: "c", direction: SortAsc)],
        @["test1", "test2", "test3"]),
    ]
    for sc in scenarios:
      let p = newProvider(TableResolver())
      discard p.withPage(2).withPerPage(123).withSort(initialSort).
        withFilter(initialFilter)
      var hadErr = false
      try:
        p.parse(sc.query)
      except ValueError:
        hadErr = true
      check hadErr == sc.expectError
      check p.page == sc.expectPage
      check p.perPage == sc.expectPerPage
      check p.sorts == sc.expectSort
      check p.filters == sc.expectFilter

  test "provider exec empty query":
    let p = newProvider(TableResolver())
    discard p.withoutQuery()
    expect ValueError:
      discard p.exec(nil)

  test "provider exec scenarios (adapted provider_test.go)":
    let db = createTestDb()
    defer: close(db)
    type Scenario = tuple[name: string, page, perPage: int,
                          sorts: seq[SortField], filters: seq[string],
                          skipTotal: bool, expectError: bool,
                          expectPage, expectPerPage, expectTotalItems,
                          expectTotalPages: int, expectIds: seq[int64]]
    let scenarios: seq[Scenario] = @[
      ("page normalization", -1, 10, @[], @[], false, false,
        1, 10, 2, 1, @[1'i64, 2]),
      ("perPage normalization", 10, 0, @[], @[], false, false,
        10, 30, 2, 1, @[]),
      ("invalid sort field", 1, 10,
        @[SortField(name: "unknown", direction: SortAsc)], @[], false, true,
        0, 0, 0, 0, @[]),
      ("invalid filter", 1, 10, @[],
        @["test2 = 'test2.1'", "invalid"], false, true, 0, 0, 0, 0, @[]),
      ("valid sort and filter fields", 1, 5555,
        @[SortField(name: "test2", direction: SortDesc)],
        @["test2 != null", "test1 >= 2"], false, false,
        1, MaxPerPage, 1, 1, @[2]),
      ("valid sort and filter fields (skipTotal=1)", 1, 5555,
        @[SortField(name: "test2", direction: SortDesc)],
        @["test2 != null", "test1 >= 2"], true, false,
        1, MaxPerPage, -1, -1, @[2]),
      ("valid sort and filter fields (zero results)", 1, 10,
        @[SortField(name: "test3", direction: SortAsc)],
        @["test3 != ''"], false, false, 1, 10, 0, 0, @[]),
      ("valid sort and filter fields (zero results; skipTotal=1)", 1, 10,
        @[SortField(name: "test3", direction: SortAsc)],
        @["test3 != ''"], true, false, 1, 10, -1, -1, @[]),
      ("pagination test", 2, 1, @[], @[], false, false,
        2, 1, 2, 2, @[2]),
      ("pagination test (skipTotal=1)", 2, 1, @[], @[], true, false,
        2, 1, -1, -1, @[2]),
    ]
    for sc in scenarios:
      let resolver = TableResolver()
      let p = newProvider(resolver)
      discard p.withQuery(baseQuery()).withPage(sc.page).
        withPerPage(sc.perPage).withSort(sc.sorts).
        withSkipTotal(sc.skipTotal).withFilter(sc.filters)
      var hadErr = false
      var res: SearchResult
      try:
        res = p.exec(db)
      except ValueError:
        hadErr = true
      check hadErr == sc.expectError
      if hadErr:
        continue
      check resolver.updateCalls == 1
      check res.page == sc.expectPage
      check res.perPage == sc.expectPerPage
      check res.totalItems == sc.expectTotalItems
      check res.totalPages == sc.expectTotalPages
      var ids: seq[int64] = @[]
      for row in res.rows:
        ids.add row["id"].getInt()
      check ids == sc.expectIds

  test "filter and sort limits (adapted provider_test.go)":
    let db = createTestDb()
    defer: close(db)
    type Scenario = tuple[name: string, filters: seq[string],
                          sorts: seq[SortField], maxFilter, maxSort: int,
                          expectError: bool]
    let longA = "a".repeat(MaxFilterLength - 4)
    let longB = "a".repeat(MaxFilterLength - 3)
    let scen: seq[Scenario] = @[
      ("<= max filter length", @["1=2", "1='" & longA & "'"], @[], 1, 0, false),
      ("> max filter length", @["1=2", "1='" & longB & "'"], @[], 1, 0, true),
      ("<= max filter exprs",
        @["1=2", "(1=1 || 1=1) && (1=1 || (1=1 || 1=1)) && (1=1)"],
        @[], 6, 0, false),
      ("> max filter exprs",
        @["1=2", "(1=1 || 1=1) && (1=1 || (1=1 || 1=1)) && (1=1)"],
        @[], 5, 0, true),
      ("<= max sort field length", @[],
        @[SortField(name: "id", direction: SortAsc),
          SortField(name: "test1", direction: SortDesc),
          SortField(name: "a".repeat(MaxSortFieldLength), direction: SortDesc)],
        0, 10, false),
      ("> max sort field length", @[],
        @[SortField(name: "id", direction: SortAsc),
          SortField(name: "test1", direction: SortDesc),
          SortField(name: "b".repeat(MaxSortFieldLength + 1),
            direction: SortDesc)],
        0, 10, true),
      ("<= max sort exprs", @[],
        @[SortField(name: "id", direction: SortAsc),
          SortField(name: "test1", direction: SortDesc)], 0, 2, false),
      ("> max sort exprs", @[],
        @[SortField(name: "id", direction: SortAsc),
          SortField(name: "test1", direction: SortDesc)], 0, 1, true),
    ]
    for sc in scen:
      let resolver = TableResolver()
      let p = newProvider(resolver)
      discard p.withQuery(baseQuery()).withSort(sc.sorts).
        withFilter(sc.filters).withMaxFilterExprLimit(sc.maxFilter).
        withMaxSortExprLimit(sc.maxSort)
      var hadErr = false
      try:
        discard p.exec(db)
      except ValueError:
        hadErr = true
      check hadErr == sc.expectError

  test "provider parseAndExec scenarios (adapted provider_test.go)":
    let db = createTestDb()
    defer: close(db)
    type Scenario = tuple[name, query: string, expectError: bool,
                          expectPage, expectPerPage, expectTotalItems,
                          expectTotalPages: int, expectIds: seq[int64]]
    let scenarios: seq[Scenario] = @[
      ("no extra query params", "", false, 2, 123, 2, 1, @[]),
      ("invalid query", "invalid;", true, 0, 0, 0, 0, @[]),
      ("invalid page", "page=a", true, 0, 0, 0, 0, @[]),
      ("invalid perPage", "perPage=a", true, 0, 0, 0, 0, @[]),
      ("invalid skipTotal", "skipTotal=a", true, 0, 0, 0, 0, @[]),
      ("invalid sorting field", "sort=-unknown", true, 0, 0, 0, 0, @[]),
      ("invalid filter field", "filter=unknown>1", true, 0, 0, 0, 0, @[]),
      ("page > existing", "page=3&perPage=9999", false, 3, 1000, 2, 1, @[]),
      ("valid query params",
        "page=1&perPage=9999&filter=test1>1&sort=-test2,test3", false,
        1, 1000, 1, 1, @[2]),
      ("valid query params with skipTotal=1",
        "page=1&perPage=9999&filter=test1>1&sort=-test2,test3&skipTotal=1",
        false, 1, 1000, -1, -1, @[2]),
    ]
    for sc in scenarios:
      let resolver = TableResolver()
      let p = newProvider(resolver)
      discard p.withQuery(baseQuery()).withPage(2).withPerPage(123).
        withSort(@[SortField(name: "test2", direction: SortAsc)]).
        withFilter(@["test1 > 0"])
      var hadErr = false
      var res: SearchResult
      try:
        res = p.parseAndExec(db, sc.query)
      except ValueError:
        hadErr = true
      check hadErr == sc.expectError
      if hadErr: continue
      check resolver.updateCalls == 1
      check res.page == sc.expectPage
      check res.perPage == sc.expectPerPage
      check res.totalItems == sc.expectTotalItems
      check res.totalPages == sc.expectTotalPages
      var ids: seq[int64] = @[]
      for row in res.rows: ids.add row["id"].getInt()
      check ids == sc.expectIds

  test "search convenience proc and sqlite execution":
    let db = createTestDb()
    defer: close(db)
    let resolver = TableResolver()
    var q0 = newSelect(quoteIdent("test"))
    q0.selects = @["*"]
    q0.andWhere("NOT (\"test1\" IS NULL)")
    let res = search(db, q0, resolver, 1, 1, "test1 >= 1",
      "-test2", false)
    check res.page == 1
    check res.perPage == 1
    check res.totalItems == 2
    check res.totalPages == 2
    check res.rows.len == 1
    check res.rows[0]["id"].getInt == 2
    # skipTotal only executes models and keeps totals at -1
    let res2 = search(db, q0, resolver, 2, 1, "", "-test2", true)
    check res2.totalItems == -1 and res2.totalPages == -1
    check res2.rows.len == 1 and res2.rows[0]["id"].getInt == 1

  test "generated provider SQL shape":
    # Equivalent SQL for the provider scenarios (from provider_test.go).
    let resolver = TableResolver()
    var q = baseQuery()
    let (expr1, p1) = buildFilterExpr("test2 != null", resolver)
    q.andWhere(expr1, p1)
    let (expr2, p2) = buildFilterExpr("test1 >= 2", resolver)
    q.andWhere(expr2, p2)
    q.orderBy.add buildSortExpr(SortField(name: "test2", direction: SortDesc),
      resolver)
    let built = q.build()
    expectSql(built,
      "SELECT * FROM \"test\" WHERE ((NOT (\"test1\" IS NULL)) AND " &
      "(((test2 IS NOT '' AND test2 IS NOT NULL)))) AND (test1 >= :TEST) " &
      "ORDER BY \"test1\" ASC, \"test2\" DESC")
    # Count query equivalent.
    var cq = q
    cq.`distinct` = false
    cq.selects = @["COUNT(DISTINCT " & quoteColumnName("test.id") & ")"]
    cq.groupBy = @[]
    cq.orderBy = @[]
    expectSql(cq.build(),
      "SELECT COUNT(DISTINCT \"test\".\"id\") FROM \"test\" WHERE " &
      "((NOT (\"test1\" IS NULL)) AND (((test2 IS NOT '' AND test2 IS NOT NULL)))) " &
      "AND (test1 >= :TEST)")

  test "@rowid sort prefixes first FROM table in provider":
    let db = createTestDb()
    defer: close(db)
    let resolver = TableResolver()
    var q = newSelect(quoteIdent("test"))
    q.selects = @["test.*"]
    q.addJoin("LEFT JOIN", quoteIdent("test_other"), quoteIdent("other"),
      "\"other\".\"id\" = \"test\".\"id\"")
    let p = newProvider(resolver)
    discard p.withQuery(q).withPage(1).withPerPage(10).
      withSort(@[SortField(name: "@rowid", direction: SortDesc)])
    let res = p.exec(db)
    check res.rows.len == 2
    check res.rows[0]["id"].getInt == 2
    check res.rows[1]["id"].getInt == 1

suite "filter SQL execution against sqlite":
  proc makeDb(): DbConn =
    result = openDb(":memory:")
    result.execScript("""
      CREATE TABLE items (
        id INTEGER PRIMARY KEY,
        name TEXT,
        title TEXT,
        score INTEGER,
        active INTEGER,
        data TEXT,
        tags TEXT,
        lon REAL,
        lat REAL,
        created TEXT
      );
    """)
    let rows = [
      (1, "alice", "Alice in Wonderland", 5, 1,
       """{"sub":"x","n":1}""", """["x","y"]""", 0.0, 0.0,
       "2024-01-02 03:04:05.000Z"),
      (2, "bob", "Bob the builder", 8, 0,
       """{"sub":"y","n":2}""", """["x"]""", 10.0, 10.0,
       "2025-06-07 08:09:10.000Z"),
      (3, "", "Empty name", 10, 1,
       """{"sub":"x"}""", """["y","z"]""", 1.0, 1.0,
       "2024-05-06 07:08:09.000Z"),
      (4, "<NULL>", "No name", 2, 0,
       """{"n":3}""", """[]""", 50.0, 50.0,
       "2023-03-04 05:06:07.000Z"),
      (5, "a_b", "literal underscore", 15, 1,
       """{}""", """["z"]""", 0.5, 0.5,
       "2024-12-31 23:59:59.000Z"),
    ]
    for row in rows:
      discard result.exec(
        "INSERT INTO items (id, name, title, score, active, data, tags, lon, lat, created) " &
        "VALUES (?,?,?,?,?,?,?,?,?,?)",
        dbValue(row[0]),
        (if row[1] == "<NULL>": DbValue(kind: dvNull) else: dbValue(row[1])),
        dbValue(row[2]), dbValue(row[3]),
        dbValue(row[4]), dbValue(row[5]), dbValue(row[6]), dbValue(row[7]),
        dbValue(row[8]), dbValue(row[9]))

  proc runFilter(db: DbConn, filter: string): seq[int64] =
    let resolver = newSimpleFieldResolver("id", "name", "title", "score",
      "active", "data", "tags", "lon", "lat", "created",
      r"^data\..+$", r"^tags\..+$")
    let (expr, params) = buildFilterExpr(filter, resolver)
    let rows = db.query("SELECT id FROM items WHERE " & expr & " ORDER BY id",
      params)
    result = @[]
    for row in rows:
      result.add row["id"].getInt()

  test "comparison, null/empty normalization, like and JSON":
    let db = makeDb()
    defer: close(db)
    check runFilter(db, "name = 'alice'") == @[1'i64]
    # Non-equal uses IS NOT which is null-safe (includes NULL row too).
    check runFilter(db, "name != 'alice'") == @[2'i64, 3, 4, 5]
    check runFilter(db, "name = ''") == @[3'i64, 4]
    check runFilter(db, "name != ''") == @[1'i64, 2, 5]
    check runFilter(db, "name = null") == @[3'i64, 4]
    check runFilter(db, "null = name") == @[3'i64, 4]
    check runFilter(db, "null != name") == @[1'i64, 2, 5]

    check runFilter(db, "name ~ 'ali'") == @[1'i64]
    check runFilter(db, "name ~ 'ali%'") == @[1'i64]
    check runFilter(db, "name ~ 'a_b'") == @[5'i64]
    check runFilter(db, "name !~ 'ali'") == @[2'i64, 3, 5]
    # Right column LIKE wraps '%' || col || '%' (NULL/empty titles yield no match)
    check runFilter(db, "title ~ name") == @[1'i64, 2, 3]
    check runFilter(db, "'Alice in Wonderland' ~ title") == @[1'i64]

    check runFilter(db, "score > 5 && score <= 10") == @[2'i64, 3]
    check runFilter(db, "score = 5 || score = 8") == @[1'i64, 2]
    check runFilter(db, "active = true") == @[1'i64, 3, 5]
    check runFilter(db, "active != false") == @[1'i64, 3, 5]
    check runFilter(db, "score >= 5 && name != 'bob'") == @[1'i64, 3, 5]

    check runFilter(db, "data.sub = 'x'") == @[1'i64, 3]
    check runFilter(db, "data.sub != 'x'") == @[2'i64, 4, 5]
    check runFilter(db, "data.n = 1") == @[1'i64]
    check runFilter(db, "tags.0 = 'x'") == @[1'i64, 2]

  test "geoDistance and strftime in executed filters":
    let db = makeDb()
    defer: close(db)
    let near = runFilter(db,
      "geoDistance(lon, lat, 0, 0) < 200")
    check near == @[1'i64, 3, 5]
    check runFilter(db, "strftime('%Y', created) = '2024'") ==
      @[1'i64, 3, 5]
    check runFilter(db, "strftime('%Y-%m', created) = '2025-06'") == @[2'i64]

  test "multi-match = (all) vs ?= (any) semantics execute correctly":
    let db = makeDb()
    defer: close(db)
    let resolver = TagsResolver()
    var q = newSelect("items")
    q.selects = @["items.id"]
    q.orderBy = @["items.id ASC"]

    # Unprefixed '=' requires all related values to match (and at least one).
    let (allExpr, allParams) = buildFilterExpr("tags = 'x'", resolver)
    check allExpr.contains("NOT EXISTS")
    check allExpr.contains("LEFT JOIN")
    var qAll = q
    qAll.`distinct` = true
    qAll.andWhere(allExpr, allParams)
    resolver.updateQuery(qAll)
    let allRows = db.query(qAll.build(), qAll.params)
    var allIds: seq[int64]
    for row in allRows: allIds.add row["id"].getInt()
    check allIds == @[2'i64]

    # Any-match '?=' skips the NOT EXISTS constraint (any related value).
    let resolverAny = TagsResolver()
    let (anyExpr, anyParams) = buildFilterExpr("tags ?= 'x'", resolverAny)
    check not anyExpr.contains("NOT EXISTS")
    var qAny = newSelect("items")
    qAny.selects = @["items.id"]
    qAny.orderBy = @["items.id ASC"]
    qAny.`distinct` = true
    qAny.andWhere(anyExpr, anyParams)
    resolverAny.updateQuery(qAny)
    let anySql = qAny.build()
    check anySql.contains("LEFT JOIN")
    check not anySql.contains("NOT EXISTS")
    let anyRows = db.query(anySql, qAny.params)
    var anyIds: seq[int64]
    for row in anyRows: anyIds.add row["id"].getInt()
    check anyIds == @[1'i64, 2]
