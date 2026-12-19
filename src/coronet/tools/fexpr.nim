## Port of PocketBase's filter expression lexer/parser (`ganigeorgiev.com/fexpr` v0.7.0).
##
## The scanner produces tokens (identifier, function, number, text, sign, join,
## group, whitespace, comment) and the parser builds a flat sequence of
## ``ExprGroup`` nodes without operator precedence.

import std/[strutils, json]

type
  TokenKind* = enum
    tkUnexpected = "unexpected",
    tkEOF = "eof",
    tkWS = "whitespace",
    tkJoin = "join",
    tkSign = "sign",
    tkIdentifier = "identifier",
    tkFunction = "function",
    tkNumber = "number",
    tkText = "text",
    tkGroup = "group",
    tkComment = "comment"

  Token* = object
    kind*: TokenKind
    literal*: string
    meta*: JsonNode
    args*: seq[Token]       # function arguments (Go Token.Meta for functions)

  JoinOp* = enum
    joinAnd = "&&",
    joinOr = "||"

  SignOp* = enum
    signEq = "=",
    signNeq = "!=",
    signLike = "~",
    signNlike = "!~",
    signLt = "<",
    signLte = "<=",
    signGt = ">",
    signGte = ">=",
    signAnyEq = "?=",
    signAnyNeq = "?!=",
    signAnyLike = "?~",
    signAnyNlike = "?!~",
    signAnyLt = "?<",
    signAnyLte = "?<=",
    signAnyGt = "?>",
    signAnyGte = "?>="

  ExprKind* = enum
    ekExpr, ekGroup

  ExprGroup* = object
    join*: JoinOp
    case kind*: ExprKind
    of ekExpr:
      left*: Token
      right*: Token
      op*: SignOp
    of ekGroup:
      items*: seq[ExprGroup]

const MaxFuncDepth = 3

# ---------------------------------------------------------------------------
# Go-style quoting helpers (used for error messages)
# ---------------------------------------------------------------------------

proc toUtf8Char(cp: int32): string =
  if cp < 0x80:
    result = $char(cp)
  elif cp < 0x800:
    result.add char(0xC0 or ((cp shr 6) and 0x1F))
    result.add char(0x80 or (cp and 0x3F))
  elif cp < 0x10000:
    result.add char(0xE0 or ((cp shr 12) and 0x0F))
    result.add char(0x80 or ((cp shr 6) and 0x3F))
    result.add char(0x80 or (cp and 0x3F))
  elif cp <= 0x10FFFF:
    result.add char(0xF0 or ((cp shr 18) and 0x07))
    result.add char(0x80 or ((cp shr 12) and 0x3F))
    result.add char(0x80 or ((cp shr 6) and 0x3F))
    result.add char(0x80 or (cp and 0x3F))
  else:
    result = "\uFFFD"

proc decodeUtf8At(data: string, pos: int): tuple[cp: int32, size: int] =
  if pos >= data.len:
    return (0'i32, 0)
  let b0 = uint8(data[pos])
  if b0 < 0x80'u8:
    return (int32(b0), 1)
  elif (b0 and 0xE0'u8) == 0xC0'u8:
    if pos + 1 < data.len:
      let b1 = uint8(data[pos + 1])
      if (b1 and 0xC0'u8) == 0x80'u8:
        let cp = (int32(b0 and 0x1F'u8) shl 6) or int32(b1 and 0x3F'u8)
        if cp >= 0x80:
          return (cp, 2)
  elif (b0 and 0xF0'u8) == 0xE0'u8:
    if pos + 2 < data.len:
      let b1 = uint8(data[pos + 1])
      let b2 = uint8(data[pos + 2])
      if (b1 and 0xC0'u8) == 0x80'u8 and (b2 and 0xC0'u8) == 0x80'u8:
        let cp = (int32(b0 and 0x0F'u8) shl 12) or
                 (int32(b1 and 0x3F'u8) shl 6) or
                 int32(b2 and 0x3F'u8)
        if cp >= 0x800 and not (cp >= 0xD800 and cp <= 0xDFFF):
          return (cp, 3)
  elif (b0 and 0xF8'u8) == 0xF0'u8:
    if pos + 3 < data.len:
      let b1 = uint8(data[pos + 1])
      let b2 = uint8(data[pos + 2])
      let b3 = uint8(data[pos + 3])
      if (b1 and 0xC0'u8) == 0x80'u8 and (b2 and 0xC0'u8) == 0x80'u8 and
         (b3 and 0xC0'u8) == 0x80'u8:
        let cp = (int32(b0 and 0x07'u8) shl 18) or
                 (int32(b1 and 0x3F'u8) shl 12) or
                 (int32(b2 and 0x3F'u8) shl 6) or
                 int32(b3 and 0x3F'u8)
        if cp >= 0x10000 and cp <= 0x10FFFF:
          return (cp, 4)
  return (0xFFFD'i32, 1)

proc isPrintableGo(cp: int32): bool =
  # Approximate Go strconv.IsPrint; all normal printable ASCII and letters.
  if cp >= 0x20 and cp <= 0x7E:
    return true
  if cp < 0x20 or cp == 0x7F:
    return false
  # Treat non-ASCII graphic runes as printable (sufficient for our messages).
  if cp >= 0xA0 and cp != 0xAD:
    return true
  false

proc goQuote*(s: string): string =
  ## Equivalent of Go's `strconv.Quote` (used in error messages and placeholder
  ## parameter serialization).
  result = "\""
  var i = 0
  while i < s.len:
    let (cp, sz) = decodeUtf8At(s, i)
    if sz == 0: break
    i += sz
    case cp
    of int32(ord('"')): result.add "\\\""
    of int32(ord('\\')): result.add "\\\\"
    of int32(ord('\n')): result.add "\\n"
    of int32(ord('\r')): result.add "\\r"
    of int32(ord('\t')): result.add "\\t"
    of int32(ord('\a')): result.add "\\a"
    of int32(ord('\b')): result.add "\\b"
    of int32(ord('\f')): result.add "\\f"
    of int32(ord('\v')): result.add "\\v"
    else:
      if isPrintableGo(cp):
        # If the input had valid UTF-8 preserve original bytes.
        if cp == 0xFFFD and sz == 1:
          result.add "\\xef\\xbf\\xbd"
        else:
          result.add toUtf8Char(cp)
      elif cp < 0x20 or cp == 0x7F:
        let hex = toHex(int(cp), 2).toLowerAscii
        result.add "\\x" & hex
      elif cp < 0x10000:
        result.add "\\u" & toHex(int(cp), 4).toLowerAscii
      else:
        result.add "\\U" & toHex(int(cp), 8).toLowerAscii
  result.add "\""

proc goQuoteRune*(cp: int32): string =
  ## Equivalent of Go's `%q` formatting for a rune.
  result = "'"
  case cp
  of int32(ord('\'')): result.add "\\'"
  of int32(ord('\\')): result.add "\\\\"
  of int32(ord('\n')): result.add "\\n"
  of int32(ord('\r')): result.add "\\r"
  of int32(ord('\t')): result.add "\\t"
  of int32(ord('\a')): result.add "\\a"
  of int32(ord('\b')): result.add "\\b"
  of int32(ord('\f')): result.add "\\f"
  of int32(ord('\v')): result.add "\\v"
  else:
    if isPrintableGo(cp):
      result.add toUtf8Char(cp)
    elif cp < 0x20 or cp == 0x7F:
      result.add "\\x" & toHex(int(cp), 2).toLowerAscii
    elif cp < 0x10000:
      result.add "\\u" & toHex(int(cp), 4).toLowerAscii
    else:
      result.add "\\U" & toHex(int(cp), 8).toLowerAscii
  result.add "'"

# ---------------------------------------------------------------------------
# Lexical helpers
# ---------------------------------------------------------------------------

const EofCp = 0'i32

proc isWhitespaceRune(ch: int32): bool {.inline.} =
  ch == int32(ord(' ')) or ch == int32(ord('\t')) or ch == int32(ord('\n'))

proc isLetterRune(ch: int32): bool {.inline.} =
  (ch >= int32(ord('a')) and ch <= int32(ord('z'))) or
  (ch >= int32(ord('A')) and ch <= int32(ord('Z')))

proc isDigitRune(ch: int32): bool {.inline.} =
  ch >= int32(ord('0')) and ch <= int32(ord('9'))

proc isTextStartRune(ch: int32): bool {.inline.} =
  ch == int32(ord('\'')) or ch == int32(ord('"'))

proc isNumberStartRune(ch: int32): bool {.inline.} =
  ch == int32(ord('-')) or isDigitRune(ch)

proc isSignStartRune(ch: int32): bool {.inline.} =
  ch == int32(ord('=')) or ch == int32(ord('?')) or ch == int32(ord('!')) or
  ch == int32(ord('>')) or ch == int32(ord('<')) or ch == int32(ord('~'))

proc isJoinStartRune(ch: int32): bool {.inline.} =
  ch == int32(ord('&')) or ch == int32(ord('|'))

proc isGroupStartRune(ch: int32): bool {.inline.} =
  ch == int32(ord('('))

proc isCommentStartRune(ch: int32): bool {.inline.} =
  ch == int32(ord('/'))

proc isIdentifierSpecialStartRune(ch: int32): bool {.inline.} =
  ch == int32(ord('@')) or ch == int32(ord('_')) or ch == int32(ord('#'))

proc isIdentifierStartRune(ch: int32): bool {.inline.} =
  isLetterRune(ch) or isIdentifierSpecialStartRune(ch)

proc isIdentifierCombineRune(ch: int32): bool {.inline.} =
  ch == int32(ord('.')) or ch == int32(ord(':'))

proc isSignOperator(literal: string): bool =
  case literal
  of "=", "!=", "<", "<=", ">", ">=", "~", "!~",
     "?=", "?!=", "?~", "?!~", "?<", "?<=", "?>", "?>=":
    true
  else:
    false

proc isJoinOperator(literal: string): bool =
  literal == "&&" or literal == "||"

proc isValidIdentifier(literal: string): bool =
  let length = literal.len
  if length == 0:
    return false
  let lastCh = literal[length - 1]
  if lastCh == '.' or lastCh == ':':
    return false
  if length == 1:
    let c = literal[0]
    if c == '@' or c == '_' or c == '#':
      return false
  true

proc signOpFromString(s: string): SignOp =
  case s
  of "=": signEq
  of "!=": signNeq
  of "~": signLike
  of "!~": signNlike
  of "<": signLt
  of "<=": signLte
  of ">": signGt
  of ">=": signGte
  of "?=": signAnyEq
  of "?!=": signAnyNeq
  of "?~": signAnyLike
  of "?!~": signAnyNlike
  of "?<": signAnyLt
  of "?<=": signAnyLte
  of "?>": signAnyGt
  of "?>=": signAnyGte
  else: signEq

# ---------------------------------------------------------------------------
# Scanner
# ---------------------------------------------------------------------------

type
  Scanner* = object
    data*: string
    pos*: int
    maxFuncDepth*: int
    lastRuneSize*: int  # -1 means invalid

proc newScanner*(data: string): Scanner =
  Scanner(data: data, pos: 0, maxFuncDepth: MaxFuncDepth, lastRuneSize: -1)

proc readCp(s: var Scanner): int32 =
  if s.pos >= s.data.len:
    s.lastRuneSize = -1
    return EofCp
  let (cp, sz) = decodeUtf8At(s.data, s.pos)
  s.lastRuneSize = sz
  s.pos += sz
  cp

proc unreadOnce(s: var Scanner) =
  if s.lastRuneSize < 0 or s.pos < s.lastRuneSize:
    return
  s.pos -= s.lastRuneSize
  s.lastRuneSize = -1

proc scanWhitespace(s: var Scanner): tuple[token: Token, err: string] =
  var buf = ""
  while true:
    let ch = s.readCp()
    if ch == EofCp:
      break
    if not isWhitespaceRune(ch):
      s.unreadOnce()
      break
    buf.add toUtf8Char(ch)
  result = (Token(kind: tkWS, literal: buf), "")

proc scanNumber(s: var Scanner): tuple[token: Token, err: string] =
  var buf = ""
  var hadDot = false
  while true:
    let ch = s.readCp()
    if ch == EofCp:
      break
    if not isDigitRune(ch) and
       (ch != int32(ord('-')) or buf.len != 0) and
       (ch != int32(ord('.')) or hadDot):
      s.unreadOnce()
      break
    buf.add toUtf8Char(ch)
    if ch == int32(ord('.')):
      hadDot = true
  let total = buf.len
  var err = ""
  if (total == 1 and buf[0] == '-') or buf[0] == '.' or buf[total - 1] == '.':
    err = "invalid number " & goQuote(buf)
  result = (Token(kind: tkNumber, literal: buf), err)

proc scanText(s: var Scanner, preserveQuotes: bool): tuple[token: Token, err: string] =
  var buf = ""
  let firstCh = s.readCp()
  if preserveQuotes:
    buf.add toUtf8Char(firstCh)
  var escapeNext = false
  var hasMatchingQuotes = false
  while true:
    let ch = s.readCp()
    if ch == EofCp:
      break
    if escapeNext:
      escapeNext = false
      if not preserveQuotes:
        case ch
        of int32(ord('n')):
          buf.add '\n'
        of int32(ord('t')):
          buf.add '\t'
        of int32(ord('r')):
          buf.add '\r'
        of int32(ord('\\')), int32(ord('\'')), int32(ord('"')):
          buf.add toUtf8Char(ch)
        else:
          buf.add '\\'
          buf.add toUtf8Char(ch)
      else:
        buf.add toUtf8Char(ch)
    elif ch == int32(ord('\\')):
      escapeNext = true
      if preserveQuotes:
        buf.add '\\'
    elif ch == firstCh:
      hasMatchingQuotes = true
      if preserveQuotes:
        buf.add toUtf8Char(ch)
      break
    else:
      buf.add toUtf8Char(ch)
  var literal = buf
  var err = ""
  if not hasMatchingQuotes:
    if not preserveQuotes:
      literal = toUtf8Char(firstCh) & literal
    err = "invalid quoted text " & goQuote(literal)
  result = (Token(kind: tkText, literal: literal), err)

proc scanComment(s: var Scanner): tuple[token: Token, err: string] =
  if not isCommentStartRune(s.readCp()) or not isCommentStartRune(s.readCp()):
    return (Token(kind: tkComment), "invalid comment")
  var buf = ""
  while true:
    let ch = s.readCp()
    if ch == EofCp or ch == int32(ord('\n')):
      break
    buf.add toUtf8Char(ch)
  result = (Token(kind: tkComment, literal: buf.strip()), "")

proc scanFunctionArgs(s: var Scanner, funcName: string, funcDepth: int):
    tuple[token: Token, err: string]

proc scanIdentifier(s: var Scanner, funcDepth: int): tuple[token: Token, err: string] =
  var buf = ""
  buf.add toUtf8Char(s.readCp())
  while true:
    let ch = s.readCp()
    if ch == EofCp:
      break
    if ch == int32(ord('(')):
      let funcName = buf
      if funcDepth <= 0:
        return (Token(kind: tkFunction, literal: funcName),
          "max nested function arguments reached (max: " & $s.maxFuncDepth & ")")
      if not isValidIdentifier(funcName):
        return (Token(kind: tkFunction, literal: funcName),
          "invalid function name " & goQuote(funcName))
      s.unreadOnce()
      return s.scanFunctionArgs(funcName, funcDepth)
    if not isLetterRune(ch) and not isDigitRune(ch) and
       not isIdentifierCombineRune(ch) and ch != int32(ord('_')):
      s.unreadOnce()
      break
    buf.add toUtf8Char(ch)
  let literal = buf
  var err = ""
  if not isValidIdentifier(literal):
    err = "invalid identifier " & goQuote(literal)
  result = (Token(kind: tkIdentifier, literal: literal), err)

proc scanSign(s: var Scanner): tuple[token: Token, err: string] =
  var buf = ""
  while true:
    let ch = s.readCp()
    if ch == EofCp:
      break
    if not isSignStartRune(ch):
      s.unreadOnce()
      break
    buf.add toUtf8Char(ch)
  var err = ""
  if not isSignOperator(buf):
    err = "invalid sign operator " & goQuote(buf)
  result = (Token(kind: tkSign, literal: buf), err)

proc scanJoin(s: var Scanner): tuple[token: Token, err: string] =
  var buf = ""
  while true:
    let ch = s.readCp()
    if ch == EofCp:
      break
    if not isJoinStartRune(ch):
      s.unreadOnce()
      break
    buf.add toUtf8Char(ch)
  var err = ""
  if not isJoinOperator(buf):
    err = "invalid join operator " & goQuote(buf)
  result = (Token(kind: tkJoin, literal: buf), err)

proc scanGroup(s: var Scanner): tuple[token: Token, err: string] =
  var buf = ""
  let firstChar = s.readCp()
  var openGroups = 1
  while true:
    let ch = s.readCp()
    if ch == EofCp:
      break
    if isGroupStartRune(ch):
      inc openGroups
      buf.add toUtf8Char(ch)
    elif isTextStartRune(ch):
      s.unreadOnce()
      let (t, err) = s.scanText(true)
      if err != "":
        buf.add t.literal
        return (Token(kind: tkGroup, literal: buf), err)
      buf.add t.literal
    elif ch == int32(ord(')')):
      dec openGroups
      if openGroups <= 0:
        break
      buf.add ')'
    else:
      buf.add toUtf8Char(ch)
  var err = ""
  if not isGroupStartRune(firstChar) or openGroups > 0:
    err = "invalid formatted group - missing " & $openGroups & " closing bracket(s)"
  result = (Token(kind: tkGroup, literal: buf), err)

proc scanFunctionArgs(s: var Scanner, funcName: string, funcDepth: int):
    tuple[token: Token, err: string] =
  var args: seq[Token] = @[]
  var expectComma = false
  var isComma = false
  var isClosed = false

  let firstCh = s.readCp()
  if firstCh != int32(ord('(')):
    return (Token(kind: tkFunction, literal: funcName, args: args),
      "invalid or incomplete function call " & goQuote(funcName))

  while true:
    let ch = s.readCp()
    if ch == EofCp:
      break
    if ch == int32(ord(')')):
      isClosed = true
      break
    if isWhitespaceRune(ch):
      let (_, err) = s.scanWhitespace()
      if err != "":
        return (Token(kind: tkFunction, literal: funcName, args: args),
          "failed to scan whitespaces in function " & goQuote(funcName) & ": " & err)
      continue
    if isCommentStartRune(ch):
      s.unreadOnce()
      let (_, err) = s.scanComment()
      if err != "":
        return (Token(kind: tkFunction, literal: funcName, args: args),
          "failed to scan comment in function " & goQuote(funcName) & ": " & err)
      continue
    isComma = ch == int32(ord(','))
    if expectComma and not isComma:
      return (Token(kind: tkFunction, literal: funcName, args: args),
        "expected comma after the last argument in function " & goQuote(funcName))
    if not expectComma and isComma:
      return (Token(kind: tkFunction, literal: funcName, args: args),
        "unexpected comma in function " & goQuote(funcName))
    expectComma = false
    if isComma:
      continue

    if isIdentifierStartRune(ch):
      s.unreadOnce()
      let (t, err) = s.scanIdentifier(funcDepth - 1)
      if err != "":
        return (Token(kind: tkFunction, literal: funcName, args: args),
          "invalid identifier argument " & goQuote(t.literal) & " in function " &
          goQuote(funcName) & ": " & err)
      args.add t
      expectComma = true
    elif isNumberStartRune(ch):
      s.unreadOnce()
      let (t, err) = s.scanNumber()
      if err != "":
        return (Token(kind: tkFunction, literal: funcName, args: args),
          "invalid number argument " & goQuote(t.literal) & " in function " &
          goQuote(funcName) & ": " & err)
      args.add t
      expectComma = true
    elif isTextStartRune(ch):
      s.unreadOnce()
      let (t, err) = s.scanText(false)
      if err != "":
        return (Token(kind: tkFunction, literal: funcName, args: args),
          "invalid text argument " & goQuote(t.literal) & " in function " &
          goQuote(funcName) & ": " & err)
      args.add t
      expectComma = true
    else:
      return (Token(kind: tkFunction, literal: funcName, args: args),
        "unsupported argument character " & goQuoteRune(ch) & " in function " &
        goQuote(funcName))

  if not isClosed:
    return (Token(kind: tkFunction, literal: funcName, args: args),
      "invalid or incomplete function " & goQuote(funcName) & " (expected ')')")
  result = (Token(kind: tkFunction, literal: funcName, args: args), "")

proc scan*(s: var Scanner): tuple[token: Token, err: string] =
  ## Reads the next token. On a lexical error the error message is returned in
  ## `err` (empty string means no error) while the token is still populated
  ## with its partial literal, matching the Go scanner behavior.
  let ch = s.readCp()
  if ch == EofCp:
    return (Token(kind: tkEOF, literal: ""), "")
  if isWhitespaceRune(ch):
    s.unreadOnce()
    return s.scanWhitespace()
  if isGroupStartRune(ch):
    s.unreadOnce()
    return s.scanGroup()
  if isIdentifierStartRune(ch):
    s.unreadOnce()
    return s.scanIdentifier(s.maxFuncDepth)
  if isNumberStartRune(ch):
    s.unreadOnce()
    return s.scanNumber()
  if isTextStartRune(ch):
    s.unreadOnce()
    return s.scanText(false)
  if isSignStartRune(ch):
    s.unreadOnce()
    return s.scanSign()
  if isJoinStartRune(ch):
    s.unreadOnce()
    return s.scanJoin()
  if isCommentStartRune(ch):
    s.unreadOnce()
    return s.scanComment()
  return (Token(kind: tkUnexpected, literal: toUtf8Char(ch)),
    "unexpected character " & goQuoteRune(ch))

proc scanAll*(text: string): seq[Token] =
  ## Scans all tokens until EOF. Raises ValueError on the first lexical error.
  ## The EOF token itself is not included.
  var s = newScanner(text)
  result = @[]
  while true:
    let (t, err) = s.scan()
    if err != "":
      raise newException(ValueError, err)
    if t.kind == tkEOF:
      break
    result.add t

# ---------------------------------------------------------------------------
# Parser
# ---------------------------------------------------------------------------

const
  StepBeforeSign = 0
  StepSign = 1
  StepAfterSign = 2
  StepJoin = 3

proc parseImpl(text: string): seq[ExprGroup] =
  result = @[]
  var scanner = newScanner(text)
  var step = StepBeforeSign
  var join = joinAnd
  var exprLeft: Token
  var exprRight: Token
  var exprOp = signEq
  var hasExpr = false

  while true:
    let (t, err) = scanner.scan()
    if err != "":
      raise newException(ValueError, err)
    if t.kind == tkEOF:
      break
    if t.kind == tkWS or t.kind == tkComment:
      continue
    if t.kind == tkGroup:
      let groupResult = parseImpl(t.literal)
      if groupResult.len > 0:
        result.add ExprGroup(kind: ekGroup, join: join, items: groupResult)
      step = StepJoin
      continue

    case step
    of StepBeforeSign:
      if t.kind != tkIdentifier and t.kind != tkText and
         t.kind != tkNumber and t.kind != tkFunction:
        raise newException(ValueError,
          "expected left operand (identifier, function, text or number), got " &
          goQuote(t.literal) & " (" & $t.kind & ")")
      exprLeft = t
      hasExpr = true
      step = StepSign
    of StepSign:
      if t.kind != tkSign:
        raise newException(ValueError,
          "expected a sign operator, got " & goQuote(t.literal) & " (" &
          $t.kind & ")")
      exprOp = signOpFromString(t.literal)
      step = StepAfterSign
    of StepAfterSign:
      if t.kind != tkIdentifier and t.kind != tkText and
         t.kind != tkNumber and t.kind != tkFunction:
        raise newException(ValueError,
          "expected right operand (identifier, function text or number), got " &
          goQuote(t.literal) & " (" & $t.kind & ")")
      exprRight = t
      result.add ExprGroup(kind: ekExpr, join: join, left: exprLeft,
        right: exprRight, op: exprOp)
      step = StepJoin
    of StepJoin:
      if t.kind != tkJoin:
        raise newException(ValueError,
          "expected && or ||, got " & goQuote(t.literal) & " (" & $t.kind & ")")
      join = if t.literal == "||": joinOr else: joinAnd
      step = StepBeforeSign
    else:
      discard

  if step != StepJoin:
    if result.len == 0 and not hasExpr:
      raise newException(ValueError, "empty filter expression")
    raise newException(ValueError, "invalid or incomplete filter expression")

proc parse*(text: string): seq[ExprGroup] =
  ## Parses the filter expression into a flat list of expression groups.
  ## Raises ValueError with the Go error messages on invalid input.
  parseImpl(text)
