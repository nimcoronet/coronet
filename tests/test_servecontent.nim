import std/[unittest, times, strutils]
import coronet/tools/servecontent

suite "servecontent parseRange":
  test "empty / absent header":
    let r = parseRange("", 26)
    check r.status == rpsOk
    check r.ranges.len == 0

  test "single byte range forms":
    var r = parseRange("bytes=0-4", 26)
    check r.status == rpsOk
    check r.ranges.len == 1
    check r.ranges[0].start == 0
    check r.ranges[0].length == 5

    r = parseRange("bytes=20-", 26)
    check r.status == rpsOk
    check r.ranges[0].start == 20
    check r.ranges[0].length == 6

    r = parseRange("bytes=20-100", 26)
    check r.status == rpsOk
    check r.ranges[0].start == 20
    check r.ranges[0].length == 6

    r = parseRange("bytes=-5", 26)
    check r.status == rpsOk
    check r.ranges[0].start == 21
    check r.ranges[0].length == 5

    r = parseRange("bytes=-100", 26)
    check r.status == rpsOk
    check r.ranges[0].start == 0
    check r.ranges[0].length == 26

    r = parseRange("bytes=0-0", 26)
    check r.status == rpsOk
    check r.ranges[0].start == 0
    check r.ranges[0].length == 1

  test "whitespace, empty elements and overlaps":
    var r = parseRange("bytes= 0 - 4 , 6-7", 26)
    check r.status == rpsOk
    check r.ranges.len == 2
    check r.ranges[0] == ByteRange(start: 0, length: 5)
    check r.ranges[1] == ByteRange(start: 6, length: 2)

    r = parseRange("bytes=0-1,,4-6,", 26)
    check r.status == rpsOk
    check r.ranges.len == 2
    check r.ranges[0] == ByteRange(start: 0, length: 2)
    check r.ranges[1] == ByteRange(start: 4, length: 3)

    r = parseRange("bytes=0-5,2-4", 26)
    check r.status == rpsOk
    check r.ranges.len == 2
    check r.ranges[0] == ByteRange(start: 0, length: 6)
    check r.ranges[1] == ByteRange(start: 2, length: 3)

    r = parseRange("bytes=,", 26)
    check r.status == rpsOk
    check r.ranges.len == 0

  test "out of bounds and mixed overlap":
    var r = parseRange("bytes=100-200", 26)
    check r.status == rpsNoOverlap

    r = parseRange("bytes=0-1,100-200", 26)
    check r.status == rpsOk
    check r.ranges.len == 1
    check r.ranges[0] == ByteRange(start: 0, length: 2)

  test "empty content file":
    var r = parseRange("bytes=0-5", 0)
    check r.status == rpsNoOverlap
    r = parseRange("bytes=0-5", 0)
    check r.status == rpsNoOverlap

  test "malformed headers":
    for h in [
      "items=0-5",
      "bytes=abc",
      "bytes=5-4",
      "bytes=-",
      "bytes=--5",
      "bytes=abc-5",
      "bytes=-abc",
      "bytes=1-2-3",
      "bytes=0-1,abc",
      "bytes=0-1,9-3",
      " bytes=0-1",
    ]:
      let r = parseRange(h, 26)
      check r.status == rpsInvalid
      check r.ranges.len == 0

  test "integer overflow digits":
    for h in [
      "bytes=999999999999999999999-",
      "bytes=-999999999999999999999",
      "bytes=0-999999999999999999999",
      "bytes=9223372036854775808-",
      "bytes=0-9223372036854775808",
    ]:
      let r = parseRange(h, 26)
      check r.status == rpsInvalid
    var r = parseRange("bytes=0-9223372036854775807", 26)
    check r.status == rpsOk
    check r.ranges[0] == ByteRange(start: 0, length: 26)

  test "too many ranges are ignored":
    var parts200 = newSeq[string](200)
    var parts201 = newSeq[string](201)
    for i in 0 ..< parts200.len: parts200[i] = "0-0"
    for i in 0 ..< parts201.len: parts201[i] = "0-0"
    let many = "bytes=" & parts200.join(",")
    var r = parseRange(many, 26)
    check r.status == rpsOk
    check r.ranges.len == 200
    let tooMany = "bytes=" & parts201.join(",")
    r = parseRange(tooMany, 26)
    check r.status == rpsOk
    check r.ranges.len == 0

  test "contentRange format":
    check contentRange(ByteRange(start: 0, length: 5), 26) == "bytes 0-4/26"
    check contentRange(ByteRange(start: 20, length: 6), 26) == "bytes 20-25/26"

suite "servecontent preconditions":
  let modTime = parseHttpTime("Sat, 19 Dec 2026 08:28:16 GMT").t
  let modTimeSub = modTime + initDuration(milliseconds = 900)
  let same = "Sat, 19 Dec 2026 08:28:16 GMT"
  let past = "Sun, 18 Dec 2026 08:28:16 GMT"
  let future = "Sun, 20 Dec 2026 08:28:16 GMT"

  test "HTTP date parsing and formatting":
    let parsed = parseHttpTime(same)
    check parsed.ok
    check parsed.t.toUnix == modTime.toUnix
    check formatHttpTime(modTime) == same

    let rfc850 = parseHttpTime("Saturday, 19-Dec-26 08:28:16 GMT")
    check rfc850.ok
    check rfc850.t.toUnix == modTime.toUnix

    let ansic = parseHttpTime("Sat Dec 19 08:28:16 2026")
    check ansic.ok
    check ansic.t.toUnix == modTime.toUnix

    check not parseHttpTime("not a date").ok
    check not parseHttpTime("2026-12-19T08:28:16Z").ok

  test "zero times":
    check isZeroTime(default(Time))
    check isZeroTime(fromUnix(0))
    check not isZeroTime(fromUnix(1))

  test "If-Match":
    check checkIfMatch("") == crNone
    check checkIfMatch("*") == crTrue
    check checkIfMatch("*, \"abc\"") == crTrue
    check checkIfMatch("\"abc\", *") == crTrue
    check checkIfMatch("\"abc\"") == crFalse
    check checkIfMatch("W/\"abc\"") == crFalse
    check checkIfMatch("abc") == crFalse
    check checkIfMatch(",") == crFalse

  test "If-Unmodified-Since":
    check checkIfUnmodifiedSince("", modTime) == crNone
    check checkIfUnmodifiedSince("bad", modTime) == crNone
    check checkIfUnmodifiedSince(same, modTime) == crTrue
    check checkIfUnmodifiedSince(future, modTime) == crTrue
    check checkIfUnmodifiedSince(past, modTime) == crFalse
    # sub-second modification time is truncated to seconds
    check checkIfUnmodifiedSince(same, modTimeSub) == crTrue
    check checkIfUnmodifiedSince(same, fromUnix(0)) == crNone

  test "If-None-Match":
    check checkIfNoneMatch("") == crNone
    check checkIfNoneMatch("*") == crFalse
    check checkIfNoneMatch("*, \"abc\"") == crFalse
    check checkIfNoneMatch("\"abc\", *") == crFalse
    check checkIfNoneMatch("\"abc\"") == crTrue
    check checkIfNoneMatch("abc") == crTrue

  test "If-Modified-Since":
    check checkIfModifiedSince("GET", "", modTime) == crNone
    check checkIfModifiedSince("GET", "bad", modTime) == crNone
    check checkIfModifiedSince("GET", same, modTime) == crFalse
    check checkIfModifiedSince("GET", future, modTime) == crFalse
    check checkIfModifiedSince("GET", past, modTime) == crTrue
    check checkIfModifiedSince("HEAD", same, modTime) == crFalse
    check checkIfModifiedSince("POST", same, modTime) == crNone
    check checkIfModifiedSince("GET", same, modTimeSub) == crFalse
    check checkIfModifiedSince("GET", same, fromUnix(0)) == crNone

  test "If-Range":
    check checkIfRange("GET", "", modTime) == crNone
    check checkIfRange("GET", same, modTime) == crTrue
    check checkIfRange("GET", same, modTimeSub) == crTrue
    check checkIfRange("GET", past, modTime) == crFalse
    check checkIfRange("GET", "\"abc\"", modTime) == crFalse
    check checkIfRange("GET", "bad", modTime) == crFalse
    check checkIfRange("POST", same, modTime) == crNone
    check checkIfRange("GET", same, fromUnix(0)) == crFalse

  test "precedence and range handling":
    var d = checkPreconditions("GET", "", "", "", "", "bytes=0-4", "", modTime)
    check d.result == prProceed
    check d.rangeHeader == "bytes=0-4"

    # If-Match present (even passing) skips If-Unmodified-Since
    d = checkPreconditions("GET", "*", past, "", "", "", "", modTime)
    check d.result == prProceed
    d = checkPreconditions("GET", "\"x\"", future, "", "", "", "", modTime)
    check d.result == prPreconditionFailed

    # If-Unmodified-Since only when If-Match is absent/invalid? (absent)
    d = checkPreconditions("GET", "", past, "", "", "", "", modTime)
    check d.result == prPreconditionFailed

    # Failed If-Match wins over If-None-Match
    d = checkPreconditions("GET", "\"x\"", "", "*", "", "", "", modTime)
    check d.result == prPreconditionFailed

    # If-None-Match match -> 304 for GET/HEAD, 412 otherwise
    d = checkPreconditions("GET", "", "", "*", "", "", "", modTime)
    check d.result == prNotModified
    d = checkPreconditions("HEAD", "", "", "*", "", "", "", modTime)
    check d.result == prNotModified
    d = checkPreconditions("POST", "", "", "*", "", "", "", modTime)
    check d.result == prPreconditionFailed

    # Non-matching If-None-Match skips If-Modified-Since
    d = checkPreconditions("GET", "", "", "\"x\"", past, "", "", modTime)
    check d.result == prProceed

    # If-None-Match absent -> If-Modified-Since applies
    d = checkPreconditions("GET", "", "", "", past, "", "", modTime)
    check d.result == prProceed
    d = checkPreconditions("GET", "", "", "", same, "", "", modTime)
    check d.result == prNotModified
    d = checkPreconditions("POST", "", "", "", same, "", "", modTime)
    check d.result == prProceed

    # If-Range mismatch clears the range header
    d = checkPreconditions("GET", "", "", "", "", "bytes=0-4", past, modTime)
    check d.result == prProceed
    check d.rangeHeader == ""
    d = checkPreconditions("GET", "", "", "", "", "bytes=0-4", same, modTime)
    check d.rangeHeader == "bytes=0-4"
    d = checkPreconditions("GET", "", "", "", "", "bytes=0-4", "\"x\"",
                           modTime)
    check d.rangeHeader == ""
    # conditional 304 clears range as well
    d = checkPreconditions("GET", "", "", "*", "", "bytes=0-4", "", modTime)
    check d.result == prNotModified
    check d.rangeHeader == ""

suite "servecontent multipart":
  let content = "abcdefghijklmnopqrstuvwxyz"
  let ranges = @[ByteRange(start: 0, length: 2),
                 ByteRange(start: 4, length: 3)]
  let boundary = "testboundary"
  let contentType = "text/plain; charset=utf-8"

  test "multipart body format and length":
    let body = buildMultipartBody(ranges, 26, contentType, boundary, content)
    let expected =
      "--testboundary\r\n" &
      "Content-Range: bytes 0-1/26\r\n" &
      "Content-Type: text/plain; charset=utf-8\r\n" &
      "\r\n" &
      "ab" &
      "\r\n--testboundary\r\n" &
      "Content-Range: bytes 4-6/26\r\n" &
      "Content-Type: text/plain; charset=utf-8\r\n" &
      "\r\n" &
      "efg" &
      "\r\n--testboundary--\r\n"
    check body == expected
    check multipartBodyLength(ranges, 26, contentType, boundary) ==
      int64(body.len)

  test "part header ordering and zero-length part":
    let h = multipartPartHeader(boundary, contentType, ranges[0], 26, true)
    check h == "--testboundary\r\nContent-Range: bytes 0-1/26\r\n" &
      "Content-Type: text/plain; charset=utf-8\r\n\r\n"
    let zero = @[ByteRange(start: 0, length: 0)]
    let body = buildMultipartBody(zero, 26, contentType, boundary, content)
    check multipartBodyLength(zero, 26, contentType, boundary) ==
      int64(body.len)

  test "out of bounds content raises":
    expect ValueError:
      discard buildMultipartBody(@[ByteRange(start: 20, length: 10)], 26,
                                 contentType, boundary, content)

  test "random boundary is 30-byte lower hex":
    let b = newMultipartBoundary()
    check b.len == 60
    for ch in b:
      check ch in {'0'..'9', 'a'..'f'}
    check newMultipartBoundary() != b
