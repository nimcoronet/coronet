## Auth record email helpers, template rendering and mailer hooks.
##
## Port of PocketBase `mails/record.go`, `mails/base.go`,
## `core/collection_model_auth_templates.go` and the mail client wiring from
## `core/base.go`.

import std/[json, strutils, typedthreads]
import types
import collections
import collections_db
import records
import tokens
import logs
import ../tools/mailer

export types, mailer

export mailer

# ---------------------------------------------------------------------------
# Placeholder rendering / HTML layout

const
  EmailPlaceholderAppName* = "{APP_NAME}"
  EmailPlaceholderAppURL* = "{APP_URL}"
  EmailPlaceholderToken* = "{TOKEN}"
  EmailPlaceholderOTP* = "{OTP}"
  EmailPlaceholderOTPId* = "{OTP_ID}"
  EmailPlaceholderAlertInfo* = "{ALERT_INFO}"

  EmailLayout* = "\n" & """<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
    <meta http-equiv="Content-Type" content="text/html; charset=UTF-8" />
    <meta name="viewport" content="width=device-width,initial-scale=1" />
    <style>
        body, html {
            padding: 0;
            margin: 0;
            border: 0;
            color: #16161a;
            background: #fff;
            font-size: 14px;
            line-height: 20px;
            font-weight: normal;
            font-family: Source Sans Pro, sans-serif, emoji;
        }
        body {
            padding: 20px 30px;
        }
        strong {
            font-weight: bold;
        }
        em, i {
            font-style: italic;
        }
        p {
            display: block;
            margin: 10px 0;
            font-family: inherit;
        }
        small {
            font-size: 12px;
            line-height: 16px;
        }
        hr {
            display: block;
            height: 1px;
            border: 0;
            width: 100%;
            background: #e1e6ea;
            margin: 10px 0;
        }
        a {
            color: inherit;
        }
        .hidden {
            display: none !important;
        }
        .btn {
            display: inline-block;
            vertical-align: top;
            border: 0;
            cursor: pointer;
            color: #fff !important;
            background: #16161a !important;
            text-decoration: none !important;
            line-height: 40px;
            width: auto;
            min-width: 150px;
            text-align: center;
            padding: 0 20px;
            margin: 5px 0;
            font-family: Source Sans Pro, sans-serif, emoji;
            font-size: 14px;
            font-weight: bold;
            border-radius: 6px;
            box-sizing: border-box;
        }
    </style>
</head>
<body>
    {{PB_EMAIL_CONTENT__}}
</body>
</html>
"""

proc htmlEscape*(s: string): string =
  ## Mirrors Go's `html.EscapeString`.
  result = newStringOfCap(s.len)
  for ch in s:
    case ch
    of '&': result.add "&amp;"
    of '\'': result.add "&#39;"
    of '<': result.add "&lt;"
    of '>': result.add "&gt;"
    of '"': result.add "&#34;"
    else: result.add ch

proc jsonStr(node: JsonNode, key: string, default = ""): string =
  if node.isNil or node.kind != JObject:
    return default
  let v = node.getOrDefault(key)
  if v.isNil or v.kind == JNull:
    return default
  if v.kind == JString:
    return v.str
  default

proc jsonBool(node: JsonNode, key: string, default = false): bool =
  if node.isNil or node.kind != JObject:
    return default
  let v = node.getOrDefault(key)
  if v.isNil or v.kind != JBool:
    return default
  v.bval

proc jsonInt64(node: JsonNode, key: string, default = 0'i64): int64 =
  if node.isNil or node.kind != JObject:
    return default
  let v = node.getOrDefault(key)
  if v.isNil:
    return default
  case v.kind
  of JInt: v.getBiggestInt().int64
  of JFloat: int64(v.getFloat())
  of JString:
    try: parseBiggestInt(v.str).int64
    except ValueError: default
  else: default

proc metaStr(app: App, key: string, default = ""): string =
  if app.isNil or app.settings.isNil or app.settings.kind != JObject:
    return default
  jsonStr(app.settings.getOrDefault("meta"), key, default)

proc setPlaceholder(placeholders: var seq[(string, string)],
                    key, value: string) =
  for (k, _) in placeholders:
    if k == key:
      return
  placeholders.add((key, value))

proc resolveTemplateText(subject, body: string,
                         placeholders: seq[(string, string)]):
    tuple[subject, body: string] =
  result.subject = subject
  result.body = body
  for (key, value) in placeholders:
    result.subject = result.subject.replace(key, value)
    result.body = result.body.replace(key, value)

proc renderEmailTemplate*(app: App, authRecord: Record, emailTemplate: JsonNode,
                          extraPlaceholders: seq[(string, string)]):
    tuple[subject, body: string] =
  ## Resolves a PB {subject, body} template with the system, record and
  ## custom placeholders and wraps the body in the shared HTML layout.
  var placeholders = extraPlaceholders
  let appName = metaStr(app, "appName", "Acme")
  let appUrl = metaStr(app, "appURL", "http://localhost:8090")
  setPlaceholder(placeholders, EmailPlaceholderAppName, appName)
  setPlaceholder(placeholders, EmailPlaceholderAppURL, appUrl)

  if not authRecord.isNil and not authRecord.collection.isNil:
    for f in authRecord.collection.fields:
      if f.isNil or f.hidden:
        continue
      let key = "{RECORD:" & f.name & "}"
      var val = authRecord.getString(f.name)
      if not (f of AutodateField or f of DateField or f of BoolField or
              f of NumberField):
        val = htmlEscape(val)
      setPlaceholder(placeholders, key, val)

  let subject = jsonStr(emailTemplate, "subject")
  let rawBody = jsonStr(emailTemplate, "body")
  let resolved = resolveTemplateText(subject, rawBody, placeholders)
  result.subject = resolved.subject
  result.body = EmailLayout.replace("{{PB_EMAIL_CONTENT__}}", resolved.body)

proc authTemplate(authRecord: Record, key: string,
                  defaultSubject, defaultBody: string): JsonNode =
  if not authRecord.isNil and not authRecord.collection.isNil and
     not authRecord.collection.authOptions.isNil and
     authRecord.collection.authOptions.kind == JObject:
    let tpl = authRecord.collection.authOptions.getOrDefault(key)
    if not tpl.isNil and tpl.kind == JObject:
      result = tpl.copy()
      if not result.hasKey("subject") or result["subject"].kind != JString:
        result["subject"] = newJString(defaultSubject)
      if not result.hasKey("body") or result["body"].kind != JString:
        result["body"] = newJString(defaultBody)
      return
  result = %*{"subject": defaultSubject, "body": defaultBody}

proc nestedAuthTemplate(authRecord: Record, section, key, defaultSubject,
                        defaultBody: string): JsonNode =
  if not authRecord.isNil and not authRecord.collection.isNil and
     not authRecord.collection.authOptions.isNil and
     authRecord.collection.authOptions.kind == JObject:
    let sec = authRecord.collection.authOptions.getOrDefault(section)
    if not sec.isNil and sec.kind == JObject:
      let tpl = sec.getOrDefault(key)
      if not tpl.isNil and tpl.kind == JObject:
        result = tpl.copy()
        if not result.hasKey("subject") or result["subject"].kind != JString:
          result["subject"] = newJString(defaultSubject)
        if not result.hasKey("body") or result["body"].kind != JString:
          result["body"] = newJString(defaultBody)
        return
  result = %*{"subject": defaultSubject, "body": defaultBody}

# ---------------------------------------------------------------------------
# Mail transport (background, plain strings only)

type
  MailTransportProc* = proc (app: App, msg: MailMessage) {.closure.}

var mailTransport*: MailTransportProc
  ## Transport override (used by tests or custom integrations). Defaults to
  ## the background SMTP/sendmail transport.
proc sendSerializedMail(payload: string) =
  try:
    let job = parseJson(payload)
    let m = job["message"]
    var tm = Message()
    tm.fromAddr = MailAddress(name: jsonStr(m, "fromName"),
                              address: jsonStr(m, "fromAddress"))
    proc readAddresses(n: JsonNode): seq[MailAddress] =
      result = @[]
      if n.isNil or n.kind != JArray: return
      for item in n.elems:
        if item.kind == JArray and item.len >= 2:
          result.add MailAddress(name: item[0].getStr, address: item[1].getStr)
        elif item.kind == JString:
          result.add MailAddress(address: item.str)
    tm.to = readAddresses(m.getOrDefault("to"))
    tm.cc = readAddresses(m.getOrDefault("cc"))
    tm.bcc = readAddresses(m.getOrDefault("bcc"))
    tm.subject = jsonStr(m, "subject")
    tm.html = jsonStr(m, "html")
    tm.text = jsonStr(m, "text")
    let headers = m.getOrDefault("headers")
    if not headers.isNil and headers.kind == JArray:
      for h in headers.elems:
        if h.kind == JArray and h.len >= 2:
          tm.headers.add((h[0].getStr, h[1].getStr))
    let atts = m.getOrDefault("attachments")
    if not atts.isNil and atts.kind == JArray:
      for a in atts.elems:
        if a.kind != JObject: continue
        tm.attachments.add MailAttachment(
          filename: jsonStr(a, "filename"),
          contentType: jsonStr(a, "contentType"),
          content: jsonStr(a, "content"),
          inline: jsonBool(a, "inline"),
          contentId: jsonStr(a, "contentId"),
        )

    let smtp = job["smtp"]
    if jsonBool(smtp, "enabled"):
      let cfg = SmtpConfig(
        host: jsonStr(smtp, "host"),
        port: int(jsonInt64(smtp, "port", 587)),
        username: jsonStr(smtp, "username"),
        password: jsonStr(smtp, "password"),
        authMethod: jsonStr(smtp, "authMethod"),
        tls: jsonBool(smtp, "tls"),
        localName: jsonStr(smtp, "localName"),
      )
      sendSmtp(cfg, tm)
    else:
      sendmail(tm)
  except CatchableError as e:
    stderr.writeLine("[nimbase] mailer error: " & e.msg)

var
  mailChannel: Channel[string]
  mailWorkerThread: Thread[void]
  mailWorkerStarted = false

proc mailWorkerLoop() {.thread.} =
  while true:
    let payload = mailChannel.recv()
    if payload.len == 0:
      break
    sendSerializedMail(payload)

proc ensureMailWorker() =
  if mailWorkerStarted:
    return
  mailChannel.open()
  createThread(mailWorkerThread, mailWorkerLoop)
  mailWorkerStarted = true

proc defaultMailTransport(app: App, msg: MailMessage) =
  ## Serializes the message + SMTP config as plain strings and sends it on a
  ## background thread so the async event loop is never blocked.
  var ja = newJArray()
  proc addAddresses(list: seq[(string, string)]): JsonNode =
    result = newJArray()
    for (name, address) in list:
      result.add(%*[name, address])
  var headers = newJArray()
  for (k, v) in msg.headers:
    headers.add(%*[k, v])
  var attachments = newJArray()
  for a in msg.attachments:
    attachments.add(%*{
      "filename": a.filename,
      "contentType": a.contentType,
      "content": a.content,
      "inline": false,
      "contentId": "",
    })
  let messageNode = %*{
    "fromName": msg.fromName,
    "fromAddress": msg.fromAddress,
    "to": addAddresses(msg.to),
    "cc": addAddresses(msg.cc),
    "bcc": addAddresses(msg.bcc),
    "subject": msg.subject,
    "html": msg.html,
    "text": msg.text,
    "headers": headers,
    "attachments": attachments,
  }
  var smtpNode = %*{
    "enabled": false,
    "host": "",
    "port": 587,
    "username": "",
    "password": "",
    "authMethod": "",
    "tls": false,
    "localName": "",
  }
  if not app.isNil and not app.settings.isNil and app.settings.kind == JObject:
    let sm = app.settings.getOrDefault("smtp")
    if not sm.isNil and sm.kind == JObject:
      smtpNode = %*{
        "enabled": jsonBool(sm, "enabled", false),
        "host": jsonStr(sm, "host"),
        "port": jsonInt64(sm, "port", 587),
        "username": jsonStr(sm, "username"),
        "password": jsonStr(sm, "password"),
        "authMethod": jsonStr(sm, "authMethod"),
        "tls": jsonBool(sm, "tls", false),
        "localName": jsonStr(sm, "localName"),
      }
  let payload = $(%*{"message": messageNode, "smtp": smtpNode})
  ensureMailWorker()
  mailChannel.send(payload)

mailTransport = defaultMailTransport

# ---------------------------------------------------------------------------
# Public send helpers

proc sendMail*(app: App, msg: MailMessage) =
  ## Triggers the global onMailerSend hook and sends the message through the
  ## configured transport (the hook can modify or swallow the message).
  let ev = MailerEvent(app: app, message: msg)
  app.onMailerSend.trigger(ev, proc (e: MailerEvent) =
    if mailTransport != nil:
      mailTransport(e.app, e.message)
    else:
      defaultMailTransport(e.app, e.message))

proc baseMessage(app: App, toAddress: string): MailMessage =
  result.fromName = metaStr(app, "senderName", "Support")
  result.fromAddress = metaStr(app, "senderAddress", "support@example.com")
  if toAddress.len > 0:
    result.to = @[("", toAddress)]

proc findOtpRecord(app: App, id: string): Record =
  let c = findCollection(app, CollectionNameOTPs)
  if c.isNil or app.db.isNil:
    return nil
  let row = app.db.queryOne(
    "SELECT * FROM " & quoteIdent(c.name) & " WHERE " & quoteIdent("id") &
    " = ? LIMIT 1", dbValue(id))
  if row.isNone: return nil
  recordFromRow(c, row.get)

proc sendRecordAuthAlert*(app: App, authRecord: Record, info: string) =
  var escapedInfo = htmlEscape(info)
  let tpl = nestedAuthTemplate(authRecord, "authAlert", "emailTemplate",
    DefaultAuthAlertSubject, DefaultAuthAlertBody)
  let resolved = renderEmailTemplate(app, authRecord, tpl,
    @[(EmailPlaceholderAlertInfo, escapedInfo)])
  var msg = baseMessage(app, if authRecord.isNil: "" else: authRecord.email())
  msg.subject = resolved.subject
  msg.html = resolved.body
  let ev = MailerRecordEvent(app: app, message: msg, record: authRecord,
                             meta: %*{"info": escapedInfo})
  app.onMailerRecordAuthAlertSend.trigger(ev, proc (e: MailerRecordEvent) =
    sendMail(e.app, e.message))

proc sendRecordOTP*(app: App, authRecord: Record, otpId, pass: string) =
  let tpl = nestedAuthTemplate(authRecord, "otp", "emailTemplate",
    DefaultOTPSubject, DefaultOTPBody)
  let resolved = renderEmailTemplate(app, authRecord, tpl, @[
    (EmailPlaceholderOTPId, otpId),
    (EmailPlaceholderOTP, pass),
  ])
  var msg = baseMessage(app, if authRecord.isNil: "" else: authRecord.email())
  msg.subject = resolved.subject
  msg.html = resolved.body
  let ev = MailerRecordEvent(app: app, message: msg, record: authRecord,
    meta: %*{"otpId": otpId, "password": pass})
  app.onMailerRecordOTPSend.trigger(ev, proc (e: MailerRecordEvent) =
    sendMail(e.app, e.message)
    var toAddress = ""
    if e.message.to.len > 0:
      toAddress = e.message.to[0][1]
    if toAddress.len == 0:
      return
    let otp = findOtpRecord(e.app, otpId)
    if otp.isNil:
      if not e.app.isNil:
        e.app.logWarn("Unable to find OTP to update its sentTo field")
      return
    if otp.getString("sentTo").len > 0:
      return
    otp.set("sentTo", newJString(toAddress))
    try:
      saveRecord(e.app, otp)
    except CatchableError as ex:
      if not e.app.isNil:
        e.app.logError("Failed to update OTP sentTo field", %*{"error": ex.msg}))

proc sendRecordPasswordReset*(app: App, authRecord: Record) =
  if not authRecord.isNil and authRecord.isSuperuser() and
     authRecord.email() == "__pbinstaller@example.com":
    raise newException(ValueError,
      "cannot reset the password for the installer superuser")
  let token = newPasswordResetToken(app, authRecord)
  let tpl = authTemplate(authRecord, "resetPasswordTemplate",
    DefaultResetPasswordSubject, DefaultResetPasswordBody)
  let resolved = renderEmailTemplate(app, authRecord, tpl,
    @[(EmailPlaceholderToken, token)])
  var msg = baseMessage(app, authRecord.email())
  msg.subject = resolved.subject
  msg.html = resolved.body
  let ev = MailerRecordEvent(app: app, message: msg, record: authRecord,
                              meta: %*{"token": token})
  app.onMailerRecordPasswordResetSend.trigger(ev, proc (e: MailerRecordEvent) =
    sendMail(e.app, e.message))

proc sendRecordVerification*(app: App, authRecord: Record) =
  let token = newVerificationToken(app, authRecord)
  let tpl = authTemplate(authRecord, "verificationTemplate",
    DefaultVerificationSubject, DefaultVerificationBody)
  let resolved = renderEmailTemplate(app, authRecord, tpl,
    @[(EmailPlaceholderToken, token)])
  var msg = baseMessage(app, authRecord.email())
  msg.subject = resolved.subject
  msg.html = resolved.body
  let ev = MailerRecordEvent(app: app, message: msg, record: authRecord,
                              meta: %*{"token": token})
  app.onMailerRecordVerificationSend.trigger(ev, proc (e: MailerRecordEvent) =
    sendMail(e.app, e.message))

proc sendRecordChangeEmail*(app: App, authRecord: Record, newEmail: string) =
  let token = newEmailChangeToken(app, authRecord, newEmail)
  let tpl = authTemplate(authRecord, "confirmEmailChangeTemplate",
    DefaultConfirmEmailChangeSubject, DefaultConfirmEmailChangeBody)
  let resolved = renderEmailTemplate(app, authRecord, tpl,
    @[(EmailPlaceholderToken, token)])
  var msg = baseMessage(app, newEmail)
  msg.subject = resolved.subject
  msg.html = resolved.body
  let ev = MailerRecordEvent(app: app, message: msg, record: authRecord,
    meta: %*{"token": token, "newEmail": newEmail})
  app.onMailerRecordEmailChangeSend.trigger(ev, proc (e: MailerRecordEvent) =
    sendMail(e.app, e.message))
