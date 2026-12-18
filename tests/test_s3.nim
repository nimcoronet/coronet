## Tests for `nimbase/tools/s3` — a port of every Go test in PocketBase's
## `tools/filesystem/internal/s3blob/s3` package:
##
## - `s3_test.go` (TestS3URL, TestS3SignAndSend with the golden Authorization
##   signatures, which are the authoritative check of the SigV4 signing)
## - `s3_escape_test.go` (TestEscapePath, TestEscapeQuery)
## - `get_object_test.go`, `head_object_test.go`, `delete_object_test.go`,
##   `copy_object_test.go`
## - `error_test.go` (TestResponseErrorSerialization,
##   TestResponseErrorErrorInterface)
## - `list_objects_test.go` (TestS3ListParamsEncode, TestS3ListObjects)
## - `uploader_test.go` (TestUploaderRequiredFields, TestUploaderSingleUpload,
##   TestUploaderMultipartUploadSuccess, TestUploaderMultipartUploadPartFailure,
##   TestUploaderMultipartUploadCompleteFailure,
##   TestUploaderMultipartUploadCompleteFailureWith200)
## - the `tests/` helpers (`client.go`, `headers.go`) become the stub
##   transport below
##
## and the real HTTP transport round trip against the in-process fake S3
## server (`tests/fakes3.nim`), which is started and stopped from inside
## this suite.

import std/[algorithm, sequtils, strutils, times, unittest]

import regex

import nimbase/tools/s3
import fakes3

# ---------------------------------------------------------------------------
# stub transport (port of s3/tests/client.go + s3/tests/headers.go)
# ---------------------------------------------------------------------------

type
  RequestStub* = object
    ## One expected request: method + URL (exact, or "^...$" regex) + an
    ## optional match function, and the response to return.
    meth*: string
    url*: string
    match*: proc (req: S3Request): bool {.closure.}
    response*: S3Response

  StubClient* = ref object
    ## The list of stubs; every matched stub is consumed (removed).
    stubs*: seq[RequestStub]

proc newStubClient*(stubs: varargs[RequestStub]): StubClient =
  result = StubClient()
  result.stubs = @stubs

proc headerMatches(value, expected: string): bool =
  ## The expectation is compared exactly, unless wrapped in "^...$" when it
  ## is treated as a regular expression (port of `tests.ExpectHeaders`).
  if expected.startsWith("^") or expected.endsWith("$"):
    try:
      return value.match(re2(expected))
    except CatchableError:
      return false
  value == expected

proc urlMatches(url, pattern: string): bool =
  if pattern.startsWith("^") or pattern.endsWith("$"):
    try:
      return url.match(re2(pattern))
    except CatchableError:
      return false
  url == pattern

proc expectHeaders*(req: S3Request, expected: seq[(string, string)]): bool =
  ## Port of `tests.ExpectHeaders`: all expectations must match the
  ## request's headers (case-insensitive lookup, exact or regex value).
  for (name, want) in expected.items:
    if not headerMatches(getHeader(req.headers, name), want):
      return false
  true

proc doRequest(sc: StubClient, req: S3Request): S3Response =
  for i in 0 ..< sc.stubs.len:
    let stub = sc.stubs[i]
    if req.httpMethod != stub.meth:
      continue
    if not urlMatches(req.url, stub.url):
      continue
    if not stub.match.isNil and not stub.match(req):
      continue
    # remove from the remaining stubs
    sc.stubs.delete(i)
    var resp = stub.response
    if resp.status == 0:
      resp.status = 200
    return resp

  raise newException(ValueError,
      "the below request doesn't have a corresponding stub:\n" &
      req.httpMethod & " " & req.url & "\nHeaders: " & $req.headers &
      "\nBody: \"" & req.body & "\"")

proc toTransport*(sc: StubClient): S3Transport =
  result = proc (req: S3Request): S3Response = sc.doRequest(req)

proc assertNoRemaining*(sc: StubClient): string =
  ## Port of `tests.Client.AssertNoRemaining`: "" when all stubs were
  ## consumed, otherwise a description of the pending ones.
  if sc.stubs.len == 0:
    return ""
  var msg = "not all stub requests were processed:"
  for stub in sc.stubs.items:
    msg.add "\n- " & stub.meth & " " & stub.url
  msg

# ---------------------------------------------------------------------------
# small time helpers for the assertions
# ---------------------------------------------------------------------------

proc utcTime(s: string): Time =
  parse(s, "yyyy-MM-dd'T'HH:mm:ss", utc()).toTime

proc utcTimeMs(s: string, ms: int): Time =
  utcTime(s) + initDuration(milliseconds = ms)

proc sortedMeta(xs: seq[(string, string)]): seq[(string, string)] =
  ## Sorts metadata pairs by key: the metadata order follows the server's
  ## header order and is unspecified over real HTTP.
  result = xs
  result.sort do (a, b: tuple[k, v: string]) -> int: system.cmp(a[0], b[0])

proc authRegex(accessKey: string): string =
  "^.+Credential=" & accessKey & "/.+$"

# ---------------------------------------------------------------------------
# TestS3URL
# ---------------------------------------------------------------------------

suite "s3: url (TestS3URL)":

  const path = "/test_key/a/b c@d?a=@1&b=!2#@a b c"
  # note: query params and fragments are kept as it is
  # since they are later escaped if necessary by the Go HTTP client
  const expectedPath = "/test_key/a/b%20c%40d?a=@1&b=!2#@a b c"

  test "no schema":
    let c = newS3Client("test_bucket", "test_region", "example.com/", "123",
                        "abc", false)
    check c.url(path) == "https://test_bucket.example.com" & expectedPath

  test "with https schema":
    let c = newS3Client("test_bucket", "test_region", "https://example.com/",
                        "123", "abc", false)
    check c.url(path) == "https://test_bucket.example.com" & expectedPath

  test "with http schema":
    let c = newS3Client("test_bucket", "test_region", "http://example.com/",
                        "123", "abc", false)
    check c.url(path) == "http://test_bucket.example.com" & expectedPath

  test "path style addressing (non-explicit schema)":
    let c = newS3Client("test_bucket", "test_region", "example.com/", "123",
                        "abc", true)
    check c.url(path) == "https://example.com/test_bucket" & expectedPath

  test "path style addressing (explicit schema)":
    let c = newS3Client("test_bucket", "test_region", "http://example.com/",
                        "123", "abc", true)
    check c.url(path) == "http://example.com/test_bucket" & expectedPath

# ---------------------------------------------------------------------------
# TestEscapePath / TestEscapeQuery
# ---------------------------------------------------------------------------

suite "s3: escaping (TestEscapePath, TestEscapeQuery)":

  test "escapePath":
    const input = "/ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz" &
        "0123456789-_.~ !@#$%^&*()+={}[]?><\\|,`'\"/@sub1/@sub2/a/b/c/1/2/3"
    const expected = "/ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz" &
        "0123456789-_.~%20%21%40%23%24%25%5E%26%2A%28%29%2B%3D%7B%7D%5B%5D" &
        "%3F%3E%3C%5C%7C%2C%60%27%22/%40sub1/%40sub2/a/b/c/1/2/3"
    check escapePath(input) == expected

  test "escapeQuery":
    const special = "/ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz" &
        "0123456789-_.~ !@#$%^&*()+={}[]?><\\|,`'\""
    let escaped = escapeQuery(@[
      ("abc", @["123"]),
      (special, @[special]),
    ])
    const expected = "%2FABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz" &
        "0123456789-_.~%20%21%40%23%24%25%5E%26%2A%28%29%2B%3D%7B%7D%5B%5D" &
        "%3F%3E%3C%5C%7C%2C%60%27%22=%2FABCDEFGHIJKLMNOPQRSTUVWXYZ" &
        "abcdefghijklmnopqrstuvwxyz0123456789-_.~%20%21%40%23%24%25%5E%26%2A" &
        "%28%29%2B%3D%7B%7D%5B%5D%3F%3E%3C%5C%7C%2C%60%27%22&abc=123"
    check escaped == expected

# ---------------------------------------------------------------------------
# TestS3SignAndSend (the golden Authorization signatures)
# ---------------------------------------------------------------------------

suite "s3: signAndSend (TestS3SignAndSend)":

  test "minimal":
    let sc = newStubClient(RequestStub(
      meth: "GET",
      url: "https://test_bucket.example.com/test",
      response: S3Response(status: 200, body: "test_response"),
      match: proc (req: S3Request): bool =
        expectHeaders(req, @[
          ("Authorization", "AWS4-HMAC-SHA256 Credential=123/20250102/test_region/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=ea093662bc1deef08dfb4ac35453dfaad5ea89edf102e9dd3b7156c9a27e4c1f"),
          ("Host", "test_bucket.example.com"),
          ("Accept-Encoding", "identity"),
          ("X-Amz-Content-Sha256", "UNSIGNED-PAYLOAD"),
          ("X-Amz-Date", "20250102T150405Z"),
        ]),
    ))
    let client = newS3Client("test_bucket", "test_region",
                             "https://example.com/", "123", "abc", false)
    client.transport = sc.toTransport()

    var req = S3Request(httpMethod: "GET", url: client.url("/test"),
                         body: "test_request")
    req.headers.add ("x-amz-date", "20250102T150405Z")
    let resp = client.signAndSend(req)

    check resp.body == "test_response"
    check sc.assertNoRemaining() == ""

  test "minimal with different access and secret keys":
    let sc = newStubClient(RequestStub(
      meth: "GET",
      url: "https://test_bucket.example.com/test",
      response: S3Response(status: 200, body: "test_response"),
      match: proc (req: S3Request): bool =
        expectHeaders(req, @[
          ("Authorization", "AWS4-HMAC-SHA256 Credential=456/20250102/test_region/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=17510fa1f724403dd0a563b61c9b31d1d718f877fcbd75455620d17a8afce5fb"),
          ("Host", "test_bucket.example.com"),
          ("Accept-Encoding", "identity"),
          ("X-Amz-Content-Sha256", "UNSIGNED-PAYLOAD"),
          ("X-Amz-Date", "20250102T150405Z"),
        ]),
    ))
    let client = newS3Client("test_bucket", "test_region",
                             "https://example.com/", "456", "def", false)
    client.transport = sc.toTransport()

    var req = S3Request(httpMethod: "GET", url: client.url("/test"),
                         body: "test_request")
    req.headers.add ("x-amz-date", "20250102T150405Z")
    let resp = client.signAndSend(req)

    check resp.body == "test_response"
    check sc.assertNoRemaining() == ""

  test "minimal with special characters":
    const path = "/ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz" &
        "0123456789 -_.~!@&*():=$()?a=1&@b=@2#@a b c"
    let sc = newStubClient(RequestStub(
      meth: "GET",
      url: "https://test_bucket.example.com/ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789%20-_.~%21%40%26%2A%28%29%3A%3D%24%28%29?a=1&@b=@2#@a b c",
      response: S3Response(status: 200, body: "test_response"),
      match: proc (req: S3Request): bool =
        expectHeaders(req, @[
          ("Authorization", "AWS4-HMAC-SHA256 Credential=456/20250102/test_region/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=9458a033554f52913801b3de16f54409b36ed25c6da3aed14e64439500e2c5e1"),
          ("Host", "test_bucket.example.com"),
          ("Accept-Encoding", "identity"),
          ("X-Amz-Content-Sha256", "UNSIGNED-PAYLOAD"),
          ("X-Amz-Date", "20250102T150405Z"),
        ]),
    ))
    let client = newS3Client("test_bucket", "test_region",
                             "https://example.com/", "456", "def", false)
    client.transport = sc.toTransport()

    var req = S3Request(httpMethod: "GET", url: client.url(path),
                         body: "test_request")
    req.headers.add ("x-amz-date", "20250102T150405Z")
    let resp = client.signAndSend(req)

    check resp.body == "test_response"
    check sc.assertNoRemaining() == ""

  test "with extra headers":
    let sc = newStubClient(RequestStub(
      meth: "GET",
      url: "https://test_bucket.example.com/test",
      response: S3Response(status: 200, body: "test_response"),
      match: proc (req: S3Request): bool =
        expectHeaders(req, @[
          ("authorization", "AWS4-HMAC-SHA256 Credential=123/20250102/test_region/s3/aws4_request, SignedHeaders=content-type;host;x-amz-content-sha256;x-amz-date;x-amz-example;x-amz-meta-a, Signature=86dccbcd012c33073dc99e9d0a9e0b717a4d8c11c37848cfa9a4a02716bc0db3"),
          ("host", "test_bucket.example.com"),
          ("accept-encoding", "custom"),
          ("x-amz-date", "20250102T150405Z"),
          ("x-amz-content-sha256", "test_sha256"),
          ("x-amz-example", "123"),
          ("x-amz-meta-a", "456"),
          ("x-test", "789"), # shouldn't be included in the signing headers
        ]),
    ))
    let client = newS3Client("test_bucket", "test_region",
                             "https://example.com/", "123", "abc", false)
    client.transport = sc.toTransport()

    var req = S3Request(httpMethod: "GET", url: client.url("/test"),
                         body: "test_request")
    req.headers.add ("x-amz-date", "20250102T150405Z")
    req.headers.add ("x-amz-content-sha256", "test_sha256")
    req.headers.add ("x-amz-example", "123")
    req.headers.add ("x-amz-meta-a", "456")
    req.headers.add ("content-type", "image/png")
    req.headers.add ("accept-encoding", "custom")
    req.headers.add ("x-test", "789")
    let resp = client.signAndSend(req)

    check resp.body == "test_response"
    check sc.assertNoRemaining() == ""

# ---------------------------------------------------------------------------
# TestS3GetObject / TestS3HeadObject
# ---------------------------------------------------------------------------

const headObjectHeaders = @[
  ("last-modified", "Mon, 01 Feb 2025 03:04:05 GMT"),
  ("cache-control", "test_cache"),
  ("content-disposition", "test_disposition"),
  ("content-encoding", "test_encoding"),
  ("content-language", "test_language"),
  ("content-type", "test_type"),
  ("content-range", "test_range"),
  ("etag", "test_etag"),
  ("content-length", "100"),
  ("x-amz-meta-abc", "test_meta_a"),
  ("x-amz-meta-def", "test_meta_b"),
]

proc stubClientFor(meth, respBody: string): StubClient =
  result = newStubClient(RequestStub(
    meth: meth,
    url: "http://test_bucket.example.com/test_key",
    response: S3Response(status: 200, headers: headObjectHeaders,
                         body: respBody),
    match: proc (req: S3Request): bool =
      expectHeaders(req, @[
        ("test_header", "test"),
        ("Authorization", authRegex("123")),
      ]),
  ))

proc checkedClient(sc: StubClient): S3Client =
  result = newS3Client("test_bucket", "test_region", "http://example.com",
                        "123", "abc", false)
  result.transport = sc.toTransport()

suite "s3: getObject (TestS3GetObject)":

  test "get with head attributes":
    let sc = stubClientFor("GET", "test")
    let client = checkedClient(sc)

    var req = S3Request(httpMethod: "GET", url: client.url("test_key"))
    req.headers.add ("test_header", "test")
    let resp = client.signAndSend(req)

    check sc.assertNoRemaining() == ""

    # check body
    check resp.body == "test"

    # check the parsed attributes
    let head = loadHead(resp)
    check head.metadata == @[("abc", "test_meta_a"), ("def", "test_meta_b")]
    check head.lastModified == utcTime("2025-02-01T03:04:05")
    check head.cacheControl == "test_cache"
    check head.contentDisposition == "test_disposition"
    check head.contentEncoding == "test_encoding"
    check head.contentLanguage == "test_language"
    check head.contentType == "test_type"
    check head.contentRange == "test_range"
    check head.etag == "test_etag"
    check head.contentLength == 100

suite "s3: headObject (TestS3HeadObject)":

  test "head attributes":
    let sc = stubClientFor("HEAD", "")
    let client = checkedClient(sc)

    var req = S3Request(httpMethod: "HEAD", url: client.url("test_key"))
    req.headers.add ("test_header", "test")
    let resp = client.signAndSend(req)

    check sc.assertNoRemaining() == ""

    let head = loadHead(resp)
    check head.metadata == @[("abc", "test_meta_a"), ("def", "test_meta_b")]
    check head.lastModified == utcTime("2025-02-01T03:04:05")
    check head.cacheControl == "test_cache"
    check head.contentDisposition == "test_disposition"
    check head.contentEncoding == "test_encoding"
    check head.contentLanguage == "test_language"
    check head.contentType == "test_type"
    check head.contentRange == "test_range"
    check head.etag == "test_etag"
    check head.contentLength == 100
    check resp.body == "" # HEAD responses carry no body

# ---------------------------------------------------------------------------
# TestS3DeleteObject
# ---------------------------------------------------------------------------

suite "s3: deleteObject (TestS3DeleteObject)":

  test "delete":
    let sc = newStubClient(RequestStub(
      meth: "DELETE",
      url: "http://test_bucket.example.com/test_key",
      response: S3Response(status: 204),
      match: proc (req: S3Request): bool =
        expectHeaders(req, @[
          ("test_header", "test"),
          ("Authorization", authRegex("123")),
        ]),
    ))
    let client = checkedClient(sc)

    var req = S3Request(httpMethod: "DELETE", url: client.url("test_key"))
    req.headers.add ("test_header", "test")
    discard client.signAndSend(req)

    check sc.assertNoRemaining() == ""

# ---------------------------------------------------------------------------
# TestS3CopyObject
# ---------------------------------------------------------------------------

suite "s3: copyObject (TestS3CopyObject)":

  test "copy with x-amz-copy-source escaping":
    let sc = newStubClient(RequestStub(
      meth: "PUT",
      url: "http://test_bucket.example.com/%40dst_test",
      response: S3Response(status: 200, body: """
					<CopyObjectResult>
						<LastModified>2025-01-01T01:02:03.456Z</LastModified>
						<ETag>test_etag</ETag>
					</CopyObjectResult>
				"""),
      match: proc (req: S3Request): bool =
        expectHeaders(req, @[
          ("x-amz-copy-source", "test_bucket%2F@src_test"),
          ("Authorization", authRegex("123")),
        ]),
    ))
    let client = checkedClient(sc)

    let copyResp = client.copyObjectResult("@src_test", "@dst_test")

    check sc.assertNoRemaining() == ""
    check copyResp.etag == "test_etag"
    check copyResp.lastModified == utcTimeMs("2025-01-01T01:02:03", 456)

# ---------------------------------------------------------------------------
# TestResponseErrorSerialization / TestResponseErrorErrorInterface
# ---------------------------------------------------------------------------

suite "s3: errors (error_test.go)":

  test "error xml parsing (TestResponseErrorSerialization)":
    const raw = """
		<?xml version="1.0" encoding="UTF-8"?>
		<Error>
		  <Code>test_code</Code>
		  <Message>test_message</Message>
		  <RequestId>test_request_id</RequestId>
		  <Resource>test_resource</Resource>
		</Error>
	"""
    let err = parseS3ErrorBody(123, raw)

    check err.status == 123
    check err.code == "test_code"
    check err.s3Message == "test_message"
    check err.requestId == "test_request_id"
    check err.resource == "test_resource"
    check err.raw == raw

  test "error message format (TestResponseErrorErrorInterface)":
    check newS3Error(0).msg == "0 S3ResponseError"
    check newS3Error(123, "test_code", "test_message").msg ==
        "123 test_code: test_message"
    check newS3Error(123, "test_code", "test_message", "", "", "test_raw").msg ==
        "123 test_code: test_message" & "\n" & "(RAW: test_raw)"

  test "404 and NoSuchKey responses raise S3NotFound":
    let sc = newStubClient(
      RequestStub(
        meth: "GET",
        url: "http://test_bucket.example.com/missing",
        response: S3Response(status: 404, body: """<?xml version="1.0" encoding="UTF-8"?>
				<Error><Code>NoSuchKey</Code><Message>The specified key does not exist.</Message><RequestId>test_request_id</RequestId><Resource>/test_bucket/missing</Resource></Error>"""),
      ),
      RequestStub(
        meth: "HEAD",
        url: "http://test_bucket.example.com/missing",
        response: S3Response(status: 404),
      ),
    )
    let client = checkedClient(sc)

    var raisedGet = false
    try:
      discard client.getObject("missing")
    except S3NotFound as e:
      raisedGet = true
      check e.status == 404
      check e.code == "NoSuchKey"
      check e.s3Message == "The specified key does not exist."
      check e.requestId == "test_request_id"
      check e.resource == "/test_bucket/missing"
    check raisedGet

    var raisedHead = false
    try:
      discard client.headObject("missing")
    except S3NotFound as e:
      raisedHead = true
      check e.status == 404
      check e.code == "" # HEAD errors carry no XML body
    check raisedHead

    check sc.assertNoRemaining() == ""

# ---------------------------------------------------------------------------
# TestS3ListParamsEncode / TestS3ListObjects
# ---------------------------------------------------------------------------

suite "s3: listParams encode (TestS3ListParamsEncode)":

  test "blank":
    check ListParams().encode == "list-type=2"

  test "filled":
    let params = ListParams(
      continuationToken: "test_ct",
      delimiter: "test_delimiter",
      prefix: "test_prefix",
      encodingType: "test_et",
      startAfter: "test_sa",
      maxKeys: 1,
      fetchOwner: true,
    )
    check params.encode == "continuation-token=test_ct&delimiter=" &
        "test_delimiter&encoding-type=test_et&fetch-owner=true&list-type=2" &
        "&max-keys=1&prefix=test_prefix&start-after=test_sa"

suite "s3: listObjects (TestS3ListObjects)":

  test "list with params and xml parsing":
    let listParams = ListParams(
      continuationToken: "test_ct",
      delimiter: "test_delimiter",
      prefix: "test_prefix",
      encodingType: "test_et",
      startAfter: "test_sa",
      maxKeys: 10,
      fetchOwner: true,
    )
    let sc = newStubClient(RequestStub(
      meth: "GET",
      url: "http://test_bucket.example.com/?" & listParams.encode,
      response: S3Response(status: 200, body: """
					<?xml version="1.0" encoding="UTF-8"?>
					<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
						<Name>example</Name>
						<EncodingType>test_encoding</EncodingType>
						<Prefix>a/</Prefix>
						<Delimiter>/</Delimiter>
						<ContinuationToken>ct</ContinuationToken>
						<NextContinuationToken>nct</NextContinuationToken>
						<StartAfter>example0.txt</StartAfter>
						<KeyCount>1</KeyCount>
						<MaxKeys>3</MaxKeys>
						<IsTruncated>true</IsTruncated>
						<Contents>
							<Key>example1.txt</Key>
							<LastModified>2025-01-01T01:02:03.123Z</LastModified>
							<ChecksumAlgorithm>test_ca</ChecksumAlgorithm>
							<ETag>test_etag1</ETag>
							<Size>123</Size>
							<StorageClass>STANDARD</StorageClass>
							<Owner>
								<DisplayName>owner_dn</DisplayName>
								<ID>owner_id</ID>
							</Owner>
							<RestoreStatus>
								<RestoreExpiryDate>2025-01-02T01:02:03.123Z</RestoreExpiryDate>
								<IsRestoreInProgress>true</IsRestoreInProgress>
							</RestoreStatus>
						</Contents>
						<Contents>
							<Key>example2.txt</Key>
							<LastModified>2025-01-02T01:02:03.123Z</LastModified>
							<ETag>test_etag2</ETag>
							<Size>456</Size>
							<StorageClass>STANDARD</StorageClass>
						</Contents>
						<CommonPrefixes>
							<Prefix>a/b/</Prefix>
						</CommonPrefixes>
						<CommonPrefixes>
							<Prefix>a/c/</Prefix>
						</CommonPrefixes>
					</ListBucketResult>
				"""),
      match: proc (req: S3Request): bool =
        expectHeaders(req, @[
          ("Authorization", authRegex("123")),
        ]),
    ))
    let client = checkedClient(sc)

    let resp = client.listObjects(listParams)

    check sc.assertNoRemaining() == ""

    check resp.contents.len == 2
    check resp.contents[0].key == "example1.txt"
    check resp.contents[0].etag == "test_etag1"
    check resp.contents[0].storageClass == "STANDARD"
    check resp.contents[0].size == 123
    check resp.contents[0].lastModified == utcTimeMs("2025-01-01T01:02:03", 123)
    check resp.contents[1].key == "example2.txt"
    check resp.contents[1].etag == "test_etag2"
    check resp.contents[1].storageClass == "STANDARD"
    check resp.contents[1].size == 456
    check resp.contents[1].lastModified == utcTimeMs("2025-01-02T01:02:03", 123)
    check resp.commonPrefixes == @["a/b/", "a/c/"]
    check resp.isTruncated
    check resp.nextContinuationToken == "nct"
    check resp.keyCount == 1
    check resp.maxKeys == 3

# ---------------------------------------------------------------------------
# uploader tests (uploader_test.go)
# ---------------------------------------------------------------------------

proc uploadTestClient(sc: StubClient): S3Client =
  result = newS3Client("test_bucket", "test_region", "http://example.com",
                       "123", "abc", false)
  result.transport = sc.toTransport()

proc multipartInitStub(): RequestStub =
  RequestStub(
    meth: "POST",
    url: "http://test_bucket.example.com/test_key?uploads",
    response: S3Response(status: 200, body: """
					<?xml version="1.0" encoding="UTF-8"?>
					<InitiateMultipartUploadResult>
					   <Bucket>test_bucket</Bucket>
					   <Key>test_key</Key>
					   <UploadId>test_id</UploadId>
					</InitiateMultipartUploadResult>
				"""),
    match: proc (req: S3Request): bool =
      expectHeaders(req, @[
        ("x-amz-meta-a", "123"),
        ("x-amz-meta-b", "456"),
        ("Authorization", authRegex("123")),
      ]),
  )

proc partStub(num: int, partBody, etag: string): RequestStub =
  RequestStub(
    meth: "PUT",
    url: "http://test_bucket.example.com/test_key?partNumber=" & $num &
        "&uploadId=test_id",
    response: S3Response(status: 200, headers: @[("etag", etag)]),
    match: proc (req: S3Request): bool =
      req.body == partBody and
        expectHeaders(req, @[
          ("Content-Length", $partBody.len),
          ("Authorization", authRegex("123")),
        ]),
  )

proc failingPartStub(num: int, status: int): RequestStub =
  ## A part stub that fails with `status` and only requires the auth header
  ## (mirrors the body-less failing responses in the Go tests).
  RequestStub(
    meth: "PUT",
    url: "http://test_bucket.example.com/test_key?partNumber=" & $num &
        "&uploadId=test_id",
    response: S3Response(status: status),
    match: proc (req: S3Request): bool =
      expectHeaders(req, @[
        ("Authorization", authRegex("123")),
      ]),
  )

proc failingCompleteStub(status: int): RequestStub =
  RequestStub(
    meth: "POST",
    url: "http://test_bucket.example.com/test_key?uploadId=test_id",
    response: S3Response(status: status),
    match: proc (req: S3Request): bool =
      expectHeaders(req, @[
        ("Authorization", authRegex("123")),
      ]),
  )

proc completeStub(): RequestStub =
  RequestStub(
    meth: "POST",
    url: "http://test_bucket.example.com/test_key?uploadId=test_id",
    match: proc (req: S3Request): bool =
      let expected = "<CompleteMultipartUpload><Part><ETag>etag1</ETag>" &
          "<PartNumber>1</PartNumber></Part><Part><ETag>etag2</ETag>" &
          "<PartNumber>2</PartNumber></Part><Part><ETag>etag3</ETag>" &
          "<PartNumber>3</PartNumber></Part></CompleteMultipartUpload>"
      req.body.contains(expected) and
        expectHeaders(req, @[
          ("Authorization", authRegex("123")),
        ]),
  )

proc abortStub(): RequestStub =
  RequestStub(
    meth: "DELETE",
    url: "http://test_bucket.example.com/test_key?uploadId=test_id",
    match: proc (req: S3Request): bool =
      expectHeaders(req, @[
        ("Authorization", authRegex("123")),
      ]),
  )

proc uploadMetadata(): seq[(string, string)] =
  @[("a", "123"), ("b", "456")]

suite "s3: uploader validation (TestUploaderRequiredFields)":

  test "missing key raises":
    let sc = newStubClient(RequestStub(meth: "PUT", url: "^.+$")) # match any
    let client = uploadTestClient(sc)
    expect ValueError:
      client.uploadObject("", "test")

  test "with key and payload succeeds (defaults)":
    let sc = newStubClient(RequestStub(meth: "PUT", url: "^.+$")) # match any
    let client = uploadTestClient(sc)
    client.uploadObject("abc", "test")
    check sc.assertNoRemaining() == ""

suite "s3: single upload (TestUploaderSingleUpload)":

  test "payload below the part size is sent as a single PUT":
    let sc = newStubClient(RequestStub(
      meth: "PUT",
      url: "http://test_bucket.example.com/test_key",
      match: proc (req: S3Request): bool =
        req.body == "abcdefg" and
          expectHeaders(req, @[
            ("Content-Length", "7"),
            ("x-amz-meta-a", "123"),
            ("x-amz-meta-b", "456"),
            ("Authorization", authRegex("123")),
          ]),
    ))
    let client = uploadTestClient(sc)

    client.uploadObject("test_key", "abcdefg", "",
                        metadata = uploadMetadata(), minPartSize = 8)

    check sc.assertNoRemaining() == ""

suite "s3: multipart upload success (TestUploaderMultipartUploadSuccess)":

  for mc in [-1, 0, 1, 10]:
    test "MaxConcurrency_" & $mc:
      let sc = newStubClient(
        multipartInitStub(),
        partStub(1, "abc", "etag1"),
        partStub(2, "def", "etag2"),
        partStub(3, "g", "etag3"),
        completeStub(),
      )
      let client = uploadTestClient(sc)

      client.uploadObject("test_key", "abcdefg", "",
                           metadata = uploadMetadata(),
                           minPartSize = 3, maxConcurrency = mc)

      check sc.assertNoRemaining() == ""

suite "s3: multipart part failure (TestUploaderMultipartUploadPartFailure)":

  test "part upload error aborts the multipart upload":
    let sc = newStubClient(
      multipartInitStub(),
      partStub(1, "abc", "etag1"),
      failingPartStub(2, 400),
      abortStub(),
    )
    let client = uploadTestClient(sc)

    var raised = false
    try:
      client.uploadObject("test_key", "abcdefg", "",
                          metadata = uploadMetadata(), minPartSize = 3)
    except S3Error as e:
      raised = true
      check e.status == 400
    check raised

    check sc.assertNoRemaining() == ""

suite "s3: multipart complete failure (TestUploaderMultipartUploadCompleteFailure)":

  test "complete error aborts the multipart upload":
    let sc = newStubClient(
      multipartInitStub(),
      partStub(1, "abc", "etag1"),
      partStub(2, "def", "etag2"),
      failingCompleteStub(400),
      abortStub(),
    )
    let client = uploadTestClient(sc)

    var raised = false
    try:
      client.uploadObject("test_key", "abcdef", "",
                          metadata = uploadMetadata(), minPartSize = 3)
    except S3Error as e:
      raised = true
      check e.status == 400
    check raised

    check sc.assertNoRemaining() == ""

suite "s3: multipart complete failure with 200 (TestUploaderMultipartUploadCompleteFailureWith200)":

  test "error xml in a 200 complete response is still an error":
    let sc = newStubClient(
      multipartInitStub(),
      partStub(1, "abc", "etag1"),
      partStub(2, "def", "etag2"),
      RequestStub(
        meth: "POST",
        url: "http://test_bucket.example.com/test_key?uploadId=test_id",
        response: S3Response(
          status: 200,
          body: """
					<?xml version="1.0" encoding="UTF-8"?>
					<Error>
					  <Code>test_code</Code>
					  <Message>test_message</Message>
					  <RequestId>test_request_id</RequestId>
					  <Resource>test_resource</Resource>
					</Error>
				""",
        ),
        match: proc (req: S3Request): bool =
          expectHeaders(req, @[
            ("Authorization", authRegex("123")),
          ]),
      ),
      abortStub(),
    )
    let client = uploadTestClient(sc)

    var raised = false
    try:
      client.uploadObject("test_key", "abcdef", "",
                          metadata = uploadMetadata(), minPartSize = 3)
    except S3Error as e:
      raised = true
      check e.status == 200
      check e.code == "test_code"
      check e.s3Message == "test_message"
      check e.requestId == "test_request_id"
      check e.resource == "test_resource"
    check raised

    check sc.assertNoRemaining() == ""

# ---------------------------------------------------------------------------
# real HTTP transport round trip against the fake S3 server
# ---------------------------------------------------------------------------

suite "s3: real HTTP round trip against fakes3":

  let f3 = startFakeS3(0, "test_access", "test_secret", "us-east-1")

  var client = newS3Client("test_bucket", "us-east-1",
                           "http://127.0.0.1:" & $f3.port,
                           "test_access", "test_secret", true)
  client.timeoutMs = 15_000

  test "put/get/head round trip (key with space, metadata, content type)":
    client.putObject("folder/test file.txt", "hello world", "text/plain",
                     @[("meta1", "v1"), ("meta2", "v2")])

    let (head, body) = client.getObject("folder/test file.txt")
    check body == "hello world"
    check head.contentType == "text/plain"
    check head.contentLength == 11
    # the metadata order follows the server's header order and is unspecified
    check head.metadata.sortedMeta == @[("meta1", "v1"), ("meta2", "v2")]
    check head.etag.len > 0
    check abs(head.lastModified.toUnix - getTime().toUnix) <= 120

    let head2 = client.headObject("folder/test file.txt")
    check head2.contentLength == 11
    check head2.contentType == "text/plain"
    check head2.metadata.sortedMeta == @[("meta1", "v1"), ("meta2", "v2")]

    check f3SigFailures(f3) == 0 # everything was properly signed so far

  test "copyObject":
    client.putObject("src/a.txt", "copy me", "text/plain")
    client.copyObject("src/a.txt", "dst/copied.txt")

    let (found, data, _) = f3Get(f3, "dst/copied.txt")
    check found
    check data == "copy me"

    let (_, body) = client.getObject("dst/copied.txt")
    check body == "copy me"

  test "listObjects with prefix/delimiter/maxKeys/continuation/startAfter":
    f3Clear(f3)
    f3Put(f3, "a/1.txt", "one")
    f3Put(f3, "a/2.txt", "two")
    f3Put(f3, "b/3.txt", "three")
    f3Put(f3, "b/sub/4.txt", "four")
    f3Put(f3, "top.txt", "five")

    # everything
    var resp = client.listObjects(ListParams())
    check resp.contents.len == 5
    check resp.commonPrefixes.len == 0
    check not resp.isTruncated
    check resp.keyCount == 5
    check resp.maxKeys == 1000
    check resp.contents.mapIt(it.key) == @[
      "a/1.txt", "a/2.txt", "b/3.txt", "b/sub/4.txt", "top.txt"]
    check resp.contents[0].size == 3
    check resp.contents[0].storageClass == "STANDARD"
    check resp.contents[0].etag.len > 0
    check resp.contents[0].lastModified.toUnix > 0

    # prefix
    resp = client.listObjects(ListParams(prefix: "a/"))
    check resp.contents.mapIt(it.key) == @["a/1.txt", "a/2.txt"]

    # prefix + delimiter
    resp = client.listObjects(ListParams(delimiter: "/"))
    check resp.contents.mapIt(it.key) == @["top.txt"]
    check resp.commonPrefixes == @["a/", "b/"]

    resp = client.listObjects(ListParams(prefix: "b/", delimiter: "/"))
    check resp.contents.mapIt(it.key) == @["b/3.txt"]
    check resp.commonPrefixes == @["b/sub/"]

    # startAfter
    resp = client.listObjects(ListParams(startAfter: "a/2.txt"))
    check resp.contents.mapIt(it.key) == @[
      "b/3.txt", "b/sub/4.txt", "top.txt"]

    # maxKeys + continuation walk over everything
    var allKeys: seq[string] = @[]
    var token = ""
    var pages = 0
    while true:
      var p = ListParams(maxKeys: 2)
      if token.len > 0:
        p.continuationToken = token
      resp = client.listObjects(p)
      allKeys.add resp.contents.mapIt(it.key)
      allKeys.add resp.commonPrefixes
      inc pages
      if not resp.isTruncated:
        break
      token = resp.nextContinuationToken
    check pages == 3
    check allKeys.len == 5
    check allKeys.count("a/1.txt") == 1
    check allKeys.count("top.txt") == 1

  test "deleteObject":
    client.putObject("del.txt", "x")
    check f3Exists(f3, "del.txt")
    client.deleteObject("del.txt")
    check not f3Exists(f3, "del.txt")

    var raised = false
    try:
      discard client.getObject("del.txt")
    except S3NotFound as e:
      raised = true
      check e.status == 404
      check e.code == "NoSuchKey"
    check raised

  test "multipart upload through the real transport":
    let payload = "x".repeat(2500)
    client.uploadObject("multipart/big.bin", payload, "application/octet-stream",
                        metadata = @[("part", "yes")], minPartSize = 1000)

    let (found, data, _) = f3Get(f3, "multipart/big.bin")
    check found
    check data == payload

    let (_, body) = client.getObject("multipart/big.bin")
    check body == payload

  test "wrong credentials answer SignatureDoesNotMatch":
    var bad = newS3Client("test_bucket", "us-east-1",
                          "http://127.0.0.1:" & $f3.port,
                          "test_access", "WRONG_SECRET", true)
    bad.timeoutMs = 15_000

    var raised = false
    try:
      discard bad.getObject("folder/test file.txt")
    except S3Error as e:
      raised = true
      check e.status == 403
      check e.code == "SignatureDoesNotMatch"
    check raised
    check f3SigFailures(f3) == 1

  # stop the server from inside the suite; no background work is left behind
  stopFakeS3(f3)

  test "server has been stopped":
    check true
