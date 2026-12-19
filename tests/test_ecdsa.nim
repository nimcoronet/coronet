## Tests for coronet/tools/ecdsa (ES256 / ECDSA P-256 in pure Nim).
##
## Run:
##   nim c -r --hints:off --warnings:off --nimcache:tmp/nc/ecdsa/t tests/test_ecdsa.nim
##
## Vector sources:
## * RFC 6979 appendix A.2.5 (ECDSA, 256-bit prime field): d, Ux, Uy and the
##   (k, r, s) triples for the messages "sample" and "test" with SHA-256.
## * tests/fixtures/ecdsa/: throwaway keys generated for these tests; the
##   expected d/x/y live in p256_expected.txt.

import std/[unittest, strutils, json, os]
import nimcrypto as nc
import coronet/tools/[ecdsa, security]

# --------------------------------------------------------------------- helpers

proc hexToBytes32(h: string): array[32, byte] =
  doAssert h.len == 64
  for i in 0 ..< 32:
    result[i] = byte(parseHexInt(h[i * 2 .. i * 2 + 1]))

proc hexToBytes64(h: string): array[64, byte] =
  doAssert h.len == 128
  for i in 0 ..< 64:
    result[i] = byte(parseHexInt(h[i * 2 .. i * 2 + 1]))

proc toHex(a: openArray[byte]): string =
  for b in a:
    result.add toHex(int(b), 2).toLowerAscii

proc scalarKey(h: string): EcPrivateKey = EcPrivateKey(d: hexToBytes32(h))

const
  nHex = "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551"
  pHex = "ffffffff00000001000000000000000000000000ffffffffffffffffffffffff"
  gXHex = "6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296"
  gYHex = "4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5"

# p - y computed byte-wise with borrow (no bigint needed in the test):
proc fieldNeg(yHex: string): array[32, byte] =
  let y = hexToBytes32(yHex)
  let p = hexToBytes32(pHex)
  var borrow: int = 0
  for i in countdown(31, 0):
    let t = int(p[i]) - int(y[i]) - borrow
    if t < 0:
      result[i] = byte(t + 256)
      borrow = 1
    else:
      result[i] = byte(t)
      borrow = 0
  doAssert borrow == 0

# ------------------------------------------------------- RFC 6979 in the test
##
## Independent reimplementation of the RFC 6979 nonce (HMAC-SHA256) so the
## published k values are checked directly, not only through r and s.

proc hmac32(key, data: openArray[byte]): array[32, byte] =
  let d = nc.sha256.hmac(key, data)
  d.data

proc cmpGeqN(a: array[32, byte]): bool =
  ## a >= n as big-endian integers.
  let n = hexToBytes32(nHex)
  for i in 0 ..< 32:
    if a[i] != n[i]: return a[i] > n[i]
  true

proc modNBe(a: array[32, byte]): array[32, byte] =
  ## a mod n for a < 2^256 (single subtract, 2n > 2^256).
  if cmpGeqN(a):
    let n = hexToBytes32(nHex)
    var borrow: int = 0
    for i in countdown(31, 0):
      let t = int(a[i]) - int(n[i]) - borrow
      if t < 0:
        result[i] = byte(t + 256)
        borrow = 1
      else:
        result[i] = byte(t)
        borrow = 0
  else:
    result = a

proc rfc6979NextKForTest(dBe, hBe: array[32, byte]): array[32, byte] =
  ## Derives the RFC 6979 nonce for int2octets(d) and hash hBe, returning
  ## the first k in [1, n-1] (bits2octets(h) = h mod n as required by the
  ## RFC for qlen = hlen = 256).
  let hModN = modNBe(hBe)
  var k, v: array[32, byte]
  for i in 0 ..< 32:
    v[i] = 0x01'u8
    k[i] = 0x00'u8
  var data: seq[byte] = @[]
  data.add v
  data.add 0x00'u8
  data.add dBe
  data.add hModN
  k = hmac32(k, data)
  v = hmac32(k, v)
  data.setLen(0)
  data.add v
  data.add 0x01'u8
  data.add dBe
  data.add hModN
  k = hmac32(k, data)
  v = hmac32(k, v)
  while true:
    v = hmac32(k, v)
    let kZero = v == hexToBytes32(repeat('0', 64))
    if not kZero and not cmpGeqN(v):
      return v
    data.setLen(0)
    data.add v
    data.add 0x00'u8
    k = hmac32(k, data)
    v = hmac32(k, v)

# ------------------------------------------------------------------- fixtures

const FixturesDir = "tests/fixtures/ecdsa"

proc readExpected(): tuple[d, x, y: string] =
  for line in readFile(joinPath(FixturesDir, "p256_expected.txt")).splitLines():
    if line.startsWith("d="): result.d = line[2 ..^ 1]
    elif line.startsWith("x="): result.x = line[2 ..^ 1]
    elif line.startsWith("y="): result.y = line[2 ..^ 1]
  doAssert result.d.len == 64 and result.x.len == 64 and result.y.len == 64
  result.d = result.d.replace("0x", "")
  result.x = result.x.replace("0x", "")
  result.y = result.y.replace("0x", "")

# ------------------------------------------------------------------------ tests

suite "ecdsa ES256 (P-256)":

  test "RFC 6979 A.2.5: publicKey(d) = Ux, Uy":
    const dHex = "C9AFA9D845BA75166B5C215767B1D6934E50C3DB36E89B127B8A622B120F6721"
    let key = scalarKey(dHex)
    let pub = publicKey(key)
    check toHex(pub.x) == "60fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb6"
    check toHex(pub.y) == "7903fe1008b8bc99a41ae9e95628bc64f2f1b20c2d7e9f5177a3c294d4462299"

  test "RFC 6979 A.2.5: k, r, s for 'sample' and 'test' with SHA-256":
    const dHex = "C9AFA9D845BA75166B5C215767B1D6934E50C3DB36E89B127B8A622B120F6721"
    let key = scalarKey(dHex)
    let dBe = hexToBytes32(dHex)

    # "sample"
    block:
      let h = nc.sha256.digest("sample").data
      let k = rfc6979NextKForTest(dBe, h)
      check toHex(k) ==
        "a6e3c57dd01abe90086538398355dd4c3b17aa873382b0f24d6129493d8aad60"
      let sig = es256Sign(key, "sample")
      check toHex(sig.toOpenArray(0, 31)) ==
        "efd48b2aacb6a8fd1140dd9cd45e81d69d2c877b56aaf991c34d0ea84eaf3716"
      check toHex(sig.toOpenArray(32, 63)) ==
        "f7cb1c942d657c41d436c7a1b6e29f65f3e900dbb9aff4064dc4ab2f843acda8"

    # "test"
    block:
      let h = nc.sha256.digest("test").data
      let k = rfc6979NextKForTest(dBe, h)
      check toHex(k) ==
        "d16b6ae827f17175e040871a1c7ec3500192c4c92677336ec2537acaee0008e0"
      let sig = es256Sign(key, "test")
      check toHex(sig.toOpenArray(0, 31)) ==
        "f1abb023518351cd71d881567b1ea663ed3efcf6c5132b354f28d3b0b7d38367"
      check toHex(sig.toOpenArray(32, 63)) ==
        "019f4113742a2b14bd25926b49c649155f267e60d3814b4c0cc84250e46f0083"

  test "sign/verify round trips over many deterministic keys and messages":
    var checked = 0
    for i in 1 .. 40:
      # derive d deterministically: sha256("ecdsa-test-<i>") reduced mod n
      let dHex = sha256("ecdsa-test-" & $i)
      var dBe = hexToBytes32(dHex)
      dBe = modNBe(dBe)
      if toHex(dBe) == repeat('0', 64):
        continue
      let key = EcPrivateKey(d: dBe)
      let pub = publicKey(key)
      for msg in ["", "a", "hello world", repeat('x', 1000), "msg-" & $i]:
        let sig = es256Sign(key, msg)
        check es256Verify(pub, msg, sig)
        inc checked
        # flip a bit in the message -> reject
        let badMsg = if msg.len >= 2: msg[0 ..^ 2] & "Z"
                     elif msg.len == 1: msg & "Z"
                     else: "x"
        check not es256Verify(pub, badMsg, sig)
        # flip a bit in the signature -> reject
        var badSig = sig
        badSig[10] = badSig[10] xor 0x80'u8
        check not es256Verify(pub, msg, badSig)
    check checked == 200

  test "verify rejects r/s = 0 and r/s = n":
    let key = scalarKey("0000000000000000000000000000000000000000000000000000000000000001")
    let pub = publicKey(key)
    let sig = es256Sign(key, "edge")
    check es256Verify(pub, "edge", sig)
    let nBe = hexToBytes32(nHex)
    let zeroBe = hexToBytes32(repeat('0', 64))

    var sigR0 = sig
    for i in 0 ..< 32: sigR0[i] = zeroBe[i]
    check not es256Verify(pub, "edge", sigR0)

    var sigS0 = sig
    for i in 0 ..< 32: sigS0[32 + i] = zeroBe[i]
    check not es256Verify(pub, "edge", sigS0)

    var sigRn = sig
    for i in 0 ..< 32: sigRn[i] = nBe[i]
    check not es256Verify(pub, "edge", sigRn)

    var sigSn = sig
    for i in 0 ..< 32: sigSn[32 + i] = nBe[i]
    check not es256Verify(pub, "edge", sigSn)

  test "verify rejects public keys that are not curve points":
    let key = scalarKey("0000000000000000000000000000000000000000000000000000000000000002")
    let pub = publicKey(key)
    let sig = es256Sign(key, "point")
    check es256Verify(pub, "point", sig)
    # tampered y: not on the curve anymore
    var bad = pub
    bad.y[0] = bad.y[0] xor 1'u8
    check not es256Verify(bad, "point", sig)
    # coordinates >= p are rejected outright
    var big = pub
    big.x = hexToBytes32(pHex)
    check not es256Verify(big, "point", sig)

  test "PEM fixtures: PKCS#8 and SEC1 parse to the same key":
    let exp = readExpected()
    let k1 = parseEcPrivateKeyPem(readFile(joinPath(FixturesDir, "p256_pkcs8.pem")))
    let k2 = parseEcPrivateKeyPem(readFile(joinPath(FixturesDir, "p256_sec1.pem")))
    check toHex(k1.d) == exp.d
    check toHex(k2.d) == exp.d
    let pub1 = publicKey(k1)
    let pub2 = publicKey(k2)
    check toHex(pub1.x) == exp.x
    check toHex(pub1.y) == exp.y
    check pub1.x == pub2.x and pub1.y == pub2.y
    # sign with one encoding, verify with the other's public key
    let sig = es256Sign(k2, "cross")
    check es256Verify(pub1, "cross", sig)

  test "PEM fixtures: CRLF, whitespace and leading garbage are tolerated":
    let exp = readExpected()
    let pem = readFile(joinPath(FixturesDir, "p256_pkcs8.pem"))
    let mangled = "some leading junk\r\n" & pem.replace("\n", "\r\n") & "\ntrailing noise\n"
    let k = parseEcPrivateKeyPem(mangled)
    check toHex(k.d) == exp.d

  test "PEM fixtures: P-384, RSA, garbage, truncated base64, wrong label raise":
    expect ValueError:
      discard parseEcPrivateKeyPem(readFile(joinPath(FixturesDir, "p384_pkcs8.pem")))
    expect ValueError:
      discard parseEcPrivateKeyPem(readFile(joinPath(FixturesDir, "rsa_pkcs8.pem")))
    expect ValueError:
      discard parseEcPrivateKeyPem("definitely not a pem")
    # truncated base64 body (total length % 4 == 1)
    expect ValueError:
      discard parseEcPrivateKeyPem(
        "-----BEGIN PRIVATE KEY-----\nMIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgC5ZhVIBr1ELgRsWU\nPJbMNXAnhUbp0TsMciz5SEtC4\n-----END PRIVATE KEY-----")
    expect ValueError:
      discard parseEcPrivateKeyPem(
        "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----")
    expect ValueError:
      discard parseEcPrivateKeyPem(
        "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----\n" &
        "-----BEGIN PRIVATE KEY-----\nBBBB\n-----END PRIVATE KEY-----")
    # error message texts match golang-jwt v5 (Apple endpoint parity)
    try:
      discard parseEcPrivateKeyPem(readFile(joinPath(FixturesDir, "p384_pkcs8.pem")))
      fail()
    except ValueError as e:
      check e.msg == "key is invalid."
    try:
      discard parseEcPrivateKeyPem(readFile(joinPath(FixturesDir, "rsa_pkcs8.pem")))
      fail()
    except ValueError as e:
      check e.msg == "key is not a valid ECDSA private key."
    try:
      discard parseEcPrivateKeyPem("garbage")
      fail()
    except ValueError as e:
      check e.msg == "invalid key: Key must be a PEM encoded PKCS1 or PKCS8 key."

  test "group/field edge cases: scalars 1 and n-1":
    # 1*G = G
    let pub1 = publicKey(scalarKey(repeat('0', 63) & "1"))
    check toHex(pub1.x) == gXHex
    check toHex(pub1.y) == gYHex
    # (n-1)*G = -G = (Gx, p - Gy)
    let pubNm1 = publicKey(scalarKey(
      "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632550"))
    check toHex(pubNm1.x) == gXHex
    check pubNm1.y == fieldNeg(gYHex)
    # signing works with the extreme scalars 1 and n-1 and round trips
    for dh in [repeat('0', 63) & "1",
               "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632550"]:
      let key = scalarKey(dh)
      let pub = publicKey(key)
      let sig = es256Sign(key, "edge-" & dh[^1 .. ^1])
      check es256Verify(pub, "edge-" & dh[^1 .. ^1], sig)

  test "out-of-range scalars raise":
    expect ValueError:
      discard publicKey(scalarKey(repeat('0', 64)))       # d = 0
    expect ValueError:
      discard es256Sign(scalarKey(repeat('0', 64)), "x")  # d = 0

  test "signJwtES256 produces the JWS compact shape and a valid signature":
    let pem = readFile(joinPath(FixturesDir, "p256_pkcs8.pem"))
    let key = parseEcPrivateKeyPem(pem)
    let header = %*{"alg": "ES256", "kid": "KEYID12345", "typ": "JWT"}
    let claims = %*{"iss": "TEAMID1234", "sub": "com.example.app",
                    "aud": ["https://appleid.apple.com"], "exp": 1234567, "iat": 1230000}
    let tok = signJwtES256(header, claims, key)
    let parts = tok.split('.')
    check parts.len == 3
    check '=' notin tok
    # header/claims round trip with key order preserved (std/json keeps it)
    let h = parseJson(base64UrlDecode(parts[0]))
    check $h == """{"alg":"ES256","kid":"KEYID12345","typ":"JWT"}"""
    let c = parseJson(base64UrlDecode(parts[1]))
    check $c == """{"iss":"TEAMID1234","sub":"com.example.app","aud":["https://appleid.apple.com"],"exp":1234567,"iat":1230000}"""
    # the signature verifies with the key's public half over the signing input
    let pub = publicKey(key)
    let sigBytes = hexToBytes64(toHex(base64UrlDecode(parts[2])))
    check es256Verify(pub, parts[0] & "." & parts[1], sigBytes)
    # a header with a flipped byte fails
    var badInput = parts[0] & "." & parts[1]
    badInput[3] = 'X'
    check not es256Verify(pub, badInput, sigBytes)

  test "signJwtES256 rejects non-object header/claims":
    let key = scalarKey(repeat('0', 63) & "2")
    expect ValueError:
      discard signJwtES256(%*[1], %*{"a": 1}, key)
    expect ValueError:
      discard signJwtES256(%*{"alg": "ES256"}, %*"claims", key)
