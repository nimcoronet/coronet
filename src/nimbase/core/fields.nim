## Field types: base methods, registry and JSON (de)serialization.
##
## Every concrete field type (TextField, NumberField, ...) is declared in types.nim and
## overrides the methods below. See docs/CORE-SPEC.md "fields.nim" and
## docs/pocketbase-ref/03-collections-fields.md for the exact PocketBase behaviour.

import std/[json, tables, options, strutils, unicode, math, times]
import regex
import types
import ../tools/[datetime, randomregex, mime]

export types

# ---------------------------------------------------------------- base methods

method typeName*(f: Field): string {.base.} =
  ## The JSON "type" value, e.g. "text".
  raise newException(ValueError, "typeName not implemented")

method columnType*(f: Field): string {.base.} =
  ## SQLite column definition (type + default), e.g. "TEXT DEFAULT '' NOT NULL".
  "JSON DEFAULT NULL"

method isMultiple*(f: Field): bool {.base.} =
  ## True for select/file/relation fields with maxSelect > 1 (array values).
  false

method zeroValue*(f: Field): JsonNode {.base.} =
  ## Canonical empty value (e.g. "" for text, 0 for number, false for bool, [] for multiple).
  newJNull()

method prepareValue*(f: Field, record: Record, raw: JsonNode): JsonNode {.base.} =
  ## Normalises/casts a raw input value (from JSON, form strings or DB) into the
  ## canonical JSON representation stored in `record.data` (e.g. "12" -> 12 for number).
  raw

method toDbValue*(f: Field, record: Record, value: JsonNode): DbValue {.base.} =
  ## Canonical JSON value -> value bound in INSERT/UPDATE.
  dbValue(value)

method fromDbValue*(f: Field, record: Record, v: DbValue): JsonNode {.base.} =
  ## Column value read from SQLite -> canonical JSON value (via prepareValue).
  f.prepareValue(record, v.toJson)

method validateValue*(f: Field, app: App, record: Record): JsonNode {.base.} =
  ## Validates record.data[f.name]. Returns nil when valid, otherwise
  ## fieldError("validation_xxx", "message").
  nil

method validateSettings*(f: Field, app: App, collection: Collection): JsonNode {.base.} =
  ## Validates the field options. Returns nil or a JObject {optionName: fieldError(...)}.
  nil

method optionsToJson*(f: Field, node: JsonNode) {.base.} =
  ## Adds the type specific option keys to `node` (base keys are written by fieldToJson).
  discard

method optionsFromJson*(f: Field, node: JsonNode) {.base.} =
  ## Reads the type specific option keys from `node` (missing keys keep defaults).
  discard

method onRecordSave*(f: Field, app: App, record: Record) {.base.} =
  ## Called right before a record is persisted (after validation). Used e.g. by
  ## autodate (set timestamps) and text (autogenerate). Default: no-op.
  discard

# ---------------------------------------------------------------- registry

type FieldFactory* = proc (): Field {.closure.}

var fieldFactories {.threadvar.}: Table[string, FieldFactory]

proc registerFieldType*(name: string, factory: FieldFactory) =
  fieldFactories[name] = factory

proc newFieldByType*(typeName: string): Field =
  ## Creates an empty field of the given type. Raises ValueError for unknown types.
  if typeName notin fieldFactories:
    raise newException(ValueError, "unknown field type: " & typeName)
  fieldFactories[typeName]()

proc fieldTypes*(): seq[string] =
  for k in fieldFactories.keys: result.add k

# ---------------------------------------------------------------- json

proc fieldToJson*(f: Field): JsonNode =
  ## {"id","name","type","system","hidden","presentable", <options...>} — same keys as PocketBase.
  result = %*{
    "hidden": f.hidden,
    "id": f.id,
    "name": f.name,
    "presentable": f.presentable,
    "system": f.system,
    "type": f.typeName,
  }
  result["help"] = %f.help
  f.optionsToJson(result)

proc fieldFromJson*(node: JsonNode): Field =
  ## Builds a field from its JSON. Raises ValueError for unknown/missing type.
  if node.isNil or node.kind != JObject or not node.hasKey("type") or node["type"].kind != JString:
    raise newException(ValueError, "invalid field definition")
  result = newFieldByType(node["type"].str)
  result.id = node{"id"}.getStr
  result.name = node{"name"}.getStr
  result.system = node{"system"}.getBool
  result.hidden = node{"hidden"}.getBool
  result.presentable = node{"presentable"}.getBool
  result.help = node{"help"}.getStr
  result.required = node{"required"}.getBool
  result.optionsFromJson(node)

# ---------------------------------------------------------------- common helpers

const
  MaxSafeJSONInt = (1 shl 53) - 1
  DefaultTextMax = 5000
  DefaultEditorMaxSize = 5 shl 20
  DefaultJSONMaxSize = 1 shl 20
  DefaultFileMaxSize = 5 shl 20
  DefaultPasswordMax = 71
  DefaultLowercaseRecordIdPattern = "^[a-z0-9]+$"
  BcryptMinCostConst = 4
  BcryptMaxCostConst = 31

proc errNode(code, message: string, params: JsonNode = nil): JsonNode =
  fieldError(code, message, params)

proc setErr(errors: JsonNode, key, code, message: string,
            params: JsonNode = nil) =
  if not errors.hasKey(key):
    errors[key] = fieldError(code, message, params)

proc finishErrors(errors: JsonNode): JsonNode =
  if errors.isNil or errors.fields.len == 0: nil else: errors

proc formatNum(f: float): string =
  if f != f: return "NaN"
  if classify(f) == fcInf: return "+Inf"
  if classify(f) == fcNegInf: return "-Inf"
  if f == trunc(f) and abs(f) < 1.0e15:
    return $int64(f)
  $f

proc numberJson(f: float): JsonNode =
  if classify(f) in {fcNan, fcInf, fcNegInf}:
    return newJFloat(f)
  if f == trunc(f) and abs(f) < 1.0e15:
    return newJInt(BiggestInt(int64(f)))
  newJFloat(f)

proc numParam(key: string, v: float): JsonNode =
  result = newJObject()
  result[key] = numberJson(v)

proc goTimeJson(d: PbDateTime): string =
  ## Go time.Time JSON marshaling (RFC3339Nano in UTC).
  if not d.isSet:
    return "0001-01-01T00:00:00Z"
  result = format(d.t, "yyyy-MM-dd'T'HH:mm:ss", utc())
  let ns = d.t.nanosecond.int
  if ns != 0:
    var frac = align($ns, 9, '0')
    while frac.len > 0 and frac[^1] == '0':
      frac.setLen(frac.len - 1)
    result.add("." & frac)
  result.add("Z")

proc goTimeString(d: PbDateTime): string =
  ## Go time.Time.String() in UTC (used by PB's validation error templates).
  if not d.isSet:
    return "0001-01-01 00:00:00 +0000 UTC"
  result = format(d.t, "yyyy-MM-dd HH:mm:ss", utc())
  let ns = d.t.nanosecond.int
  if ns != 0:
    var frac = align($ns, 9, '0')
    while frac.len > 0 and frac[^1] == '0':
      frac.setLen(frac.len - 1)
    result.add("." & frac)
  result.add(" +0000 UTC")

proc jsonToString(raw: JsonNode): string =
  if raw.isNil: return ""
  case raw.kind
  of JString: raw.str
  of JInt: $raw.getBiggestInt()
  of JFloat: formatNum(raw.getFloat())
  of JBool: (if raw.bval: "true" else: "false")
  of JNull: ""
  of JArray, JObject: ""

proc jsonToFloat(raw: JsonNode): float =
  if raw.isNil: return 0.0
  case raw.kind
  of JNull: 0.0
  of JInt: float(raw.getBiggestInt())
  of JFloat: raw.fnum
  of JBool: (if raw.bval: 1.0 else: 0.0)
  of JString:
    let s = raw.str.strip
    if s.len == 0: return 0.0
    let low = s.toLowerAscii
    if low in ["inf", "+inf", "infinity", "+infinity"]: return Inf
    if low in ["-inf", "-infinity"]: return NegInf
    if low in ["nan", "+nan", "-nan"]: return NaN
    try:
      parseFloat(s)
    except ValueError:
      0.0
  of JArray, JObject: 0.0

proc jsonToBool(raw: JsonNode): bool =
  if raw.isNil: return false
  case raw.kind
  of JNull: false
  of JBool: raw.bval
  of JInt: raw.getBiggestInt() != 0
  of JFloat: raw.fnum != 0.0
  of JString:
    raw.str in ["1", "t", "T", "TRUE", "true", "True"]
  of JArray, JObject: false

proc jsonToUniqueStrings(raw: JsonNode): seq[string] =
  var vals: seq[string]
  if raw.isNil or raw.kind == JNull:
    discard
  elif raw.kind == JString:
    let s = raw.str
    if s.len > 0:
      if '[' in s:
        try:
          let parsed = parseJson(s)
          if parsed.kind == JArray:
            var allStrings = true
            var tmp: seq[string]
            for e in parsed.elems:
              if e.kind != JString:
                allStrings = false
                break
              tmp.add e.str
            if allStrings:
              vals = tmp
            else:
              vals = @[s]
          else:
            vals = @[s]
        except CatchableError:
          vals = @[s]
      else:
        vals = @[s]
  elif raw.kind == JArray:
    for e in raw.elems:
      vals.add jsonToString(e)
  elif raw.kind in {JInt, JFloat, JBool}:
    vals.add jsonToString(raw)
  # JObject -> no values

  var seen: seq[string]
  for v in vals:
    if v.len == 0: continue
    if v in seen: continue
    seen.add v
  result = seen

proc stringArrayJson(values: seq[string]): JsonNode =
  result = newJArray()
  for v in values:
    result.add newJString(v)

proc sliceOptionJson(values: seq[string]): JsonNode =
  stringArrayJson(values)

proc hexVal(c: char): int =
  if c in {'0'..'9'}: ord(c) - ord('0')
  elif c in {'a'..'f'}: ord(c) - ord('a') + 10
  elif c in {'A'..'F'}: ord(c) - ord('A') + 10
  else: -1

proc goEscape(s: string, start: int): tuple[value, next: int, code, expr: string] =
  ## Validates a Go regexp/syntax ordinary escape sequence starting at `\\`.
  result.next = start
  if start + 1 >= s.len:
    return (0, start, "trailing backslash at end of expression", "")
  var j = start + 1
  let r = s.runeAt(j)
  let sz = max(1, s.runeLenAt(j))
  j += sz
  let c = r.int
  case c
  of ord('a'): return (7, j, "", "")
  of ord('f'): return (12, j, "", "")
  of ord('n'): return (10, j, "", "")
  of ord('r'): return (13, j, "", "")
  of ord('t'): return (9, j, "", "")
  of ord('v'): return (11, j, "", "")
  of ord('x'):
    if j >= s.len:
      return (0, j, "invalid escape sequence", s[start ..< j])
    if s[j] == '{':
      inc j
      var nhex = 0
      var val = 0
      while j < s.len and s[j] != '}':
        let h = hexVal(s[j])
        if h < 0:
          inc j
          return (0, j, "invalid escape sequence", s[start ..< j])
        inc j
        inc nhex
        val = val * 16 + h
        if val > 0x10FFFF:
          return (0, j, "invalid escape sequence", s[start ..< j])
      if j < s.len and s[j] == '}' and nhex > 0:
        inc j
        return (val, j, "", "")
      return (0, j, "invalid escape sequence", s[start ..< j])
    else:
      if j >= s.len:
        return (0, j, "invalid escape sequence", s[start ..< j])
      let h1 = hexVal(s[j])
      inc j
      if j >= s.len:
        return (0, j, "invalid escape sequence", s[start ..< j])
      let h2 = hexVal(s[j])
      inc j
      if h1 < 0 or h2 < 0:
        return (0, j, "invalid escape sequence", s[start ..< j])
      return (h1 * 16 + h2, j, "", "")
  of ord('0'):
    var val = 0
    var count = 0
    while count < 3 and j < s.len and s[j] in {'0'..'7'}:
      val = val * 8 + (ord(s[j]) - ord('0'))
      inc j
      inc count
    return (val, j, "", "")
  of ord('1')..ord('7'):
    if j >= s.len or s[j] notin {'0'..'7'}:
      return (0, j, "invalid escape sequence", s[start ..< j])
    var val = c - ord('0')
    var count = 1
    while count < 3 and j < s.len and s[j] in {'0'..'7'}:
      val = val * 8 + (ord(s[j]) - ord('0'))
      inc j
      inc count
    return (val, j, "", "")
  else:
    if c < 128 and not (c in ord('0')..ord('9') or
                        c in ord('A')..ord('Z') or
                        c in ord('a')..ord('z')):
      return (c, j, "", "")
    return (0, j, "invalid escape sequence", s[start ..< j])

proc goUnicodeClass(s: string, start: int): tuple[next: int, code, expr: string] =
  ## Validates the shape of a Go regexp/syntax `\\p`/`\\P` class.
  var j = start + 2
  if j >= s.len:
    return (j, "invalid character class range", s[start ..< s.len])
  let r = s.runeAt(j)
  let sz = max(1, s.runeLenAt(j))
  if r.int == ord('{'):
    let closePos = s.find('}', j + 1)
    if closePos < 0:
      return (s.len, "invalid character class range", s[start ..< s.len])
    if closePos == j + 1:
      return (closePos + 1, "invalid character class range", s[start ..< closePos + 1])
    return (closePos + 1, "", "")
  let next = j + sz
  if r.int notin [ord('L'), ord('M'), ord('N'), ord('P'), ord('S'), ord('Z'), ord('C')]:
    return (next, "invalid character class range", s[start ..< next])
  (next, "", "")

proc parseGoRepeat(s: string, start: int): tuple[ok: bool, next, minv, maxv: int, overflow: bool] =
  if start + 1 >= s.len or s[start] != '{' or s[start + 1] notin {'0'..'9'}:
    return (false, start, 0, 0, false)
  var j = start + 1
  var v = 0
  var ov = false
  while j < s.len and s[j] in {'0'..'9'}:
    if not ov:
      v = v * 10 + (ord(s[j]) - ord('0'))
      if v > 1000000:
        ov = true
    inc j
  var minv = if ov: -1 else: v
  var maxv = minv
  if j < s.len and s[j] == ',':
    inc j
    if j >= s.len:
      return (false, start, 0, 0, false)
    if s[j] == '}':
      return (true, j + 1, minv, -1, ov)
    if s[j] notin {'0'..'9'}:
      return (false, start, 0, 0, false)
    var v2 = 0
    var ov2 = false
    while j < s.len and s[j] in {'0'..'9'}:
      if not ov2:
        v2 = v2 * 10 + (ord(s[j]) - ord('0'))
        if v2 > 1000000:
          ov2 = true
      inc j
    if j >= s.len or s[j] != '}':
      return (false, start, 0, 0, false)
    if ov2:
      minv = -1
      maxv = -1
    else:
      maxv = v2
    return (true, j + 1, minv, maxv, ov or ov2)
  if j >= s.len or s[j] != '}':
    return (false, start, 0, 0, false)
  (true, j + 1, minv, maxv, ov)

const GoPosixClasses = ["alnum", "alpha", "ascii", "blank", "cntrl", "digit",
  "graph", "lower", "print", "punct", "space", "upper", "word", "xdigit"]

proc goRegexError(pattern: string): tuple[code, expr: string] =
  ## Detects common Go regexp/syntax compile errors and returns its exact
  ## Go error code/expression pair. Returns code="" when no error was found.
  result = ("", "")
  let n = pattern.len
  var i = 0
  var openParens = 0
  var hasAtom = false
  var lastRepeatStart = -1

  template fail(c, e: string) =
    result = (c, e)
    return

  while i < n:
    let prevRepeatStart = lastRepeatStart
    lastRepeatStart = -1
    let start = i
    let ch = pattern[i]

    case ch
    of '(':
      if i + 1 < n and pattern[i + 1] == '?':
        let remLen = n - i
        let startsWithP = remLen > 4 and pattern[i + 2] == 'P' and pattern[i + 3] == '<'
        let startsWithName = remLen > 3 and pattern[i + 2] == '<'
        if startsWithP or startsWithName:
          let exprStart = if startsWithP: i + 4 else: i + 3
          let gt = pattern.find('>', i)
          if gt < 0:
            fail("invalid named capture", pattern[i ..< n])
          let name = pattern[exprStart ..< gt]
          var valid = name.len > 0
          for c in name:
            if not (c in {'A'..'Z'} or c in {'a'..'z'} or c in {'0'..'9'} or c == '_'):
              valid = false
              break
          if not valid:
            fail("invalid named capture", pattern[i ..< gt + 1])
          inc openParens
          i = gt + 1
          hasAtom = false
          continue
        var j = i + 2
        var sign = 1
        var sawFlag = false
        var closed = false
        while j < n:
          let r = pattern.runeAt(j)
          let sz = max(1, pattern.runeLenAt(j))
          j += sz
          let c = r.int
          case c
          of ord('i'), ord('m'), ord('s'), ord('U'):
            sawFlag = true
          of ord('-'):
            if sign < 0:
              fail("invalid or unsupported Perl syntax", pattern[i ..< j])
            sign = -1
            sawFlag = false
          of ord(':'), ord(')'):
            if sign < 0 and not sawFlag:
              fail("invalid or unsupported Perl syntax", pattern[i ..< j])
            if c == ord(':'):
              inc openParens
              hasAtom = false
            closed = true
            i = j
            break
          else:
            fail("invalid or unsupported Perl syntax", pattern[i ..< j])
        if not closed:
          fail("invalid or unsupported Perl syntax", pattern[i ..< n])
        continue
      inc openParens
      inc i
      hasAtom = false
    of ')':
      if openParens == 0:
        fail("unexpected )", pattern)
      dec openParens
      inc i
      hasAtom = true
    of '|':
      inc i
      hasAtom = false
    of '[':
      let classStart = i
      var j = i + 1
      var first = true
      if j < n and pattern[j] == '^':
        inc j
      while true:
        if j < n and pattern[j] == ']' and not first:
          break
        if j >= n:
          fail("missing closing ]", pattern[classStart ..< n])
        first = false
        if j + 1 < n and pattern[j] == '[' and pattern[j + 1] == ':':
          let endPos = pattern.find(":]", j + 2)
          if endPos >= 0:
            let name = pattern[j + 2 ..< endPos]
            if name notin GoPosixClasses:
              fail("invalid character class range", pattern[j ..< endPos + 2])
            j = endPos + 2
            continue
        if j + 1 < n and pattern[j] == '\\' and pattern[j + 1] in {'p', 'P'}:
          let u = goUnicodeClass(pattern, j)
          if u.code.len > 0:
            fail(u.code, u.expr)
          j = u.next
          continue
        if j + 1 < n and pattern[j] == '\\' and pattern[j + 1] in {'d', 'D', 's', 'S', 'w', 'W'}:
          j += 2
          continue
        var loVal: int
        let loStart = j
        if pattern[j] == '\\':
          let e = goEscape(pattern, j)
          if e.code.len > 0:
            fail(e.code, e.expr)
          loVal = e.value
          j = e.next
        else:
          loVal = pattern.runeAt(j).int
          j += max(1, pattern.runeLenAt(j))
        if j + 1 < n and pattern[j] == '-' and pattern[j + 1] != ']':
          var hiVal: int
          inc j
          if pattern[j] == '\\':
            let e = goEscape(pattern, j)
            if e.code.len > 0:
              fail(e.code, e.expr)
            hiVal = e.value
            j = e.next
          else:
            hiVal = pattern.runeAt(j).int
            j += max(1, pattern.runeLenAt(j))
          if hiVal < loVal:
            fail("invalid character class range", pattern[loStart ..< j])
      i = j + 1
      hasAtom = true
    of '\\':
      if i + 1 >= n:
        fail("trailing backslash at end of expression", "")
      let nc = pattern[i + 1]
      case nc
      of 'A', 'b', 'B', 'z':
        i += 2
        hasAtom = true
      of 'C':
        fail("invalid escape sequence", pattern[i ..< i + 2])
      of 'Q':
        let contentStart = i + 2
        let endPos = pattern.find("\\E", contentStart)
        if endPos < 0:
          if contentStart < n: hasAtom = true
          i = n
        else:
          if endPos > contentStart: hasAtom = true
          i = endPos + 2
      of 'p', 'P':
        let u = goUnicodeClass(pattern, i)
        if u.code.len > 0:
          fail(u.code, u.expr)
        i = u.next
        hasAtom = true
      of 'd', 'D', 's', 'S', 'w', 'W':
        i += 2
        hasAtom = true
      else:
        let e = goEscape(pattern, i)
        if e.code.len > 0:
          fail(e.code, e.expr)
        i = e.next
        hasAtom = true
    of '*', '+', '?':
      inc i
      if i < n and pattern[i] == '?':
        inc i
      let tokenEnd = i
      if prevRepeatStart >= 0:
        fail("invalid nested repetition operator", pattern[prevRepeatStart ..< tokenEnd])
      if not hasAtom:
        fail("missing argument to repetition operator", pattern[start ..< tokenEnd])
      lastRepeatStart = start
    of '{':
      let rep = parseGoRepeat(pattern, i)
      if not rep.ok:
        inc i
        hasAtom = true
      else:
        let rawToken = pattern[i ..< rep.next]
        if rep.overflow or rep.minv < 0 or rep.minv > 1000 or
           (rep.maxv >= 0 and (rep.maxv > 1000 or rep.minv > rep.maxv)):
          fail("invalid repeat count", rawToken)
        var endPos = rep.next
        if endPos < n and pattern[endPos] == '?':
          inc endPos
        if prevRepeatStart >= 0:
          fail("invalid nested repetition operator", pattern[prevRepeatStart ..< endPos])
        if not hasAtom:
          fail("missing argument to repetition operator", pattern[i ..< endPos])
        lastRepeatStart = i
        i = endPos
    of '.':
      inc i
      hasAtom = true
    else:
      let sz = max(1, pattern.runeLenAt(i))
      i += sz
      hasAtom = true

  if openParens > 0:
    return ("missing closing )", pattern)
  return ("", "")

proc regexErrorMessage(pattern: string): string =
  ## Returns PocketBase/API-formatted regexp compile error, or "" if valid.
  if pattern.len == 0: return ""
  let ge = goRegexError(pattern)
  if ge.code.len > 0:
    return "Error parsing regexp: " & ge.code & ": `" & ge.expr & "`."
  try:
    discard re2(pattern)
    ""
  except CatchableError, Defect:
    # The Nim regex engine rejected a pattern our Go-syntax scanner accepted
    # (or hit an internal engine error). Keep the same validation structure.
    "Invalid regular expression."

proc regexValid(pattern: string): bool =
  regexErrorMessage(pattern).len == 0

proc regexSearch(pattern, value: string): bool =
  if pattern.len == 0: return true
  try:
    let r = re2(pattern)
    contains(value, r)
  except RegexError:
    false

proc regexMatches(pattern, value: string): bool =
  regexSearch(pattern, value)

proc regexFullMatch(pattern, value: string): bool =
  if pattern.len == 0: return true
  try:
    let r = re2(pattern)
    match(value, r)
  except RegexError:
    false

const DomainPattern = r"^(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+(?:[a-zA-Z]{1,63}|xn--[a-z0-9]{1,59})$"
const EmailPattern = r"^[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+(?:\.[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+)*@(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$"

proc isDomainValid(s: string): bool =
  if s.len == 0 or s.len > 253 or ' ' in s: return false
  try:
    match(s, re2(DomainPattern))
  except RegexError:
    false

proc isEmailValid(s: string): bool =
  if s.len == 0 or s.len > 320: return false
  if ".." in s: return false
  try:
    match(s, re2(EmailPattern))
  except RegexError:
    false

proc urlParts(s: string): tuple[valid: bool, scheme, host: string] =
  result = (false, "", "")
  if s.len == 0: return
  for c in s:
    if c in {' ', '\t', '\r', '\n'}:
      return
  let idx = s.find("://")
  if idx <= 0: return
  let scheme = s[0 ..< idx].toLowerAscii
  if scheme != "http" and scheme != "https": return
  let rest = s[idx + 3 .. ^1]
  var endIdx = rest.len
  for i, c in rest:
    if c in {'/', '?', '#'}:
      endIdx = i
      break
  var authority = rest[0 ..< endIdx]
  if authority.len == 0: return
  let at = authority.rfind('@')
  if at >= 0:
    authority = authority[at + 1 .. ^1]
  if authority.len == 0: return
  var hostname = authority
  if hostname[0] == '[':
    let close = hostname.find(']')
    if close <= 1: return
    hostname = hostname[1 ..< close]
  else:
    let colon = hostname.find(':')
    if colon >= 0:
      hostname = hostname[0 ..< colon]
  if hostname.len == 0 or hostname == ".": return
  result = (true, scheme, authority)

proc findCachedCollection(app: App, nameOrId: string): Collection =
  if app.isNil or nameOrId.len == 0: return nil
  if app.collectionsById.hasKey(nameOrId):
    return app.collectionsById[nameOrId]
  let low = nameOrId.toLowerAscii
  if app.collectionsByName.hasKey(low):
    return app.collectionsByName[low]
  nil

proc originalString(record: Record, name: string): string =
  if record.isNil or record.original.isNil: return ""
  if record.original.kind == JObject and record.original.hasKey(name):
    return jsonToString(record.original[name])
  ""

proc rawField(record: Record, name: string): JsonNode =
  if record.isNil or record.data.isNil or record.data.kind != JObject:
    return nil
  if not record.data.hasKey(name): return nil
  record.data[name]

proc parseDateSafe(s: string): PbDateTime =
  if s.len == 0: return PbDateTime()
  try:
    parsePbDate(s)
  except ValueError:
    PbDateTime()

proc dateFromRaw(raw: JsonNode): string =
  if raw.isNil or raw.kind == JNull: return ""
  var s: string
  case raw.kind
  of JString: s = raw.str
  of JInt, JFloat: s = jsonToString(raw)
  of JBool: s = jsonToString(raw)
  else: return ""
  if s.len == 0: return ""
  let d = parseDateSafe(s)
  if d.isSet: $d else: ""

proc uniqueStringsRaw(raw: JsonNode): seq[string] = jsonToUniqueStrings(raw)

proc cloneRaw(raw: JsonNode): JsonNode =
  if raw.isNil: newJNull() else: raw

# ---------------------------------------------------------------- common settings

const ExcludedNames = ["null", "true", "false", "_rowid_", "collectionId", "collectionName", "expand"]

proc checkCommonSettings(f: Field, includeHelp = true): JsonNode =
  result = newJObject()

  # id: Required, Length(1, 100)
  if f.id.len == 0:
    result.setErr("id", "validation_required", "Cannot be blank.")
  elif f.id.len > 100:
    result.setErr("id", "validation_length_out_of_range",
      "The length must be between 1 and 100.", %*{"min": 1, "max": 100})

  # name: Required, Length(1,100), Match(^\w+$), NotIn(...), checkForVia
  if f.name.len == 0:
    result.setErr("name", "validation_required", "Cannot be blank.")
  elif f.name.len > 100:
    result.setErr("name", "validation_length_out_of_range",
      "The length must be between 1 and 100.", %*{"min": 1, "max": 100})
  elif not regexMatches("^[A-Za-z0-9_]+$", f.name):
    result.setErr("name", "validation_match_invalid", "Must be in a valid format.")
  elif f.name in ExcludedNames:
    result.setErr("name", "validation_not_in_invalid", "Must not be in list.")
  elif "_via_" in f.name.toLowerAscii:
    result.setErr("name", "validation_found_via", "The value cannot contain \"_via_\".")

  if includeHelp and f.help.len > 300:
    result.setErr("help", "validation_length_out_of_range",
      "The length must be between 1 and 300.", %*{"min": 1, "max": 300})

proc thresholdMinErr(threshold: int): JsonNode =
  errNode("validation_min_greater_equal_than_required",
          "Must be no less than " & $threshold & ".",
          %*{"threshold": threshold})

proc thresholdMaxErr(threshold: int): JsonNode =
  errNode("validation_max_less_equal_than_required",
          "Must be no greater than " & $threshold & ".",
          %*{"threshold": threshold})

proc thresholdMinErrF(threshold: float): JsonNode =
  errNode("validation_min_greater_equal_than_required",
          "Must be no less than " & formatNum(threshold) & ".",
          numParam("threshold", threshold))

proc thresholdMaxErrF(threshold: float): JsonNode =
  errNode("validation_max_less_equal_than_required",
          "Must be no greater than " & formatNum(threshold) & ".",
          numParam("threshold", threshold))

proc setArrayOption(node: JsonNode, key: string, values: seq[string]) =
  node[key] = sliceOptionJson(values)

proc readStringSeq(node: JsonNode, key: string): seq[string] =
  result = @[]
  if node.isNil or not node.hasKey(key): return
  let v = node[key]
  if v.isNil or v.kind == JNull: return
  if v.kind == JArray:
    for e in v.elems:
      if e.kind == JString: result.add e.str

proc readOptFloat(node: JsonNode): Option[float] =
  if node.isNil or node.kind == JNull: return none(float)
  if node.kind in {JInt, JFloat}: return some(node.getFloat)
  if node.kind == JString:
    try:
      return some(parseFloat(node.str.strip))
    except ValueError:
      return none(float)
  none(float)

proc defaultFieldId*(f: Field): string =
  ## PocketBase style `<type><crc32 of name>` field id.
  let name = f.name
  var crc = 0xFFFFFFFF'u32
  for ch in name:
    crc = crc xor uint32(ord(ch))
    for _ in 0 ..< 8:
      if (crc and 1'u32) != 0'u32:
        crc = (crc shr 1) xor 0xEDB88320'u32
      else:
        crc = crc shr 1
  crc = not crc
  f.typeName & $crc

proc newTextFieldId*(): TextField =
  result = TextField(
    id: "text3208210256",
    name: "id",
    system: true,
    primaryKey: true,
    required: true,
    min: 15,
    max: 15,
    pattern: "^[a-z0-9]+$",
    autogeneratePattern: "[a-z0-9]{15}"
  )

# forward declarations for helpers used by multiple fields
proc textValidatePlainValue(f: TextField, value: string): JsonNode

# ---------------------------------------------------------------- text

method typeName*(f: TextField): string = FieldTypeText
method columnType*(f: TextField): string =
  if f.primaryKey:
    "TEXT PRIMARY KEY DEFAULT ('r'||lower(hex(randomblob(7)))) NOT NULL"
  else:
    "TEXT DEFAULT '' NOT NULL"
method isMultiple*(f: TextField): bool = false
method zeroValue*(f: TextField): JsonNode = newJString("")
method prepareValue*(f: TextField, record: Record, raw: JsonNode): JsonNode =
  newJString(jsonToString(cloneRaw(raw)))
method toDbValue*(f: TextField, record: Record, value: JsonNode): DbValue =
  dbValue(jsonToString(cloneRaw(value)))
method fromDbValue*(f: TextField, record: Record, v: DbValue): JsonNode =
  f.prepareValue(record, v.toJson)

proc textValidatePlainValue(f: TextField, value: string): JsonNode =
  if f.required or f.primaryKey:
    if value.len == 0:
      return errNode("validation_required", "Cannot be blank.")
  if value.len == 0:
    return nil
  let length = runeLen(value)
  if f.min > 0 and length < f.min:
    return errNode("validation_min_text_constraint",
      "Must be at least " & $f.min & " character(s).",
      %*{"min": f.min})
  var maxLen = f.max
  if maxLen == 0: maxLen = DefaultTextMax
  if maxLen > 0 and length > maxLen:
    return errNode("validation_max_text_constraint",
      "Must be no more than " & $maxLen & " character(s).",
      %*{"max": maxLen})
  if f.pattern.len > 0:
    if not regexSearch(f.pattern, value):
      return errNode("validation_invalid_format", "Invalid value format.")
  if f.primaryKey and f.pattern != DefaultLowercaseRecordIdPattern:
    const forbidden = [".", "/", "\\", "|", "\"", "'", "`", "<", ">", ":", "?", "*", "%", "$",
                       "\0", "\t", "\n", "\r", " "]
    for ch in forbidden:
      if ch in value:
        return errNode("validation_forbidden_pk_character",
          "'" & ch & "' is not a valid primary key character.",
          %*{"ch": $ch})
    const reservedPKs = ["CON", "PRN", "AUX", "NUL",
      "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
      "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"]
    if length <= 4:
      for rsv in reservedPKs:
        if value.toUpperAscii == rsv:
          return errNode("validation_reserved_pk",
            "The primary key '" & rsv & "' is reserved and cannot be used.",
            %*{"reserved": rsv})
  nil

method validateValue*(f: TextField, app: App, record: Record): JsonNode =
  let raw = rawField(record, f.name)
  if raw.isNil or raw.kind != JString:
    return errNode("validation_unsupported_value_type", "Invalid or unsupported value type.")
  let newVal = raw.str
  if f.primaryKey:
    if not record.isNew:
      let oldVal = originalString(record, f.name)
      if oldVal != newVal:
        return errNode("validation_pk_change", "The record primary key cannot be changed.")
      if oldVal.len > 0:
        return nil
    else:
      if f.pattern != DefaultLowercaseRecordIdPattern:
        if not app.isNil and not app.db.isNil and record.collection != nil:
          try:
            let row = app.db.queryOne(
              "SELECT 1 FROM " & quoteIdent(record.collection.name) &
              " WHERE \"id\" = ? COLLATE NOCASE LIMIT 1", dbValue(newVal))
            if row.isSome:
              return errNode("validation_pk_invalid", "The record primary key is invalid or already exists.")
          except CatchableError:
            discard
  f.textValidatePlainValue(newVal)

method validateSettings*(f: TextField, app: App, collection: Collection): JsonNode =
  var errors = f.checkCommonSettings(true)

  if f.primaryKey and f.name.len > 0 and f.name != "id" and not errors.hasKey("name"):
    errors.setErr("name", "validation_in_invalid", "The primary key must be named \"id\".")

  if f.primaryKey:
    var totalPK = 0
    if collection != nil:
      for fld in collection.fields:
        if fld of TextField and TextField(fld).primaryKey:
          inc totalPK
        if totalPK > 1:
          errors.setErr("primaryKey", "validation_unsupported_composite_pk",
            "Composite PKs are not supported and the collection must have only 1 PK.")
          break

  if f.min < 0:
    errors.setErr("min", "validation_min_greater_equal_than_required", "Must be no less than 0.",
      %*{"threshold": 0})
  elif f.min > MaxSafeJSONInt:
    errors.setErr("min", "validation_max_less_equal_than_required",
      "Must be no greater than " & $MaxSafeJSONInt & ".",
      %*{"threshold": MaxSafeJSONInt})

  if f.max != 0 and f.max < f.min:
    errors.setErr("max", "validation_min_greater_equal_than_required",
      "Must be no less than " & $f.min & ".", %*{"threshold": f.min})
  elif f.max > MaxSafeJSONInt:
    errors.setErr("max", "validation_max_less_equal_than_required",
      "Must be no greater than " & $MaxSafeJSONInt & ".",
      %*{"threshold": MaxSafeJSONInt})
  elif f.max < 0:
    errors.setErr("max", "validation_min_greater_equal_than_required",
      "Must be no less than " & $f.min & ".", %*{"threshold": f.min})

  if f.pattern.len == 0:
    if f.primaryKey:
      errors.setErr("pattern", "validation_required", "Cannot be blank.")
  else:
    let reErr = regexErrorMessage(f.pattern)
    if reErr.len > 0:
      errors.setErr("pattern", "validation_invalid_regex", reErr)

  if f.primaryKey and f.hidden:
    errors.setErr("hidden", "validation_empty", "Must be blank.")
  if f.primaryKey and not f.required:
    errors.setErr("required", "validation_required", "Cannot be blank.")

  if f.autogeneratePattern.len > 0:
    let reErr = regexErrorMessage(f.autogeneratePattern)
    if reErr.len > 0:
      errors.setErr("autogeneratePattern", "validation_invalid_regex", reErr)
    else:
      for _ in 0 ..< 10:
        var generated: string
        try:
          generated = generateRandomByPattern(f.autogeneratePattern)
        except ValueError as e:
          errors.setErr("autogeneratePattern", "validation_invalid_autogenerate_pattern", e.msg)
          break
        let verr = textValidatePlainValue(f, generated)
        if not verr.isNil:
          let sample = $newJString(generated)
          errors.setErr("autogeneratePattern", "validation_invalid_autogenerate_pattern_value",
            "The provided autogenerate pattern could produce invalid field values, ex.: " &
            sample & ".")
          break

  finishErrors(errors)

method optionsToJson*(f: TextField, node: JsonNode) =
  node["autogeneratePattern"] = newJString(f.autogeneratePattern)
  node["max"] = newJInt(BiggestInt(f.max))
  node["min"] = newJInt(BiggestInt(f.min))
  node["pattern"] = newJString(f.pattern)
  node["primaryKey"] = newJBool(f.primaryKey)
  node["required"] = newJBool(f.required)

method optionsFromJson*(f: TextField, node: JsonNode) =
  if node.hasKey("min"): f.min = node["min"].getInt
  if node.hasKey("max"): f.max = node["max"].getInt
  if node.hasKey("pattern"): f.pattern = node{"pattern"}.getStr
  if node.hasKey("autogeneratePattern"): f.autogeneratePattern = node{"autogeneratePattern"}.getStr
  if node.hasKey("required"): f.required = node["required"].getBool
  if node.hasKey("primaryKey"): f.primaryKey = node["primaryKey"].getBool

method onRecordSave*(f: TextField, app: App, record: Record) =
  if f.autogeneratePattern.len == 0 or record.isNil or not record.isNew:
    return
  let raw = rawField(record, f.name)
  let cur = if raw.isNil: "" else: jsonToString(raw)
  if cur.len > 0:
    return
  try:
    let generated = generateRandomByPattern(f.autogeneratePattern)
    if record.data.isNil:
      record.data = newJObject()
    record.data[f.name] = newJString(generated)
  except ValueError as e:
    raise newException(ValueError,
      "failed to autogenerate \"" & f.name & "\" value: " & e.msg)

# ---------------------------------------------------------------- number

method typeName*(f: NumberField): string = FieldTypeNumber
method columnType*(f: NumberField): string = "NUMERIC DEFAULT 0 NOT NULL"
method isMultiple*(f: NumberField): bool = false
method zeroValue*(f: NumberField): JsonNode = newJInt(0)
method prepareValue*(f: NumberField, record: Record, raw: JsonNode): JsonNode =
  numberJson(jsonToFloat(cloneRaw(raw)))
method toDbValue*(f: NumberField, record: Record, value: JsonNode): DbValue =
  if value.isNil: return dbValue(0)
  case value.kind
  of JInt: dbValue(value.getBiggestInt().int64)
  of JFloat: dbValue(value.fnum)
  else:
    let v = jsonToFloat(value)
    if v == trunc(v) and abs(v) < 1.0e15:
      dbValue(int64(v))
    else:
      dbValue(v)
method fromDbValue*(f: NumberField, record: Record, v: DbValue): JsonNode =
  f.prepareValue(record, v.toJson)
method validateValue*(f: NumberField, app: App, record: Record): JsonNode =
  let raw = rawField(record, f.name)
  if raw.isNil or raw.kind notin {JInt, JFloat}:
    return errNode("validation_unsupported_value_type", "Invalid or unsupported value type.")
  let val = raw.getFloat
  if classify(val) in {fcNan, fcInf, fcNegInf}:
    return errNode("validation_not_a_number", "The submitted number is not properly formatted.")
  if val == 0.0:
    if f.required:
      return errNode("validation_required", "Cannot be blank.")
    return nil
  if f.onlyInt and (abs(val) > 9.0e18 or val != trunc(val)):
    return errNode("validation_only_int_constraint", "Decimal numbers are not allowed.")
  if f.min.isSome and val < f.min.get:
    return errNode("validation_min_number_constraint",
      "Must be greater or equal than " & formatNum(f.min.get) & ".",
      numParam("min", f.min.get))
  if f.max.isSome and val > f.max.get:
    return errNode("validation_max_number_constraint",
      "Must be less or equal than " & formatNum(f.max.get) & ".",
      numParam("max", f.max.get))
  nil

method validateSettings*(f: NumberField, app: App, collection: Collection): JsonNode =
  var errors = f.checkCommonSettings(true)
  if f.min.isSome:
    if f.onlyInt and (abs(f.min.get) > 9.0e18 or f.min.get != trunc(f.min.get)):
      errors.setErr("min", "validation_only_int_constraint", "Decimal numbers are not allowed.")
  if f.max.isSome:
    if f.onlyInt and (abs(f.max.get) > 9.0e18 or f.max.get != trunc(f.max.get)):
      errors.setErr("max", "validation_only_int_constraint", "Decimal numbers are not allowed.")
    elif f.min.isSome and f.max.get < f.min.get:
      errors.setErr("max", "validation_min_number_constraint",
        "Must be greater or equal than " & formatNum(f.min.get) & ".",
        numParam("min", f.min.get))
  finishErrors(errors)

method optionsToJson*(f: NumberField, node: JsonNode) =
  node["min"] = (if f.min.isSome: numberJson(f.min.get) else: newJNull())
  node["max"] = (if f.max.isSome: numberJson(f.max.get) else: newJNull())
  node["onlyInt"] = newJBool(f.onlyInt)
  node["required"] = newJBool(f.required)

method optionsFromJson*(f: NumberField, node: JsonNode) =
  if node.hasKey("min"): f.min = readOptFloat(node["min"])
  if node.hasKey("max"): f.max = readOptFloat(node["max"])
  if node.hasKey("onlyInt"): f.onlyInt = node["onlyInt"].getBool
  if node.hasKey("required"): f.required = node["required"].getBool

method onRecordSave*(f: NumberField, app: App, record: Record) = discard

# ---------------------------------------------------------------- bool

method typeName*(f: BoolField): string = FieldTypeBool
method columnType*(f: BoolField): string = "BOOLEAN DEFAULT FALSE NOT NULL"
method isMultiple*(f: BoolField): bool = false
method zeroValue*(f: BoolField): JsonNode = newJBool(false)
method prepareValue*(f: BoolField, record: Record, raw: JsonNode): JsonNode =
  newJBool(jsonToBool(cloneRaw(raw)))
method toDbValue*(f: BoolField, record: Record, value: JsonNode): DbValue =
  dbValue(jsonToBool(cloneRaw(value)))
method fromDbValue*(f: BoolField, record: Record, v: DbValue): JsonNode =
  f.prepareValue(record, v.toJson)
method validateValue*(f: BoolField, app: App, record: Record): JsonNode =
  let raw = rawField(record, f.name)
  if raw.isNil or raw.kind != JBool:
    return errNode("validation_unsupported_value_type", "Invalid or unsupported value type.")
  if f.required and not raw.bval:
    return errNode("validation_required", "Cannot be blank.")
  nil
method validateSettings*(f: BoolField, app: App, collection: Collection): JsonNode =
  finishErrors(f.checkCommonSettings(true))
method optionsToJson*(f: BoolField, node: JsonNode) =
  node["required"] = newJBool(f.required)
method optionsFromJson*(f: BoolField, node: JsonNode) =
  if node.hasKey("required"): f.required = node["required"].getBool
method onRecordSave*(f: BoolField, app: App, record: Record) = discard

# ---------------------------------------------------------------- email / url shared

proc domainSettingsErrors(fieldName: string, onlyD, exceptD: seq[string]): JsonNode =
  result = newJObject()
  if onlyD.len > 0:
    if exceptD.len > 0:
      result.setErr("exceptDomains", "validation_empty", "Must be blank.")
  else:
    for d in exceptD:
      if not isDomainValid(d):
        result.setErr("exceptDomains", "validation_is_domain", "Must be a valid domain.")
        break
  if exceptD.len > 0:
    if onlyD.len > 0:
      result.setErr("onlyDomains", "validation_empty", "Must be blank.")
  else:
    for d in onlyD:
      if not isDomainValid(d):
        result.setErr("onlyDomains", "validation_is_domain", "Must be a valid domain.")
        break

# ---------------------------------------------------------------- email

method typeName*(f: EmailField): string = FieldTypeEmail
method columnType*(f: EmailField): string = "TEXT DEFAULT '' NOT NULL"
method isMultiple*(f: EmailField): bool = false
method zeroValue*(f: EmailField): JsonNode = newJString("")
method prepareValue*(f: EmailField, record: Record, raw: JsonNode): JsonNode =
  newJString(jsonToString(cloneRaw(raw)))
method toDbValue*(f: EmailField, record: Record, value: JsonNode): DbValue =
  dbValue(jsonToString(cloneRaw(value)))
method fromDbValue*(f: EmailField, record: Record, v: DbValue): JsonNode =
  f.prepareValue(record, v.toJson)
method validateValue*(f: EmailField, app: App, record: Record): JsonNode =
  let raw = rawField(record, f.name)
  if raw.isNil or raw.kind != JString:
    return errNode("validation_unsupported_value_type", "Invalid or unsupported value type.")
  let val = raw.str
  if f.required and val.len == 0:
    return errNode("validation_required", "Cannot be blank.")
  if val.len == 0:
    return nil
  if not isEmailValid(val):
    return errNode("validation_is_email", "Must be a valid email address.")
  let at = val.rfind('@')
  let domain = if at >= 0: val[at + 1 .. ^1] else: ""
  if f.onlyDomains.len > 0 and domain notin f.onlyDomains:
    return errNode("validation_email_domain_not_allowed", "Email domain is not allowed.")
  if f.exceptDomains.len > 0 and domain in f.exceptDomains:
    return errNode("validation_email_domain_not_allowed", "Email domain is not allowed.")
  nil
method validateSettings*(f: EmailField, app: App, collection: Collection): JsonNode =
  let errors = f.checkCommonSettings(true)
  let domainErrs = domainSettingsErrors(f.name, f.onlyDomains, f.exceptDomains)
  for k, v in domainErrs.fields:
    if not errors.hasKey(k): errors[k] = v
  finishErrors(errors)
method optionsToJson*(f: EmailField, node: JsonNode) =
  node["exceptDomains"] = sliceOptionJson(f.exceptDomains)
  node["onlyDomains"] = sliceOptionJson(f.onlyDomains)
  node["required"] = newJBool(f.required)
method optionsFromJson*(f: EmailField, node: JsonNode) =
  if node.hasKey("exceptDomains"): f.exceptDomains = readStringSeq(node, "exceptDomains")
  if node.hasKey("onlyDomains"): f.onlyDomains = readStringSeq(node, "onlyDomains")
  if node.hasKey("required"): f.required = node["required"].getBool
method onRecordSave*(f: EmailField, app: App, record: Record) = discard

# ---------------------------------------------------------------- url

method typeName*(f: UrlField): string = FieldTypeUrl
method columnType*(f: UrlField): string = "TEXT DEFAULT '' NOT NULL"
method isMultiple*(f: UrlField): bool = false
method zeroValue*(f: UrlField): JsonNode = newJString("")
method prepareValue*(f: UrlField, record: Record, raw: JsonNode): JsonNode =
  newJString(jsonToString(cloneRaw(raw)))
method toDbValue*(f: UrlField, record: Record, value: JsonNode): DbValue =
  dbValue(jsonToString(cloneRaw(value)))
method fromDbValue*(f: UrlField, record: Record, v: DbValue): JsonNode =
  f.prepareValue(record, v.toJson)
method validateValue*(f: UrlField, app: App, record: Record): JsonNode =
  let raw = rawField(record, f.name)
  if raw.isNil or raw.kind != JString:
    return errNode("validation_unsupported_value_type", "Invalid or unsupported value type.")
  let val = raw.str
  if f.required and val.len == 0:
    return errNode("validation_required", "Cannot be blank.")
  if val.len == 0:
    return nil
  let parts = urlParts(val)
  if not parts.valid:
    return errNode("validation_invalid_url", "Must be a valid url.")
  if f.onlyDomains.len > 0 and parts.host notin f.onlyDomains:
    return errNode("validation_url_domain_not_allowed", "Url domain is not allowed.")
  if f.exceptDomains.len > 0 and parts.host in f.exceptDomains:
    return errNode("validation_url_domain_not_allowed", "Url domain is not allowed.")
  nil
method validateSettings*(f: UrlField, app: App, collection: Collection): JsonNode =
  let errors = f.checkCommonSettings(true)
  let domainErrs = domainSettingsErrors(f.name, f.onlyDomains, f.exceptDomains)
  for k, v in domainErrs.fields:
    if not errors.hasKey(k): errors[k] = v
  finishErrors(errors)
method optionsToJson*(f: UrlField, node: JsonNode) =
  node["exceptDomains"] = sliceOptionJson(f.exceptDomains)
  node["onlyDomains"] = sliceOptionJson(f.onlyDomains)
  node["required"] = newJBool(f.required)
method optionsFromJson*(f: UrlField, node: JsonNode) =
  if node.hasKey("exceptDomains"): f.exceptDomains = readStringSeq(node, "exceptDomains")
  if node.hasKey("onlyDomains"): f.onlyDomains = readStringSeq(node, "onlyDomains")
  if node.hasKey("required"): f.required = node["required"].getBool
method onRecordSave*(f: UrlField, app: App, record: Record) = discard

# ---------------------------------------------------------------- editor

method typeName*(f: EditorField): string = FieldTypeEditor
method columnType*(f: EditorField): string = "TEXT DEFAULT '' NOT NULL"
method isMultiple*(f: EditorField): bool = false
method zeroValue*(f: EditorField): JsonNode = newJString("")
method prepareValue*(f: EditorField, record: Record, raw: JsonNode): JsonNode =
  newJString(jsonToString(cloneRaw(raw)))
method toDbValue*(f: EditorField, record: Record, value: JsonNode): DbValue =
  dbValue(jsonToString(cloneRaw(value)))
method fromDbValue*(f: EditorField, record: Record, v: DbValue): JsonNode =
  f.prepareValue(record, v.toJson)
method validateValue*(f: EditorField, app: App, record: Record): JsonNode =
  let raw = rawField(record, f.name)
  if raw.isNil or raw.kind != JString:
    return errNode("validation_unsupported_value_type", "Invalid or unsupported value type.")
  let val = raw.str
  if f.required and val.len == 0:
    return errNode("validation_required", "Cannot be blank.")
  let maxSize = if f.maxSize > 0: f.maxSize else: DefaultEditorMaxSize
  if val.len > maxSize:
    return errNode("validation_content_size_limit",
      "The maximum allowed content size is " & $maxSize & " bytes.",
      %*{"maxSize": maxSize})
  nil
method validateSettings*(f: EditorField, app: App, collection: Collection): JsonNode =
  var errors = f.checkCommonSettings(true)
  if f.maxSize < 0:
    errors.setErr("maxSize", "validation_min_greater_equal_than_required", "Must be no less than 0.",
      %*{"threshold": 0})
  elif f.maxSize > MaxSafeJSONInt:
    errors.setErr("maxSize", "validation_max_less_equal_than_required",
      "Must be no greater than " & $MaxSafeJSONInt & ".",
      %*{"threshold": MaxSafeJSONInt})
  finishErrors(errors)
method optionsToJson*(f: EditorField, node: JsonNode) =
  node["maxSize"] = newJInt(BiggestInt(f.maxSize))
  node["convertURLs"] = newJBool(f.convertURLs)
  node["required"] = newJBool(f.required)
method optionsFromJson*(f: EditorField, node: JsonNode) =
  if node.hasKey("maxSize"): f.maxSize = node["maxSize"].getInt
  if node.hasKey("convertURLs"): f.convertURLs = node["convertURLs"].getBool
  if node.hasKey("required"): f.required = node["required"].getBool
method onRecordSave*(f: EditorField, app: App, record: Record) = discard

# ---------------------------------------------------------------- date

method typeName*(f: DateField): string = FieldTypeDate
method columnType*(f: DateField): string = "TEXT DEFAULT '' NOT NULL"
method isMultiple*(f: DateField): bool = false
method zeroValue*(f: DateField): JsonNode = newJString("")
method prepareValue*(f: DateField, record: Record, raw: JsonNode): JsonNode =
  newJString(dateFromRaw(cloneRaw(raw)))
method toDbValue*(f: DateField, record: Record, value: JsonNode): DbValue =
  dbValue(dateFromRaw(cloneRaw(value)))
method fromDbValue*(f: DateField, record: Record, v: DbValue): JsonNode =
  f.prepareValue(record, v.toJson)
method validateValue*(f: DateField, app: App, record: Record): JsonNode =
  let raw = rawField(record, f.name)
  if raw.isNil or raw.kind != JString:
    return errNode("validation_unsupported_value_type", "Invalid or unsupported value type.")
  let val = parseDateSafe(raw.str)
  if not val.isSet:
    if f.required:
      return errNode("validation_required", "Cannot be blank.")
    return nil
  if f.min.len > 0:
    let minD = parseDateSafe(f.min)
    if minD.isSet and val < minD:
      return errNode("validation_min_greater_equal_than_required",
        "Must be no less than " & goTimeString(minD) & ".",
        %*{"threshold": goTimeJson(minD)})
  if f.max.len > 0:
    let maxD = parseDateSafe(f.max)
    if maxD.isSet and maxD < val:
      return errNode("validation_max_less_equal_than_required",
        "Must be no greater than " & goTimeString(maxD) & ".",
        %*{"threshold": goTimeJson(maxD)})
  nil
method validateSettings*(f: DateField, app: App, collection: Collection): JsonNode =
  var errors = f.checkCommonSettings(true)
  if f.min.len > 0:
    let d = parseDateSafe(f.min)
    if not d.isSet:
      errors.setErr("min", "validation_date_invalid", "Must be a valid date.")
  if f.max.len > 0:
    let d = parseDateSafe(f.max)
    if not d.isSet:
      errors.setErr("max", "validation_date_invalid", "Must be a valid date.")
  finishErrors(errors)
method optionsToJson*(f: DateField, node: JsonNode) =
  node["min"] = newJString(f.min)
  node["max"] = newJString(f.max)
  node["required"] = newJBool(f.required)
method optionsFromJson*(f: DateField, node: JsonNode) =
  if node.hasKey("min"):
    let d = dateFromRaw(node["min"])
    f.min = d
  if node.hasKey("max"):
    let d = dateFromRaw(node["max"])
    f.max = d
  if node.hasKey("required"): f.required = node["required"].getBool
method onRecordSave*(f: DateField, app: App, record: Record) = discard

# ---------------------------------------------------------------- autodate

method typeName*(f: AutodateField): string = FieldTypeAutodate
method columnType*(f: AutodateField): string = "TEXT DEFAULT '' NOT NULL"
method isMultiple*(f: AutodateField): bool = false
method zeroValue*(f: AutodateField): JsonNode = newJString("")
method prepareValue*(f: AutodateField, record: Record, raw: JsonNode): JsonNode =
  newJString(dateFromRaw(cloneRaw(raw)))
method toDbValue*(f: AutodateField, record: Record, value: JsonNode): DbValue =
  dbValue(dateFromRaw(cloneRaw(value)))
method fromDbValue*(f: AutodateField, record: Record, v: DbValue): JsonNode =
  f.prepareValue(record, v.toJson)
method validateValue*(f: AutodateField, app: App, record: Record): JsonNode = nil
method validateSettings*(f: AutodateField, app: App, collection: Collection): JsonNode =
  var errors = f.checkCommonSettings(false)
  var oldOnCreate = f.onCreate
  var oldOnUpdate = f.onUpdate
  if not app.isNil and collection != nil and collection.id.len > 0:
    let oldCol = findCachedCollection(app, collection.id)
    if oldCol != nil:
      for fld in oldCol.fields:
        if fld.id == f.id and fld of AutodateField:
          let oldField = AutodateField(fld)
          oldOnCreate = oldField.onCreate
          oldOnUpdate = oldField.onUpdate
          break
  if f.system:
    if f.onCreate != oldOnCreate:
      errors.setErr("onCreate", "validation_values_mismatch", "Values don't match.")
    if f.onUpdate != oldOnUpdate:
      errors.setErr("onUpdate", "validation_values_mismatch", "Values don't match.")
  if not f.onUpdate and not f.onCreate:
    errors.setErr("onCreate", "validation_required",
      "Either onCreate or onUpdate must be enabled.")
  if not f.onCreate and not f.onUpdate:
    errors.setErr("onUpdate", "validation_required",
      "Either onCreate or onUpdate must be enabled.")
  finishErrors(errors)
method optionsToJson*(f: AutodateField, node: JsonNode) =
  if node.hasKey("help"): node.delete("help")
  if node.hasKey("required"): node.delete("required")
  node["onCreate"] = newJBool(f.onCreate)
  node["onUpdate"] = newJBool(f.onUpdate)
method optionsFromJson*(f: AutodateField, node: JsonNode) =
  if node.hasKey("onCreate"): f.onCreate = node["onCreate"].getBool
  if node.hasKey("onUpdate"): f.onUpdate = node["onUpdate"].getBool
method onRecordSave*(f: AutodateField, app: App, record: Record) =
  if record.isNil: return
  let raw = rawField(record, f.name)
  let cur = if raw.isNil: PbDateTime() else: parseDateSafe(jsonToString(raw))
  let last = parseDateSafe(originalString(record, f.name))
  let shouldUpdate = (record.isNew and f.onCreate) or (not record.isNew and f.onUpdate)
  if shouldUpdate and cur == last:
    if record.data.isNil:
      record.data = newJObject()
    record.data[f.name] = newJString($nowPb())

# ---------------------------------------------------------------- select

method typeName*(f: SelectField): string = FieldTypeSelect
method isMultiple*(f: SelectField): bool = f.maxSelect > 1
method columnType*(f: SelectField): string =
  if f.isMultiple: "JSON DEFAULT '[]' NOT NULL" else: "TEXT DEFAULT '' NOT NULL"
method zeroValue*(f: SelectField): JsonNode =
  if f.isMultiple: newJArray() else: newJString("")
method prepareValue*(f: SelectField, record: Record, raw: JsonNode): JsonNode =
  let vals = jsonToUniqueStrings(cloneRaw(raw))
  if not f.isMultiple:
    if vals.len > 0: newJString(vals[^1]) else: newJString("")
  else:
    stringArrayJson(vals)
method toDbValue*(f: SelectField, record: Record, value: JsonNode): DbValue =
  let vals = jsonToUniqueStrings(cloneRaw(value))
  if not f.isMultiple:
    if vals.len > 0: dbValue(vals[^1]) else: dbValue("")
  else:
    dbValue($stringArrayJson(vals))
method fromDbValue*(f: SelectField, record: Record, v: DbValue): JsonNode =
  f.prepareValue(record, v.toJson)
method validateValue*(f: SelectField, app: App, record: Record): JsonNode =
  let vals = jsonToUniqueStrings(rawField(record, f.name))
  if vals.len == 0:
    if f.required: return errNode("validation_required", "Cannot be blank.")
    return nil
  let maxSelect = if f.maxSelect > 1: f.maxSelect else: 1
  if vals.len > maxSelect:
    return errNode("validation_too_many_values", "Select no more than " & $maxSelect & ".",
      %*{"maxSelect": maxSelect})
  for v in vals:
    if v notin f.values:
      return errNode("validation_invalid_value", "Invalid value " & v & ".",
        %*{"value": v})
  nil
method validateSettings*(f: SelectField, app: App, collection: Collection): JsonNode =
  var errors = f.checkCommonSettings(true)
  if f.values.len == 0:
    errors.setErr("values", "validation_required", "Cannot be blank.")
  var maxAllowed = f.values.len
  if maxAllowed == 0: maxAllowed = 1
  if f.maxSelect < 0:
    errors.setErr("maxSelect", "validation_min_greater_equal_than_required", "Must be no less than 0.",
      %*{"threshold": 0})
  elif f.maxSelect > maxAllowed:
    errors.setErr("maxSelect", "validation_max_less_equal_than_required",
      "Must be no greater than " & $maxAllowed & ".",
      %*{"threshold": maxAllowed})
  finishErrors(errors)
method optionsToJson*(f: SelectField, node: JsonNode) =
  node["values"] = sliceOptionJson(f.values)
  node["maxSelect"] = newJInt(BiggestInt(f.maxSelect))
  node["required"] = newJBool(f.required)
method optionsFromJson*(f: SelectField, node: JsonNode) =
  if node.hasKey("values"): f.values = readStringSeq(node, "values")
  if node.hasKey("maxSelect"): f.maxSelect = node["maxSelect"].getInt
  if node.hasKey("required"): f.required = node["required"].getBool
method onRecordSave*(f: SelectField, app: App, record: Record) = discard

# ---------------------------------------------------------------- json

method typeName*(f: JsonField): string = FieldTypeJson
method columnType*(f: JsonField): string = "JSON DEFAULT NULL"
method isMultiple*(f: JsonField): bool = false
method zeroValue*(f: JsonField): JsonNode = newJNull()
method prepareValue*(f: JsonField, record: Record, raw: JsonNode): JsonNode =
  if raw.isNil: return newJNull()
  if raw.kind != JString: return raw
  let s = raw.str
  if s.len == 0: return newJString("")
  if s == "null": return newJNull()
  if s == "true": return newJBool(true)
  if s == "false": return newJBool(false)
  if s[0] in {'0'..'9', '-', '"', '[', '{'}:
    try:
      return parseJson(s)
    except CatchableError:
      discard
  newJString(s)
method toDbValue*(f: JsonField, record: Record, value: JsonNode): DbValue =
  let v = if value.isNil: newJNull() else: value
  dbValue($v)
method fromDbValue*(f: JsonField, record: Record, v: DbValue): JsonNode =
  if v.kind == dvNull:
    return newJNull()
  f.prepareValue(record, v.toJson)
method validateValue*(f: JsonField, app: App, record: Record): JsonNode =
  let raw = rawField(record, f.name)
  if raw.isNil:
    return errNode("validation_unsupported_value_type", "Invalid or unsupported value type.")
  let maxSize = if f.maxSize > 0: f.maxSize else: DefaultJSONMaxSize
  let serialized = $raw
  if serialized.len > maxSize:
    return errNode("validation_json_size_limit",
      "The maximum allowed JSON size is " & $maxSize & " bytes.",
      %*{"maxSize": maxSize})
  if f.required:
    var isEmpty = false
    case raw.kind
    of JNull: isEmpty = true
    of JString: isEmpty = raw.str.len == 0
    of JArray: isEmpty = raw.elems.len == 0
    of JObject: isEmpty = raw.fields.len == 0
    else: isEmpty = false
    if isEmpty:
      return errNode("validation_required", "Cannot be blank.")
  nil
method validateSettings*(f: JsonField, app: App, collection: Collection): JsonNode =
  var errors = f.checkCommonSettings(true)
  if f.maxSize < 0:
    errors.setErr("maxSize", "validation_min_greater_equal_than_required", "Must be no less than 0.",
      %*{"threshold": 0})
  elif f.maxSize > MaxSafeJSONInt:
    errors.setErr("maxSize", "validation_max_less_equal_than_required",
      "Must be no greater than " & $MaxSafeJSONInt & ".",
      %*{"threshold": MaxSafeJSONInt})
  finishErrors(errors)
method optionsToJson*(f: JsonField, node: JsonNode) =
  node["maxSize"] = newJInt(BiggestInt(f.maxSize))
  node["required"] = newJBool(f.required)
method optionsFromJson*(f: JsonField, node: JsonNode) =
  if node.hasKey("maxSize"): f.maxSize = node["maxSize"].getInt
  if node.hasKey("required"): f.required = node["required"].getBool
method onRecordSave*(f: JsonField, app: App, record: Record) = discard

# ---------------------------------------------------------------- file helpers

proc pendingFiles(record: Record, fieldName: string): seq[UploadedFile] =
  if record.isNil: return @[]
  if record.newFiles.hasKey(fieldName):
    return record.newFiles[fieldName]
  @[]

proc oldExistingFileNames(app: App, record: Record, f: FileField): seq[string] =
  var oldRaw: JsonNode = nil
  if not record.isNil and not record.isNew and not app.isNil and not app.db.isNil and
     record.collection != nil and record.id.len > 0:
    try:
      let rowOpt = app.db.queryOne(
        "SELECT " & quoteIdent(f.name) & " FROM " & quoteIdent(record.collection.name) &
        " WHERE \"id\" = ? LIMIT 1", dbValue(record.id))
      if rowOpt.isSome:
        let row = rowOpt.get
        oldRaw = f.fromDbValue(record, row[f.name])
    except CatchableError:
      discard
  if oldRaw.isNil and not record.isNil and record.original != nil and
     record.original.kind == JObject and record.original.hasKey(f.name):
    oldRaw = record.original[f.name]
  uniqueStringsRaw(oldRaw)

proc cutStr(s: string, maxLen: int): string =
  if s.len > maxLen: s[0 ..< maxLen] & "..." else: s

proc mimeMatches(detected, allowed: string): bool =
  let d = detected.toLowerAscii
  let a = allowed.toLowerAscii
  if a == d: return true
  if a.endsWith("/*"):
    let prefix = a[0 ..< a.len - 1] # includes '/'
    return d.startsWith(prefix)
  if a.endsWith("/"):
    return d.startsWith(a)
  # allow parent type names like "text" / "image"
  if "/" notin a:
    return d.startsWith(a & "/")
  false

const LooseFilenamePattern = r"^[^\./\\][^/\\]+$"
const ThumbSizePattern = r"^(\d+)x(\d+)(t|b|f)?$"

proc uploadMime(upload: UploadedFile): string =
  let detected = detectMime(upload.content, upload.filename)
  if detected.len == 0 or detected == "application/octet-stream":
    if upload.contentType.len > 0:
      return upload.contentType
  detected

# ---------------------------------------------------------------- file

method typeName*(f: FileField): string = FieldTypeFile
method isMultiple*(f: FileField): bool = f.maxSelect > 1
method columnType*(f: FileField): string =
  if f.isMultiple: "JSON DEFAULT '[]' NOT NULL" else: "TEXT DEFAULT '' NOT NULL"
method zeroValue*(f: FileField): JsonNode =
  if f.isMultiple: newJArray() else: newJString("")
method prepareValue*(f: FileField, record: Record, raw: JsonNode): JsonNode =
  let vals = jsonToUniqueStrings(cloneRaw(raw))
  if not f.isMultiple:
    if vals.len > 0: newJString(vals[^1]) else: newJString("")
  else:
    stringArrayJson(vals)
method toDbValue*(f: FileField, record: Record, value: JsonNode): DbValue =
  let vals = jsonToUniqueStrings(cloneRaw(value))
  if not f.isMultiple:
    if vals.len > 0: dbValue(vals[^1]) else: dbValue("")
  else:
    dbValue($stringArrayJson(vals))
method fromDbValue*(f: FileField, record: Record, v: DbValue): JsonNode =
  f.prepareValue(record, v.toJson)
method validateValue*(f: FileField, app: App, record: Record): JsonNode =
  let storedNames = jsonToUniqueStrings(rawField(record, f.name))
  let pending = pendingFiles(record, f.name)
  let oldExisting = oldExistingFileNames(app, record, f)

  var pendingNames: seq[string]
  for u in pending:
    pendingNames.add u.filename

  var invalidNew: seq[string]
  for name in storedNames:
    if name in oldExisting or name in pendingNames:
      continue
    let invalid = if name.len > 250: name[0 ..< 250] else: name
    if invalid notin invalidNew:
      invalidNew.add invalid
  if invalidNew.len > 0:
    var arr = newJArray()
    for s in invalidNew: arr.add(newJString(s))
    var params = newJObject()
    params["invalidFiles"] = arr
    return errNode("validation_invalid_file",
      "Invalid new files: [" & invalidNew.join(" ") & "].",
      params)

  var allNames: seq[string]
  for name in storedNames:
    if name notin allNames: allNames.add name
  for name in pendingNames:
    if name notin allNames: allNames.add name
  # pending uploads with an empty generated name still count as files
  if pending.len > pendingNames.len:
    for i in pendingNames.len ..< pending.len:
      allNames.add ""
  let maxSel = if f.maxSelect > 1: f.maxSelect else: 1
  if allNames.len > maxSel:
    return errNode("validation_too_many_files",
      "The maximum allowed files is " & $maxSel & ".",
      %*{"maxSelect": maxSel})
  if allNames.len == 0:
    if f.required:
      return errNode("validation_required", "Cannot be blank.")
    return nil

  let maxSize = if f.maxSize > 0: f.maxSize else: DefaultFileMaxSize
  for upload in pending:
    let name = upload.filename
    let nameLen = name.len
    if nameLen < 1 or nameLen > 150:
      return errNode("validation_length_out_of_range",
        "The length must be between 1 and 150.", %*{"min": 1, "max": 150})
    if not regexSearch(LooseFilenamePattern, name) or
       not (name.len > 0 and name[0] notin {'.', '/', '\\'} and '/' notin name and '\\' notin name):
      return errNode("validation_match_invalid", "Must be in a valid format.")
    if upload.content.len > maxSize:
      let original = cutStr(if upload.originalName.len > 0: upload.originalName else: name, 300)
      return errNode("validation_file_size_limit",
        "Failed to upload " & original & " - the maximum allowed file size is " &
        $maxSize & " bytes.",
        %*{"file": original, "maxSize": maxSize})
    if f.mimeTypes.len > 0:
      let detected = uploadMime(upload)
      var matched = false
      for t in f.mimeTypes:
        if mimeMatches(detected, t) or
           (upload.contentType.len > 0 and mimeMatches(upload.contentType, t)):
          matched = true
          break
      if not matched:
        if detected.len == 0 and upload.contentType.len == 0:
          return errNode("validation_invalid_mime_type",
            "Failed to upload \"" & cutStr(name, 300) & "\" due to unsupported file type.")
        return errNode("validation_invalid_mime_type",
          "\"" & name & "\" mime type must be one of: " & f.mimeTypes.join(", ") & ".")
  nil
method validateSettings*(f: FileField, app: App, collection: Collection): JsonNode =
  var errors = f.checkCommonSettings(true)
  if f.maxSelect < 0:
    errors.setErr("maxSelect", "validation_min_greater_equal_than_required", "Must be no less than 0.",
      %*{"threshold": 0})
  elif f.maxSelect > MaxSafeJSONInt:
    errors.setErr("maxSelect", "validation_max_less_equal_than_required",
      "Must be no greater than " & $MaxSafeJSONInt & ".",
      %*{"threshold": MaxSafeJSONInt})
  if f.maxSize < 0:
    errors.setErr("maxSize", "validation_min_greater_equal_than_required", "Must be no less than 0.",
      %*{"threshold": 0})
  elif f.maxSize > MaxSafeJSONInt:
    errors.setErr("maxSize", "validation_max_less_equal_than_required",
      "Must be no greater than " & $MaxSafeJSONInt & ".",
      %*{"threshold": MaxSafeJSONInt})
  var thumbErrs = newJObject()
  for idx, t in f.thumbs:
    if t.len == 0:
      continue
    if t in ["0x0", "0x0t", "0x0b", "0x0f"]:
      thumbErrs[$idx] = errNode("validation_not_in_invalid", "Must not be in list.")
    elif not regexFullMatch(ThumbSizePattern, t):
      thumbErrs[$idx] = errNode("validation_match_invalid", "Must be in a valid format.")
  if thumbErrs.fields.len > 0:
    errors["thumbs"] = thumbErrs
  finishErrors(errors)
method optionsToJson*(f: FileField, node: JsonNode) =
  node["maxSelect"] = newJInt(BiggestInt(f.maxSelect))
  node["maxSize"] = newJInt(BiggestInt(f.maxSize))
  node["mimeTypes"] = sliceOptionJson(f.mimeTypes)
  node["thumbs"] = sliceOptionJson(f.thumbs)
  node["protected"] = newJBool(f.protected)
  node["required"] = newJBool(f.required)
method optionsFromJson*(f: FileField, node: JsonNode) =
  if node.hasKey("maxSelect"): f.maxSelect = node["maxSelect"].getInt
  if node.hasKey("maxSize"): f.maxSize = node["maxSize"].getInt
  if node.hasKey("mimeTypes"): f.mimeTypes = readStringSeq(node, "mimeTypes")
  if node.hasKey("thumbs"): f.thumbs = readStringSeq(node, "thumbs")
  if node.hasKey("protected"): f.protected = node["protected"].getBool
  if node.hasKey("required"): f.required = node["required"].getBool
method onRecordSave*(f: FileField, app: App, record: Record) = discard

# ---------------------------------------------------------------- relation

method typeName*(f: RelationField): string = FieldTypeRelation
method isMultiple*(f: RelationField): bool = f.maxSelect > 1
method columnType*(f: RelationField): string =
  if f.isMultiple: "JSON DEFAULT '[]' NOT NULL" else: "TEXT DEFAULT '' NOT NULL"
method zeroValue*(f: RelationField): JsonNode =
  if f.isMultiple: newJArray() else: newJString("")
method prepareValue*(f: RelationField, record: Record, raw: JsonNode): JsonNode =
  let vals = jsonToUniqueStrings(cloneRaw(raw))
  if not f.isMultiple:
    if vals.len > 0: newJString(vals[^1]) else: newJString("")
  else:
    stringArrayJson(vals)
method toDbValue*(f: RelationField, record: Record, value: JsonNode): DbValue =
  let vals = jsonToUniqueStrings(cloneRaw(value))
  if not f.isMultiple:
    if vals.len > 0: dbValue(vals[^1]) else: dbValue("")
  else:
    dbValue($stringArrayJson(vals))
method fromDbValue*(f: RelationField, record: Record, v: DbValue): JsonNode =
  f.prepareValue(record, v.toJson)
method validateValue*(f: RelationField, app: App, record: Record): JsonNode =
  let ids = jsonToUniqueStrings(rawField(record, f.name))
  if ids.len == 0:
    if f.required: return errNode("validation_required", "Cannot be blank.")
    return nil
  if f.minSelect > 0 and ids.len < f.minSelect:
    return errNode("validation_not_enough_values", "Select at least " & $f.minSelect & ".",
      %*{"minSelect": f.minSelect})
  let maxSelect = if f.maxSelect > 1: f.maxSelect else: 1
  if ids.len > maxSelect:
    return errNode("validation_too_many_values", "Select no more than " & $maxSelect & ".",
      %*{"maxSelect": maxSelect})
  let relCollection = findCachedCollection(app, f.collectionId)
  if relCollection.isNil:
    return errNode("validation_missing_rel_collection",
      "Relation connection is missing or cannot be accessed.")
  var total = 0
  if not app.db.isNil:
    try:
      var placeholders: seq[string]
      var params: seq[DbValue]
      for id in ids:
        placeholders.add("?")
        params.add(dbValue(id))
      let row = app.db.queryOne(
        "SELECT COUNT(*) AS cnt FROM " & quoteIdent(relCollection.name) &
        " WHERE \"id\" IN (" & placeholders.join(",") & ")",
        params)
      if row.isSome:
        total = int(row.get["cnt"].getInt)
    except CatchableError:
      total = 0
  if total != ids.len:
    return errNode("validation_missing_rel_records",
      "Failed to find all relation records with the provided ids.")
  nil

proc relationCollectionIdError(f: RelationField, app: App, collection: Collection): JsonNode =
  if f.collectionId.len == 0:
    return errNode("validation_required", "Cannot be blank.")
  var oldCollection: Collection = nil
  if collection != nil and not app.isNil:
    oldCollection = findCachedCollection(app, collection.id)
  if oldCollection != nil:
    for fld in oldCollection.fields:
      if fld.id == f.id and fld of RelationField:
        let oldField = RelationField(fld)
        if oldField.collectionId != f.collectionId:
          return errNode("validation_field_relation_change",
            "The relation collection cannot be changed.")
        break
  let relCollection = findCachedCollection(app, f.collectionId)
  if relCollection.isNil or relCollection.id != f.collectionId:
    return errNode("validation_field_relation_missing_collection",
      "The relation collection doesn't exist.")
  if collection != nil and collection.kind != CollectionTypeView and
     relCollection.kind == CollectionTypeView:
    return errNode("validation_relation_field_non_view_base_collection",
      "Only view collections are allowed to have relations to other views.")
  nil

method validateSettings*(f: RelationField, app: App, collection: Collection): JsonNode =
  var errors = f.checkCommonSettings(true)
  let colErr = f.relationCollectionIdError(app, collection)
  if not colErr.isNil:
    errors["collectionId"] = colErr
  if f.minSelect < 0:
    errors.setErr("minSelect", "validation_min_greater_equal_than_required", "Must be no less than 0.",
      %*{"threshold": 0})
  if f.minSelect > 0 and f.maxSelect == 0:
    errors.setErr("maxSelect", "validation_required", "Cannot be blank.")
  elif f.maxSelect != 0 and f.maxSelect < f.minSelect:
    errors.setErr("maxSelect", "validation_min_greater_equal_than_required",
      "Must be no less than " & $f.minSelect & ".",
      %*{"threshold": f.minSelect})
  elif f.minSelect == 0 and f.maxSelect < 0:
    errors.setErr("maxSelect", "validation_min_greater_equal_than_required", "Must be no less than 0.",
      %*{"threshold": 0})
  finishErrors(errors)
method optionsToJson*(f: RelationField, node: JsonNode) =
  node["collectionId"] = newJString(f.collectionId)
  node["cascadeDelete"] = newJBool(f.cascadeDelete)
  node["minSelect"] = newJInt(BiggestInt(f.minSelect))
  node["maxSelect"] = newJInt(BiggestInt(f.maxSelect))
  node["required"] = newJBool(f.required)
method optionsFromJson*(f: RelationField, node: JsonNode) =
  if node.hasKey("collectionId"): f.collectionId = node{"collectionId"}.getStr
  if node.hasKey("cascadeDelete"): f.cascadeDelete = node["cascadeDelete"].getBool
  if node.hasKey("minSelect"): f.minSelect = node["minSelect"].getInt
  if node.hasKey("maxSelect"): f.maxSelect = node["maxSelect"].getInt
  if node.hasKey("required"): f.required = node["required"].getBool
method onRecordSave*(f: RelationField, app: App, record: Record) = discard

# ---------------------------------------------------------------- password

method typeName*(f: PasswordField): string = FieldTypePassword
method columnType*(f: PasswordField): string = "TEXT DEFAULT '' NOT NULL"
method isMultiple*(f: PasswordField): bool = false
method zeroValue*(f: PasswordField): JsonNode = newJString("")
method prepareValue*(f: PasswordField, record: Record, raw: JsonNode): JsonNode =
  newJString(jsonToString(cloneRaw(raw)))
method toDbValue*(f: PasswordField, record: Record, value: JsonNode): DbValue =
  dbValue(jsonToString(cloneRaw(value)))
method fromDbValue*(f: PasswordField, record: Record, v: DbValue): JsonNode =
  f.prepareValue(record, v.toJson)
method validateValue*(f: PasswordField, app: App, record: Record): JsonNode =
  let raw = rawField(record, f.name)
  if raw.isNil or raw.kind != JString:
    return errNode("validation_unsupported_value_type", "Invalid or unsupported value type.")
  let hash = raw.str
  if f.required and hash.len == 0:
    return errNode("validation_required", "Cannot be blank.")
  if not record.passwordChanged:
    return nil
  let plain = record.plainPassword
  if plain.len == 0:
    return nil
  let length = runeLen(plain)
  if length < f.min:
    return errNode("validation_min_text_constraint",
      "Must be at least " & $f.min & " character(s).")
  let maxLength = if f.max > 0: f.max else: DefaultPasswordMax
  if length > maxLength:
    return errNode("validation_max_text_constraint",
      "Must be less than " & $maxLength & " character(s).")
  if f.pattern.len > 0 and not regexSearch(f.pattern, plain):
    return errNode("validation_invalid_format", "Invalid value format.")
  nil
method validateSettings*(f: PasswordField, app: App, collection: Collection): JsonNode =
  var errors = f.checkCommonSettings(true)
  if f.min != 0:
    if f.min < 1:
      errors.setErr("min", "validation_min_greater_equal_than_required", "Must be no less than 1.",
        %*{"threshold": 1})
    elif f.min > 71:
      errors.setErr("min", "validation_max_less_equal_than_required", "Must be no greater than 71.",
        %*{"threshold": 71})
  if f.max != 0:
    if f.max < f.min:
      errors.setErr("max", "validation_min_greater_equal_than_required",
        "Must be no less than " & $f.min & ".", %*{"threshold": f.min})
    elif f.max > 71:
      errors.setErr("max", "validation_max_less_equal_than_required", "Must be no greater than 71.",
        %*{"threshold": 71})
  if f.cost != 0:
    if f.cost < BcryptMinCostConst:
      errors.setErr("cost", "validation_min_greater_equal_than_required",
        "Must be no less than " & $BcryptMinCostConst & ".",
        %*{"threshold": BcryptMinCostConst})
    elif f.cost > BcryptMaxCostConst:
      errors.setErr("cost", "validation_max_less_equal_than_required",
        "Must be no greater than " & $BcryptMaxCostConst & ".",
        %*{"threshold": BcryptMaxCostConst})
  if f.pattern.len > 0:
    let reErr = regexErrorMessage(f.pattern)
    if reErr.len > 0:
      errors.setErr("pattern", "validation_invalid_regex", reErr)
  finishErrors(errors)
method optionsToJson*(f: PasswordField, node: JsonNode) =
  node["pattern"] = newJString(f.pattern)
  node["min"] = newJInt(BiggestInt(f.min))
  node["max"] = newJInt(BiggestInt(f.max))
  node["cost"] = newJInt(BiggestInt(f.cost))
  node["required"] = newJBool(f.required)
method optionsFromJson*(f: PasswordField, node: JsonNode) =
  if node.hasKey("pattern"): f.pattern = node{"pattern"}.getStr
  if node.hasKey("min"): f.min = node["min"].getInt
  if node.hasKey("max"): f.max = node["max"].getInt
  if node.hasKey("cost"): f.cost = node["cost"].getInt
  if node.hasKey("required"): f.required = node["required"].getBool
method onRecordSave*(f: PasswordField, app: App, record: Record) = discard

# ---------------------------------------------------------------- geoPoint

proc geoPointJson(lon, lat: float): JsonNode =
  result = newJObject()
  result["lon"] = numberJson(lon)
  result["lat"] = numberJson(lat)

proc parseGeoPoint(raw: JsonNode): tuple[lon, lat: float, valid: bool] =
  result = (0.0, 0.0, false)
  if raw.isNil or raw.kind == JNull:
    return (0.0, 0.0, true)
  if raw.kind == JString:
    if raw.str.len == 0: return (0.0, 0.0, true)
    try:
      let parsed = parseJson(raw.str)
      return parseGeoPoint(parsed)
    except CatchableError:
      return (0.0, 0.0, false)
  if raw.kind == JObject:
    var lon = 0.0
    var lat = 0.0
    if raw.hasKey("lon"): lon = jsonToFloat(raw["lon"])
    if raw.hasKey("lat"): lat = jsonToFloat(raw["lat"])
    return (lon, lat, true)
  return (0.0, 0.0, false)

method typeName*(f: GeoPointField): string = FieldTypeGeoPoint
method columnType*(f: GeoPointField): string =
  "JSON DEFAULT '{\"lon\":0,\"lat\":0}' NOT NULL"
method isMultiple*(f: GeoPointField): bool = false
method zeroValue*(f: GeoPointField): JsonNode = geoPointJson(0.0, 0.0)
method prepareValue*(f: GeoPointField, record: Record, raw: JsonNode): JsonNode =
  let p = parseGeoPoint(cloneRaw(raw))
  if p.valid: geoPointJson(p.lon, p.lat) else: geoPointJson(0.0, 0.0)
method toDbValue*(f: GeoPointField, record: Record, value: JsonNode): DbValue =
  let p = parseGeoPoint(cloneRaw(value))
  if p.valid: dbValue($geoPointJson(p.lon, p.lat)) else: dbValue($geoPointJson(0.0, 0.0))
method fromDbValue*(f: GeoPointField, record: Record, v: DbValue): JsonNode =
  if v.kind == dvNull: return geoPointJson(0.0, 0.0)
  f.prepareValue(record, v.toJson)
method validateValue*(f: GeoPointField, app: App, record: Record): JsonNode =
  let raw = rawField(record, f.name)
  if raw.isNil or raw.kind != JObject:
    return errNode("validation_unsupported_value_type", "Invalid or unsupported value type.")
  let p = parseGeoPoint(raw)
  if not p.valid:
    return errNode("validation_unsupported_value_type", "Invalid or unsupported value type.")
  if p.lat == 0.0 and p.lon == 0.0:
    if f.required:
      return errNode("validation_required", "Cannot be blank.")
    return nil
  if p.lat < -90.0 or p.lat > 90.0:
    return errNode("validation_invalid_latitude",
      "Latitude must be between -90 and 90 degrees.")
  if p.lon < -180.0 or p.lon > 180.0:
    return errNode("validation_invalid_longitude",
      "Longitude must be between -180 and 180 degrees.")
  nil
method validateSettings*(f: GeoPointField, app: App, collection: Collection): JsonNode =
  finishErrors(f.checkCommonSettings(true))
method optionsToJson*(f: GeoPointField, node: JsonNode) =
  node["required"] = newJBool(f.required)
method optionsFromJson*(f: GeoPointField, node: JsonNode) =
  if node.hasKey("required"): f.required = node["required"].getBool
method onRecordSave*(f: GeoPointField, app: App, record: Record) = discard

# ---------------------------------------------------------------- fields list json + registration

proc fieldsToJson*(fields: seq[Field]): JsonNode =
  result = newJArray()
  for f in fields:
    if not f.isNil:
      result.add fieldToJson(f)

proc addFieldToList(list: var seq[Field], f: Field) =
  var replaceByName = false
  if f.id.len == 0:
    replaceByName = true
    let baseId = defaultFieldId(f)
    var newId = baseId
    var suffix = 2
    while true:
      var exists = false
      for existing in list:
        if existing.id == newId:
          exists = true
          break
      if not exists: break
      newId = baseId & $suffix
      inc suffix
      if suffix >= 1000: break
    f.id = newId
  if replaceByName:
    if f.name.len > 0:
      for i, existing in list:
        if existing.name == f.name:
          f.id = existing.id
          list[i] = f
          return
  else:
    for i, existing in list:
      if existing.id == f.id:
        list[i] = f
        return
  list.add f

proc fieldsFromJson*(arr: JsonNode): seq[Field] =
  result = @[]
  if arr.isNil: return
  if arr.kind == JNull: return
  var items: seq[JsonNode]
  if arr.kind == JArray:
    items = arr.elems
  elif arr.kind == JObject:
    items = @[arr]
  else:
    raise newException(ValueError, "invalid fields definition")
  for item in items:
    addFieldToList(result, fieldFromJson(item))

proc registerBuiltinFields*() =
  registerFieldType(FieldTypeText, proc (): Field = TextField())
  registerFieldType(FieldTypeNumber, proc (): Field = NumberField())
  registerFieldType(FieldTypeBool, proc (): Field = BoolField())
  registerFieldType(FieldTypeEmail, proc (): Field = EmailField())
  registerFieldType(FieldTypeUrl, proc (): Field = UrlField())
  registerFieldType(FieldTypeEditor, proc (): Field = EditorField())
  registerFieldType(FieldTypeDate, proc (): Field = DateField())
  registerFieldType(FieldTypeAutodate, proc (): Field = AutodateField())
  registerFieldType(FieldTypeSelect, proc (): Field = SelectField())
  registerFieldType(FieldTypeJson, proc (): Field = JsonField())
  registerFieldType(FieldTypeFile, proc (): Field = FileField())
  registerFieldType(FieldTypeRelation, proc (): Field = RelationField())
  registerFieldType(FieldTypePassword, proc (): Field = PasswordField())
  registerFieldType(FieldTypeGeoPoint, proc (): Field = GeoPointField())

registerBuiltinFields()
