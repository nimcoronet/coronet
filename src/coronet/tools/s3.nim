## Minimal client for any S3 compatible object storage service.
##
## Port of PocketBase's `tools/filesystem/internal/s3blob/s3` package:
## the SigV4 signing (`s3.go`), the AWS URI encoding and the virtual-host vs
## path style URL construction (`s3.go` + `s3_escape_test.go`), the object
## operations (get/head/delete/copy/list) and the single/multipart Uploader
## (`uploader.go`) with PocketBase's default part size and limits.
##
## The client is synchronous on purpose: storage calls run inside synchronous
## request handlers, the same as the SQLite calls.
##
## Error responses (status >= 300) are normalized to `S3Error`
## (with `S3NotFound` for 404/NoSuchKey), mirroring `error.go`.
##
## Dependencies: stdlib + `nimcrypto` (sha256/hmac) only.

import std/[algorithm, httpclient, strutils, times, xmlparser, xmltree]

import nimcrypto as nc

# ---------------------------------------------------------------------------
# constants
# ---------------------------------------------------------------------------

const
  AwsS3ServiceCode* = "s3"
  AwsSignAlgorithm* = "AWS4-HMAC-SHA256"
  AwsTerminationString* = "aws4_request"
  MetadataPrefix* = "x-amz-meta-"
  AwsDateTimeLayout* = "yyyyMMdd'T'HHmmss'Z'"  ## Go: "20060102T150405Z"
  AwsDateLayout* = "yyyyMMdd"                 ## Go: "20060102"
  Rfc1123Layout* = "ddd, dd MMM yyyy HH:mm:ss 'GMT'" ## S3 Last-Modified header

  ## Fallback when `S3Client.timeoutMs` is left at 0.
  S3DefaultTimeoutMs* = 30_000
  ## PocketBase's Uploader defaults (`uploader.go`).
  S3DefaultMaxConcurrency* = 5
  S3DefaultMinPartSize* = 6 shl 20 ## 6 MiB

  GoXmlHeader* = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" ## Go encoding/xml.Header

# ---------------------------------------------------------------------------
# types
# ---------------------------------------------------------------------------

type
  S3Request* = object
    ## A single S3 API request.
    httpMethod*: string                 ## "GET", "HEAD", "PUT", "DELETE", ...
    url*: string                        ## absolute URL as produced by `url`
    headers*: seq[(string, string)]     ## in insertion order; `sign` adds its own
    body*: string                       ## raw bytes

  S3Response* = object
    status*: int                        ## HTTP status code
    headers*: seq[(string, string)]      ## lower-cased names
    body*: string

  S3Transport* = proc (req: S3Request): S3Response {.closure.}
    ## Replaces the real HTTP transport; used by tests to stub responses.

  S3Client* = ref object
    bucket*, region*, endpoint*, accessKey*, secretKey*: string
    usePathStyle*: bool
    timeoutMs*: int                      ## 0 (the default) selects `S3DefaultTimeoutMs`
    transport*: S3Transport              ## nil = real HTTP via std/httpclient

  S3Error* = object of CatchableError    ## parsed from the S3 XML error body
    status*: int
    code*, s3Message*, requestId*, resource*: string
    raw*: string                         ## the unparsed error body (PB's `Raw`)

  S3NotFound* = object of S3Error        ## 404 responses / NoSuchKey

  HeadObjectResponse* = object
    contentType*, contentDisposition*, contentEncoding*, contentLanguage*,
      cacheControl*, contentRange*, etag*: string
    contentLength*: int64
    lastModified*: Time                  ## `default(Time)` when unparsable
    metadata*: seq[(string, string)]     ## from x-amz-meta-* (lower-cased keys)

  CopyObjectResponse* = object
    etag*: string
    lastModified*: Time                  ## `default(Time)` when unparsable

  ListObjectContent* = object
    key*, etag*, storageClass*: string
    size*: int64
    lastModified*: Time

  ListObjectsResponse* = object
    contents*: seq[ListObjectContent]
    commonPrefixes*: seq[string]
    isTruncated*: bool
    nextContinuationToken*: string
    keyCount*, maxKeys*: int

  ListParams* = object
    prefix*, delimiter*, continuationToken*, startAfter*, encodingType*: string
    maxKeys*: int
    fetchOwner*: bool

proc newS3Client*(bucket, region, endpoint, accessKey, secretKey: string,
                  usePathStyle: bool): S3Client =
  ## Creates a new S3 client instance.
  ##
  ## `endpoint` can be with or without the schema (an explicit "http://" is
  ## required for plain HTTP, otherwise HTTPS is assumed).
  S3Client(
    bucket: bucket,
    region: region,
    endpoint: endpoint,
    accessKey: accessKey,
    secretKey: secretKey,
    usePathStyle: usePathStyle,
  )

# ---------------------------------------------------------------------------
# request header helpers
# ---------------------------------------------------------------------------

proc getHeader*(headers: seq[(string, string)], name: string): string =
  ## Returns the first value of the `name` header (case-insensitive).
  let n = name.toLowerAscii
  for (k, v) in headers.items:
    if k.toLowerAscii == n:
      return v
  ""

proc setHeader*(headers: var seq[(string, string)], name, value: string) =
  ## Go `http.Header.Set` equivalent: replaces any existing values of `name`
  ## (case-insensitive) with a single `value`, or appends when not present.
  let n = name.toLowerAscii
  var replaced = false
  var i = 0
  while i < headers.len:
    if headers[i][0].toLowerAscii == n:
      if replaced:
        headers.delete(i)
        continue
      headers[i][1] = value
      replaced = true
    inc i
  if not replaced:
    headers.add (name, value)

# ---------------------------------------------------------------------------
# hashing helpers (nimcrypto)
# ---------------------------------------------------------------------------

proc hexLower*(data: openArray[byte]): string =
  ## Lower-case hex encoding (nimcrypto's `$digest` is upper-case).
  const hexDigits = "0123456789abcdef"
  result = newString(data.len * 2)
  var j = 0
  for b in data:
    result[j] = hexDigits[int(b shr 4)]
    result[j + 1] = hexDigits[int(b and 0x0F'u8)]
    j += 2

proc sha256Hex*(content: string): string =
  ## SHA-256 of `content` as lower-case hex.
  let d = nc.sha256.digest(content)
  hexLower(d.data)

proc hmacSha256Raw*(key: openArray[byte], content: string): seq[byte] =
  ## Raw HMAC-SHA256 (used for the SigV4 signing key derivation).
  let d = nc.sha256.hmac(key, content)
  result = newSeq[byte](d.data.len)
  for i in 0 ..< d.data.len:
    result[i] = d.data[i]

proc toByteSeq(s: string): seq[byte] =
  result = newSeq[byte](s.len)
  for i in 0 ..< s.len:
    result[i] = byte(s[i])

# ---------------------------------------------------------------------------
# AWS S3 URI encoding (s3.go escape/shouldEscape/escapePath/escapeQuery)
# ---------------------------------------------------------------------------

proc shouldEscape*(c: char): bool =
  ## True for every byte except the unreserved characters 'A'-'Z', 'a'-'z',
  ## '0'-'9', '-', '.', '_' and '~' (the AWS UriEncode requirements).
  const unreserved = {'A'..'Z', 'a'..'z', '0'..'9', '-', '.', '_', '~'}
  c notin unreserved

proc escape*(s: string): string =
  ## AWS UriEncode: URI encodes every byte except the unreserved characters;
  ## the space is encoded as "%20" (and not as "+"); the hex digits are
  ## upper-case.
  const upperHex = "0123456789ABCDEF"
  var hexCount = 0
  for c in s:
    if shouldEscape(c):
      inc hexCount
  if hexCount == 0:
    return s
  result = newString(s.len + 2 * hexCount)
  var j = 0
  for c in s:
    if shouldEscape(c):
      result[j] = '%'
      result[j + 1] = upperHex[int(c) shr 4]
      result[j + 2] = upperHex[int(c) and 15]
      j += 3
    else:
      result[j] = c
      inc j

proc escapePath*(path: string): string =
  ## `escape` applied to every "/" separated path segment.
  result = newStringOfCap(path.len)
  var first = true
  for part in path.split('/'):
    if not first:
      result.add '/'
    first = false
    result.add escape(part)

proc escapeQuery*(values: seq[(string, seq[string])]): string =
  ## Canonical query string: keys sorted, every key and value passed through
  ## `escape`, one "key=value" pair per value.
  ##
  ## Mirrors `s3.go` `escapeQuery(url.Values{...})`.
  var order = newSeq[int](values.len)
  for i in 0 ..< values.len:
    order[i] = i
  proc keyAt(a, b: int): int = cmp(values[a][0], values[b][0])
  order.sort do (a, b: int) -> int: keyAt(a, b)
  for idx in order:
    let (key, vals) = values[idx]
    let keyEscaped = escape(key)
    for v in vals:
      if result.len > 0:
        result.add '&'
      result.add keyEscaped
      result.add '='
      result.add escape(v)

# ---------------------------------------------------------------------------
# Go net/url compatible helpers
# ---------------------------------------------------------------------------
#
# `S3.URL` and `sign` rely on Go's `net/url` parsing semantics (which
# characters stay unescaped in which URL component, when RawPath/RawFragment
# is preserved, etc). The small subset below mirrors the Go 1.27 behavior
# exactly so that the produced URLs (and therefore the signatures) are
# byte-identical to the PocketBase client.

type
  GoUrlMode* = enum
    gmPath            ## Go encodePath
    gmPathSegment     ## Go encodePathSegment (used by url.PathEscape)
    gmQueryComponent  ## Go encodeQueryComponent (used by url.QueryEscape)
    gmFragment        ## Go encodeFragment

  GoUrl* = object
    ## The parts of `net/url.URL` that this client cares about.
    ok*: bool           ## false when Go's url.Parse would have errored
    scheme*: string
    host*: string       ## authority host[:port] (userinfo stripped)
    path*: string       ## decoded path
    rawQuery*: string
    rawFragment*: string ## Go RawFragment: only set when the raw fragment is
                         ## not already in its canonical encoding
    opaque*: string     ## set for scheme:"opaque" URLs (path stays "")

proc shouldEscapeGo*(c: char, mode: GoUrlMode): bool =
  ## Go `net/url` `shouldEscape(c, mode)`.
  if (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or
      (c >= '0' and c <= '9'):
    return false
  if c in {'-', '_', '.', '~'}:
    return false
  if c in {'$', '&', '+', ',', '/', ':', ';', '=', '?', '@'}:
    case mode
    of gmPath:
      return c == '?'
    of gmPathSegment:
      return c == '/' or c == ';' or c == ',' or c == '?'
    of gmQueryComponent:
      return true
    of gmFragment:
      return false
  if mode == gmFragment and c in {'!', '(', ')', '*'}:
    return false
  true

proc escapeGo*(s: string, mode: GoUrlMode): string =
  ## Go `net/url` `escape(s, mode)`: space becomes '+' in query components,
  ## everything else is %XX with upper-case hex digits.
  const upperHex = "0123456789ABCDEF"
  var hexCount = 0
  var spaceCount = 0
  for c in s:
    if shouldEscapeGo(c, mode):
      if c == ' ' and mode == gmQueryComponent:
        inc spaceCount
      else:
        inc hexCount
  if spaceCount == 0 and hexCount == 0:
    return s
  result = newString(s.len + 2 * hexCount + spaceCount)
  var j = 0
  for c in s:
    if shouldEscapeGo(c, mode):
      if c == ' ' and mode == gmQueryComponent:
        result[j] = '+'
        inc j
      else:
        result[j] = '%'
        result[j + 1] = upperHex[int(c) shr 4]
        result[j + 2] = upperHex[int(c) and 15]
        j += 3
    else:
      result[j] = c
      inc j

proc goQueryEscape*(s: string): string =
  ## Go `url.QueryEscape`.
  escapeGo(s, gmQueryComponent)

proc goPathEscape*(s: string): string =
  ## Go `url.PathEscape`.
  escapeGo(s, gmPathSegment)

proc unhexDigit(c: char): int =
  case c
  of '0'..'9': ord(c) - ord('0')
  of 'a'..'f': ord(c) - ord('a') + 10
  of 'A'..'F': ord(c) - ord('A') + 10
  else: -1

proc unescapeGo*(s: string, mode: GoUrlMode): tuple[ok: bool, value: string] =
  ## Go `net/url` `unescape(s, mode)`; `ok=false` on invalid %-escapes.
  var n = 0
  var hasPlus = false
  var i = 0
  while i < s.len:
    case s[i]
    of '%':
      inc n
      if i + 2 >= s.len or unhexDigit(s[i + 1]) < 0 or unhexDigit(s[i + 2]) < 0:
        return (false, "")
      i += 3
    of '+':
      if mode == gmQueryComponent:
        hasPlus = true
      inc i
    else:
      inc i
  if n == 0 and not hasPlus:
    return (true, s)
  result = (true, newString(s.len - 2 * n))
  var j = 0
  i = 0
  while i < s.len:
    case s[i]
    of '%':
      result[1][j] = char((unhexDigit(s[i + 1]) shl 4) or unhexDigit(s[i + 2]))
      inc j
      i += 3
    of '+':
      result[1][j] = if mode == gmQueryComponent: ' ' else: '+'
      inc j
      inc i
    else:
      result[1][j] = s[i]
      inc j
      inc i

proc parseGoQuery*(rawQuery: string): seq[(string, seq[string])] =
  ## Go `url.ParseQuery` equivalent (as used by `req.URL.Query()`):
  ## splits on "&", skips pairs containing ";", empty pairs and pairs with
  ## invalid %-escapes, and unescapes keys/values with '+' decoded as space.
  var q = rawQuery
  while q.len > 0:
    var pair = q
    let amp = q.find('&')
    if amp >= 0:
      pair = q[0 ..< amp]
      q = q[amp + 1 .. ^1]
    else:
      q = ""
    if pair.contains(';') or pair.len == 0:
      continue
    var key = pair
    var value = ""
    let eq = pair.find('=')
    if eq >= 0:
      key = pair[0 ..< eq]
      value = pair[eq + 1 .. ^1]
    let (keyOk, keyDec) = unescapeGo(key, gmQueryComponent)
    if not keyOk:
      continue
    let (valOk, valDec) = unescapeGo(value, gmQueryComponent)
    if not valOk:
      continue
    var found = false
    for entry in result.mitems:
      if entry[0] == keyDec:
        entry[1].add valDec
        found = true
        break
    if not found:
      result.add (keyDec, @[valDec])

proc parseGoUrl*(s: string): GoUrl =
  ## The `net/url` `Parse` subset used by `url` and `sign`.
  ##
  ## On `ok=false` the caller keeps the raw string (mirroring `s3.go`'s
  ## "truly rare case, keep the path as it is").
  for c in s:
    if ord(c) < 0x20 or ord(c) == 0x7f:
      return GoUrl(ok: false)

  # cut off the fragment (everything after the first '#')
  var base = s
  var frag = ""
  let hashIdx = s.find('#')
  if hashIdx >= 0:
    base = s[0 ..< hashIdx]
    frag = s[hashIdx + 1 .. ^1]

  # getScheme
  var scheme = ""
  var rest = base
  block getscheme:
    var i = 0
    while i < base.len:
      let c = base[i]
      if (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z'):
        discard
      elif (c >= '0' and c <= '9') or c == '+' or c == '-' or c == '.':
        if i == 0:
          break getscheme # no valid scheme can start with a digit
      elif c == ':':
        if i == 0:
          return GoUrl(ok: false) # Go: "missing protocol scheme"
        scheme = base[0 ..< i]
        rest = base[i + 1 .. ^1]
        break getscheme
      else:
        break getscheme # no valid scheme
      inc i
  scheme = scheme.toLowerAscii

  # query (cut at the first '?'; a trailing lone '?' just sets ForceQuery)
  var rawQuery = ""
  if rest.endsWith("?") and rest.count('?') == 1:
    rest = rest[0 ..< ^1]
  else:
    let qi = rest.find('?')
    if qi >= 0:
      rawQuery = rest[qi + 1 .. ^1]
      rest = rest[0 ..< qi]

  var path = ""
  var host = ""
  var opaque = ""
  if not rest.startsWith("/"):
    if scheme.len > 0:
      # rootless path with a scheme is treated as opaque (u.Path stays "")
      opaque = rest
    else:
      # relative reference: the first segment cannot contain a colon
      var seg = rest
      let si = rest.find('/')
      if si >= 0:
        seg = rest[0 ..< si]
      if seg.contains(':'):
        return GoUrl(ok: false)
  else:
    # authority component
    if rest.startsWith("//") and (scheme.len > 0 or not rest.startsWith("///")):
      var authority = rest[2 .. ^1]
      rest = ""
      let si = authority.find('/')
      if si >= 0:
        rest = authority[si .. ^1]
        authority = authority[0 ..< si]
      # strip userinfo (everything before the last '@')
      let ai = authority.rfind('@')
      if ai >= 0:
        authority = authority[ai + 1 .. ^1]
      host = authority
    # fall through to the path handling below

  if opaque.len == 0:
    let (pathOk, pathDec) = unescapeGo(rest, gmPath)
    if not pathOk:
      return GoUrl(ok: false)
    path = pathDec

  # RawFragment is only kept when the raw fragment is not already in its
  # canonical encoding (Go `URL.setFragment`)
  var rawFragment = ""
  if frag.len > 0:
    let (fragOk, fragDec) = unescapeGo(frag, gmFragment)
    if not fragOk:
      return GoUrl(ok: false)
    if escapeGo(fragDec, gmFragment) != frag:
      rawFragment = frag

  GoUrl(
    ok: true,
    scheme: scheme,
    host: host,
    path: path,
    rawQuery: rawQuery,
    rawFragment: rawFragment,
    opaque: opaque,
  )

# ---------------------------------------------------------------------------
# URL construction (s3.go URL)
# ---------------------------------------------------------------------------

proc url*(c: S3Client, path: string): string =
  ## Constructs an S3 request URL for `path` (a key, optionally with a query
  ## and/or fragment) based on the current configuration.
  ##
  ## The path is URI escaped with the AWS UriEncode rules; query params and
  ## fragments are kept as they are (they are escaped later if necessary by
  ## the HTTP client). Virtual-host or path style addressing follows
  ## `usePathStyle`.
  var scheme = "https"
  var endpoint = c.endpoint.strip(false, true, {'/'})
  if endpoint.startsWith("https://"):
    endpoint = endpoint["https://".len .. ^1]
  elif endpoint.startsWith("http://"):
    endpoint = endpoint["http://".len .. ^1]
    scheme = "http"

  var p = path
  let parsed = parseGoUrl(path)
  if parsed.ok:
    # to prevent double escaping we first parse/unescape it
    p = escapePath(parsed.path)
    if parsed.rawQuery.len > 0:
      p.add "?" & parsed.rawQuery
    if parsed.rawFragment.len > 0:
      p.add "#" & parsed.rawFragment
  # else: truly rare case, keep the path as it is

  p = p.strip(true, false, {'/'})

  if c.usePathStyle:
    result = scheme & "://" & endpoint & "/" & c.bucket & "/" & p
  else:
    result = scheme & "://" & c.bucket & "." & endpoint & "/" & p

# ---------------------------------------------------------------------------
# SigV4 signing (s3.go sign)
# ---------------------------------------------------------------------------

proc normalizeHeaderValue(v: string): string =
  ## Trims leading/trailing spaces and converts sequential spaces to a
  ## single space (Go: `strings.ReplaceAll(strings.TrimSpace(v), "  ", " ")`).
  result = v.strip.replace("  ", " ")

proc canonicalAndSignedHeaders*(headers: seq[(string, string)]): tuple[
    canonical, signed: string] =
  ## Builds the canonical headers block (one "name:value\n" line per header,
  ## sorted) and the "; " joined signed headers list.
  ##
  ## Only "host", "content-type" and "x-amz-*" headers are signed; for
  ## duplicate names the last occurrence wins (Go http.Header map semantics).
  var signed: seq[tuple[k, v: string]] = @[]
  for (name, value) in headers.items:
    let k = name.toLowerAscii
    if k != "host" and k != "content-type" and not k.startsWith("x-amz-"):
      continue
    var updated = false
    for i in 0 ..< signed.len:
      if signed[i].k == k:
        signed[i].v = normalizeHeaderValue(value)
        updated = true
        break
    if not updated:
      signed.add (k, normalizeHeaderValue(value))
  signed.sort do (a, b: tuple[k, v: string]) -> int: system.cmp(a.k, b.k)

  for i, s in signed:
    result.canonical.add s.k & ":" & s.v & "\n"
    if i > 0:
      result.signed.add ';'
    result.signed.add s.k

proc sign*(c: S3Client, req: var S3Request, now: Time) =
  ## Signs `req` per AWS Signature v4 (mutating its headers).
  ##
  ## `now` is used only when the request has no valid `x-amz-date` header,
  ## which the tests use to freeze the clock.
  ##
  ## Mirrors `s3.go` `sign` byte for byte, including the UNSIGNED-PAYLOAD
  ## fallback and the explicit `accept-encoding` (kept to avoid transparent
  ## decompression and Content-Length zeroing by some HTTP clients).
  if getHeader(req.headers, "accept-encoding").len == 0:
    req.headers.add ("accept-encoding", "identity")

  if getHeader(req.headers, "x-amz-content-sha256").len == 0:
    req.headers.add ("x-amz-content-sha256", "UNSIGNED-PAYLOAD")

  var reqDateTime = now
  var haveDateTime = false
  let dateHeader = getHeader(req.headers, "x-amz-date")
  if dateHeader.len > 0:
    try:
      reqDateTime = parse(dateHeader, AwsDateTimeLayout, utc()).toTime
      haveDateTime = true
    except CatchableError:
      discard
  if not haveDateTime:
    reqDateTime = now
    setHeader(req.headers, "x-amz-date",
              format(now.utc, AwsDateTimeLayout))

  let parsed = parseGoUrl(req.url)
  setHeader(req.headers, "host", parsed.host)

  let date = format(reqDateTime.utc, AwsDateLayout)
  let dateTime = format(reqDateTime.utc, AwsDateTimeLayout)

  # 1. create the canonical request
  let (canonicalHeaders, signedHeaders) = canonicalAndSignedHeaders(req.headers)
  let canonicalParts = [
    req.httpMethod,
    escapePath(parsed.path),
    escapeQuery(parseGoQuery(parsed.rawQuery)),
    canonicalHeaders,
    signedHeaders,
    getHeader(req.headers, "x-amz-content-sha256"),
  ]

  # 2. hash the canonical request
  let hashedCanonicalRequest = sha256Hex(canonicalParts.join("\n"))

  # 3. create the string to sign
  let scope = date & "/" & c.region & "/" & AwsS3ServiceCode & "/" &
      AwsTerminationString
  let stringToSign = AwsSignAlgorithm & "\n" & dateTime & "\n" & scope & "\n" &
      hashedCanonicalRequest

  # 4. derive the signing key
  let dateKey = hmacSha256Raw(toByteSeq("AWS4" & c.secretKey), date)
  let dateRegionKey = hmacSha256Raw(dateKey, c.region)
  let dateRegionServiceKey = hmacSha256Raw(dateRegionKey, AwsS3ServiceCode)
  let signingKey = hmacSha256Raw(dateRegionServiceKey, AwsTerminationString)
  let signature = hexLower(hmacSha256Raw(signingKey, stringToSign))

  # 5. add the signature to the request
  setHeader(req.headers, "authorization",
            AwsSignAlgorithm & " Credential=" & c.accessKey & "/" & scope &
            ", SignedHeaders=" & signedHeaders & ", Signature=" & signature)

# ---------------------------------------------------------------------------
# XML helpers
# ---------------------------------------------------------------------------

proc parseXmlRoot*(body: string): XmlNode =
  ## Parses an XML document, returning nil on any error.
  if body.len == 0:
    return nil
  try:
    result = parseXml(body)
  except CatchableError:
    result = nil

proc childText*(root: XmlNode, name: string): string =
  ## The inner text of `root`'s first `name` child ("" when missing).
  if root.isNil:
    return ""
  let ch = root.child(name)
  if ch.isNil:
    return ""
  ch.innerText

proc xmlEscapeText*(s: string): string =
  ## Escapes "&", "<" and ">" for use in generated XML text nodes.
  result = s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")

# ---------------------------------------------------------------------------
# errors (error.go)
# ---------------------------------------------------------------------------

proc s3ErrorMsg(status: int, code, message, raw: string): string =
  result = $status & " "
  if code.len > 0:
    result.add code
  else:
    result.add "S3ResponseError"
  if message.len > 0:
    result.add ": " & message
  if raw.len > 0:
    result.add "\n(RAW: " & raw & ")"

proc newS3Error*(status: int, code = "", message = "", requestId = "",
                 resource = "", raw = ""): ref S3Error =
  ## Builds an `S3Error` with the same `msg` format as Go's
  ## `ResponseError.Error()`.
  result = newException(S3Error, s3ErrorMsg(status, code, message, raw))
  result.status = status
  result.code = code
  result.s3Message = message
  result.requestId = requestId
  result.resource = resource
  result.raw = raw

proc parseS3ErrorBody*(status: int, rawBody: string): ref S3Error =
  ## Parses an S3 XML error body (the Go `xml.Unmarshal` into
  ## `ResponseError`); unparsable bodies keep the raw form only.
  result = newS3Error(status, "", "", "", "", rawBody)
  if rawBody.len > 0:
    let root = parseXmlRoot(rawBody)
    if not root.isNil and root.kind == xnElement and root.tag == "Error":
      result.code = childText(root, "Code")
      result.s3Message = childText(root, "Message")
      result.requestId = childText(root, "RequestId")
      result.resource = childText(root, "Resource")
      result.msg = s3ErrorMsg(status, result.code, result.s3Message, rawBody)

proc raiseS3ErrorFromResponse*(resp: S3Response) =
  ## Raises `S3NotFound` for 404/NoSuchKey responses and `S3Error` for
  ## everything else with status >= 300.
  var err = parseS3ErrorBody(resp.status, resp.body)
  if resp.status == 404 or err.code == "NoSuchKey":
    var e = newException(S3NotFound, err.msg)
    e.status = err.status
    e.code = err.code
    e.s3Message = err.s3Message
    e.requestId = err.requestId
    e.resource = err.resource
    e.raw = err.raw
    raise e
  raise err

# ---------------------------------------------------------------------------
# sending
# ---------------------------------------------------------------------------

proc toHttpMethod(m: string): HttpMethod =
  case m.toUpperAscii
  of "GET": HttpGet
  of "HEAD": HttpHead
  of "POST": HttpPost
  of "PUT": HttpPut
  of "DELETE": HttpDelete
  of "PATCH": HttpPatch
  of "OPTIONS": HttpOptions
  of "TRACE": HttpTrace
  of "CONNECT": HttpConnect
  else:
    raise newException(ValueError, "Invalid HTTP method name: " & m)

proc realHttpSend(c: S3Client, req: S3Request): S3Response =
  ## Sends `req` through the real `std/httpclient` transport.
  let timeout = if c.timeoutMs > 0: c.timeoutMs else: S3DefaultTimeoutMs
  let client = newHttpClient(timeout = timeout, maxRedirects = 10)
  defer: client.close()
  let headers = newHttpHeaders()
  for (k, v) in req.headers.items:
    headers[k] = v
  let resp = client.request(req.url, toHttpMethod(req.httpMethod),
                            req.body, headers)
  result.status =
    try:
      resp.status[0 .. 2].parseInt
    except CatchableError:
      0
  for (k, v) in resp.headers.pairs:
    result.headers.add (k.toLowerAscii, v)
  if resp.status.startsWith("204"):
    result.body = ""
  else:
    result.body = resp.body

proc signAndSend*(c: S3Client, req: S3Request): S3Response =
  ## Signs the provided request per AWS Signature v4 and sends it.
  ##
  ## All responses with status >= 300 are normalized to `S3Error`
  ## (`S3NotFound` for 404/NoSuchKey). Transport level failures (timeouts,
  ## DNS errors, ...) propagate as their original exception types.
  var r = req
  c.sign(r, getTime())
  if not c.transport.isNil:
    result = c.transport(r)
  else:
    result = realHttpSend(c, r)
  if result.status >= 300:
    raiseS3ErrorFromResponse(result)

# ---------------------------------------------------------------------------
# response header parsing (head_object.go HeadObjectResponse.load)
# ---------------------------------------------------------------------------

proc parseRfc1123Time(s: string): Time =
  try:
    result = parse(s, Rfc1123Layout, utc()).toTime
  except CatchableError:
    result = default(Time)

proc parseS3XmlTime(s: string): Time =
  ## Parses an RFC3339-ish timestamp as produced by S3 XML responses
  ## ("2025-01-01T01:02:03.123Z"); `default(Time)` on failure.
  const baseLayout = "yyyy-MM-dd'T'HH:mm:ss"
  const baseLen = 19 ## len("2025-01-01T01:02:03"), the fixed-width date part
  if s.len < baseLen:
    return default(Time)
  try:
    result = parse(s[0 ..< baseLen], baseLayout, utc()).toTime
  except CatchableError:
    return default(Time)
  var rest = s[baseLen .. ^1]
  if rest.len > 0 and rest[0] == '.':
    var i = 1
    var nanos = 0'i64
    var scale = 100_000_000'i64 # nanoseconds per fractional digit
    while i < rest.len and rest[i] in {'0'..'9'}:
      if scale >= 1:
        nanos += (int64(ord(rest[i]) - ord('0'))) * scale
      scale = scale div 10
      inc i
    rest = rest[i .. ^1]
    if nanos != 0:
      result = result + initDuration(nanoseconds = nanos)
  if rest.len == 1 and (rest[0] == 'Z' or rest[0] == 'z'):
    return
  if rest.len == 0:
    return # no zone info: treat as UTC (S3 always sends "Z")
  result = default(Time) # unsupported zone offset

proc extractMetadata*(headers: seq[(string, string)]): seq[(string, string)] =
  ## Extracts the "x-amz-meta-*" headers; the keys are lower-cased and
  ## without the prefix. For duplicate names the first value wins.
  var seen: seq[string] = @[]
  for (k, v) in headers.items:
    let lk = k.toLowerAscii
    if not lk.startsWith(MetadataPrefix) or v.len == 0:
      continue
    let metaKey = lk[MetadataPrefix.len .. ^1]
    if seen.contains(metaKey):
      continue
    seen.add metaKey
    result.add (metaKey, v)

proc loadHead*(resp: S3Response): HeadObjectResponse =
  ## Parses a GET/HEAD object response into a `HeadObjectResponse`
  ## (the Go `HeadObjectResponse.load`).
  result.lastModified = parseRfc1123Time(getHeader(resp.headers, "last-modified"))
  result.cacheControl = getHeader(resp.headers, "cache-control")
  result.contentDisposition = getHeader(resp.headers, "content-disposition")
  result.contentEncoding = getHeader(resp.headers, "content-encoding")
  result.contentLanguage = getHeader(resp.headers, "content-language")
  result.contentType = getHeader(resp.headers, "content-type")
  result.contentRange = getHeader(resp.headers, "content-range")
  result.etag = getHeader(resp.headers, "etag")
  let lenStr = getHeader(resp.headers, "content-length")
  result.contentLength =
    try:
      int64(lenStr.parseInt)
    except CatchableError:
      0'i64
  result.metadata = extractMetadata(resp.headers)

# ---------------------------------------------------------------------------
# object operations
# ---------------------------------------------------------------------------

proc getObject*(c: S3Client, key: string,
                rangeHeader = ""): tuple[head: HeadObjectResponse,
    body: string] =
  ## Retrieves a single object by its key.
  ##
  ## When `rangeHeader` is non-empty (e.g. `"bytes=0-99"`), it is sent as the
  ## HTTP `Range` header so compatible servers answer `206 Partial Content`.
  ##
  ## Raises `S3NotFound` (a subclass of `S3Error`) when the key doesn't exist.
  var req = S3Request(
    httpMethod: "GET",
    url: c.url(key),
  )
  if rangeHeader.len > 0:
    setHeader(req.headers, "range", rangeHeader)
  let resp = c.signAndSend(req)
  (loadHead(resp), resp.body)

proc headObject*(c: S3Client, key: string): HeadObjectResponse =
  ## Sends a HEAD request for a single object to check its existence and to
  ## retrieve its metadata.
  var req = S3Request(
    httpMethod: "HEAD",
    url: c.url(key),
  )
  let resp = c.signAndSend(req)
  loadHead(resp)

proc deleteObject*(c: S3Client, key: string) =
  ## Deletes a single object by its key.
  var req = S3Request(
    httpMethod: "DELETE",
    url: c.url(key),
  )
  discard c.signAndSend(req)

proc copyObjectResult*(c: S3Client, srcKey, dstKey: string): CopyObjectResponse =
  ## Copies a single object from `srcKey` to `dstKey` (both keys are expected
  ## to be within the same bucket) and returns the parsed
  ## `CopyObjectResult` response.
  var req = S3Request(
    httpMethod: "PUT",
    url: c.url(dstKey),
  )
  # per the doc the header value must be URL-encoded
  setHeader(req.headers, "x-amz-copy-source",
            goPathEscape(c.bucket & "/" & srcKey.strip(true, false, {'/'})))
  let resp = c.signAndSend(req)
  let root = parseXmlRoot(resp.body)
  if root.isNil or root.kind != xnElement or root.tag != "CopyObjectResult":
    raise newException(ValueError,
                      "failed to parse CopyObjectResult response")
  result.etag = childText(root, "ETag")
  result.lastModified = parseS3XmlTime(childText(root, "LastModified"))

proc copyObject*(c: S3Client, srcKey, dstKey: string) =
  ## Copies a single object from `srcKey` to `dstKey` (both keys are expected
  ## to be within the same bucket).
  discard copyObjectResult(c, srcKey, dstKey)

# ---------------------------------------------------------------------------
# list objects (list_objects.go)
# ---------------------------------------------------------------------------

proc encode*(params: ListParams): string =
  ## Encodes the list parameters in a properly formatted query string
  ## (Go `url.Values.Encode` semantics: keys sorted, url.QueryEscape values).
  type KV = tuple[k, v: string]
  var pairs: seq[KV] = @[]
  pairs.add ("list-type", "2")
  if params.continuationToken.len > 0:
    pairs.add ("continuation-token", params.continuationToken)
  if params.delimiter.len > 0:
    pairs.add ("delimiter", params.delimiter)
  if params.prefix.len > 0:
    pairs.add ("prefix", params.prefix)
  if params.encodingType.len > 0:
    pairs.add ("encoding-type", params.encodingType)
  if params.fetchOwner:
    pairs.add ("fetch-owner", "true")
  if params.maxKeys > 0:
    pairs.add ("max-keys", $params.maxKeys)
  if params.startAfter.len > 0:
    pairs.add ("start-after", params.startAfter)
  pairs.sort do (a, b: KV) -> int: system.cmp(a.k, b.k)
  for i, p in pairs:
    if i > 0:
      result.add '&'
    result.add goQueryEscape(p.k)
    result.add '='
    result.add goQueryEscape(p.v)

proc listObjects*(c: S3Client, params: ListParams): ListObjectsResponse =
  ## Retrieves a paginated objects list (ListObjectsV2).
  var req = S3Request(
    httpMethod: "GET",
    url: c.url("?" & params.encode),
  )
  let resp = c.signAndSend(req)
  let root = parseXmlRoot(resp.body)
  if root.isNil or root.kind != xnElement or root.tag != "ListBucketResult":
    raise newException(ValueError,
                      "failed to parse ListBucketResult response")

  proc intField(name: string): int =
    try:
      childText(root, name).parseInt
    except CatchableError:
      0

  result.keyCount = intField("KeyCount")
  result.maxKeys = intField("MaxKeys")
  result.isTruncated = childText(root, "IsTruncated").toLowerAscii == "true"
  result.nextContinuationToken = childText(root, "NextContinuationToken")
  for ch in root.items:
    if ch.kind != xnElement:
      continue
    case ch.tag
    of "Contents":
      var content: ListObjectContent
      content.key = childText(ch, "Key")
      content.etag = childText(ch, "ETag")
      content.storageClass = childText(ch, "StorageClass")
      content.lastModified = parseS3XmlTime(childText(ch, "LastModified"))
      let sizeStr = childText(ch, "Size")
      content.size =
        try:
          int64(sizeStr.parseInt)
        except CatchableError:
          0'i64
      result.contents.add content
    of "CommonPrefixes":
      result.commonPrefixes.add childText(ch, "Prefix")
    else:
      discard

# ---------------------------------------------------------------------------
# uploader (uploader.go)
# ---------------------------------------------------------------------------

type MPPart = object
  etag: string
  partNumber: int

proc uploadSingle(c: S3Client, key, payload, contentType: string,
                  metadata: seq[(string, string)]) =
  var req = S3Request(
    httpMethod: "PUT",
    url: c.url(key),
    body: payload,
  )
  setHeader(req.headers, "content-length", $payload.len)
  for (k, v) in metadata.items:
    setHeader(req.headers, MetadataPrefix & k, v)
  if contentType.len > 0:
    setHeader(req.headers, "content-type", contentType)
  discard c.signAndSend(req)

proc multipartInit(c: S3Client, key, contentType: string,
                   metadata: seq[(string, string)]): string =
  var req = S3Request(
    httpMethod: "POST",
    url: c.url(key & "?uploads"),
  )
  for (k, v) in metadata.items:
    setHeader(req.headers, MetadataPrefix & k, v)
  if contentType.len > 0:
    setHeader(req.headers, "content-type", contentType)
  let resp = c.signAndSend(req)
  let root = parseXmlRoot(resp.body)
  if root.isNil or root.kind != xnElement or
      root.tag != "InitiateMultipartUploadResult":
    raise newException(ValueError,
                      "failed to parse InitiateMultipartUploadResult response")
  childText(root, "UploadId")

proc multipartAbort(c: S3Client, key, uploadId: string) =
  var req = S3Request(
    httpMethod: "DELETE",
    url: c.url(key & "?" & goQueryEscape("uploadId") & "=" &
        goQueryEscape(uploadId)),
  )
  discard c.signAndSend(req)

proc uploadPart(c: S3Client, key, uploadId: string, partNumber: int,
                partData: string): MPPart =
  var req = S3Request(
    httpMethod: "PUT",
    url: c.url(key & "?" & goQueryEscape("partNumber") & "=" &
        $partNumber & "&" & goQueryEscape("uploadId") & "=" &
        goQueryEscape(uploadId)),
    body: partData,
  )
  setHeader(req.headers, "content-length", $partData.len)
  let resp = c.signAndSend(req)
  MPPart(etag: getHeader(resp.headers, "etag"), partNumber: partNumber)

proc multipartComplete(c: S3Client, key, uploadId: string,
                       parts: seq[MPPart]) =
  var sorted = parts
  # the list of parts must be sorted in ascending order
  sorted.sort do (a, b: MPPart) -> int: system.cmp(a.partNumber, b.partNumber)

  var body = GoXmlHeader & "<CompleteMultipartUpload>"
  for p in sorted:
    body.add "<Part><ETag>" & xmlEscapeText(p.etag) & "</ETag><PartNumber>" &
        $p.partNumber & "</PartNumber></Part>"
  body.add "</CompleteMultipartUpload>"

  var req = S3Request(
    httpMethod: "POST",
    url: c.url(key & "?" & goQueryEscape("uploadId") & "=" &
        goQueryEscape(uploadId)),
    body: body,
  )
  let resp = c.signAndSend(req)
  # we don't need the body but because S3 chunks processing can fail with 200
  # we need to check for an error response
  if resp.body.len > 0:
    let err = parseS3ErrorBody(resp.status, resp.body)
    if err.code.len > 0 or err.s3Message.len > 0 or err.requestId.len > 0 or
        err.resource.len > 0:
      raise err

proc uploadObject*(c: S3Client, key, payload: string, contentType = "",
                   metadata: openArray[(string, string)] = @[],
                   minPartSize = S3DefaultMinPartSize,
                   maxConcurrency = S3DefaultMaxConcurrency) =
  ## Handles the upload of a single S3 object (the Go `Uploader.Upload`).
  ##
  ## If the payload size is less than `minPartSize` a single PUT is sent,
  ## otherwise a chunked/multipart upload (init, parts, complete) is
  ## performed, aborting the multipart upload on any failure.
  ##
  ## `maxConcurrency` is accepted for API parity with the Go Uploader; the
  ## parts are uploaded sequentially (the wire behavior is identical).
  if key.len == 0:
    raise newException(ValueError, "Uploader.Key is required")
  let mps = if minPartSize <= 0: S3DefaultMinPartSize else: minPartSize
  let _ = maxConcurrency # normalized for parity; parts are uploaded in order
  var meta: seq[(string, string)] = @[]
  for (k, v) in metadata.items:
    meta.add (k, v)

  if payload.len < mps:
    uploadSingle(c, key, payload, contentType, meta)
    return

  let uploadId = multipartInit(c, key, contentType, meta)
  try:
    var parts: seq[MPPart] = @[]
    var i = 0
    var partNumber = 1
    while i < payload.len:
      let chunkEnd = min(i + mps, payload.len)
      parts.add uploadPart(c, key, uploadId, partNumber,
                            payload[i ..< chunkEnd])
      i = chunkEnd
      inc partNumber
    multipartComplete(c, key, uploadId, parts)
  except CatchableError as uploadErr:
    # ensure that the upload is always aborted to allow cleanup
    try:
      multipartAbort(c, key, uploadId)
    except CatchableError:
      discard
    raise uploadErr

proc putObject*(c: S3Client, key, content: string, contentType = "",
                metadata: openArray[(string, string)] = []) =
  ## Uploads `content` to `key` via the Uploader (a single PUT below the
  ## default part size, a multipart upload above it).
  uploadObject(c, key, content, contentType, metadata)
