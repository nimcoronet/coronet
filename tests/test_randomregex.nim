import std/unittest
import regex
import nimbase/tools/randomregex

suite "randomregex":
  test "literal patterns":
    check generateRandomByPattern("test") == "test"
    check generateRandomByPattern("-abc") == "-abc"

  test "generated values match the pattern":
    let patterns = [
      r"\d+",
      r"\d*",
      r"\d{1,20}",
      r"\d{5}",
      r"\d{0,}-abc",
      r"[a-zA-Z_]*",
      r"[^a-zA-Z]{5,30}",
      r"\w+_abc",
      r"[2-9]{10}-\w+",
      r"(a|b|c)",
      r"[a-z0-9]{15}",
      r"^[a-z0-9]+$",
      r"[a-fA-F0-9]{8}",
      r"(foo|bar)-\d{2,4}",
    ]
    for pat in patterns:
      let compiled = re2(pat)
      for _ in 0 ..< 20:
        let s = generateRandomByPattern(pat)
        check s.contains(compiled)

  test "invalid or unsupported patterns raise":
    for pat in ["", "(invalid", "[a-z", "*abc", "a{2,1}", "a{", "\\", "(?:a)("]:
      expect ValueError:
        discard generateRandomByPattern(pat)

  test "repetition bounds are respected":
    for _ in 0 ..< 50:
      let s = generateRandomByPattern(r"[a-z]{3}")
      check s.len == 3
      let u = generateRandomByPattern(r"[a-z]{2,4}")
      check u.len in 2..4
      let p = generateRandomByPattern(r"a?")
      check p == "" or p == "a"
