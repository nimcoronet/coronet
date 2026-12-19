import std/unittest

import coronet/tools/multipart

proc makePart(headers: string, content: string): string =
  headers & "\r\n\r\n" & content

proc makeBody(boundary: string, parts: seq[string]): string =
  result = ""
  for p in parts:
    result.add("--" & boundary & "\r\n")
    result.add(p)
    result.add("\r\n")
  result.add("--" & boundary & "--\r\n")

suite "multipart":
  test "boundaryFromContentType":
    check boundaryFromContentType("multipart/form-data; boundary=abc123") == "abc123"
    check boundaryFromContentType("multipart/form-data; boundary=\"abc 123\"") == "abc 123"
    check boundaryFromContentType("multipart/form-data; boundary=\"----WebKitFormBoundaryXYZ\"") == "----WebKitFormBoundaryXYZ"
    check boundaryFromContentType("multipart/form-data; charset=utf-8; BOUNDARY=xyz") == "xyz"
    check boundaryFromContentType("multipart/form-data; boundary = \"q;v\"") == "q;v"
    check boundaryFromContentType("multipart/form-data") == ""
    check boundaryFromContentType("application/json") == ""
    check boundaryFromContentType("") == ""

  test "simple values and repeated keys":
    let boundary = "----TestBoundary"
    let body = makeBody(boundary, @[
      makePart("Content-Disposition: form-data; name=\"title\"", "Hello world"),
      makePart("Content-Disposition: form-data; name=\"tag\"", "one"),
      makePart("Content-Disposition: form-data; name=\"tag\"", "two"),
      makePart("Content-Disposition: form-data; name=\"empty\"", "")
    ])
    let fd = parseMultipart(body, boundary)
    check fd.files.len == 0
    check fd.values == @[
      ("title", "Hello world"),
      ("tag", "one"),
      ("tag", "two"),
      ("empty", "")
    ]

  test "file part with explicit content type":
    let boundary = "b1"
    let body = makeBody(boundary, @[
      makePart("Content-Disposition: form-data; name=\"file\"; filename=\"hello.txt\"\r\nContent-Type: text/plain", "hello file")
    ])
    let fd = parseMultipart(body, boundary)
    check fd.values.len == 0
    check fd.files.len == 1
    check fd.files[0].fieldName == "file"
    check fd.files[0].filename == "hello.txt"
    check fd.files[0].contentType == "text/plain"
    check fd.files[0].content == "hello file"

  test "file part defaults to application/octet-stream":
    let boundary = "b2"
    let body = makeBody(boundary, @[
      makePart("Content-Disposition: form-data; name=\"upload\"; filename=\"data.bin\"", "abc")
    ])
    let fd = parseMultipart(body, boundary)
    check fd.files.len == 1
    check fd.files[0].contentType == "application/octet-stream"
    check fd.files[0].content == "abc"

  test "binary content bytes 0..255 intact":
    let boundary = "binary-boundary"
    var bin = ""
    for i in 0 .. 255:
      bin.add(char(i))
    bin.add("\r\n--binary-boundary-not-a-delimiter")
    let body = makeBody(boundary, @[
      makePart("Content-Disposition: form-data; name=\"file\"; filename=\"all.bin\"\r\nContent-Type: application/octet-stream", bin)
    ])
    let fd = parseMultipart(body, boundary)
    check fd.files.len == 1
    check fd.files[0].content.len == bin.len
    check fd.files[0].content == bin
    var same = true
    for i in 0 .. 255:
      if fd.files[0].content[i] != char(i):
        same = false
        break
    check same

  test "filename* RFC 5987 UTF-8":
    let boundary = "b3"
    let body = makeBody(boundary, @[
      makePart("Content-Disposition: form-data; name=\"file\"; filename=\"fallback.txt\"; filename*=UTF-8''%E2%9C%93%20report%2B1.txt\r\nContent-Type: text/plain", "content")
    ])
    let fd = parseMultipart(body, boundary)
    check fd.files.len == 1
    check fd.files[0].filename == "✓ report+1.txt"
    check fd.files[0].fieldName == "file"

  test "quoted filename with semicolon and escaped quote":
    let boundary = "b4"
    let body = makeBody(boundary, @[
      makePart("Content-Disposition: form-data; name=\"f\"; filename=\"a;b\\\"c.txt\"", "x")
    ])
    let fd = parseMultipart(body, boundary)
    check fd.files.len == 1
    check fd.files[0].filename == "a;b\"c.txt"

  test "skip empty file part with empty filename":
    let boundary = "b5"
    let body = makeBody(boundary, @[
      makePart("Content-Disposition: form-data; name=\"file\"; filename=\"\"\r\nContent-Type: application/octet-stream", ""),
      makePart("Content-Disposition: form-data; name=\"other\"", "value")
    ])
    let fd = parseMultipart(body, boundary)
    check fd.files.len == 0
    check fd.values == @[("other", "value")]

  test "empty file content with non-empty filename is kept":
    let boundary = "b6"
    let body = makeBody(boundary, @[
      makePart("Content-Disposition: form-data; name=\"file\"; filename=\"empty.txt\"", "")
    ])
    let fd = parseMultipart(body, boundary)
    check fd.files.len == 1
    check fd.files[0].filename == "empty.txt"
    check fd.files[0].content == ""

  test "quoted boundary parsed end to end":
    let ct = "multipart/form-data; boundary=\"----Quoted Boundary\""
    let boundary = boundaryFromContentType(ct)
    check boundary == "----Quoted Boundary"
    let body = makeBody(boundary, @[
      makePart("Content-Disposition: form-data; name=\"a\"", "b")
    ])
    let fd = parseMultipart(body, boundary)
    check fd.values == @[("a", "b")]

  test "no parts":
    let fd = parseMultipart("--abc--\r\n", "abc")
    check fd.values.len == 0
    check fd.files.len == 0

  test "malformed bodies raise ValueError":
    expect(ValueError):
      discard parseMultipart("", "abc")
    expect(ValueError):
      discard parseMultipart("--abc\r\n\r\n", "abc")
    expect(ValueError):
      discard parseMultipart("not multipart", "abc")
    expect(ValueError):
      discard parseMultipart("--wrong--\r\n", "abc")
    expect(ValueError):
      discard parseMultipart("--abc\r\nContent-Disposition: form-data; name=\"x\"\r\n\r\nvalue", "abc")
    expect(ValueError):
      discard parseMultipart("--abc\r\nBadHeader\r\n\r\nvalue\r\n--abc--\r\n", "abc")
    expect(ValueError):
      discard parseMultipart("--abc\r\nContent-Type: text/plain\r\n\r\nvalue\r\n--abc--\r\n", "abc")
    expect(ValueError):
      discard parseMultipart("--abc--\r\n", "")

  test "parseUrlEncoded":
    check parseUrlEncoded("").len == 0
    check parseUrlEncoded("a=1&b=hello+world&c=%2B%26%3D") == @[
      ("a", "1"), ("b", "hello world"), ("c", "+&=")
    ]
    check parseUrlEncoded("x=1&x=2&flag&=empty") == @[
      ("x", "1"), ("x", "2"), ("flag", ""), ("", "empty")
    ]
    check parseUrlEncoded("a=1&&b=2&") == @[("a", "1"), ("b", "2")]
    check parseUrlEncoded("eq=a=b&percent=%E2%9C%93") == @[
      ("eq", "a=b"), ("percent", "✓")
    ]
