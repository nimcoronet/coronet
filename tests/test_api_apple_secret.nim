## Tests for POST /api/settings/apple/generate-client-secret.
##
## Run:
##   nim c -r --hints:off --warnings:off --nimcache:tmp/nc/ecdsa/a tests/test_api_apple_secret.nim
##
## Response texts/codes were captured from the reference PocketBase v0.43.1
## binary (see tmp/prompts/ecdsa.md); the fixture keys are throwaway keys
## generated for these tests (tests/fixtures/ecdsa/).

import std/[unittest, os, json, strutils, times]
import coronet/core/[types, app, collections, collections_db, records, tokens]
import coronet/apis/[server, settings as settingsApi]
import coronet/tools/[ecdsa, security]

proc authMiddleware(app: App): proc (e: RequestEvent) {.closure.} =
  result = proc (e: RequestEvent) =
    let tok = e.bearerToken()
    if tok.len > 0:
      let rec = findRecordByToken(app, tok, TokenTypeAuth)
      if not rec.isNil: e.auth = rec
    e.next()

proc newTestApp(): App =
  let dir = "tmp/test_api_apple_secret"
  removeDir(dir)
  result = newApp(AppConfig(dataDir: dir))
  result.bootstrap()
  result.router.bindMw(Middleware[RequestEvent](
    id: "testLoadAuthToken", priority: -1020, fn: authMiddleware(result)))
  let api = result.router.group("/api")
  result.bindSettingsApi(api)

proc makeSuperuser(app: App, email = "admin@example.com"): Record =
  let c = app.findCollection(CollectionNameSuperusers)
  let r = newRecord(c)
  r.set(FieldNameEmail, newJString(email))
  r.setPassword("1234567890")
  saveRecord(app, r)
  r

proc makeRegularUser(app: App, email = "user@example.com"): Record =
  let c = app.findCollection("users")
  let r = newRecord(c)
  r.set(FieldNameEmail, newJString(email))
  r.setPassword("1234567890")
  saveRecord(app, r)
  r

proc request(app: App, httpMethod = "", url = "", token = "", body = "",
             headers: seq[(string, string)] = @[]): Response =
  var hs = headers
  if token.len > 0:
    hs.add(("Authorization", "Bearer " & token))
  testRequest(app, httpMethod, url, body, hs)

proc parseBody(res: Response): JsonNode =
  parseJson(res.body)

const FixturesDir = "tests/fixtures/ecdsa"

let p256Pem = readFile(joinPath(FixturesDir, "p256_pkcs8.pem"))
let p384Pem = readFile(joinPath(FixturesDir, "p384_pkcs8.pem"))
let rsaPem = readFile(joinPath(FixturesDir, "rsa_pkcs8.pem"))
let p256Key = parseEcPrivateKeyPem(p256Pem)
let p256Pub = publicKey(p256Key)

proc validBody(pem: string, duration = 600): string =
  $(%*{"clientId": "com.example.app", "teamId": "TEAMID1234",
       "keyId": "KEYID12345", "privateKey": pem, "duration": duration})

proc toHexStr(s: string): string =
  for c in s:
    result.add toHex(int(byte(c)), 2)

suite "settings API: apple generate-client-secret":

  var app: App
  var suToken: string
  var userToken: string

  setup:
    app = newTestApp()
    let su = makeSuperuser(app)
    suToken = newAuthToken(app, su)
    let userRec = makeRegularUser(app)
    userToken = newAuthToken(app, userRec)

  teardown:
    app.close()
    removeDir("tmp/test_api_apple_secret")

  test "auth guards: guest 401, regular user 403":
    var res = request(app, "POST", "/api/settings/apple/generate-client-secret",
      "", validBody(p256Pem))
    check res.status == 401
    var body = parseBody(res)
    check body["message"].str == "The request requires valid record authorization token."
    check body["data"].kind == JObject and body["data"].len == 0

    res = request(app, "POST", "/api/settings/apple/generate-client-secret",
      userToken, validBody(p256Pem))
    check res.status == 403
    body = parseBody(res)
    check body["message"].str == "The authorized record is not allowed to perform this action."

  test "unparseable body":
    var res = request(app, "POST", "/api/settings/apple/generate-client-secret",
      suToken, "{")
    check res.status == 400
    var body = parseBody(res)
    check body["message"].str == "An error occurred while loading the submitted data."
    check body["data"].kind == JObject and body["data"].len == 0

    # wrong JSON types fail the whole bind, like Go's BindBody
    res = request(app, "POST", "/api/settings/apple/generate-client-secret",
      suToken, """{"clientId": 5, "teamId": "TEAMID1234", "keyId": "KEYID12345", "privateKey": "x", "duration": 1}""")
    check res.status == 400
    check parseBody(res)["message"].str == "An error occurred while loading the submitted data."

    res = request(app, "POST", "/api/settings/apple/generate-client-secret",
      suToken, """{"clientId": "a", "teamId": "TEAMID1234", "keyId": "KEYID12345", "privateKey": "x", "duration": "5"}""")
    check res.status == 400
    check parseBody(res)["message"].str == "An error occurred while loading the submitted data."

    res = request(app, "POST", "/api/settings/apple/generate-client-secret",
      suToken, """{"clientId": "a", "teamId": "TEAMID1234", "keyId": "KEYID12345", "privateKey": "x", "duration": 1.5}""")
    check res.status == 400
    check parseBody(res)["message"].str == "An error occurred while loading the submitted data."

  test "empty json body: all five fields required":
    let res = request(app, "POST", "/api/settings/apple/generate-client-secret",
      suToken, "{}")
    check res.status == 400
    let body = parseBody(res)
    check body["message"].str == "Invalid client secret data."
    check body["data"].len == 5
    for field in ["clientId", "teamId", "keyId", "privateKey", "duration"]:
      check body["data"][field]["code"].str == "validation_required"
      check body["data"][field]["message"].str == "Cannot be blank."
    # Go marshals the errors map with sorted keys
    check res.body.find("\"clientId\"") < res.body.find("\"duration\"")
    check res.body.find("\"duration\"") < res.body.find("\"keyId\"")
    check res.body.find("\"keyId\"") < res.body.find("\"privateKey\"")
    check res.body.find("\"privateKey\"") < res.body.find("\"teamId\"")

  test "invalid data: exact ozzo codes and messages":
    let res = request(app, "POST", "/api/settings/apple/generate-client-secret",
      suToken, """{"clientId": "", "teamId": "123456789", "keyId": "123456789", "privateKey": "invalid", "duration": -1}""")
    check res.status == 400
    let body = parseBody(res)
    check body["message"].str == "Invalid client secret data."
    check body["data"]["clientId"]["code"].str == "validation_required"
    check body["data"]["teamId"]["code"].str == "validation_length_invalid"
    check body["data"]["teamId"]["message"].str == "The length must be exactly 10."
    check body["data"]["teamId"]["params"]["max"].getInt == 10
    check body["data"]["teamId"]["params"]["min"].getInt == 10
    check body["data"]["keyId"]["code"].str == "validation_length_invalid"
    check body["data"]["privateKey"]["code"].str == "validation_match_invalid"
    check body["data"]["privateKey"]["message"].str == "Must be in a valid format."
    check body["data"]["duration"]["code"].str == "validation_min_greater_equal_than_required"
    check body["data"]["duration"]["message"].str == "Must be no less than 1."
    check body["data"]["duration"]["params"]["threshold"].getInt == 1
    # only the failing fields are reported
    check body["data"].len == 5

  test "teamId/keyId longer than 10 chars and duration max":
    var res = request(app, "POST", "/api/settings/apple/generate-client-secret",
      suToken, """{"clientId": "a", "teamId": "12345678901", "keyId": "KEYID12345", "privateKey": "x", "duration": 15777000}""")
    check res.status == 400
    var body = parseBody(res)
    check body["data"].len == 2
    check body["data"]["teamId"]["code"].str == "validation_length_invalid"
    check body["data"]["privateKey"]["code"].str == "validation_match_invalid"

    res = request(app, "POST", "/api/settings/apple/generate-client-secret",
      suToken, """{"clientId": "a", "teamId": "TEAMID1234", "keyId": "KEYID12345", "privateKey": "x", "duration": 15777001}""")
    check res.status == 400
    body = parseBody(res)
    check body["data"]["duration"]["code"].str == "validation_max_less_equal_than_required"
    check body["data"]["duration"]["message"].str == "Must be no greater than 15777000."
    check body["data"]["duration"]["params"]["threshold"].getInt == 15777000

    # duration = 0 counts as blank (Go zero value)
    res = request(app, "POST", "/api/settings/apple/generate-client-secret",
      suToken, """{"clientId": "a", "teamId": "TEAMID1234", "keyId": "KEYID12345", "privateKey": "x", "duration": 0}""")
    check res.status == 400
    body = parseBody(res)
    check body["data"]["duration"]["code"].str == "validation_required"

    # null duration is blank too
    res = request(app, "POST", "/api/settings/apple/generate-client-secret",
      suToken, """{"clientId": "a", "teamId": "TEAMID1234", "keyId": "KEYID12345", "privateKey": "x", "duration": null}""")
    check res.status == 400
    check parseBody(res)["data"]["duration"]["code"].str == "validation_required"

  test "keys that pass the regex but fail to parse":
    # P-384 key: parses in Go as an EC key, then golang-jwt rejects the curve
    var res = request(app, "POST", "/api/settings/apple/generate-client-secret",
      suToken, validBody(p384Pem))
    check res.status == 400
    var body = parseBody(res)
    check body["message"].str == "Failed to generate client secret. Raw error: \nkey is invalid."
    check body["data"].kind == JObject and body["data"].len == 0

    # RSA key: golang-jwt's type-assert failure text
    res = request(app, "POST", "/api/settings/apple/generate-client-secret",
      suToken, validBody(rsaPem))
    check res.status == 400
    body = parseBody(res)
    check body["message"].str ==
      "Failed to generate client secret. Raw error: \nkey is not a valid ECDSA private key."

    # valid base64 structure but invalid base64 chars: pem.Decode fails
    res = request(app, "POST", "/api/settings/apple/generate-client-secret",
      suToken, validBody("-----BEGIN PRIVATE KEY-----\nnot base64!!\n-----END PRIVATE KEY-----"))
    check res.status == 400
    body = parseBody(res)
    check body["message"].str ==
      "Failed to generate client secret. Raw error: \ninvalid key: Key must be a PEM encoded PKCS1 or PKCS8 key."

  test "success: JWT shape, claims order and signature":
    let before = getTime().toUnix()
    let res = request(app, "POST", "/api/settings/apple/generate-client-secret",
      suToken, validBody(p256Pem, 15777000))
    let after = getTime().toUnix()
    check res.status == 200
    let body = parseBody(res)
    check body.hasKey("secret")
    let tok = body["secret"].str

    let parts = tok.split('.')
    check parts.len == 3
    check '=' notin tok

    # header: alg, kid, typ in this exact order
    let headerJson = parseJson(base64UrlDecode(parts[0]))
    check $headerJson == """{"alg":"ES256","kid":"KEYID12345","typ":"JWT"}"""

    # claims: golang-jwt v5 RegisteredClaims struct order with aud as an array
    let claims = parseJson(base64UrlDecode(parts[1]))
    check claims["iss"].str == "TEAMID1234"
    check claims["sub"].str == "com.example.app"
    check claims["aud"].kind == JArray
    check claims["aud"].len == 1
    check claims["aud"][0].str == "https://appleid.apple.com"
    let iat = claims["iat"].getInt
    let exp = claims["exp"].getInt
    check iat in before .. after
    check exp == iat + 15777000
    let expectedOrder = %*{"iss": "TEAMID1234", "sub": "com.example.app",
                            "aud": ["https://appleid.apple.com"],
                            "exp": exp, "iat": iat}
    check $claims == $expectedOrder

    # the signature is a real ES256 signature over the signing input
    let sigHex = toHexStr(base64UrlDecode(parts[2]))
    var sigBytes: array[64, byte]
    doAssert sigHex.len == 128
    for i in 0 ..< 64:
      sigBytes[i] = byte(parseHexInt(sigHex[i * 2 .. i * 2 + 1]))
    check es256Verify(p256Pub, parts[0] & "." & parts[1], sigBytes)
    # tampering with the signing input breaks it
    check not es256Verify(p256Pub, "x" & parts[0] & "." & parts[1], sigBytes)

  test "success: minimal duration 1":
    let res = request(app, "POST", "/api/settings/apple/generate-client-secret",
      suToken, validBody(p256Pem, 1))
    check res.status == 200
    let claims = parseJson(base64UrlDecode(parseBody(res)["secret"].str.split('.')[1]))
    check claims["exp"].getInt - claims["iat"].getInt == 1

  test "form bodies bind like Go's form decoder":
    # urlencoded form: duration arrives as a string and is converted
    let form = "clientId=com.example.app&teamId=TEAMID1234&keyId=KEYID12345" &
      "&privateKey=" & p256Pem.replace("\n", "%0A").replace("+", "%2B") &
      "&duration=60"
    let res = request(app, "POST", "/api/settings/apple/generate-client-secret",
      suToken, form, @[("Content-Type", "application/x-www-form-urlencoded")])
    check res.status == 200
    check parseBody(res).hasKey("secret")

    # a non-numeric duration in a form still fails the bind
    let badForm = "clientId=a&teamId=TEAMID1234&keyId=KEYID12345" &
      "&privateKey=x&duration=abc"
    let res2 = request(app, "POST", "/api/settings/apple/generate-client-secret",
      suToken, badForm, @[("Content-Type", "application/x-www-form-urlencoded")])
    check res2.status == 400
    check parseBody(res2)["message"].str == "An error occurred while loading the submitted data."

