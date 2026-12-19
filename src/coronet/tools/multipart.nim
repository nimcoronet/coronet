## Multipart/form-data and application/x-www-form-urlencoded parsers.

import std/[strutils, uri]

type
  UploadedFile* = object
    fieldName*, filename*, contentType*: string
    content*: string
    originalName*: string   ## client-supplied name (filename may be replaced by a generated one)

  FormData* = object
    values*: seq[(string, string)]     # repeated keys preserved in order
    files*: seq[UploadedFile]

proc hasAt(s: string, pos: int, sub: string): bool =
  if pos < 0 or pos + sub.len > s.len:
    return false
  for i in 0 ..< sub.len:
    if s[pos + i] != sub[i]:
      return false
  true

proc parseHeaderParams*(s: string): seq[(string, string)] =
  ## Parses `; key=value` style header parameters (values may be quoted).
  var i = 0
  while i < s.len:
    while i < s.len and (s[i] == ';' or s[i] == ' ' or s[i] == '\t' or
                         s[i] == '\r' or s[i] == '\n'):
      inc i
    if i >= s.len:
      break
    let keyStart = i
    while i < s.len and s[i] != '=' and s[i] != ';':
      inc i
    let key = s[keyStart ..< i].strip().toLowerAscii
    if i >= s.len or s[i] != '=':
      if i < s.len and s[i] == ';':
        inc i
      continue
    inc i # '='
    while i < s.len and (s[i] == ' ' or s[i] == '\t'):
      inc i
    var val = ""
    if i < s.len and s[i] == '"':
      inc i
      while i < s.len and s[i] != '"':
        if s[i] == '\\' and i + 1 < s.len:
          inc i
          val.add s[i]
        else:
          val.add s[i]
        inc i
      if i < s.len and s[i] == '"':
        inc i
      while i < s.len and s[i] != ';':
        inc i
    else:
      let valStart = i
      while i < s.len and s[i] != ';':
        inc i
      val = s[valStart ..< i].strip()
    if key.len > 0:
      result.add((key, val))

proc headerMainValue(s: string): string =
  let semi = s.find(';')
  if semi < 0:
    s.strip()
  else:
    s[0 ..< semi].strip()

proc boundaryFromContentType*(ct: string): string =
  ## Extracts the `boundary` parameter from a Content-Type header value.
  ## Returns "" if absent.
  for (k, v) in parseHeaderParams(ct):
    if k == "boundary":
      return v
  ""

proc percentDecodeBytes(s: string): string =
  proc hexVal(c: char): int =
    if c >= '0' and c <= '9': ord(c) - ord('0')
    elif c >= 'a' and c <= 'f': ord(c) - ord('a') + 10
    elif c >= 'A' and c <= 'F': ord(c) - ord('A') + 10
    else: -1
  var i = 0
  while i < s.len:
    if s[i] == '%' and i + 2 < s.len:
      let hi = hexVal(s[i + 1])
      let lo = hexVal(s[i + 2])
      if hi >= 0 and lo >= 0:
        result.add char(hi * 16 + lo)
        i += 3
        continue
    result.add s[i]
    inc i

proc decodeExtendedParam(v: string): string =
  ## Decodes an RFC 5987/2231 extended parameter value (`charset'lang'value`).
  var s = v.strip()
  if s.len >= 2 and s[0] == '"' and s[^1] == '"':
    var inner = ""
    var i = 1
    while i < s.len - 1:
      if s[i] == '\\' and i + 1 < s.len - 1:
        inner.add s[i + 1]
        i += 2
      else:
        inner.add s[i]
        inc i
    s = inner

  var charset = ""
  var encoded = s
  let q1 = s.find('\'')
  if q1 >= 0:
    let q2 = s.find('\'', q1 + 1)
    if q2 >= 0:
      charset = s[0 ..< q1].toLowerAscii
      encoded = s[q2 + 1 .. ^1]

  let decoded = percentDecodeBytes(encoded)
  if charset == "iso-8859-1" or charset == "latin1":
    var outStr = ""
    for ch in decoded:
      let b = ord(ch)
      if b < 0x80:
        outStr.add ch
      else:
        outStr.add char(0xC0 or (b shr 6))
        outStr.add char(0x80 or (b and 0x3F))
    return outStr
  decoded

proc findOpeningBoundary(body, delim: string): int =
  proc validAfter(pos: int): bool =
    if pos >= body.len:
      return false
    if pos + 1 < body.len and body[pos] == '\r' and body[pos + 1] == '\n':
      return true
    if pos + 1 < body.len and body[pos] == '-' and body[pos + 1] == '-':
      return true
    if body[pos] == ' ' or body[pos] == '\t':
      return true
    false

  if hasAt(body, 0, delim) and validAfter(delim.len):
    return 0
  var search = 0
  while true:
    let idx = body.find("\r\n" & delim, search)
    if idx < 0:
      return -1
    let p = idx + 2
    if validAfter(p + delim.len):
      return p
    search = idx + 2

proc parseMultipart*(body, boundary: string): FormData =
  ## Parses a `multipart/form-data` body with CRLF-delimited boundaries.
  ## Raises ValueError on malformed input.
  if boundary.len == 0:
    raise newException(ValueError, "multipart: missing boundary")

  let delim = "--" & boundary
  var pos = findOpeningBoundary(body, delim)
  if pos < 0:
    raise newException(ValueError, "multipart: boundary not found in body")

  var sawClosing = false
  while true:
    if not hasAt(body, pos, delim):
      raise newException(ValueError, "multipart: malformed boundary")
    pos += delim.len

    if pos + 1 < body.len and body[pos] == '-' and body[pos + 1] == '-':
      pos += 2
      var q = pos
      while q < body.len and (body[q] == ' ' or body[q] == '\t'):
        inc q
      if q == body.len or
         (q + 1 < body.len and body[q] == '\r' and body[q + 1] == '\n') or
         (q < body.len and body[q] == '\n'):
        sawClosing = true
        break
      raise newException(ValueError, "multipart: malformed closing boundary")

    # Skip optional transport padding and expect CRLF.
    var linePos = pos
    while linePos < body.len and (body[linePos] == ' ' or body[linePos] == '\t'):
      inc linePos
    if linePos + 1 >= body.len or body[linePos] != '\r' or body[linePos + 1] != '\n':
      raise newException(ValueError, "multipart: expected CRLF after boundary")
    pos = linePos + 2

    let headerEnd = body.find("\r\n\r\n", pos)
    if headerEnd < 0:
      raise newException(ValueError, "multipart: malformed part headers")
    let headerBlock = body[pos ..< headerEnd]
    let dataStart = headerEnd + 4

    # Parse headers (with simple folding support).
    var headerLines: seq[string]
    if headerBlock.len > 0:
      for rawLine in headerBlock.split("\r\n"):
        if rawLine.len > 0 and (rawLine[0] == ' ' or rawLine[0] == '\t') and
           headerLines.len > 0:
          headerLines[^1].add " " & rawLine.strip()
        else:
          headerLines.add rawLine

    var headers: seq[(string, string)]
    for line in headerLines:
      if line.len == 0:
        continue
      let colon = line.find(':')
      if colon <= 0:
        raise newException(ValueError, "multipart: malformed header line")
      let name = line[0 ..< colon].strip().toLowerAscii
      let value = line[colon + 1 .. ^1].strip()
      headers.add((name, value))

    # Locate the next boundary preceded by CRLF.
    let sep = "\r\n" & delim
    var searchFrom = dataStart
    var nextIdx = -1
    while true:
      let idx = body.find(sep, searchFrom)
      if idx < 0:
        break
      let after = idx + sep.len
      var valid = false
      if after + 1 < body.len and body[after] == '-' and body[after + 1] == '-':
        valid = true
      elif after + 1 < body.len and body[after] == '\r' and body[after + 1] == '\n':
        valid = true
      else:
        var q = after
        while q < body.len and (body[q] == ' ' or body[q] == '\t'):
          inc q
        if q + 1 < body.len and body[q] == '\r' and body[q + 1] == '\n':
          valid = true
      if valid:
        nextIdx = idx
        break
      searchFrom = idx + 2

    if nextIdx < 0:
      raise newException(ValueError, "multipart: missing closing boundary")

    let content = body[dataStart ..< nextIdx]
    pos = nextIdx + 2

    var disposition = ""
    var partContentType = ""
    for (hn, hv) in headers:
      if hn == "content-disposition":
        disposition = hv
      elif hn == "content-type":
        partContentType = hv

    if disposition.len == 0:
      raise newException(ValueError, "multipart: missing Content-Disposition")

    let dispMain = headerMainValue(disposition).toLowerAscii
    if dispMain != "form-data":
      raise newException(ValueError, "multipart: unsupported Content-Disposition")

    var name = ""
    var filename = ""
    var hasFilenameParam = false
    var hasFilenameStar = false
    var filenameStar = ""
    let semi = disposition.find(';')
    let paramStr = if semi < 0: "" else: disposition[semi .. ^1]
    for (pk, pv) in parseHeaderParams(paramStr):
      case pk
      of "name":
        name = pv
      of "filename":
        hasFilenameParam = true
        filename = pv
      of "filename*":
        hasFilenameStar = true
        filenameStar = decodeExtendedParam(pv)
      else:
        discard

    if hasFilenameStar:
      hasFilenameParam = true
      if filenameStar.len > 0:
        filename = filenameStar

    if hasFilenameParam:
      if filename.len == 0:
        # Empty file inputs (filename="") are skipped.
        continue
      let ct = if partContentType.len > 0: partContentType else: "application/octet-stream"
      result.files.add(UploadedFile(fieldName: name, filename: filename, originalName: filename,
                                    contentType: ct, content: content))
    else:
      result.values.add((name, content))

  if not sawClosing:
    raise newException(ValueError, "multipart: missing closing boundary")

proc parseUrlEncoded*(body: string): seq[(string, string)] =
  ## Parses `application/x-www-form-urlencoded` data, decoding '+' and `%XX`.
  result = @[]
  if body.len == 0:
    return
  for part in body.split('&'):
    if part.len == 0:
      continue
    let eq = part.find('=')
    var key, value: string
    if eq < 0:
      key = part
      value = ""
    else:
      key = part[0 ..< eq]
      value = part[eq + 1 .. ^1]
    key = decodeUrl(key, decodePlus = true)
    value = decodeUrl(value, decodePlus = true)
    result.add((key, value))
