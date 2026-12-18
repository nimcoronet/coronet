## Random string generator for the regular-expression subset used by
## PocketBase's `autogeneratePattern` option.
##
## Supports literals, character classes (ranges and negation), escapes
## (`\d`, `\w`, `\s` and their negations, `\n`, `\t`, ...), `.`, groups,
## alternation, `?`, `*`, `+`, `{n}`, `{n,}`, `{n,m}`, and the anchors `^`/`$`.
## Unsupported or malformed patterns raise `ValueError`.

import std/[strutils, sysrand]

const DefaultMaxRepeat = 6
const PrintableLow = 32
const PrintableHigh = 126

type
  RegexNodeKind = enum
    rnEmpty, rnLiteral, rnClass, rnAny, rnConcat, rnAlt, rnRepeat

  RegexNode = ref object
    case kind: RegexNodeKind
    of rnEmpty: discard
    of rnLiteral:
      lit: string
    of rnClass:
      negated: bool
      ranges: seq[(char, char)]
    of rnAny: discard
    of rnConcat, rnAlt:
      children: seq[RegexNode]
    of rnRepeat:
      child: RegexNode
      minRep, maxRep: int

proc randBelow(n: int): int =
  if n <= 1: return 0
  let un = uint32(n)
  let limit = high(uint32) - (high(uint32) mod un)
  while true:
    let b = urandom(4)
    if b.len < 4: raise newException(IOError, "failed to generate random bytes")
    let v = uint32(b[0]) or (uint32(b[1]) shl 8) or
            (uint32(b[2]) shl 16) or (uint32(b[3]) shl 24)
    if v < limit:
      return int(v mod un)

proc randomCharFromRanges(ranges: seq[(char, char)]): char =
  var total = 0
  for (a, b) in ranges:
    total += ord(b) - ord(a) + 1
  if total <= 0:
    raise newException(ValueError, "empty character class")
  var pick = randBelow(total)
  for (a, b) in ranges:
    let size = ord(b) - ord(a) + 1
    if pick < size:
      return char(ord(a) + pick)
    pick -= size
  raise newException(ValueError, "empty character class")

proc addRange(ranges: var seq[(char, char)], a, b: char) =
  if ord(a) > ord(b):
    raise newException(ValueError, "invalid character class range")
  ranges.add((a, b))

proc digitsRanges(): seq[(char, char)] = @[('0', '9')]
proc wordRanges(): seq[(char, char)] = @[('0', '9'), ('A', 'Z'), ('a', 'z'), ('_', '_')]
proc spaceRanges(): seq[(char, char)] = @[('\t', '\r'), (' ', ' ')]
proc anyPrintableRanges(): seq[(char, char)] = @[(char(PrintableLow), char(PrintableHigh))]

proc complementRanges(ranges: seq[(char, char)]): seq[(char, char)] =
  ## Complement of `ranges` within the printable ASCII range.
  var covered = newSeq[bool](256)
  for (a, b) in ranges:
    for i in ord(a)..ord(b):
      if i >= 0 and i < 256: covered[i] = true
  var start = -1
  for i in PrintableLow..PrintableHigh:
    if not covered[i]:
      if start < 0: start = i
    else:
      if start >= 0:
        result.add((char(start), char(i - 1)))
        start = -1
  if start >= 0:
    result.add((char(start), char(PrintableHigh)))

type Parser = object
  s: string
  pos: int

proc atEnd(p: Parser): bool = p.pos >= p.s.len
proc peek(p: Parser): char =
  if p.pos < p.s.len: p.s[p.pos] else: '\0'

proc next(p: var Parser): char =
  result = p.s[p.pos]
  inc p.pos

proc emptyNode(): RegexNode = RegexNode(kind: rnEmpty)
proc literalNode(s: string): RegexNode = RegexNode(kind: rnLiteral, lit: s)
proc classNode(ranges: seq[(char, char)], negated = false): RegexNode =
  if negated:
    let comp = complementRanges(ranges)
    if comp.len == 0: raise newException(ValueError, "empty character class")
    RegexNode(kind: rnClass, negated: false, ranges: comp)
  else:
    if ranges.len == 0: raise newException(ValueError, "empty character class")
    RegexNode(kind: rnClass, negated: false, ranges: ranges)

proc parseExpr(p: var Parser): RegexNode

proc parseEscape(p: var Parser): RegexNode =
  if p.atEnd():
    raise newException(ValueError, "missing character after escape")
  let c = p.next()
  case c
  of 'd': classNode(digitsRanges())
  of 'D': classNode(digitsRanges(), true)
  of 'w': classNode(wordRanges())
  of 'W': classNode(wordRanges(), true)
  of 's': classNode(spaceRanges())
  of 'S': classNode(spaceRanges(), true)
  of 'n': literalNode("\n")
  of 'r': literalNode("\r")
  of 't': literalNode("\t")
  of 'f': literalNode("\f")
  of 'v': literalNode("\v")
  of 'b', 'B', 'A', 'z': emptyNode()
  of 'x':
    if p.pos + 2 <= p.s.len:
      let hex = p.s[p.pos ..< p.pos + 2]
      p.pos += 2
      try:
        literalNode($char(parseHexInt(hex)))
      except ValueError:
        raise newException(ValueError, "invalid hex escape")
    else:
      raise newException(ValueError, "invalid hex escape")
  else:
    literalNode($c)

proc parseClassEscape(p: var Parser, ranges: var seq[(char, char)]) =
  if p.atEnd(): raise newException(ValueError, "missing character after escape")
  let c = p.next()
  case c
  of 'd': ranges.add(digitsRanges())
  of 'w': ranges.add(wordRanges())
  of 's': ranges.add(spaceRanges())
  of 'n': ranges.add(('\n', '\n'))
  of 'r': ranges.add(('\r', '\r'))
  of 't': ranges.add(('\t', '\t'))
  of 'f': ranges.add(('\f', '\f'))
  of 'v': ranges.add(('\v', '\v'))
  of 'x':
    if p.pos + 2 <= p.s.len:
      let hex = p.s[p.pos ..< p.pos + 2]
      p.pos += 2
      try:
        let ch = char(parseHexInt(hex))
        ranges.add((ch, ch))
      except ValueError:
        raise newException(ValueError, "invalid hex escape")
    else:
      raise newException(ValueError, "invalid hex escape")
  else:
    ranges.add((c, c))

proc parseCharClass(p: var Parser): RegexNode =
  # '[' already consumed
  var negated = false
  if not p.atEnd() and p.peek() == '^':
    discard p.next()
    negated = true
  var ranges: seq[(char, char)]
  var first = true
  while true:
    if p.atEnd():
      raise newException(ValueError, "missing closing ]")
    if p.peek() == ']' and not first:
      discard p.next()
      break
    if p.peek() == ']' and first:
      # literal ] as first character
      discard p.next()
      ranges.add((']', ']'))
      first = false
      continue
    first = false
    if p.peek() == '\\':
      discard p.next()
      # shorthand classes cannot be range start/end
      if not p.atEnd() and p.peek() in {'d', 'D', 'w', 'W', 's', 'S'}:
        let c = p.next()
        case c
        of 'd': ranges.add(digitsRanges())
        of 'D': ranges.add(complementRanges(digitsRanges()))
        of 'w': ranges.add(wordRanges())
        of 'W': ranges.add(complementRanges(wordRanges()))
        of 's': ranges.add(spaceRanges())
        of 'S': ranges.add(complementRanges(spaceRanges()))
        else: discard
      else:
        let before = p.pos
        var tmp: seq[(char, char)]
        parseClassEscape(p, tmp)
        let ch = if tmp.len == 1: tmp[0][0] else: '\0'
        # handle range for escaped single char
        if tmp.len == 1 and not p.atEnd() and p.peek() == '-':
          if p.pos + 1 < p.s.len and p.s[p.pos + 1] != ']':
            discard p.next() # '-'
            var endTmp: seq[(char, char)]
            if p.peek() == '\\':
              discard p.next()
              parseClassEscape(p, endTmp)
            else:
              endTmp = @[(p.next(), p.next())]
            if endTmp.len == 1:
              addRange(ranges, ch, endTmp[0][0])
            else:
              ranges.add(tmp)
              ranges.add(('-', '-'))
              ranges.add(endTmp)
          else:
            ranges.add(tmp)
        else:
          ranges.add(tmp)
        discard before
      continue
    let startC = p.next()
    if not p.atEnd() and p.peek() == '-':
      if p.pos + 1 < p.s.len and p.s[p.pos + 1] != ']':
        discard p.next() # '-'
        if p.peek() == '\\':
          discard p.next()
          var endTmp: seq[(char, char)]
          parseClassEscape(p, endTmp)
          if endTmp.len == 1:
            addRange(ranges, startC, endTmp[0][0])
          else:
            ranges.add((startC, startC))
            ranges.add(('-', '-'))
            ranges.add(endTmp)
        else:
          let endC = p.next()
          addRange(ranges, startC, endC)
      else:
        ranges.add((startC, startC))
    else:
      ranges.add((startC, startC))
  classNode(ranges, negated)

proc parseAtom(p: var Parser): RegexNode =
  if p.atEnd(): raise newException(ValueError, "unexpected end of pattern")
  let c = p.peek()
  case c
  of '(':
    discard p.next()
    if p.pos + 1 < p.s.len and p.s[p.pos] == '?':
      if p.s[p.pos + 1] == ':':
        p.pos += 2
      else:
        raise newException(ValueError, "unsupported group syntax")
    let inner = parseExpr(p)
    if p.atEnd() or p.peek() != ')':
      raise newException(ValueError, "missing closing )")
    discard p.next()
    inner
  of '[':
    discard p.next()
    parseCharClass(p)
  of '\\':
    discard p.next()
    parseEscape(p)
  of '.':
    discard p.next()
    RegexNode(kind: rnAny)
  of '^', '$':
    discard p.next()
    emptyNode()
  of '*', '+', '?':
    raise newException(ValueError, "missing argument to repetition operator")
  of '{':
    raise newException(ValueError, "invalid repetition count")
  else:
    discard p.next()
    literalNode($c)

proc parseQuantifier(p: var Parser): tuple[has: bool, minRep, maxRep: int] =
  if p.atEnd(): return (false, 0, 0)
  let c = p.peek()
  case c
  of '?':
    discard p.next()
    return (true, 0, 1)
  of '*':
    discard p.next()
    return (true, 0, -1)
  of '+':
    discard p.next()
    return (true, 1, -1)
  of '{':
    let save = p.pos
    discard p.next()
    var nStr = ""
    while not p.atEnd() and p.peek() in {'0'..'9'}:
      nStr.add p.next()
    if nStr.len == 0:
      p.pos = save
      return (false, 0, 0)
    var minRep = parseInt(nStr)
    var maxRep = minRep
    var unbounded = false
    if not p.atEnd() and p.peek() == ',':
      discard p.next()
      var mStr = ""
      while not p.atEnd() and p.peek() in {'0'..'9'}:
        mStr.add p.next()
      if mStr.len == 0:
        unbounded = true
        maxRep = -1
      else:
        maxRep = parseInt(mStr)
    if p.atEnd() or p.peek() != '}':
      raise newException(ValueError, "invalid repetition count")
    discard p.next()
    if unbounded:
      maxRep = -1
    elif maxRep < minRep:
      raise newException(ValueError, "invalid repeat count")
    return (true, minRep, maxRep)
  else:
    return (false, 0, 0)

proc parseRepeat(p: var Parser): RegexNode =
  var atom = parseAtom(p)
  let q = parseQuantifier(p)
  if q.has:
    result = RegexNode(kind: rnRepeat, child: atom, minRep: q.minRep, maxRep: q.maxRep)
  else:
    result = atom

proc parseConcat(p: var Parser): RegexNode =
  var children: seq[RegexNode]
  while not p.atEnd() and p.peek() != ')' and p.peek() != '|':
    children.add p.parseRepeat()
  if children.len == 0:
    return emptyNode()
  if children.len == 1:
    return children[0]
  RegexNode(kind: rnConcat, children: children)

proc parseExpr(p: var Parser): RegexNode =
  var branches: seq[RegexNode]
  branches.add p.parseConcat()
  while not p.atEnd() and p.peek() == '|':
    discard p.next()
    branches.add p.parseConcat()
  if branches.len == 1:
    return branches[0]
  RegexNode(kind: rnAlt, children: branches)

proc parsePattern(pattern: string): RegexNode =
  if pattern.len == 0:
    raise newException(ValueError, "empty pattern")
  var p = Parser(s: pattern, pos: 0)
  result = p.parseExpr()
  if not p.atEnd():
    raise newException(ValueError, "unexpected character in pattern")

proc writeNode(n: RegexNode, buf: var string) =
  case n.kind
  of rnEmpty: discard
  of rnLiteral:
    buf.add n.lit
  of rnClass:
    buf.add randomCharFromRanges(n.ranges)
  of rnAny:
    buf.add randomCharFromRanges(anyPrintableRanges())
  of rnConcat:
    for c in n.children: writeNode(c, buf)
  of rnAlt:
    if n.children.len > 0:
      let idx = randBelow(n.children.len)
      writeNode(n.children[idx], buf)
  of rnRepeat:
    var maxRep = n.maxRep
    if maxRep < 0: maxRep = DefaultMaxRepeat
    if maxRep < n.minRep: maxRep = n.minRep
    let span = maxRep - n.minRep
    let count = if span <= 0: n.minRep else: n.minRep + randBelow(span + 1)
    for _ in 0 ..< count:
      writeNode(n.child, buf)

proc generateRandomByPattern*(pattern: string): string =
  ## Generates a random string matching `pattern`. Raises `ValueError` for
  ## empty, malformed or unsupported patterns.
  let root = parsePattern(pattern)
  result = ""
  writeNode(root, result)
