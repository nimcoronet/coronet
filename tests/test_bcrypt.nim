import std/[strutils, unittest]
import coronet/tools/bcrypt

suite "bcrypt":
  test "OpenBSD $2a$ known vectors":
    check bcryptVerify("U*U",
      "$2a$05$CCCCCCCCCCCCCCCCCCCCC.E5YPO9kmyuRGyh0XouQYb4YMJKvyOeW")
    check bcryptVerify("",
      "$2a$06$DCq7YPn5Rq63x1Lad4cll.TV4S6ytwfsfvkgY8jIucDrjc8deX1s.")
    check bcryptVerify("abcdefghijklmnopqrstuvwxyz",
      "$2a$10$fVH8e28OQRj9tqiDXs1e1uxpsjN0c7II7YPKXua2NAKYvM6iQk7dq")

  test "wrong password is rejected":
    check not bcryptVerify("password",
      "$2a$10$N9qo8uLOickgx2ZMRZoMyeIjZAgcfl7p92ldGxad68LJZdL17lhWy")
    check not bcryptVerify("U*V",
      "$2a$05$CCCCCCCCCCCCCCCCCCCCC.E5YPO9kmyuRGyh0XouQYb4YMJKvyOeW")
    check not bcryptVerify("",
      "$2a$06$DCq7YPn5Rq63x1Lad4cll.TV4S6ytwfsfvkgY8jIucDrjc8deX1s.x")

  test "python bcrypt generated $2a$ and $2b$ vectors":
    check bcryptVerify("password",
      "$2a$04$wIlT4103YYJufJ0waTWaJ.ZWnESTZoYfwMu5usphJfvO6246nJ2TC")
    check not bcryptVerify("Password",
      "$2a$04$wIlT4103YYJufJ0waTWaJ.ZWnESTZoYfwMu5usphJfvO6246nJ2TC")
    check bcryptVerify("abcdefghijklmnopqrstuvwxyz",
      "$2a$04$okJSQHL9q.ldsXaAuben5OBUY3nAblSQ/k3burx/ugEzsm8IeVrmu")
    check bcryptVerify("correct horse battery staple",
      "$2b$04$KZLry6OvRwL3S2xz29kEguAKi0lbE4Sq6hN4MwchffFdkFktKknGa")
    check not bcryptVerify("correct horse battery stapler",
      "$2b$04$KZLry6OvRwL3S2xz29kEguAKi0lbE4Sq6hN4MwchffFdkFktKknGa")

  test "accepts $2y$ prefix variants":
    let body = "04$2Y5oMUcj35Q6Aq1GVbBzHOyQFyONHCV2I4FhWe73oGcguMjIWGITO"
    let h2a = "$2a$" & body
    let h2b = "$2b$" & body
    let h2y = "$2y$" & body
    check bcryptVerify("correct horse battery staple", h2a)
    check bcryptVerify("correct horse battery staple", h2b)
    check bcryptVerify("correct horse battery staple", h2y)
    check not bcryptVerify("wrong", h2y)

  test "hash format and roundtrip":
    let h = bcryptHash("secret", cost = 4)
    check h.len == 60
    check h.startsWith("$2a$04$")
    check bcryptVerify("secret", h)
    check not bcryptVerify("secreT", h)
    check not bcryptVerify("", h)
    # prefix $2b$/$2y$ accepted on same body
    check bcryptVerify("secret", "$2b$" & h[4 .. ^1])
    check bcryptVerify("secret", "$2y$" & h[4 .. ^1])
    # random salts produce different hashes
    let h2 = bcryptHash("secret", cost = 4)
    check h2 != h
    check bcryptVerify("secret", h2)

  test "empty password and unicode password roundtrip":
    let h = bcryptHash("", cost = 4)
    check bcryptVerify("", h)
    check not bcryptVerify("x", h)
    let hu = bcryptHash("pässwörd-日本語", cost = 4)
    check bcryptVerify("pässwörd-日本語", hu)
    check not bcryptVerify("pässwörd-日本", hu)

  test "password is truncated at 72 bytes":
    let p72 = repeat('a', 72)
    let p73 = repeat('a', 73)
    let p71 = repeat('a', 71)
    let h = bcryptHash(p73, cost = 4)
    check bcryptVerify(p72, h)
    check bcryptVerify(p73, h)
    check not bcryptVerify(p71, h)
    let h72 = bcryptHash(p72, cost = 4)
    check bcryptVerify(p73, h72)
    # python bcrypt generated hash for 72-byte password
    const python72Hash =
      "$2b$04$KIKRX/G1q0sPaRfbUq2zNuXBmpXGu6.woIg9I26OY2qD.De0zd7CK"
    check bcryptVerify(p72, python72Hash)
    check bcryptVerify(p73, python72Hash)
    check bcryptVerify(repeat('a', 100), python72Hash)
    check not bcryptVerify(p71, python72Hash)

  test "default and low cost handling":
    # cost below 4 defaults to 10
    let h = bcryptHash("x", cost = 3)
    check h.len == 60
    check h.startsWith("$2a$10$")
    check bcryptVerify("x", h)
    expect ValueError:
      discard bcryptHash("x", cost = 32)

  test "malformed hashes return false":
    for bad in [
      "",
      "not-a-bcrypt-hash",
      "$2a$04$short",
      "$1a$04$KZLry6OvRwL3S2xz29kEguAKi0lbE4Sq6hN4MwchffFdkFktKknGa",
      "$2z$04$KZLry6OvRwL3S2xz29kEguAKi0lbE4Sq6hN4MwchffFdkFktKknGa",
      "$2a$03$KZLry6OvRwL3S2xz29kEguAKi0lbE4Sq6hN4MwchffFdkFktKknGa",
      "$2a$32$KZLry6OvRwL3S2xz29kEguAKi0lbE4Sq6hN4MwchffFdkFktKknGa",
      "$2a$xx$KZLry6OvRwL3S2xz29kEguAKi0lbE4Sq6hN4MwchffFdkFktKknGa",
      "$2a$04$KZLry6OvRwL3S2xz29kEguAKi0lbE4Sq6hN4MwchffFdkFktKknG=",
      "$2a$04$INVALID!RwL3S2xz29kEguAKi0lbE4Sq6hN4MwchffFdkFktKknGa",
      "$2a$04$KZLry6OvRwL3S2xz29kEguAKi0lbE4Sq6hN4MwchffFdkFktKknGaX",
    ]:
      check not bcryptVerify("password", bad)

  test "tampering hash body returns false":
    let h = bcryptHash("secret", cost = 4)
    var tampered = h
    let idx = tampered.len - 2
    tampered[idx] = if tampered[idx] == 'A': 'B' else: 'A'
    check not bcryptVerify("secret", tampered)
    var tamperedSalt = h
    tamperedSalt[10] = if tamperedSalt[10] == 'A': 'B' else: 'A'
    check not bcryptVerify("secret", tamperedSalt)
