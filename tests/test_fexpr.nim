import std/[unittest, strutils, sequtils]
import coronet/tools/fexpr

proc tokenDebug(t: Token): string =
  let meta =
    if t.kind == tkFunction:
      "[" & t.args.map(tokenDebug).join(" ") & "]"
    else:
      "<nil>"
  "{" & meta & " " & $t.kind & " " & t.literal & "}"

proc exprDebug(e: ExprGroup): string

proc exprListDebug(items: seq[ExprGroup]): string =
  "[" & items.map(exprDebug).join(" ") & "]"

proc exprDebug(e: ExprGroup): string =
  if e.kind == ekExpr:
    let item = "{" & tokenDebug(e.left) & " " & $e.op & " " &
      tokenDebug(e.right) & "}"
    "{" & item & " " & $e.join & "}"
  else:
    "{" & exprListDebug(e.items) & " " & $e.join & "}"

proc parseDebug(text: string): string =
  exprListDebug(parse(text))

suite "fexpr scanner":
  test "whitespace":
    var s = newScanner("   ")
    var (t, err) = s.scan()
    check err == ""
    check tokenDebug(t) == "{<nil> whitespace    }"
    (t, err) = s.scan()
    check err == "" and t.kind == tkEOF

    s = newScanner("test 123")
    var seqOut: seq[string]
    while true:
      (t, err) = s.scan()
      check err == ""
      if t.kind == tkEOF: break
      seqOut.add tokenDebug(t)
    check seqOut == @["{<nil> identifier test}",
      "{<nil> whitespace  }", "{<nil> number 123}"]

  test "scanner scenarios":
    type Output = tuple[error: bool, print: string]
    type Scenario = tuple[text: string, expects: seq[Output]]
    let scenarios: seq[Scenario] = @[
      ("   ", @[(false, "{<nil> whitespace    }")]),
      ("test 123", @[(false, "{<nil> identifier test}"),
        (false, "{<nil> whitespace  }"), (false, "{<nil> number 123}")]),
      ("test", @[(false, "{<nil> identifier test}")]),
      ("@", @[(true, "{<nil> identifier @}")]),
      ("test:", @[(true, "{<nil> identifier test:}")]),
      ("test.", @[(true, "{<nil> identifier test.}")]),
      ("@test.123:c", @[(false, "{<nil> identifier @test.123:c}")]),
      ("_test_a.123", @[(false, "{<nil> identifier _test_a.123}")]),
      ("#test.123:456", @[(false, "{<nil> identifier #test.123:456}")]),
      (".test.123", @[(true, "{<nil> unexpected .}"),
        (false, "{<nil> identifier test.123}")]),
      (":test.123", @[(true, "{<nil> unexpected :}"),
        (false, "{<nil> identifier test.123}")]),
      ("test#@", @[(false, "{<nil> identifier test}"),
        (true, "{<nil> identifier #}"), (true, "{<nil> identifier @}")]),
      ("test'", @[(false, "{<nil> identifier test}"),
        (true, "{<nil> text '}")]),
      ("test\"d", @[(false, "{<nil> identifier test}"),
        (true, "{<nil> text \"d}")]),
      ("123", @[(false, "{<nil> number 123}")]),
      ("-123", @[(false, "{<nil> number -123}")]),
      ("-123.456", @[(false, "{<nil> number -123.456}")]),
      ("123.456", @[(false, "{<nil> number 123.456}")]),
      ("12.34.56", @[(false, "{<nil> number 12.34}"),
        (true, "{<nil> unexpected .}"), (false, "{<nil> number 56}")]),
      (".123", @[(true, "{<nil> unexpected .}"),
        (false, "{<nil> number 123}")]),
      ("- 123", @[(true, "{<nil> number -}"),
        (false, "{<nil> whitespace  }"), (false, "{<nil> number 123}")]),
      ("12-3", @[(false, "{<nil> number 12}"), (false, "{<nil> number -3}")]),
      ("123.abc", @[(true, "{<nil> number 123.}"),
        (false, "{<nil> identifier abc}")]),
      ("\"\"", @[(false, "{<nil> text }")]),
      ("''", @[(false, "{<nil> text }")]),
      ("'test'", @[(false, "{<nil> text test}")]),
      (r"'te\'st'", @[(false, "{<nil> text te'st}")]),
      ("\"te\\\"st\"", @[(false, "{<nil> text te\"st}")]),
      ("\"tes@#,;!@#%^'\\\"t\"", @[(false, "{<nil> text tes@#,;!@#%^'\"t}")]),
      ("'tes@#,;!@#%^\\'\"t'", @[(false, "{<nil> text tes@#,;!@#%^'\"t}")]),
      ("\"test", @[(true, "{<nil> text \"test}")]),
      ("'test", @[(true, "{<nil> text 'test}")]),
      ("'АБЦ", @[(true, "{<nil> text 'АБЦ}")]),
      ("&&||", @[(true, "{<nil> join &&||}")]),
      ("&& ||", @[(false, "{<nil> join &&}"),
        (false, "{<nil> whitespace  }"), (false, "{<nil> join ||}")]),
      ("'||test&&'&&123", @[(false, "{<nil> text ||test&&}"),
        (false, "{<nil> join &&}"), (false, "{<nil> number 123}")]),
      ("=!=", @[(true, "{<nil> sign =!=}")]),
      ("/ test", @[(true, "{<nil> comment }"),
        (false, "{<nil> identifier test}")]),
      ("/ / test", @[(true, "{<nil> comment }"),
        (true, "{<nil> comment }"), (false, "{<nil> identifier test}")]),
      ("//", @[(false, "{<nil> comment }")]),
      ("//test", @[(false, "{<nil> comment test}")]),
      ("// test", @[(false, "{<nil> comment test}")]),
      ("//   test1 //test2  ", @[(false, "{<nil> comment test1 //test2}")]),
      ("///test", @[(false, "{<nil> comment /test}")]),
      ("test()", @[(false, "{[] function test}")]),
      ("test(a, b", @[(true, "{[{<nil> identifier a} {<nil> identifier b}] function test}")]),
      ("@test:abc()", @[(false, "{[] function @test:abc}")]),
      ("test(  a  )", @[(false, "{[{<nil> identifier a}] function test}")]),
      ("test(a, b)", @[(false, "{[{<nil> identifier a} {<nil> identifier b}] function test}")]),
      ("test(a, b,  )", @[(false, "{[{<nil> identifier a} {<nil> identifier b}] function test}")]),
      ("test(a,,)", @[(true, "{[{<nil> identifier a}] function test}"),
        (true, "{<nil> unexpected )}")]),
      ("test(a,,,b)", @[(true, "{[{<nil> identifier a}] function test}"),
        (true, "{<nil> unexpected ,}"),
        (false, "{<nil> identifier b}"),
        (true, "{<nil> unexpected )}")]),
      ("test(   @test.a.b:test  , 123, \"ab)c\", 'd,ce', false)",
        @[(false, "{[{<nil> identifier @test.a.b:test} {<nil> number 123} {<nil> text ab)c} {<nil> text d,ce} {<nil> identifier false}] function test}")]),
      ("test(a //test)", @[(true, "{[{<nil> identifier a}] function test}")]),
      ("test(a //test\n)", @[(false, "{[{<nil> identifier a}] function test}")]),
      ("test(a, //test\n, b)", @[(true, "{[{<nil> identifier a}] function test}"),
        (false, "{<nil> whitespace  }"),
        (false, "{<nil> identifier b}"),
        (true, "{<nil> unexpected )}")]),
      ("test(a, //test\n b)", @[(false, "{[{<nil> identifier a} {<nil> identifier b}] function test}")]),
      ("test(a, test(test(b), c), d)",
        @[(false, "{[{<nil> identifier a} {[{[{<nil> identifier b}] function test} {<nil> identifier c}] function test} {<nil> identifier d}] function test}")]),
      ("a(b(c(1)))", @[(false, "{[{[{[{<nil> number 1}] function c}] function b}] function a}")]),
      ("a(b(c(d(1))))", @[(true, "{[] function a}"),
        (false, "{<nil> number 1}"),
        (true, "{<nil> unexpected )}"),
        (true, "{<nil> unexpected )}"),
        (true, "{<nil> unexpected )}"),
        (true, "{<nil> unexpected )}")]),
      ("a)", @[(false, "{<nil> identifier a}"),
        (true, "{<nil> unexpected )}")]),
      ("(a b c", @[(true, "{<nil> group a b c}")]),
      ("(a b c)", @[(false, "{<nil> group a b c}")]),
      ("((a b c))", @[(false, "{<nil> group (a b c)}")]),
      ("((a )b c))", @[(false, "{<nil> group (a )b c}"),
        (true, "{<nil> unexpected )}")]),
      ("(\"ab)(\"c)", @[(false, "{<nil> group \"ab)(\"c}")]),
      ("(\"ab)(c)", @[(true, "{<nil> group \"ab)(c)}")]),
      ("( func(1, 2, 3, func(4)) a b c )",
        @[(false, "{<nil> group  func(1, 2, 3, func(4)) a b c }")]),
    ]

    for sc in scenarios:
      var s = newScanner(sc.text)
      for j, expect in sc.expects:
        let (t, err) = s.scan()
        let hasErr = err.len > 0
        if hasErr != expect.error:
          checkpoint(sc.text & " [" & $j & "] err=" & err)
        check hasErr == expect.error
        if tokenDebug(t) != expect.print:
          checkpoint(sc.text & " [" & $j & "] got: " & tokenDebug(t) &
            " expected: " & expect.print)
        check tokenDebug(t) == expect.print
      let (last, err) = s.scan()
      check err == "" and last.kind == tkEOF

  test "all sign operators":
    let text = "= != ~ !~ > >= < <= ?= ?!= ?~ ?!~ ?> ?>= ?< ?<="
    let toks = scanAll(text)
    var signs: seq[string]
    for t in toks:
      if t.kind == tkSign:
        signs.add t.literal
    check signs == @["=", "!=", "~", "!~", ">", ">=", "<", "<=", "?=",
      "?!=", "?~", "?!~", "?>", "?>=", "?<", "?<="]

  test "error messages":
    var s = newScanner(".")
    var (_, err) = s.scan()
    check err == "unexpected character '.'"
    s = newScanner("'abc")
    (_, err) = s.scan()
    check err == "invalid quoted text \"'abc\""
    s = newScanner("=!=")
    (_, err) = s.scan()
    check err == "invalid sign operator \"=!=\""
    s = newScanner("&&||")
    (_, err) = s.scan()
    check err == "invalid join operator \"&&||\""
    s = newScanner("(a=1")
    (_, err) = s.scan()
    check err == "invalid formatted group - missing 1 closing bracket(s)"
    s = newScanner("a(b(c(d(1))))")
    (_, err) = s.scan()
    check err == "invalid identifier argument \"b\" in function \"a\": invalid identifier argument \"c\" in function \"b\": invalid identifier argument \"d\" in function \"c\": max nested function arguments reached (max: 3)"

suite "fexpr parser":
  test "ExprGroup default join and variant":
    var g = ExprGroup(kind: ekGroup, join: joinAnd,
      items: @[ExprGroup(kind: ekExpr, join: joinOr,
        left: Token(kind: tkIdentifier, literal: "a"),
        right: Token(kind: tkNumber, literal: "1"),
        op: signEq)])
    check g.kind == ekGroup
    check g.items[0].join == joinOr
    check g.items[0].op == signEq

  test "parse scenarios":
    type Scenario = tuple[input: string, expectedError: bool,
                          expectedPrint: string]
    let scenarios: seq[Scenario] = @[
      ("> 1", true, "[]"),
      ("a >", true, "[]"),
      ("a > >", true, "[]"),
      ("a > %", true, "[]"),
      ("a ! 1", true, "[]"),
      ("a - 1", true, "[]"),
      ("a + 1", true, "[]"),
      ("1 - 1", true, "[]"),
      ("1 + 1", true, "[]"),
      ("> a 1", true, "[]"),
      ("a || 1", true, "[]"),
      ("a && 1", true, "[]"),
      ("test > 1 &&", true, "[]"),
      ("|| test = 1", true, "[]"),
      ("test = 1 && ||", true, "[]"),
      ("test = 1 && a", true, "[]"),
      ("test = 1 && \"a\"", true, "[]"),
      ("test = 1 a", true, "[]"),
      ("test = 1 \"a\"", true, "[]"),
      ("test = 1@test", true, "[]"),
      ("test = .@test", true, "[]"),
      ("test = \"demo'", true, "[]"),
      ("test = 'demo\"", true, "[]"),
      ("test = 'demo'\"", true, "[]"),
      ("test = 'demo''", true, "[]"),
      ("test = \"demo\"'", true, "[]"),
      ("test = \"demo\"\"", true, "[]"),
      ("test = \"\"demo\"\"", true, "[]"),
      ("test = ''demo''", true, "[]"),
      ("test = `demo`", true, "[]"),
      (r"demo='a\b\c\d'", false, r"[{{{<nil> identifier demo} = {<nil> text a\b\c\d}} &&}]"),
      ("demo='a\\n'", false, "[{{{<nil> identifier demo} = {<nil> text a\n}} &&}]"),
      ("demo='a\\r'", false, "[{{{<nil> identifier demo} = {<nil> text a\r}} &&}]"),
      ("demo='a\\t'", false, "[{{{<nil> identifier demo} = {<nil> text a\t}} &&}]"),
      ("demo='a\\r\\n'", false, "[{{{<nil> identifier demo} = {<nil> text a\r\n}} &&}]"),
      ("demo='a\\nb'", false, "[{{{<nil> identifier demo} = {<nil> text a\nb}} &&}]"),
      ("demo='a\\tb'", false, "[{{{<nil> identifier demo} = {<nil> text a\tb}} &&}]"),
      (r"demo='te\'st'", false, "[{{{<nil> identifier demo} = {<nil> text te'st}} &&}]"),
      (r"(demo='te\'st')", false, "[{[{{{<nil> identifier demo} = {<nil> text te'st}} &&}] &&}]"),
      (r"demo='te\\'st'", true, "[]"),
      (r"(demo='te\\'st')", true, "[]"),
      ("demo=\"te\\\"st\"", false, "[{{{<nil> identifier demo} = {<nil> text te\"st}} &&}]"),
      ("(demo=\"te\\\"st\")", false, "[{[{{{<nil> identifier demo} = {<nil> text te\"st}} &&}] &&}]"),
      ("demo=\"te\\\\\\\"st\"", false, "[{{{<nil> identifier demo} = {<nil> text te\\\"st}} &&}]"),
      ("demo=\"te\\\\\"st\"", true, "[]"),
      ("demo=\"te\\\\\\\\\"st\"", true, "[]"),
      ("(demo=\"te\\\\\"st\")", true, "[]"),
      ("demo=\"te\\'st\"", false, "[{{{<nil> identifier demo} = {<nil> text te'st}} &&}]"),
      ("(demo=\"te\\'st\")", false, "[{[{{{<nil> identifier demo} = {<nil> text te'st}} &&}] &&}]"),
      ("demo=\"te\\\\'st\"", false, "[{{{<nil> identifier demo} = {<nil> text te\\'st}} &&}]"),
      ("(demo=\"te\\\\'st\")", false, "[{[{{{<nil> identifier demo} = {<nil> text te\\'st}} &&}] &&}]"),
      ("demo=\"te\\\\\\'st\"", false, "[{{{<nil> identifier demo} = {<nil> text te\\'st}} &&}]"),
      ("demo = 'a\\\\'", false, "[{{{<nil> identifier demo} = {<nil> text a\\}} &&}]"),
      ("(demo = 'a\\\\')", false, "[{[{{{<nil> identifier demo} = {<nil> text a\\}} &&}] &&}]"),
      ("demo = 'a\\'\\\\'", false, "[{{{<nil> identifier demo} = {<nil> text a'\\}} &&}]"),
      ("demo1 = 'a\\' && demo2 = 2", true, "[]"),
      ("(demo1 = 'a\\' && demo2 = 2)", true, "[]"),
      ("demo1 = 'a\\\\' && demo2 = 2", false,
        "[{{{<nil> identifier demo1} = {<nil> text a\\}} &&} {{{<nil> identifier demo2} = {<nil> number 2}} &&}]"),
      ("(demo1 = 'a\\\\' && demo2 = 2)", false,
        "[{[{{{<nil> identifier demo1} = {<nil> text a\\}} &&} {{{<nil> identifier demo2} = {<nil> number 2}} &&}] &&}]"),
      ("demo1 = 'a\\\\\\\\' && demo2 = 2", false,
        "[{{{<nil> identifier demo1} = {<nil> text a\\\\}} &&} {{{<nil> identifier demo2} = {<nil> number 2}} &&}]"),
      ("(demo1 = 'a\\\\\\\\' && demo2 = 2)", false,
        "[{[{{{<nil> identifier demo1} = {<nil> text a\\\\}} &&} {{{<nil> identifier demo2} = {<nil> number 2}} &&}] &&}]"),
      ("test = / demo", true, "[]"),
      ("test = // demo", true, "[]"),
      ("// demo", true, "[]"),
      ("test = 123 // demo (1, 2, 3, '')", false,
        "[{{{<nil> identifier test} = {<nil> number 123}} &&}]"),
      ("// demo (1, 2, 3, '')\ntest = 123", false,
        "[{{{<nil> identifier test} = {<nil> number 123}} &&}]"),
      ("test = // demo\n123", false,
        "[{{{<nil> identifier test} = {<nil> number 123}} &&}]"),
      ("\n\t\t\ta = 123 &&\n\t\t\t// demo\n\t\t\tb = 456\n\t\t", false,
        "[{{{<nil> identifier a} = {<nil> number 123}} &&} {{{<nil> identifier b} = {<nil> number 456}} &&}]"),
      ("test() = 12", false,
        "[{{{[] function test} = {<nil> number 12}} &&}]"),
      ("(a.b.c(1) = d.e.f(2)) || 1=2", false,
        "[{[{{{[{<nil> number 1}] function a.b.c} = {[{<nil> number 2}] function d.e.f}} &&}] &&} {{{<nil> number 1} = {<nil> number 2}} ||}]"),
      ("1=12", false, "[{{{<nil> number 1} = {<nil> number 12}} &&}]"),
      ("   1    =    12    ", false, "[{{{<nil> number 1} = {<nil> number 12}} &&}]"),
      ("\"demo\" != test", false, "[{{{<nil> text demo} != {<nil> identifier test}} &&}]"),
      ("a~1", false, "[{{{<nil> identifier a} ~ {<nil> number 1}} &&}]"),
      ("a !~ 1", false, "[{{{<nil> identifier a} !~ {<nil> number 1}} &&}]"),
      ("test>12", false, "[{{{<nil> identifier test} > {<nil> number 12}} &&}]"),
      ("test > 12", false, "[{{{<nil> identifier test} > {<nil> number 12}} &&}]"),
      ("test >=\"test\"", false, "[{{{<nil> identifier test} >= {<nil> text test}} &&}]"),
      ("test<@demo.test2", false, "[{{{<nil> identifier test} < {<nil> identifier @demo.test2}} &&}]"),
      ("1<=\"test\"", false, "[{{{<nil> number 1} <= {<nil> text test}} &&}]"),
      ("1<=\"te'st\"", false, "[{{{<nil> number 1} <= {<nil> text te'st}} &&}]"),
      ("(a=1", true, "[]"),
      ("a=1)", true, "[]"),
      ("((a=1)", true, "[]"),
      ("{a=1}", true, "[]"),
      ("[a=1]", true, "[]"),
      ("((a=1 || a=2) && c=1))", true, "[]"),
      ("()", true, "[]"),
      ("(a=1)", false, "[{[{{{<nil> identifier a} = {<nil> number 1}} &&}] &&}]"),
      ("(a=\"test(\")", false, "[{[{{{<nil> identifier a} = {<nil> text test(}} &&}] &&}]"),
      ("(a=\"test)\")", false, "[{[{{{<nil> identifier a} = {<nil> text test)}} &&}] &&}]"),
      ("((a=1))", false, "[{[{[{{{<nil> identifier a} = {<nil> number 1}} &&}] &&}] &&}]"),
      ("a=1 || 2!=3", false,
        "[{{{<nil> identifier a} = {<nil> number 1}} &&} {{{<nil> number 2} != {<nil> number 3}} ||}]"),
      ("a=1 && 2!=3", false,
        "[{{{<nil> identifier a} = {<nil> number 1}} &&} {{{<nil> number 2} != {<nil> number 3}} &&}]"),
      ("a=1 && 2!=3 || \"b\"=a", false,
        "[{{{<nil> identifier a} = {<nil> number 1}} &&} {{{<nil> number 2} != {<nil> number 3}} &&} {{{<nil> text b} = {<nil> identifier a}} ||}]"),
      ("(a=1 && 2!=3) || \"b\"=a", false,
        "[{[{{{<nil> identifier a} = {<nil> number 1}} &&} {{{<nil> number 2} != {<nil> number 3}} &&}] &&} {{{<nil> text b} = {<nil> identifier a}} ||}]"),
      ("((a=1 || a=2) && (c=1))", false,
        "[{[{[{{{<nil> identifier a} = {<nil> number 1}} &&} {{{<nil> identifier a} = {<nil> number 2}} ||}] &&} {[{{{<nil> identifier c} = {<nil> number 1}} &&}] &&}] &&}]"),
      ("(a='\"')", false, "[{[{{{<nil> identifier a} = {<nil> text \"}} &&}] &&}]"),
      ("(a='\\'')", false, "[{[{{{<nil> identifier a} = {<nil> text '}} &&}] &&}]"),
      ("(a=\"'\")", false, "[{[{{{<nil> identifier a} = {<nil> text '}} &&}] &&}]"),
      ("(a=\"\\\"\")", false, "[{[{{{<nil> identifier a} = {<nil> text \"}} &&}] &&}]"),
    ]

    for sc in scenarios:
      if sc.expectedPrint == "[]" and sc.expectedError:
        expect ValueError:
          discard parse(sc.input)
      else:
        let got = parseDebug(sc.input)
        if got != sc.expectedPrint:
          checkpoint("input: " & sc.input & "\n got: " & got &
            "\n exp: " & sc.expectedPrint)
        check got == sc.expectedPrint

  test "empty and error messages":
    expect ValueError:
      discard parse("")
    try:
      discard parse("")
    except ValueError as e:
      check e.msg == "empty filter expression"
    expect ValueError:
      discard parse("a =")
    try:
      discard parse("a =")
    except ValueError as e:
      check e.msg == "invalid or incomplete filter expression"
    try:
      discard parse("> 1")
    except ValueError as e:
      check e.msg == "expected left operand (identifier, function, text or number), got \">\" (sign)"
    try:
      discard parse("a 1")
    except ValueError as e:
      check e.msg == "expected a sign operator, got \"1\" (number)"
    try:
      discard parse("a = >")
    except ValueError as e:
      check e.msg == "expected right operand (identifier, function text or number), got \">\" (sign)"
    try:
      discard parse("a = 1 b")
    except ValueError as e:
      check e.msg == "expected && or ||, got \"b\" (identifier)"
    try:
      discard parse("test(a //comment)")
    except ValueError as e:
      check e.msg == "invalid or incomplete function \"test\" (expected ')')"
