## Field picker (`?fields=`) and modifiers (port of PocketBase `tools/picker`).

import std/[json, strutils, tables, unicode]
{.push warning[Deprecated]: off.}
import std/htmlparser
{.pop.}
import std/xmltree

# ---------------------------------------------------------------------------
# Simple tokenizer matching PocketBase's tools/tokenizer (comma / modifier
# expression scanning, respecting quotes and parentheses).
# ---------------------------------------------------------------------------

proc trimTokenWhitespace(s: string, separators: set[char]): string =
  var a = 0
  var b = s.len
  const whitespace = {'\t', '\n', '\v', '\f', '\r', ' '}
  while a < b and s[a] in whitespace and s[a] notin separators:
    inc a
  while b > a and s[b - 1] in whitespace and s[b - 1] notin separators:
    dec b
  if a >= b: "" else: s[a ..< b]

proc tokenize(raw: string, separators: set[char], ignoreParenthesis: bool): seq[string] =
  var i = 0
  while i < raw.len:
    var buf = ""
    var depth = 0
    var quoteCh = '\0'
    var prevCh = '\0'
    while i < raw.len:
      let ch = raw[i]
      if prevCh != '\\':
        if not ignoreParenthesis and ch == '(' and quoteCh == '\0':
          inc depth
        elif not ignoreParenthesis and ch == ')' and depth > 0 and quoteCh == '\0':
          dec depth
        elif ch == '\'' or ch == '"' or ch == '`':
          if quoteCh == ch:
            quoteCh = '\0'
          elif quoteCh == '\0':
            quoteCh = ch

      if ch in separators and depth == 0 and quoteCh == '\0':
        inc i
        break

      prevCh = ch
      buf.add ch
      inc i

    if depth > 0 or quoteCh != '\0':
      raise newException(ValueError,
        "unbalanced parenthesis or quoted expression: " & buf)

    let token = trimTokenWhitespace(buf, separators)
    if token.len > 0:
      result.add token

# ---------------------------------------------------------------------------
# Modifiers
# ---------------------------------------------------------------------------

type
  ModifierKind = enum
    mkNone, mkExcerpt

  Modifier = object
    case kind: ModifierKind
    of mkNone: discard
    of mkExcerpt:
      maxLen: int
      withEllipsis: bool

  FieldTable = Table[string, Modifier]

const
  excerptExcludeTags = [
    "head", "style", "script", "iframe", "embed", "applet", "object",
    "svg", "img", "picture", "dialog", "template", "button", "form",
    "textarea", "input", "select", "option"
  ]
  excerptInlineTags = [
    "a", "abbr", "acronym", "b", "bdo", "big", "br", "button",
    "cite", "code", "em", "i", "label", "q", "small", "span",
    "strong", "strike", "sub", "sup", "time"
  ]

proc castToInt(s: string): int =
  try:
    result = parseInt(s)
  except ValueError:
    result = 0

proc castToBool(s: string): bool =
  # Matches Go's strconv.ParseBool (cast.ToBool ignores parse errors).
  case s
  of "1", "t", "T", "TRUE", "true", "True":
    result = true
  else:
    result = false

proc parseExcerptModifier(args: seq[string]): Modifier =
  if args.len == 0:
    raise newException(ValueError,
      "max argument is required - expected (max, withEllipsis?)")
  if args.len > 2:
    raise newException(ValueError,
      "too many arguments - expected (max, withEllipsis?)")

  let maxLen = castToInt(args[0])
  if maxLen <= 0:
    raise newException(ValueError, "max argument must be > 0")

  var withEllipsis = false
  if args.len > 1:
    withEllipsis = castToBool(args[1])

  Modifier(kind: mkExcerpt, maxLen: maxLen, withEllipsis: withEllipsis)

proc initModifier(rawModifier: string): Modifier =
  let parts = tokenize(rawModifier, {'(', ')', ',', ' '}, true)
  if parts.len == 0:
    raise newException(ValueError,
      "invalid or empty modifier expression " & escapeJson(rawModifier))
  let name = parts[0]
  let args = if parts.len > 1: parts[1 .. ^1] else: @[]
  case name
  of "excerpt":
    result = parseExcerptModifier(args)
  else:
    raise newException(ValueError,
      "missing or invalid modifier " & escapeJson(name))

proc parseFields(rawFields: string): FieldTable =
  let tokens = tokenize(rawFields, {','}, false)
  result = initTable[string, Modifier]()
  for token in tokens:
    let f = token.strip
    let idx = f.find(':')
    if idx >= 0:
      let name = f[0 ..< idx]
      let rawModifier = f[idx + 1 .. ^1]
      result[name] = initModifier(rawModifier)
    else:
      result[f] = Modifier(kind: mkNone)

# ---------------------------------------------------------------------------
# Excerpt modifier
# ---------------------------------------------------------------------------

proc collapseWhitespace(s: string): string =
  result = newStringOfCap(s.len)
  var prevSpace = false
  for ch in s:
    if ch in {' ', '\t', '\n', '\r', '\f'}:
      if not prevSpace:
        result.add ' '
        prevSpace = true
    else:
      result.add ch
      prevSpace = false

proc stripHtmlTags(root: XmlNode, maxLen: int): string =
  var builder = ""
  var hasPrevSpace = false

  if root.kind == xnElement and toLowerAscii(root.tag) in excerptExcludeTags:
    return ""

  proc walk(n: XmlNode) =
    if n.kind in {xnText, xnVerbatimText, xnCData, xnEntity}:
      var txt = collapseWhitespace(n.text)
      if hasPrevSpace and txt.len > 0 and txt[0] == ' ':
        txt = txt[1 .. ^1]
      if txt.len > 0:
        hasPrevSpace = txt[^1] == ' '
        builder.add txt

    # +2 for the extra whitespace suffix/prefix that will be trimmed later.
    if builder.len > maxLen + 2:
      return

    if n.kind == xnElement:
      for i in 0 ..< n.len:
        let c = n[i]
        let tag = if c.kind == xnElement: toLowerAscii(c.tag) else: ""
        if c.kind != xnElement or tag notin excerptExcludeTags:
          let isElement = c.kind == xnElement
          let isBlock = isElement and tag notin excerptInlineTags
          if isBlock and not hasPrevSpace:
            builder.add ' '
            hasPrevSpace = true
          walk(c)
          if isBlock and not hasPrevSpace:
            builder.add ' '
            hasPrevSpace = true

  walk(root)
  result = builder.strip

proc applyExcerpt(value: string, maxLen: int, withEllipsis: bool): string =
  let doc = parseHtml(value)
  var res = stripHtmlTags(doc, maxLen)

  if res.len > maxLen:
    let runes = toRunes(res)
    if runes.len > maxLen:
      res = $runes[0 ..< maxLen]
      res = res.strip
      if withEllipsis:
        res.add "..."

  result = res

proc applyModifier(m: Modifier, value: JsonNode): JsonNode =
  case m.kind
  of mkNone:
    result = copy(value)
  of mkExcerpt:
    if value.kind == JString:
      result = newJString(applyExcerpt(value.str, m.maxLen, m.withEllipsis))
    else:
      # Non-string values are kept untouched.
      result = copy(value)

# ---------------------------------------------------------------------------
# Picking
# ---------------------------------------------------------------------------

proc pickMapFields(data: JsonNode, fields: FieldTable): JsonNode

proc pickParsedFields(data: JsonNode, fields: FieldTable): JsonNode =
  case data.kind
  of JObject:
    result = pickMapFields(data, fields)
  of JArray:
    if data.len == 0 or data[0].kind != JObject:
      result = copy(data)
      return
    result = newJArray()
    for item in data:
      if item.kind == JObject:
        result.add(pickMapFields(item, fields))
      else:
        result.add(copy(item))
  else:
    result = copy(data)

proc pickMapFields(data: JsonNode, fields: FieldTable): JsonNode =
  if fields.len == 0:
    return copy(data)

  var localFields = fields

  if localFields.hasKey("*"):
    let wildcardModifier = localFields["*"]
    for key, _ in data.pairs:
      var exists = false
      for fieldName in localFields.keys:
        if (fieldName & ".").startsWith(key & "."):
          exists = true
          break
      if not exists:
        localFields[key] = wildcardModifier

  result = newJObject()
  for key, value in data.pairs:
    var matchingFields = initTable[string, Modifier]()
    for fieldName, modifier in localFields.pairs:
      if (fieldName & ".").startsWith(key & "."):
        matchingFields[fieldName] = modifier

    if matchingFields.len == 0:
      continue

    if matchingFields.hasKey(key):
      let modifier = matchingFields[key]
      if modifier.kind != mkNone:
        result[key] = applyModifier(modifier, value)
      else:
        result[key] = copy(value)
      continue

    var subFields = initTable[string, Modifier]()
    for fieldName, modifier in matchingFields.pairs:
      # fieldName starts with key & "."
      var remains = fieldName
      let prefix = key & "."
      if remains.startsWith(prefix):
        if remains.len > prefix.len:
          remains = remains[prefix.len .. ^1]
        else:
          remains = ""
      if remains.len > 0 and remains[^1] == '.':
        remains = remains[0 ..< remains.len - 1]
      if remains.len > 0:
        subFields[remains] = modifier
    result[key] = pickParsedFields(value, subFields)

proc pickFields*(data: JsonNode, fields: string): JsonNode =
  ## Picks fields from `data` according to the PocketBase `?fields=` syntax.
  ##
  ## Returns a new `JsonNode`; the input `data` is not modified.
  ## Applies to objects and arrays of objects (arrays of non-objects are
  ## returned unchanged).
  let parsedFields = parseFields(fields)
  result = pickParsedFields(data, parsedFields)
