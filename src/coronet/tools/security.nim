## Security helpers: hashing, HMAC, random strings, base64url, AES-256-GCM and
## HS256 JWTs.  The wire formats match PocketBase (Go) byte for byte.

import std/[json, random, strutils]
{.push warning[Deprecated]: off.}
from std/md5 import getMD5
{.pop.}
import std/sysrand as stdsysrand
import std/times as stdtimes
import nimcrypto as nc

const
  AlphanumericAlphabet* = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
  B64UrlAlphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
  B64StdAlphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  HexLower = "0123456789abcdef"

type
  JwtError* = object of ValueError

# ---------------------------------------------------------------------------
# small conversion helpers

proc bytesToHex(data: openArray[byte]): string =
  result = newString(data.len * 2)
  var j = 0
  for b in data:
    result[j] = HexLower[int(b shr 4)]
    result[j + 1] = HexLower[int(b and 0x0F'u8)]
    j += 2

proc toByteSeq(s: string): seq[byte] =
  result = newSeq[byte](s.len)
  for i in 0 ..< s.len:
    result[i] = byte(s[i])

proc bytesToString(data: openArray[byte]): string =
  result = newString(data.len)
  for i in 0 ..< data.len:
    result[i] = char(data[i])

proc secureRandomBytes(n: int): seq[byte] =
  if n <= 0:
    return @[]
  result = stdsysrand.urandom(n)

# ---------------------------------------------------------------------------
# random strings

proc randomStringWithAlphabet*(length: int, alphabet: string): string =
  if length <= 0:
    return ""
  if alphabet.len == 0 or alphabet.len > 256:
    raise newException(ValueError, "alphabet must contain between 1 and 256 bytes")

  result = newStringOfCap(length)
  # Rejection sampling keeps the distribution uniform.
  let limit = 256 - (256 mod alphabet.len)
  var buf = newSeq[byte](max(length * 2, 16))
  while result.len < length:
    if not stdsysrand.urandom(buf):
      raise newException(IOError, "failed to obtain cryptographic random bytes")
    for b in buf:
      if int(b) < limit:
        result.add alphabet[int(b) mod alphabet.len]
        if result.len >= length:
          break

proc randomString*(length: int): string =
  randomStringWithAlphabet(length, AlphanumericAlphabet)

proc pseudorandomString*(length: int): string =
  if length <= 0:
    return ""
  result = newStringOfCap(length)
  for _ in 0 ..< length:
    result.add AlphanumericAlphabet[rand(AlphanumericAlphabet.len - 1)]

# ---------------------------------------------------------------------------
# hashes and HMAC

proc sha256*(s: string): string =
  let d = nc.sha256.digest(s)
  bytesToHex(d.data)

proc sha512*(s: string): string =
  let d = nc.sha512.digest(s)
  bytesToHex(d.data)

proc md5*(s: string): string =
  getMD5(s)

proc hmacSha256Raw*(data, key: string): string =
  let d = nc.sha256.hmac(key, data)
  bytesToString(d.data)

proc hmacSha256*(data, key: string): string =
  let d = nc.sha256.hmac(key, data)
  bytesToHex(d.data)

proc equal*(a, b: string): bool =
  ## Constant-time comparison (for equal lengths).
  if a.len != b.len:
    return false
  var diff = 0
  for i in 0 ..< a.len:
    diff = diff or (ord(a[i]) xor ord(b[i]))
  result = diff == 0

# ---------------------------------------------------------------------------
# base64 / base64url

proc b64Index(c: char, alphabet: string): int =
  for i in 0 ..< alphabet.len:
    if alphabet[i] == c:
      return i
  -1

proc b64EncodeWith(s: string, alphabet: string, pad: bool): string =
  let n = s.len
  if n == 0:
    return ""
  var outStr = newStringOfCap(((n + 2) div 3) * 4)
  var i = 0
  while i + 2 < n:
    let v = (uint32(byte(s[i])) shl 16) or
            (uint32(byte(s[i + 1])) shl 8) or
            uint32(byte(s[i + 2]))
    outStr.add alphabet[int((v shr 18) and 63'u32)]
    outStr.add alphabet[int((v shr 12) and 63'u32)]
    outStr.add alphabet[int((v shr 6) and 63'u32)]
    outStr.add alphabet[int(v and 63'u32)]
    i += 3
  let rem = n - i
  if rem == 1:
    let v = uint32(byte(s[i])) shl 16
    outStr.add alphabet[int((v shr 18) and 63'u32)]
    outStr.add alphabet[int((v shr 12) and 63'u32)]
    if pad:
      outStr.add '='
      outStr.add '='
  elif rem == 2:
    let v = (uint32(byte(s[i])) shl 16) or (uint32(byte(s[i + 1])) shl 8)
    outStr.add alphabet[int((v shr 18) and 63'u32)]
    outStr.add alphabet[int((v shr 12) and 63'u32)]
    outStr.add alphabet[int((v shr 6) and 63'u32)]
    if pad:
      outStr.add '='
  result = outStr

proc b64DecodeWith(s: string, alphabet: string, requirePadding = false): string =
  if s.len == 0:
    return ""
  var padCount = 0
  var dataLen = s.len
  while dataLen > 0 and s[dataLen - 1] == '=':
    inc padCount
    dec dataLen
  if padCount > 2:
    raise newException(ValueError, "invalid base64 padding")
  if requirePadding:
    if s.len mod 4 != 0:
      raise newException(ValueError, "invalid base64 padding")
    let needPad = (4 - (dataLen mod 4)) mod 4
    if needPad != padCount:
      raise newException(ValueError, "invalid base64 padding")
  elif padCount > 0:
    if s.len mod 4 != 0:
      raise newException(ValueError, "invalid base64 padding")
    let needPad = (4 - (dataLen mod 4)) mod 4
    if needPad != padCount:
      raise newException(ValueError, "invalid base64 padding")

  let rem = dataLen mod 4
  if rem == 1:
    raise newException(ValueError, "invalid base64 length")

  var outStr = newStringOfCap((dataLen div 4) * 3 + 2)
  var i = 0
  while i + 4 <= dataLen:
    let a = b64Index(s[i], alphabet)
    let b = b64Index(s[i + 1], alphabet)
    let c = b64Index(s[i + 2], alphabet)
    let d = b64Index(s[i + 3], alphabet)
    if a < 0 or b < 0 or c < 0 or d < 0:
      raise newException(ValueError, "invalid base64 character")
    let v = (a shl 18) or (b shl 12) or (c shl 6) or d
    outStr.add char((v shr 16) and 0xFF)
    outStr.add char((v shr 8) and 0xFF)
    outStr.add char(v and 0xFF)
    i += 4
  if rem == 2:
    let a = b64Index(s[i], alphabet)
    let b = b64Index(s[i + 1], alphabet)
    if a < 0 or b < 0:
      raise newException(ValueError, "invalid base64 character")
    outStr.add char(((a shl 2) or (b shr 4)) and 0xFF)
  elif rem == 3:
    let a = b64Index(s[i], alphabet)
    let b = b64Index(s[i + 1], alphabet)
    let c = b64Index(s[i + 2], alphabet)
    if a < 0 or b < 0 or c < 0:
      raise newException(ValueError, "invalid base64 character")
    outStr.add char(((a shl 2) or (b shr 4)) and 0xFF)
    outStr.add char((((b and 0x0F) shl 4) or (c shr 2)) and 0xFF)
  result = outStr

proc base64UrlEncode*(s: string, pad = false): string =
  b64EncodeWith(s, B64UrlAlphabet, pad)

proc base64UrlDecode*(s: string): string =
  b64DecodeWith(s, B64UrlAlphabet, requirePadding = false)

# ---------------------------------------------------------------------------
# AES-256-GCM (nonce(12) || ciphertext || tag(16), std base64)

proc encrypt*(data: string, key: string): string =
  if key.len != 32:
    raise newException(ValueError, "AES-256 key must be exactly 32 bytes")
  let nonceBytes = secureRandomBytes(12)
  var nonce: array[12, byte]
  for i in 0 ..< 12:
    nonce[i] = nonceBytes[i]
  let keyBytes = toByteSeq(key)
  let input = toByteSeq(data)
  var aad: seq[byte] = @[]
  var ctx: nc.GCM[nc.aes256]
  nc.init(ctx, keyBytes, nonce, aad)
  var ct = newSeq[byte](input.len)
  nc.encrypt(ctx, input, ct)
  var tag: array[16, byte]
  nc.getTag(ctx, tag)
  nc.clear(ctx)

  var raw = newStringOfCap(12 + input.len + 16)
  for b in nonce:
    raw.add char(b)
  for b in ct:
    raw.add char(b)
  for b in tag:
    raw.add char(b)
  result = b64EncodeWith(raw, B64StdAlphabet, pad = true)

proc decrypt*(cipherText: string, key: string): string =
  if key.len != 32:
    raise newException(ValueError, "AES-256 key must be exactly 32 bytes")
  if cipherText.len == 0:
    raise newException(ValueError, "empty ciphertext")
  let raw = b64DecodeWith(cipherText, B64StdAlphabet, requirePadding = true)
  if raw.len < 12 + 16:
    raise newException(ValueError, "invalid ciphertext length")

  var nonce: array[12, byte]
  for i in 0 ..< 12:
    nonce[i] = byte(raw[i])
  let ctLen = raw.len - 12 - 16
  var ct = newSeq[byte](ctLen)
  for i in 0 ..< ctLen:
    ct[i] = byte(raw[12 + i])
  var tag: array[16, byte]
  for i in 0 ..< 16:
    tag[i] = byte(raw[12 + ctLen + i])

  let keyBytes = toByteSeq(key)
  var aad: seq[byte] = @[]
  var ctx: nc.GCM[nc.aes256]
  nc.init(ctx, keyBytes, nonce, aad)
  var plain = newSeq[byte](ctLen)
  let ok = nc.decrypt(ctx, ct, plain, tag)
  nc.clear(ctx)
  if not ok:
    raise newException(ValueError, "decryption failed: authentication tag mismatch")
  result = bytesToString(plain)

# ---------------------------------------------------------------------------
# JWT (HS256)

proc splitJwtParts(token: string): tuple[header, payload, signature: string] =
  let p1 = token.find('.')
  if p1 < 0:
    raise newException(JwtError, "malformed token: expected 3 segments")
  let p2 = token.find('.', p1 + 1)
  if p2 < 0:
    raise newException(JwtError, "malformed token: expected 3 segments")
  if token.find('.', p2 + 1) >= 0:
    raise newException(JwtError, "malformed token: expected 3 segments")
  if p1 == 0 or p2 == p1 + 1 or p2 == token.len - 1:
    raise newException(JwtError, "malformed token: empty segment")
  result = (token[0 ..< p1], token[p1 + 1 ..< p2], token[p2 + 1 ..< token.len])

proc decodeJwtSegment(segment, name: string): string =
  try:
    result = base64UrlDecode(segment)
  except ValueError:
    raise newException(JwtError, "malformed token: invalid base64url " & name)

proc parseJwtJsonSegment(segment, name: string): JsonNode =
  let raw = decodeJwtSegment(segment, name)
  try:
    result = parseJson(raw)
  except CatchableError:
    raise newException(JwtError, "malformed token: invalid JSON " & name)
  if result.isNil or result.kind != JObject:
    raise newException(JwtError, "malformed token: " & name & " is not a JSON object")

proc validateJwtHeader(header: JsonNode) =
  if not header.hasKey("alg") or header["alg"].kind != JString:
    raise newException(JwtError, "malformed token: missing alg")
  let alg = header["alg"].getStr()
  if alg != "HS256":
    raise newException(JwtError, "unsupported JWT algorithm: " & alg)

proc parseTimeClaim(claims: JsonNode, name: string): tuple[present: bool, value: float64] =
  if not claims.hasKey(name):
    return (false, 0.0)
  let n = claims[name]
  case n.kind
  of JInt:
    return (true, float64(n.getBiggestInt()))
  of JFloat:
    return (true, n.getFloat())
  else:
    raise newException(JwtError, "invalid " & name & " claim")

proc validateTimeClaims(claims: JsonNode) =
  let now = float64(stdtimes.getTime().toUnix())
  let exp = parseTimeClaim(claims, "exp")
  if exp.present and not (now < exp.value):
    raise newException(JwtError, "token is expired")
  let nbf = parseTimeClaim(claims, "nbf")
  if nbf.present and now < nbf.value:
    raise newException(JwtError, "token is not valid yet")
  let iat = parseTimeClaim(claims, "iat")
  if iat.present and now < iat.value:
    raise newException(JwtError, "token used before issued")

proc newJwt*(payload: JsonNode, signingKey: string, durationSecs: int64): string =
  if payload.isNil or payload.kind != JObject:
    raise newException(ValueError, "JWT payload must be a JSON object")
  var claims = newJObject()
  let exp = stdtimes.getTime().toUnix() + durationSecs
  claims["exp"] = %exp
  for k, v in payload.pairs:
    claims[k] = v

  let headerSeg = base64UrlEncode("""{"alg":"HS256","typ":"JWT"}""")
  let payloadSeg = base64UrlEncode($claims)
  let signingInput = headerSeg & "." & payloadSeg
  let sigSeg = base64UrlEncode(hmacSha256Raw(signingInput, signingKey))
  result = signingInput & "." & sigSeg

proc parseJwt*(token: string, verificationKey: string): JsonNode =
  let parts = splitJwtParts(token)
  let header = parseJwtJsonSegment(parts.header, "header")
  validateJwtHeader(header)
  let claims = parseJwtJsonSegment(parts.payload, "payload")
  let sigBytes = decodeJwtSegment(parts.signature, "signature")
  let signingInput = parts.header & "." & parts.payload
  let expected = hmacSha256Raw(signingInput, verificationKey)
  if not equal(sigBytes, expected):
    raise newException(JwtError, "invalid JWT signature")
  validateTimeClaims(claims)
  result = claims

proc parseUnverifiedJwt*(token: string): JsonNode =
  let parts = splitJwtParts(token)
  let header = parseJwtJsonSegment(parts.header, "header")
  validateJwtHeader(header)
  let claims = parseJwtJsonSegment(parts.payload, "payload")
  discard decodeJwtSegment(parts.signature, "signature")
  validateTimeClaims(claims)
  result = claims
