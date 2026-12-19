import std/[unittest, os, json, strutils]
import coronet/core/[types, app, collections, collections_db, records, mails]
import coronet/tools/[security]

proc newTestApp(): App =
  let dir = "tmp/test_mails"
  removeDir(dir)
  result = newApp(AppConfig(dataDir: dir))
  result.bootstrap()

proc makeUser(app: App, email = "user@example.com",
              name = "Alicia"): Record =
  let c = app.findCollection("users")
  let r = newRecord(c)
  r.set("email", newJString(email))
  r.set("name", newJString(name))
  r.setPassword("1234567890")
  saveRecord(app, r)
  r

suite "mails":
  var app: App
  var captured: seq[MailMessage]

  setup:
    app = newTestApp()
    captured = @[]
    mailTransport = proc (a: App, m: MailMessage) =
      captured.add(m)

  teardown:
    mailTransport = nil
    app.close()
    removeDir("tmp/test_mails")

  test "verification email default template, link and placeholders":
    let user = makeUser(app, name = "Alice")
    var hookCount = 0
    var hookToken = ""
    discard app.onMailerRecordVerificationSend.bindFn(proc (e: MailerRecordEvent) =
      inc hookCount
      hookToken = e.meta["token"].getStr
      check e.record.id == user.id
      e.next())

    sendRecordVerification(app, user)

    check hookCount == 1
    check hookToken.len > 0
    check captured.len == 1
    let msg = captured[0]
    check msg.to.len == 1
    check msg.to[0][1] == "user@example.com"
    check msg.fromName == "Support"
    check msg.fromAddress == "support@example.com"
    check msg.subject == "Verify your Acme email"
    check "<!DOCTYPE html" in msg.html
    check "/_/#/auth/confirm-verification/" & hookToken in msg.html
    check "http://localhost:8090" in msg.html
    let claims = parseUnverifiedJwt(hookToken)
    check claims["type"].getStr == TokenTypeVerification
    check claims["id"].getStr == user.id
    check claims["email"].getStr == "user@example.com"

  test "custom template placeholders and record HTML escaping":
    var c = app.findCollection("users")
    c.authOptions["verificationTemplate"]["subject"] = newJString("Hi {APP_NAME} {RECORD:name}")
    c.authOptions["verificationTemplate"]["body"] =
      newJString("<p>{RECORD:name}|{RECORD:email}|{TOKEN}|{APP_URL}</p>")
    saveCollection(app, c)
    var user = makeUser(app, name = "A & B <tag> \"x\"")
    user = findRecordById(app, "users", user.id)

    var token = ""
    discard app.onMailerRecordVerificationSend.bindFn(proc (e: MailerRecordEvent) =
      token = e.meta["token"].getStr
      e.next())
    sendRecordVerification(app, user)

    check captured.len == 1
    let msg = captured[0]
    check msg.subject == "Hi Acme A &amp; B &lt;tag&gt; &#34;x&#34;"
    check "A &amp; B &lt;tag&gt; &#34;x&#34;" in msg.html
    check "|user@example.com|" in msg.html
    check "|" & token & "|" in msg.html
    check "|http://localhost:8090</p>" in msg.html

  test "password reset email and installer superuser guard":
    let user = makeUser(app)
    var metaToken = ""
    discard app.onMailerRecordPasswordResetSend.bindFn(proc (e: MailerRecordEvent) =
      metaToken = e.meta["token"].getStr
      e.next())
    sendRecordPasswordReset(app, user)
    check captured.len == 1
    check captured[0].subject == "Reset your Acme password"
    check "/_/#/auth/confirm-password-reset/" & metaToken in captured[0].html
    let claims = parseUnverifiedJwt(metaToken)
    check claims["type"].getStr == TokenTypePasswordReset
    check claims["email"].getStr == "user@example.com"

    let suColl = app.findCollection(CollectionNameSuperusers)
    let installer = newRecord(suColl)
    installer.set("email", newJString("__pbinstaller@example.com"))
    installer.setPassword("1234567890")
    saveRecord(app, installer)
    expect(ValueError):
      sendRecordPasswordReset(app, installer)
    check captured.len == 1

  test "email change email target and meta":
    let user = makeUser(app)
    var meta: JsonNode = nil
    discard app.onMailerRecordEmailChangeSend.bindFn(proc (e: MailerRecordEvent) =
      meta = e.meta
      e.next())
    sendRecordChangeEmail(app, user, "new@example.com")
    check captured.len == 1
    check captured[0].to[0][1] == "new@example.com"
    check captured[0].subject == "Confirm your Acme new email address"
    check captured[0].html.contains("/_/#/auth/confirm-email-change/" & meta["token"].getStr)
    check meta["newEmail"].getStr == "new@example.com"
    let claims = parseUnverifiedJwt(meta["token"].getStr)
    check claims["type"].getStr == TokenTypeEmailChange
    check claims["newEmail"].getStr == "new@example.com"

  test "OTP email and sentTo update":
    let user = makeUser(app)
    let otpColl = app.findCollection(CollectionNameOTPs)
    let otp = newRecord(otpColl)
    otp.set("collectionRef", newJString(user.collection.id))
    otp.set("recordRef", newJString(user.id))
    otp.setPassword("12345678")
    saveRecord(app, otp)

    var meta: JsonNode = nil
    discard app.onMailerRecordOTPSend.bindFn(proc (e: MailerRecordEvent) =
      meta = e.meta
      e.next())
    sendRecordOTP(app, user, otp.id, "12345678")
    check captured.len == 1
    check captured[0].subject == "OTP for Acme"
    check "<strong>12345678</strong>" in captured[0].html
    check meta["otpId"].getStr == otp.id
    check meta["password"].getStr == "12345678"
    let reloaded = findRecordById(app, CollectionNameOTPs, otp.id)
    check reloaded.getString("sentTo") == user.email()

  test "OTP hook interception skips send and sentTo update":
    let user = makeUser(app)
    let otpColl = app.findCollection(CollectionNameOTPs)
    let otp = newRecord(otpColl)
    otp.set("collectionRef", newJString(user.collection.id))
    otp.set("recordRef", newJString(user.id))
    otp.setPassword("12345678")
    saveRecord(app, otp)

    discard app.onMailerRecordOTPSend.bindFn(proc (e: MailerRecordEvent) =
      discard)
    sendRecordOTP(app, user, otp.id, "12345678")
    check captured.len == 0
    let reloaded = findRecordById(app, CollectionNameOTPs, otp.id)
    check reloaded.getString("sentTo") == ""

  test "auth alert escapes alert info":
    let user = makeUser(app)
    sendRecordAuthAlert(app, user, "127.0.0.1 - <script>alert(1)</script>")
    check captured.len == 1
    check captured[0].subject == "Login from a new location"
    check "&lt;script&gt;alert(1)&lt;/script&gt;" in captured[0].html
    check "<script>" notin captured[0].html

  test "sendMail triggers onMailerSend hook and can be swallowed":
    var calls = 0
    discard app.onMailerSend.bindFn(proc (e: MailerEvent) =
      inc calls
      e.message.subject = "changed"
      e.message.to = @[("", "a@b.com")]
      e.next())
    var msg = MailMessage(fromName: "A", fromAddress: "a@example.com",
                          subject: "orig", html: "<p>hi</p>",
                          to: @[("", "x@example.com")])
    sendMail(app, msg)
    check calls == 1
    check captured.len == 1
    check captured[0].subject == "changed"
    check captured[0].to[0][1] == "a@b.com"

    app.onMailerSend.unbindAll()
    var calls2 = 0
    discard app.onMailerSend.bindFn(proc (e: MailerEvent) =
      inc calls2
      discard)
    sendMail(app, msg)
    check calls2 == 1
    check captured.len == 1
