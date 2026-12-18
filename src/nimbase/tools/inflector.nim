## String inflection helpers matching PocketBase's `tools/inflector` package.

import std/[strutils, unicode]
import regex

proc ucFirst*(s: string): string =
  ## Converts the first character of a string into uppercase.
  if s.len == 0:
    return ""
  var runes = toRunes(s)
  runes[0] = toUpper(runes[0])
  result = $runes

proc isColumnifyAllowed(c: char): bool {.inline.} =
  c in {'a'..'z', 'A'..'Z', '0'..'9', '_', '.', '*', '-', '@', '#'}

proc columnify*(s: string): string =
  ## Strips invalid db identifier characters.
  result = newStringOfCap(s.len)
  for c in s:
    if isColumnifyAllowed(c):
      result.add c

proc sentenize*(s: string): string =
  ## Converts and normalizes a string into a sentence.
  var v = s.strip()
  if v.len == 0:
    return ""
  v = ucFirst(v)
  let lastChar = v[^1]
  if lastChar notin {'.', '?', '!'}:
    return v & "."
  v

proc isSnakeWordChar(c: char): bool {.inline.} =
  c in {'a'..'z', 'A'..'Z', '0'..'9'}

proc isUpperAscii(c: char): bool {.inline.} =
  c in {'A'..'Z'}

proc snakecase*(s: string): string =
  ## Removes all non word characters and converts any english text into snakecase.
  ## Abbreviations are preserved, e.g. "myTestDB" -> "my_test_db".
  var words: seq[string]
  var current = ""
  for c in s:
    if isSnakeWordChar(c):
      current.add c
    elif current.len > 0:
      words.add current
      current.setLen(0)
  if current.len > 0:
    words.add current

  var outStr = ""
  for word in words:
    if outStr.len > 0:
      outStr.add "_"
    for i, c in word:
      if isUpperAscii(c) and i > 0 and not isUpperAscii(word[i - 1]):
        outStr.add "_"
      outStr.add c
  result = outStr.toLowerAscii

proc camelize*(s: string): string =
  ## Converts the provided string to its "CamelCased" version
  ## (non alphanumeric characters are removed).
  var isPrevSpecial = false
  var first = true
  for r in runes(s):
    let cp = int(r)
    let isNum = cp >= ord('0') and cp <= ord('9')
    if not isAlpha(r) and not isNum:
      isPrevSpecial = true
      continue
    if isPrevSpecial or first:
      isPrevSpecial = false
      first = false
      result.add $toUpper(r)
    else:
      result.add $r

proc sanitize*(str: string, removePattern: string): string =
  ## Removes all substring matches of `removePattern` from `str`.
  ## Raises `ValueError` when the pattern is not a valid regex.
  let re =
    try:
      re2(removePattern)
    except RegexError as e:
      raise newException(ValueError, e.msg)
  result = str.replace(re, "")

# Singularization rules ported from PocketBase's `tools/inflector/singularize.go`.
# Each rule is a compiled regex and its replacement.
const singularRules: seq[tuple[re: Regex2, replacement: string]] = @[
  (re2(r"(?i)([nrlm]ese|deer|fish|sheep|measles|ois|pox|media|ss)$"), "${1}"),
  (re2(r"(?i)^(sea[- ]bass)$"), "${1}"),
  (re2(r"(?i)(s)tatuses$"), "${1}tatus"),
  (re2(r"(?i)(f)eet$"), "${1}oot"),
  (re2(r"(?i)(t)eeth$"), "${1}ooth"),
  (re2(r"(?i)^(.*)(menu)s$"), "${1}${2}"),
  (re2(r"(?i)(quiz)zes$"), "${1}"),
  (re2(r"(?i)(matr)ices$"), "${1}ix"),
  (re2(r"(?i)(vert|ind)ices$"), "${1}ex"),
  (re2(r"(?i)^(ox)en"), "${1}"),
  (re2(r"(?i)(alias)es$"), "${1}"),
  (re2(r"(?i)(alumn|bacill|cact|foc|fung|nucle|radi|stimul|syllab|termin|viri?)i$"), "${1}us"),
  (re2(r"(?i)([ftw]ax)es"), "${1}"),
  (re2(r"(?i)(cris|ax|test)es$"), "${1}is"),
  (re2(r"(?i)(shoe)s$"), "${1}"),
  (re2(r"(?i)(o)es$"), "${1}"),
  (re2(r"(?i)ouses$"), "ouse"),
  (re2(r"(?i)([^a])uses$"), "${1}us"),
  (re2(r"(?i)([m|l])ice$"), "${1}ouse"),
  (re2(r"(?i)(x|ch|ss|sh)es$"), "${1}"),
  (re2(r"(?i)(m)ovies$"), "${1}ovie"),
  (re2(r"(?i)(s)eries$"), "${1}eries"),
  (re2(r"(?i)([^aeiouy]|qu)ies$"), "${1}y"),
  (re2(r"(?i)([lr])ves$"), "${1}f"),
  (re2(r"(?i)(tive)s$"), "${1}"),
  (re2(r"(?i)(hive)s$"), "${1}"),
  (re2(r"(?i)(drive)s$"), "${1}"),
  (re2(r"(?i)([^fo])ves$"), "${1}fe"),
  (re2(r"(?i)(^analy)ses$"), "${1}sis"),
  (re2(r"(?i)(analy|diagno|^ba|(p)arenthe|(p)rogno|(s)ynop|(t)he)ses$"), "${1}${2}sis"),
  (re2(r"(?i)([ti])a$"), "${1}um"),
  (re2(r"(?i)(p)eople$"), "${1}erson"),
  (re2(r"(?i)(m)en$"), "${1}an"),
  (re2(r"(?i)(c)hildren$"), "${1}hild"),
  (re2(r"(?i)(n)ews$"), "${1}ews"),
  (re2(r"(?i)(n)etherlands$"), "${1}etherlands"),
  (re2(r"(?i)eaus$"), "eau"),
  (re2(r"(?i)(currenc)ies$"), "${1}y"),
  (re2(r"(?i)^(.*us)$"), "${1}"),
  (re2(r"(?i)s$"), "")
]

proc singularize*(s: string): string =
  ## Converts the specified word into its singular version.
  if s.len == 0:
    return ""
  for rule in singularRules:
    if contains(s, rule.re):
      return replace(s, rule.re, rule.replacement)
  s
