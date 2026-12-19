## Parsing and building of SQLite `CREATE INDEX` expressions.
##
## Faithful port of PocketBase `tools/dbutils/index.go`.

import std/[strutils]
import regex

type
  IndexColumn* = object
    name*: string        ## identifier or expression
    collate*: string
    sort*: string

  Index* = object
    schemaName*: string
    indexName*: string
    tableName*: string
    where*: string
    columns*: seq[IndexColumn]
    unique*: bool
    optional*: bool

const
  IndexRegex = r"(?i)\s*create\s+(unique\s+)?\s*index\s*(if\s+not\s+exists\s+)?(\S*)\s+on\s+(\S*)\s*\(([\s\S]*?)\)(?:\s+where\s+([\s\S]*?))?\s*$"
  IndexColumnRegex = r"(?i)^([\s\S]+?)(?:\s+collate\s+([\w]+))?(?:\s+(asc|desc))?\s*$"
  TrimChars = {'`', '"', '\'', '[', ']', '\r', '\n', '\t', '\f', '\v', ' '}

proc groupStr(s: string, m: RegexMatch2, i: int): string =
  let sl = m.group(i)
  if sl.a <= sl.b and sl.a >= 0 and sl.b < s.len:
    s[sl.a .. sl.b]
  else:
    ""

proc isQuote(ch: char): bool =
  ch == '\'' or ch == '"' or ch == '`'

proc splitRespecting(s: string, sep: char): seq[string] =
  ## Lightweight equivalent of the PocketBase tokenizer with a single
  ## separator (respects quotes and parentheses boundaries).
  result = @[]
  var buf = ""
  var paren = 0
  var quoteCh = '\0'
  var prev = '\0'
  var i = 0
  while i < s.len:
    let ch = s[i]
    inc i
    if prev != '\\':
      if ch == '(' and quoteCh == '\0':
        inc paren
      elif ch == ')' and paren > 0 and quoteCh == '\0':
        dec paren
      elif isQuote(ch):
        if quoteCh == ch: quoteCh = '\0'
        elif quoteCh == '\0': quoteCh = ch
    if ch == sep and paren == 0 and quoteCh == '\0':
      let t = buf.strip(chars = Whitespace)
      if t.len > 0: result.add t
      buf = ""
    else:
      buf.add ch
    prev = ch
  let t = buf.strip(chars = Whitespace)
  if t.len > 0: result.add t

proc isValid*(idx: Index): bool =
  ## Checks if the index contains the minimum required fields.
  idx.indexName.len > 0 and idx.tableName.len > 0 and idx.columns.len > 0

proc build*(idx: Index): string =
  ## Builds a `CREATE INDEX` SQL string. Returns "" when the index is invalid.
  if not idx.isValid:
    return ""

  result = "CREATE "
  if idx.unique:
    result.add "UNIQUE "
  result.add "INDEX "
  if idx.optional:
    result.add "IF NOT EXISTS "
  if idx.schemaName.len > 0:
    result.add "`" & idx.schemaName & "`."
  result.add "`" & idx.indexName & "` "
  result.add "ON `" & idx.tableName & "` ("

  if idx.columns.len > 1:
    result.add "\n  "

  var hasCol = false
  for col in idx.columns:
    let trimmed = col.name.strip()
    if trimmed.len == 0:
      continue
    if hasCol:
      result.add ",\n  "
    if '(' in col.name or ' ' in col.name:
      result.add trimmed
    else:
      result.add "`" & trimmed & "`"
    if col.collate.len > 0:
      result.add " COLLATE " & col.collate
    if col.sort.len > 0:
      result.add " " & col.sort.toUpperAscii()
    hasCol = true

  if hasCol and idx.columns.len > 1:
    result.add "\n"

  result.add ")"
  if idx.where.len > 0:
    result.add " WHERE " & idx.where

proc parseIndex*(createIndexExpr: string): Index =
  ## Parses a `CREATE INDEX` SQL string into an `Index`.
  result = Index()
  let pattern = re2(IndexRegex)
  var m: RegexMatch2
  if not createIndexExpr.find(pattern, m) or m.groupsCount != 6:
    return

  result.unique = groupStr(createIndexExpr, m, 0).strip().len > 0
  result.optional = groupStr(createIndexExpr, m, 1).strip().len > 0

  let namesPart = groupStr(createIndexExpr, m, 2)
  let nameParts = splitRespecting(namesPart, '.')
  case nameParts.len
  of 1:
    result.indexName = nameParts[0].strip(chars = TrimChars)
  of 2:
    result.schemaName = nameParts[0].strip(chars = TrimChars)
    result.indexName = nameParts[1].strip(chars = TrimChars)
  else:
    discard

  result.tableName = groupStr(createIndexExpr, m, 3).strip(chars = TrimChars)

  let colsPart = groupStr(createIndexExpr, m, 4)
  let rawColumns = splitRespecting(colsPart, ',')

  result.columns = @[]
  let colPattern = re2(IndexColumnRegex)
  for rawCol in rawColumns:
    var cm: RegexMatch2
    if not rawCol.find(colPattern, cm) or cm.groupsCount != 3:
      continue
    let trimmedName = groupStr(rawCol, cm, 0).strip(chars = TrimChars)
    if trimmedName.len == 0:
      continue
    result.columns.add IndexColumn(
      name: trimmedName,
      collate: groupStr(rawCol, cm, 1).strip(),
      sort: groupStr(rawCol, cm, 2).strip().toUpperAscii()
    )

  if rawColumns.len != result.columns.len:
    result.columns = @[]

  result.where = groupStr(createIndexExpr, m, 5).strip()

proc findSingleColumnUniqueIndex*(indexes: seq[string], column: string): tuple[index: Index, found: bool] =
  ## Returns the first matching single-column unique index.
  for raw in indexes:
    let idx = parseIndex(raw)
    if idx.unique and idx.columns.len == 1 and
       idx.columns[0].name.toLowerAscii() == column.toLowerAscii():
      return (idx, true)
  (Index(), false)

proc hasSingleColumnUniqueIndex*(indexes: seq[string], column: string): bool =
  findSingleColumnUniqueIndex(indexes, column).found
