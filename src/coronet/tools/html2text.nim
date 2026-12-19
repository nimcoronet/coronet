## Rudimentary HTML to plain-text conversion, used to auto-generate the text
## version of an HTML mail body.
##
## Port of PocketBase's `tools/mailer/html2text.go` (its Go test expectations
## are mirrored in `tests/test_html2text.nim`).
##
## Caveats (same as the Go original):
## - The HTML document is not checked for correctness.
## - Links are converted to a `[text](url)` format.
## - List items (`<li>`) are prefixed with "- ".
## - Indentation is stripped (both tabs and spaces).
## - Trailing spaces are preserved.
## - Multiple consecutive newlines are collapsed into one unless multiple
##   `<br>` tags are used.
##
## Instead of building a full DOM (Go's `x/net/html.Parse`), this port feeds a
## small HTML tokenizer into the same emission rules the Go version applies
## while walking the document tree, which produces byte-identical output for
## well-formed and for the usual kinds of broken markup (stray end tags,
## unclosed inline elements, comments, raw-text elements, ...).

import std/strutils
from std/unicode import Rune, toUTF8

# ---------------------------------------------------------------------------
# porting notes
# ---------------------------------------------------------------------------
#
# The Go version visits every DOM node with f(node, activeBuilder):
#
#   * text nodes collapse runs of whitespace (\s+ -> " "); when the previous
#     emission was a newline (canAddNewLine == false) leading spaces are
#     trimmed as well; non-empty results are written to the *active* builder
#     (a link's subtree writes into its own buffer) and set canAddNewLine.
#   * `<br>` always writes CRLF and clears canAddNewLine; any other element
#     (except inline tags) writes CRLF first when canAddNewLine was set;
#     `<li>` additionally writes "- ".
#   * subtrees of tagsToSkip elements are never visited.
#   * when `</a>` (or EOF) ends a link, its buffer is trimmed ("LINK" when
#     empty) and written as `[text](href)` (href part omitted when absent or
#     empty).
#
# Here the same rules are applied by a single pass over tokens: element
# handling happens on the start tag, `</a>` flushes the link buffer, and
# everything else is a no-op. Because the `<a>` element is itself inline and
# never emits anything, the ordering difference (Go swaps in the link builder
# before running the element switch) cannot be observed.

const
  TagsToSkip = ["style", "script", "iframe", "applet", "object", "svg", "img",
    "button", "form", "textarea", "input", "select", "option", "template"]

  InlineTags = ["a", "span", "small", "strike", "strong",
    "sub", "sup", "em", "b", "u", "i"]

  ## Elements whose content is raw text (no nested tags are recognized until
  ## the literal close tag). They all happen to be in TagsToSkip, but the raw
  ## scan must happen *before* the generic nested-close-tag scan.
  RawTextTags = ["script", "style", "textarea"]

# ---------------------------------------------------------------------------
# character level helpers
# ---------------------------------------------------------------------------

func isRegexWs(c: char): bool {.inline.} =
  ## Go's regexp `\s` == [\t\n\f\r ] (note: no \v).
  c == ' ' or c == '\t' or c == '\n' or c == '\f' or c == '\r'

func isTrimWs(c: char): bool {.inline.} =
  ## Go's unicode.IsSpace (ASCII part).
  c == ' ' or c == '\t' or c == '\n' or c == '\v' or c == '\f' or c == '\r'

func collapseWs(s: string): string =
  ## Go: whitespaceRegex.ReplaceAllString(data, " ")
  result = newStringOfCap(s.len)
  var prevWs = false
  for c in s:
    if isRegexWs(c):
      if not prevWs:
        result.add ' '
      prevWs = true
    else:
      result.add c
      prevWs = false

func trimLeftSpaces(s: string): string =
  ## Go: strings.TrimLeft(txt, " ") - only spaces are trimmed (tabs and
  ## newlines were already collapsed into a single space).
  var i = 0
  while i < s.len and s[i] == ' ':
    inc i
  if i == 0: s else: s[i ..^ 1]

proc trimGoSpace(s: string): string =
  ## Go: strings.TrimSpace (unicode.IsSpace: ASCII whitespace plus U+0085 and
  ## U+00A0).
  var b = 0
  var e = s.len
  while b < e:
    let c = s[b]
    if isTrimWs(c):
      inc b
    elif c == '\xc2' and b + 1 < e and (s[b + 1] == '\x85' or s[b + 1] == '\xa0'):
      inc b, 2
    else:
      break
  while e > b:
    let c = s[e - 1]
    if isTrimWs(c):
      dec e
    elif c == '\xa0' and e - 2 >= b and s[e - 2] == '\xc2':
      dec e, 2
    else:
      break
  if b == 0 and e == s.len: s else: s[b ..< e]

# ---------------------------------------------------------------------------
# character entity decoding
# ---------------------------------------------------------------------------

proc hexVal(c: char): int {.inline.} =
  case c
  of '0'..'9': ord(c) - ord('0')
  of 'a'..'f': ord(c) - ord('a') + 10
  else: ord(c) - ord('A') + 10

proc decodeEntities(s: string): string =
  ## Decodes the handful of character references that matter in mail bodies:
  ## the XML five, `&nbsp;` and numeric `&#123;` / `&#x1F;` forms.
  ## Unknown or malformed references are kept verbatim (like the Go parser,
  ## which leaves them as literal text in the DOM).
  if '&' notin s:
    return s
  result = newStringOfCap(s.len)
  var i = 0
  let n = s.len
  while i < n:
    if s[i] != '&':
      result.add s[i]
      inc i
      continue
    var j = i + 1
    block entity:
      if j < n and s[j] == '#':
        inc j
        var cp = -1
        if j < n and (s[j] == 'x' or s[j] == 'X'):
          inc j
          let ds = j
          var v = 0
          while j < n and s[j] in {'0'..'9', 'a'..'f', 'A'..'F'}:
            v = v shl 4 or hexVal(s[j])
            inc j
          if j == ds: break entity
          cp = v
        else:
          let ds = j
          var v = 0
          while j < n and s[j] in {'0'..'9'}:
            v = v * 10 + (ord(s[j]) - ord('0'))
            inc j
          if j == ds: break entity
          cp = v
        if j < n and s[j] == ';' and cp >= 0 and cp <= 0x10FFFF:
          if cp <= 0x7F:
            result.add char(cp)
          else:
            result.add toUTF8(Rune(cp))
          i = j + 1
          continue
        break entity
      # named references
      let ns = j
      while j < n and s[j].isAlphaAscii:
        inc j
      let ent = s[ns ..< j].toLowerAscii
      if j < n and s[j] == ';':
        case ent
        of "amp":
          result.add '&'
          i = j + 1
        of "lt":
          result.add '<'
          i = j + 1
        of "gt":
          result.add '>'
          i = j + 1
        of "quot":
          result.add '"'
          i = j + 1
        of "apos":
          result.add '\''
          i = j + 1
        of "nbsp":
          result.add "\xc2\xa0"
          i = j + 1
        else:
          break entity
        continue
      break entity
    # not a recognized entity: emit the '&' verbatim
    result.add '&'
    inc i

# ---------------------------------------------------------------------------
# tokenizer
# ---------------------------------------------------------------------------

type
  ScannedTag {.pure.} = enum
    stStart        ## `<name attrs>`
    stEnd          ## `</name>`
    stComment      ## `<!-- ... -->`
    stDeclaration  ## `<!DOCTYPE ...>`, `<?...?>`, bogus comments
    stLiteralLt    ## the '<' is plain text, not a tag

proc scanTag(s: string, start: int, name: var string,
             attrs: var seq[(string, string)]): tuple[kind: ScannedTag, next: int] =
  ## Parses the markup starting at `s[start] == '<'`.
  ##
  ## `name`/`attrs` are only filled for stStart/stEnd; `next` is the position
  ## just past the token. A '<' that does not open a tag at all reports
  ## stLiteralLt (per the HTML5 spec it is then plain text).
  let n = s.len
  var i = start + 1
  if i >= n:
    return (stLiteralLt, i)
  if s[i] == '!':
    if i + 2 < n and s[i + 1] == '-' and s[i + 2] == '-':
      let idx = s.find("-->", i + 3)
      if idx < 0:
        return (stComment, n)
      return (stComment, idx + 3)
    while i < n and s[i] != '>':
      inc i
    return (stDeclaration, if i < n: i + 1 else: n)
  if s[i] == '?':
    while i < n and s[i] != '>':
      inc i
    return (stDeclaration, if i < n: i + 1 else: n)
  if s[i] == '/':
    inc i
    let ns = i
    while i < n and (s[i].isAlphaAscii or s[i] in {'0'..'9'}):
      inc i
    if i == ns:
      # "</>" (ignored) or "</ x" (bogus comment): swallow up to '>'
      while i < n and s[i] != '>':
        inc i
      return (stDeclaration, if i < n: i + 1 else: n)
    name = s[ns ..< i].toLowerAscii
    while i < n and s[i] != '>':
      inc i
    return (stEnd, if i < n: i + 1 else: n)
  if not s[i].isAlphaAscii:
    return (stLiteralLt, start + 1)
  # start tag
  let ns = i
  while i < n and (s[i].isAlphaAscii or s[i] in {'0'..'9'} or s[i] == '-'):
    inc i
  name = s[ns ..< i].toLowerAscii
  attrs = @[]
  while i < n:
    # separators: whitespace and stray '/' (self-closing markers)
    while i < n and (isRegexWs(s[i]) or s[i] == '/'):
      inc i
    if i >= n:
      break
    if s[i] == '>':
      inc i
      break
    # attribute name
    let ks = i
    while i < n and not isRegexWs(s[i]) and s[i] != '=' and s[i] != '>':
      inc i
    if i == ks:
      # stray character inside the tag: skip it
      inc i
      continue
    let key = s[ks ..< i].toLowerAscii
    var val = ""
    if i < n and s[i] == '=':
      inc i
      while i < n and isRegexWs(s[i]):
        inc i
      if i < n and (s[i] == '"' or s[i] == '\''):
        let q = s[i]
        inc i
        let vs = i
        while i < n and s[i] != q:
          inc i
        val = decodeEntities(s[vs ..< i])
        if i < n:
          inc i # closing quote
      else:
        let vs = i
        while i < n and not isRegexWs(s[i]) and s[i] != '>':
          inc i
        val = decodeEntities(s[vs ..< i])
    attrs.add (key, val)
  result = (stStart, i)

proc ciFind(s: string, needle: string, start: int): int =
  ## Case-insensitive `find` that does not allocate a lowercased copy.
  result = -1
  if start >= s.len:
    return
  let first = needle[0].toLowerAscii
  var i = start
  while i <= s.len - needle.len:
    if s[i].toLowerAscii == first:
      var match = true
      for k in 1 ..< needle.len:
        if s[i + k].toLowerAscii != needle[k].toLowerAscii:
          match = false
          break
      if match:
        return i
    inc i

# ---------------------------------------------------------------------------
# conversion state + emission rules
# ---------------------------------------------------------------------------

type
  ConvState = object
    src: string
    i: int
    outBuf: string          # the main builder
    linkBuf: string         # active <a> subtree builder
    linkHref: string        # href of the active <a>
    inLink: bool
    canAddNewLine: bool

proc addCur(st: var ConvState, s: string) =
  if st.inLink:
    st.linkBuf.add s
  else:
    st.outBuf.add s

proc closeLink(st: var ConvState) =
  var linkTxt = trimGoSpace(st.linkBuf)
  if linkTxt.len == 0:
    linkTxt = "LINK"
  st.outBuf.add "["
  st.outBuf.add linkTxt
  st.outBuf.add "]"
  if st.linkHref.len > 0:
    st.outBuf.add "("
    st.outBuf.add st.linkHref
    st.outBuf.add ")"
  st.inLink = false
  st.linkBuf = ""
  st.linkHref = ""

proc handleText(st: var ConvState, raw: string) =
  var txt = collapseWs(decodeEntities(raw))
  if not st.canAddNewLine:
    txt = trimLeftSpaces(txt)
  if txt.len > 0:
    addCur(st, txt)
    st.canAddNewLine = true

proc firstAttr(attrs: seq[(string, string)], key: string): string =
  for (k, v) in attrs:
    if k == key:
      return v
  ""

proc skipSubtree(st: var ConvState, name: string) =
  ## Consumes the whole subtree of a tagsToSkip element without emitting
  ## anything (the Go version simply never recurses into them).
  let s = st.src
  var i = st.i
  if name in RawTextTags:
    # raw text: only the literal close tag ends the element
    let idx = ciFind(s, "</" & name, i)
    if idx < 0:
      st.i = s.len
      return
    var j = idx + 2 + name.len
    while j < s.len and s[j] != '>':
      inc j
    st.i = if j < s.len: j + 1 else: s.len
  elif name == "img" or name == "input":
    discard # void elements: nothing to skip
  else:
    var depth = 1
    while i < s.len:
      if s[i] != '<':
        inc i
        continue
      var tname = ""
      var tattrs: seq[(string, string)]
      let (kind, next) = scanTag(s, i, tname, tattrs)
      case kind
      of stStart:
        if tname == name:
          inc depth
      of stEnd:
        if tname == name:
          dec depth
          if depth == 0:
            st.i = next
            return
      else:
        discard
      i = next
    st.i = s.len

proc handleStartTag(st: var ConvState, name: string,
                    attrs: seq[(string, string)]) =
  if name in TagsToSkip:
    skipSubtree(st, name)
    return
  if name == "br":
    # always write new lines when <br> is used
    addCur(st, "\r\n")
    st.canAddNewLine = false
  elif st.canAddNewLine and name notin InlineTags:
    addCur(st, "\r\n")
    st.canAddNewLine = false
  if name == "li":
    # prefix list items with dash
    addCur(st, "- ")
  if name == "a":
    if st.inLink:
      # mirror the HTML5 parser auto-closing a nested <a>
      closeLink(st)
    st.inLink = true
    st.linkBuf = ""
    st.linkHref = firstAttr(attrs, "href")

# ---------------------------------------------------------------------------
# public API
# ---------------------------------------------------------------------------

proc html2Text*(htmlDocument: string): string =
  ## Very rudimentary HTML to text mail body converter. See the module docs
  ## for the exact behavior (port of PocketBase's html2text.go).
  var st = ConvState(src: htmlDocument)
  let n = htmlDocument.len
  while st.i < n:
    if st.src[st.i] != '<':
      let start = st.i
      while st.i < n and st.src[st.i] != '<':
        inc st.i
      handleText(st, st.src[start ..< st.i])
      continue
    var name = ""
    var attrs: seq[(string, string)]
    let (kind, next) = scanTag(st.src, st.i, name, attrs)
    case kind
    of stLiteralLt:
      # the '<' is plain text (e.g. "a < b"); splitting text runs around it is
      # lossless because '<' is never whitespace
      handleText(st, "<")
      inc st.i
    of stComment, stDeclaration:
      st.i = next
    of stEnd:
      st.i = next
      if name == "a" and st.inLink:
        closeLink(st)
    of stStart:
      st.i = next
      handleStartTag(st, name, attrs)
  if st.inLink:
    # implicit close of an unterminated <a>
    closeLink(st)
  result = trimGoSpace(st.outBuf)
