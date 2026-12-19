## Reusable HTTP content-serving helpers (port of Go's `net/http` ServeContent
## pieces used by PocketBase's file downloads).
##
## This module is app-free and side-effect free (except the random multipart
## boundary generator), so Range parsing, precondition evaluation and
## multipart body formatting can be unit-tested directly.

import std/[times, strutils]
import ./security

type
  ByteRange* = object
    ## A resolved byte range: `length` bytes starting at `start`.
    start*, length*: int64

  RangeParseStatus* = enum
    rpsOk          ## header parsed (including absent/ignored -> empty ranges)
    rpsInvalid     ## malformed range -> 416 "invalid range"
    rpsNoOverlap   ## none of the ranges overlap -> 416
  RangeParseResult* = object
    status*: RangeParseStatus
    ranges*: seq[ByteRange]

  ConditionResult* = enum
    crNone, crTrue, crFalse

  PreconditionResult* = enum
    prProceed, prNotModified, prPreconditionFailed

  PreconditionDecision* = object
    result*: PreconditionResult
    rangeHeader*: string   ## effective Range header ("" if ignored/absent)

const
  HttpTimeFormat = "ddd, dd MMM yyyy HH:mm:ss 'GMT'"
  DefaultMaxContentRanges = 200

proc trimHttp(s: string): string =
  ## Go `textproto.TrimString`: trims ASCII whitespace on both ends.
  s.strip(chars = {' ', '\t', '\r', '\n'})

proc parseGoInt64(s: string): tuple[ok: bool, val: int64] =
  ## Go `strconv.ParseInt(s, 10, 64)` subset: optional sign, decimal digits,
  ## overflow rejected.
  if s.len == 0:
    return (false, 0)
  var i = 0
  var neg = false
  if s[0] == '+' or s[0] == '-':
    neg = s[0] == '-'
    i = 1
  if i >= s.len:
    return (false, 0)
  let limit = if neg: uint64(high(int64)) + 1'u64 else: uint64(high(int64))
  var acc = 0'u64
  while i < s.len:
    let c = s[i]
    if c < '0' or c > '9':
      return (false, 0)
    let d = uint64(ord(c) - ord('0'))
    if acc > (limit - d) div 10'u64:
      return (false, 0)
    acc = acc * 10'u64 + d
    inc i
  if neg:
    if acc == uint64(high(int64)) + 1'u64:
      return (true, low(int64))
    return (true, -int64(acc))
  (true, int64(acc))

proc parseRange*(s: string, size: int64): RangeParseResult =
  ## Parses a Range header as Go's `net/http.parseRange` does.
  ##
  ## `s == ""` returns `rpsOk` with no ranges (serve the full content).
  ## More than 200 ranges is ignored like Go (also full content). Malformed
  ## values and non-`bytes=` units return `rpsInvalid`; a syntactically valid
  ## header with no overlapping range returns `rpsNoOverlap`.
  result.status = rpsOk
  if s.len == 0:
    return
  const prefix = "bytes="
  if not s.startsWith(prefix):
    result.status = rpsInvalid
    return
  let spec = s[prefix.len .. ^1]
  let numRanges = spec.count(',') + 1
  if numRanges > DefaultMaxContentRanges:
    return

  var noOverlap = false
  for rawPart in spec.split(','):
    let ra = trimHttp(rawPart)
    if ra.len == 0:
      continue
    let dash = ra.find('-')
    if dash < 0:
      result.status = rpsInvalid
      result.ranges = @[]
      return
    let startStr = trimHttp(ra[0 ..< dash])
    let endStr = trimHttp(ra[dash + 1 .. ^1])
    var r: ByteRange
    if startStr.len == 0:
      # suffix range: -<length>
      if endStr.len == 0 or endStr[0] == '-':
        result.status = rpsInvalid
        result.ranges = @[]
        return
      let parsedEnd = parseGoInt64(endStr)
      if not parsedEnd.ok or parsedEnd.val < 0:
        result.status = rpsInvalid
        result.ranges = @[]
        return
      var i = parsedEnd.val
      if i > size:
        i = size
      r.start = size - i
      r.length = size - r.start
    else:
      let parsedStart = parseGoInt64(startStr)
      if not parsedStart.ok or parsedStart.val < 0:
        result.status = rpsInvalid
        result.ranges = @[]
        return
      let i = parsedStart.val
      if i >= size:
        noOverlap = true
        continue
      r.start = i
      if endStr.len == 0:
        r.length = size - r.start
      else:
        let parsedEnd = parseGoInt64(endStr)
        if not parsedEnd.ok or r.start > parsedEnd.val:
          result.status = rpsInvalid
          result.ranges = @[]
          return
        var endVal = parsedEnd.val
        if endVal >= size:
          endVal = size - 1
        r.length = endVal - r.start + 1
    result.ranges.add r

  if noOverlap and result.ranges.len == 0:
    result.status = rpsNoOverlap
    result.ranges = @[]

proc contentRange*(r: ByteRange, size: int64): string =
  ## Go `httpRange.contentRange`.
  "bytes " & $r.start & "-" & $(r.start + r.length - 1) & "/" & $size

proc sumRangesSize*(ranges: openArray[ByteRange]): int64 =
  for r in ranges:
    result += r.length

# ---------------------------------------------------------------------------
# HTTP dates

proc parseHttpTime*(s: string): tuple[ok: bool, t: Time] =
  ## Go `http.ParseTime`: RFC 1123, RFC 850 and ANSIC variants.
  const formats = [
    "ddd, dd MMM yyyy HH:mm:ss 'GMT'",
    "dddd, dd-MMM-yy HH:mm:ss 'GMT'",
    "ddd MMM dd HH:mm:ss yyyy",
  ]
  for f in formats:
    try:
      let dt = parse(s, f, utc())
      return (true, dt.toTime)
    except CatchableError:
      discard
  (false, default(Time))

proc formatHttpTime*(t: Time): string =
  ## Go `http.TimeFormat` (GMT, second precision).
  format(t.utc, HttpTimeFormat)

proc isZeroTime*(t: Time): bool =
  ## Go `isZeroTime`: zero time or Unix epoch.
  t == default(Time) or t == fromUnix(0)

# ---------------------------------------------------------------------------
# ETag / conditional request evaluation (ETag is never emitted by PocketBase)

proc scanETag*(s: string): tuple[etag, remain: string] =
  ## Go `net/http.scanETag`.
  var s = trimHttp(s)
  var start = 0
  if s.startsWith("W/"):
    start = 2
  if s.len - start < 2 or s[start] != '"':
    return ("", "")
  var i = start + 1
  while i < s.len:
    let c = s[i]
    let b = ord(c)
    if b == 0x21 or (b >= 0x23 and b <= 0x7E) or b >= 0x80:
      inc i
    elif c == '"':
      return (s[0 .. i], s[i + 1 .. ^1])
    else:
      return ("", "")
  ("", "")

proc etagStrongMatch(a, b: string): bool =
  a == b and a.len > 0 and a[0] == '"'

proc etagWeakMatch(a, b: string): bool =
  let ax = if a.startsWith("W/"): a[2 .. ^1] else: a
  let bx = if b.startsWith("W/"): b[2 .. ^1] else: b
  ax == bx

proc checkIfMatch*(ifMatch = "", etag = ""): ConditionResult =
  ## Go `checkIfMatch`. With no ETag only `*` matches.
  var im = ifMatch
  if im.len == 0:
    return crNone
  while true:
    im = trimHttp(im)
    if im.len == 0:
      break
    if im[0] == ',':
      im = im[1 .. ^1]
      continue
    if im[0] == '*':
      return crTrue
    let (tag, remain) = scanETag(im)
    if tag.len == 0:
      break
    if etagStrongMatch(tag, etag):
      return crTrue
    im = remain
  crFalse

proc checkIfUnmodifiedSince*(ifUnmodifiedSince: string,
                              modTime: Time): ConditionResult =
  if ifUnmodifiedSince.len == 0 or isZeroTime(modTime):
    return crNone
  let parsed = parseHttpTime(ifUnmodifiedSince)
  if not parsed.ok:
    return crNone
  if modTime.toUnix <= parsed.t.toUnix:
    return crTrue
  crFalse

proc checkIfNoneMatch*(ifNoneMatch = "", etag = ""): ConditionResult =
  ## Go `checkIfNoneMatch`. With no ETag only `*` matches.
  var inm = ifNoneMatch
  if inm.len == 0:
    return crNone
  while true:
    inm = trimHttp(inm)
    if inm.len == 0:
      break
    if inm[0] == ',':
      inm = inm[1 .. ^1]
      continue
    if inm[0] == '*':
      return crFalse
    let (tag, remain) = scanETag(inm)
    if tag.len == 0:
      break
    if etagWeakMatch(tag, etag):
      return crFalse
    inm = remain
  crTrue

proc checkIfModifiedSince*(httpMethod, ifModifiedSince: string,
                           modTime: Time): ConditionResult =
  if httpMethod != "GET" and httpMethod != "HEAD":
    return crNone
  if ifModifiedSince.len == 0 or isZeroTime(modTime):
    return crNone
  let parsed = parseHttpTime(ifModifiedSince)
  if not parsed.ok:
    return crNone
  if modTime.toUnix <= parsed.t.toUnix:
    return crFalse
  crTrue

proc checkIfRange*(httpMethod, ifRange: string, modTime: Time,
                   etag = ""): ConditionResult =
  if httpMethod != "GET" and httpMethod != "HEAD":
    return crNone
  if ifRange.len == 0:
    return crNone
  let (tag, _) = scanETag(ifRange)
  if tag.len > 0:
    if etagStrongMatch(tag, etag):
      return crTrue
    return crFalse
  if isZeroTime(modTime):
    return crFalse
  let parsed = parseHttpTime(ifRange)
  if not parsed.ok:
    return crFalse
  if parsed.t.toUnix == modTime.toUnix:
    return crTrue
  crFalse

proc checkPreconditions*(httpMethod, ifMatch, ifUnmodifiedSince, ifNoneMatch,
                         ifModifiedSince, rangeHeader, ifRange: string,
                         modTime: Time, etag = ""): PreconditionDecision =
  ## Go `checkPreconditions` (RFC 7232 §6 precedence).
  var ch = checkIfMatch(ifMatch, etag)
  if ch == crNone:
    ch = checkIfUnmodifiedSince(ifUnmodifiedSince, modTime)
  if ch == crFalse:
    return PreconditionDecision(result: prPreconditionFailed)

  case checkIfNoneMatch(ifNoneMatch, etag)
  of crFalse:
    if httpMethod == "GET" or httpMethod == "HEAD":
      return PreconditionDecision(result: prNotModified)
    return PreconditionDecision(result: prPreconditionFailed)
  of crNone:
    if checkIfModifiedSince(httpMethod, ifModifiedSince, modTime) == crFalse:
      return PreconditionDecision(result: prNotModified)
  of crTrue:
    discard

  var effectiveRange = rangeHeader
  if effectiveRange.len > 0 and
      checkIfRange(httpMethod, ifRange, modTime, etag) == crFalse:
    effectiveRange = ""
  PreconditionDecision(result: prProceed, rangeHeader: effectiveRange)

# ---------------------------------------------------------------------------
# multipart/byteranges (Go `mime/multipart` format)

proc newMultipartBoundary*(): string =
  ## 30 random bytes, lower-case hex (Go `multipart.randomBoundary`).
  randomStringWithAlphabet(60, "0123456789abcdef")

proc multipartPartHeader*(boundary, contentType: string, r: ByteRange,
                           size: int64, first: bool): string =
  ## Headers of one range part (keys sorted: Content-Range, Content-Type).
  if first:
    result = "--" & boundary & "\r\n"
  else:
    result = "\r\n--" & boundary & "\r\n"
  result.add "Content-Range: " & contentRange(r, size) & "\r\n"
  result.add "Content-Type: " & contentType & "\r\n\r\n"

proc multipartClose*(boundary: string): string =
  "\r\n--" & boundary & "--\r\n"

proc multipartBodyLength*(ranges: openArray[ByteRange], size: int64,
                          contentType, boundary: string): int64 =
  for i, r in ranges:
    result += int64(multipartPartHeader(boundary, contentType, r, size,
                                        i == 0).len)
    result += r.length
  result += int64(multipartClose(boundary).len)

proc buildMultipartBody*(ranges: openArray[ByteRange], size: int64,
                         contentType, boundary, content: string): string =
  ## Builds a complete multipart/byteranges body from the full file content.
  result = newStringOfCap(int(multipartBodyLength(ranges, size, contentType,
                                                  boundary)))
  for i, r in ranges:
    result.add multipartPartHeader(boundary, contentType, r, size, i == 0)
    if r.length > 0:
      let start = int(r.start)
      let stop = int(r.start + r.length)
      if start < 0 or stop > content.len or start > stop:
        raise newException(ValueError, "range out of bounds")
      result.add content[start ..< stop]
  result.add multipartClose(boundary)
