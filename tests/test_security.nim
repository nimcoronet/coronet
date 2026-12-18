import std/[json, strutils, times, unittest]
import nimbase/tools/security as sec

suite "security: random":
  test "randomString uses crypto alphabet and requested length":
    for n in [0, 1, 16, 64]:
      let s = sec.randomString(n)
      check s.len == n
      for c in s:
        check sec.AlphanumericAlphabet.contains(c)

  test "randomString differs between calls":
    check sec.randomString(32) != sec.randomString(32)

  test "randomStringWithAlphabet":
    let s = sec.randomStringWithAlphabet(50, "abc")
    check s.len == 50
    for c in s:
      check c in {'a', 'b', 'c'}
    check sec.randomStringWithAlphabet(0, "abc") == ""
    check sec.randomStringWithAlphabet(10, "x") == "xxxxxxxxxx"
    expect ValueError:
      discard sec.randomStringWithAlphabet(10, "")

  test "pseudorandomString":
    let s = sec.pseudorandomString(40)
    check s.len == 40
    for c in s:
      check sec.AlphanumericAlphabet.contains(c)
    check sec.pseudorandomString(0) == ""

suite "security: hashes and hmac":
  test "sha256 known vectors":
    check sec.sha256("") ==
      "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    check sec.sha256("123") ==
      "a665a45920422f9d417e4867efdc4fb8a04a1f3fff1fa07e998e86f7f7a27ae3"
    check sec.sha256("abc") ==
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

  test "sha512 known vectors":
    check sec.sha512("") ==
      "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce" &
      "47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e"
    check sec.sha512("123") ==
      "3c9909afec25354d551dae21590bb26e38d53f2173b8d3dc3eee4c047e7ab1c1" &
      "eb8b85103e3be7ba613b31bb5c9c36214dc9f14a42fd7a2fdb84856bca5c44c2"

  test "md5 known vectors":
    check sec.md5("") == "d41d8cd98f00b204e9800998ecf8427e"
    check sec.md5("123") == "202cb962ac59075b964b07152d234b70"
    check sec.md5("abc") == "900150983cd24fb0d6963f7d28e17f72"

  test "hmacSha256 PocketBase vectors":
    check sec.hmacSha256(" ", "test") ==
      "9fb4e4a12d50728683a222b4fc466a69ee977332cfcdd6b9ebb44c7121dbd99f"
    check sec.hmacSha256(" ", "test2") ==
      "d792417a504716e22805d940125ec12e68e8cb18fc84674703bd96c59f1e1228"
    check sec.hmacSha256("hello", "test") ==
      "f151ea24bda91a18e89b8bb5793ef324b2a02133cce15a28a719acbd2e58a986"
    check sec.hmacSha256("hello", "test2") ==
      "16436e8dcbf3d7b5b0455573b27e6372699beb5bfe94e6a2a371b14b4ae068f4"

  test "hmacSha256 RFC 4231":
    # Test Case 1
    let key1 = repeat("\x0b", 20)
    check sec.hmacSha256("Hi There", key1) ==
      "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7"
    # Test Case 2
    check sec.hmacSha256("what do ya want for nothing?", "Jefe") ==
      "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"
    # Test Case 3
    let key3 = repeat("\xaa", 20)
    let data3 = repeat("\xdd", 50)
    check sec.hmacSha256(data3, key3) ==
      "773ea91e36800e46854db8ebd09181a72959098b3ef8c122d9635514ced565fe"
    check sec.hmacSha256Raw(data3, key3).len == 32

  test "equal":
    check sec.equal("", "")
    check sec.equal("abc", "abc")
    check not sec.equal("abc", "abd")
    check not sec.equal("abc", "abcd")

suite "security: base64url":
  test "encode/decode without padding":
    check sec.base64UrlEncode("") == ""
    let h = sec.base64UrlEncode(sec.sha256("").toHex())
    check h.len > 0
    # S256Challenge-style known value for empty input
    check sec.base64UrlEncode(sec.hmacSha256Raw("", "x")).len == 43
    check sec.base64UrlEncode("Hello World") == "SGVsbG8gV29ybGQ"
    check sec.base64UrlEncode("Hello World", pad = true) == "SGVsbG8gV29ybGQ="
    check sec.base64UrlDecode("SGVsbG8gV29ybGQ") == "Hello World"
    check sec.base64UrlDecode("SGVsbG8gV29ybGQ=") == "Hello World"

  test "known RFC 4648 base64url vector":
    check sec.base64UrlEncode("f") == "Zg"
    check sec.base64UrlEncode("fo") == "Zm8"
    check sec.base64UrlEncode("foo") == "Zm9v"
    check sec.base64UrlEncode("foob") == "Zm9vYg"
    check sec.base64UrlEncode("fooba") == "Zm9vYmE"
    check sec.base64UrlEncode("foobar") == "Zm9vYmFy"
    check sec.base64UrlDecode("Zg") == "f"
    check sec.base64UrlDecode("Zm8") == "fo"
    check sec.base64UrlDecode("Zm9v") == "foo"
    check sec.base64UrlDecode("Zm9vYg") == "foob"
    check sec.base64UrlDecode("Zm9vYmE") == "fooba"
    check sec.base64UrlDecode("Zm9vYmFy") == "foobar"

  test "url safe alphabet and binary roundtrip":
    let binary = "\x00\x01\xfe\xff\x80hello"
    let enc = sec.base64UrlEncode(binary)
    check sec.base64UrlDecode(enc) == binary
    let allBytes = block:
      var s = newString(256)
      for i in 0 ..< 256:
        s[i] = char(i)
      s
    let enc2 = sec.base64UrlEncode(allBytes, pad = true)
    check sec.base64UrlDecode(enc2) == allBytes
    check sec.base64UrlEncode("\xfb\xff") == "-_8"

  test "invalid base64url":
    expect ValueError:
      discard sec.base64UrlDecode("!!!")
    expect ValueError:
      discard sec.base64UrlDecode("a")
    expect ValueError:
      discard sec.base64UrlDecode("Zg=")
    expect ValueError:
      discard sec.base64UrlDecode("Z=g")

suite "security: AES-256-GCM":
  const key = "abcdabcdabcdabcdabcdabcdabcdabcd"

  test "roundtrip":
    for data in ["", "123", "hello world", "\x00\x01\x02\xff", "unicode: éñ"]:
      let c = sec.encrypt(data, key)
      check c.len > 0
      check c != data
      check sec.decrypt(c, key) == data

  test "random nonce gives different ciphertexts":
    let c1 = sec.encrypt("same data", key)
    let c2 = sec.encrypt("same data", key)
    check c1 != c2
    check sec.decrypt(c1, key) == "same data"
    check sec.decrypt(c2, key) == "same data"

  test "Go compatibility vector":
    check sec.decrypt("8kcEqilvv+YKYcfnSr0aSC54gmnQCsB02SaB8ATlnA==", key) == "123"

  test "invalid key sizes":
    expect ValueError:
      discard sec.encrypt("123", "")
    expect ValueError:
      discard sec.encrypt("123", "test")
    expect ValueError:
      discard sec.decrypt("123", "test")
    expect ValueError:
      discard sec.decrypt("8kcEqilvv+YKYcfnSr0aSC54gmnQCsB02SaB8ATlnA==", "test")

  test "tampered ciphertext/tag rejected":
    let c = sec.encrypt("hello world", key)
    # flip one char in the ciphertext/tag part (last char before padding)
    var tampered = c
    let idx = tampered.len - 3
    tampered[idx] = if tampered[idx] == 'A': 'B' else: 'A'
    expect ValueError:
      discard sec.decrypt(tampered, key)

  test "malformed ciphertext rejected":
    expect ValueError:
      discard sec.decrypt("", key)
    expect ValueError:
      discard sec.decrypt("8kcEqilvvYKYcfnSr0aSC54gmnQCsB02SaB8ATlnA==", key)
    expect ValueError:
      discard sec.decrypt("not base64!!!", key)
    expect ValueError:
      discard sec.decrypt("AAAA", key)
    expect ValueError:
      discard sec.decrypt(sec.encrypt("abc", key), "abcdabcdabcdabcdabcdabcdabcdabcX")

suite "security: JWT":
  const secret = "test"
  const expiredToken =
    "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9." &
    "eyJuYW1lIjoidGVzdCIsImV4cCI6MTUxNjIzOTAyMn0." &
    "xYHirwESfSEW3Cq2BL47CEASvD_p_ps3QCA54XtNktU"
  const noExpToken =
    "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9." &
    "eyJuYW1lIjoidGVzdCJ9." &
    "ml0QsTms3K9wMygTu41ZhKlTyjmW9zHQtoS8FUsCCjU"
  const validFutureToken =
    "eyJ0eXAiOiJKV1QiLCJhbGciOiJIUzI1NiJ9." &
    "eyJuYW1lIjoidGVzdCIsImV4cCI6MjUyNDYwNDQ2MX0." &
    "VIEO73GP5QRQOSfHgQhaqeuYqcx59vL3xlxmFP-fytQ"

  test "newJwt format and roundtrip":
    let payload = %*{"name": "test", "role": "admin"}
    let before = getTime().toUnix()
    let token = sec.newJwt(payload, "my-secret", 60)
    let after = getTime().toUnix()
    let parts = token.split('.')
    check parts.len == 3
    check sec.base64UrlDecode(parts[0]) == """{"alg":"HS256","typ":"JWT"}"""
    check not parts[0].contains('=')
    check not parts[1].contains('=')
    check not parts[2].contains('=')
    let claims = sec.parseJwt(token, "my-secret")
    check claims["name"].getStr() == "test"
    check claims["role"].getStr() == "admin"
    let exp = claims["exp"].getBiggestInt()
    check exp >= before + 60
    check exp <= after + 60
    # wrong key
    expect sec.JwtError:
      discard sec.parseJwt(token, "wrong-secret")

  test "newJwt rejects non-object payload":
    expect ValueError:
      discard sec.newJwt(%"not-an-object", "k", 10)
    expect ValueError:
      discard sec.newJwt(newJArray(), "k", 10)

  test "newJwt payload exp override":
    let token = sec.newJwt(%*{"exp": getTime().toUnix() + 1000}, "k", -10000)
    let claims = sec.parseJwt(token, "k")
    check claims["exp"].getBiggestInt() > getTime().toUnix()

  test "parseJwt Go reference vectors":
    let claims = sec.parseJwt(noExpToken, secret)
    check claims.len == 1
    check claims["name"].getStr() == "test"
    let claims2 = sec.parseJwt(validFutureToken, secret)
    check claims2["name"].getStr() == "test"
    check claims2["exp"].getBiggestInt() == 2524604461
    check sec.parseUnverifiedJwt(noExpToken)["name"].getStr() == "test"
    check sec.parseUnverifiedJwt(validFutureToken)["exp"].getBiggestInt() == 2524604461

  test "expired token rejected":
    expect sec.JwtError:
      discard sec.parseJwt(expiredToken, secret)
    expect sec.JwtError:
      discard sec.parseUnverifiedJwt(expiredToken)

  test "invalid signature rejected":
    let token = sec.newJwt(%*{"name": "x"}, secret, 60)
    var parts = token.split('.')
    var sig = parts[2]
    # alter the FIRST char: the last one carries unused padding bits, so
    # changing it can decode to the same (valid) signature
    if sig[0] == 'A': sig[0] = 'B' else: sig[0] = 'A'
    parts[2] = sig
    let bad = parts.join(".")
    expect sec.JwtError:
      discard sec.parseJwt(bad, secret)
    # malformed signature base64
    expect sec.JwtError:
      discard sec.parseJwt(parts[0] & "." & parts[1] & ".!!!", secret)

  test "alg none and unsupported algs rejected":
    let payloadSeg = sec.base64UrlEncode("""{"name":"test"}""")
    for alg in ["none", "HS512", "RS256", ""]:
      let headerSeg = sec.base64UrlEncode("""{"alg":""" & escapeJson(alg) &
        ""","typ":"JWT"}""")
      let token = headerSeg & "." & payloadSeg & "." & "AAAA"
      expect sec.JwtError:
        discard sec.parseJwt(token, secret)
      expect sec.JwtError:
        discard sec.parseUnverifiedJwt(token)

  test "malformed tokens rejected":
    expect sec.JwtError:
      discard sec.parseJwt("", secret)
    expect sec.JwtError:
      discard sec.parseJwt("abc", secret)
    expect sec.JwtError:
      discard sec.parseJwt("a.b", secret)
    expect sec.JwtError:
      discard sec.parseJwt("a.b.c.d", secret)
    expect sec.JwtError:
      discard sec.parseJwt("..", secret)
    expect sec.JwtError:
      discard sec.parseUnverifiedJwt("a.b")
    # valid b64 but non-object JSON / invalid JSON
    let badPayload = sec.base64UrlEncode("not json")
    let headerSeg = sec.base64UrlEncode("""{"alg":"HS256","typ":"JWT"}""")
    expect sec.JwtError:
      discard sec.parseJwt(headerSeg & "." & badPayload & ".AAAA", secret)
    expect sec.JwtError:
      discard sec.parseUnverifiedJwt(headerSeg & "." & badPayload & ".AAAA")
    let arrayPayload = sec.base64UrlEncode("[]")
    expect sec.JwtError:
      discard sec.parseJwt(headerSeg & "." & arrayPayload & ".AAAA", secret)

  test "nbf and iat claims":
    let now = getTime().toUnix()
    let futureNbf = sec.newJwt(%*{"nbf": now + 3600}, secret, 3600)
    expect sec.JwtError:
      discard sec.parseJwt(futureNbf, secret)
    let futureIat = sec.newJwt(%*{"iat": now + 3600}, secret, 3600)
    expect sec.JwtError:
      discard sec.parseJwt(futureIat, secret)
    let pastClaims = sec.newJwt(%*{"nbf": now - 60, "iat": now - 60}, secret, 3600)
    let parsed = sec.parseJwt(pastClaims, secret)
    check parsed["nbf"].getBiggestInt() == now - 60

  test "exp check has no leeway":
    let now = getTime().toUnix()
    let expired = sec.newJwt(%*{"exp": now}, secret, 0)
    expect sec.JwtError:
      discard sec.parseJwt(expired, secret)

  test "negative duration expires":
    let token = sec.newJwt(%*{"name": "x"}, secret, -10)
    expect sec.JwtError:
      discard sec.parseJwt(token, secret)
