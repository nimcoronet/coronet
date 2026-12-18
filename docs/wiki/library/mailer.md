# Mailer
Source: `src/nimbase/core/mails.nim`, `src/nimbase/tools/mailer.nim`, `src/nimbase/tools/html2text.nim`, `src/nimbase/tools/mime.nim`

NimBase has two mail layers:

1. **App mailer (`nimbase/core/mails`, re-exported by `import nimbase`)** — record
   auth emails, template rendering, mailer hooks, the `MailMessage` type and a
   background transport. Most library code should use this layer.
2. **Low-level mailer (`nimbase/tools/mailer`, also re-exported through `mails`)** —
   MIME message building, `sendmail` piping and a synchronous SMTP client. It has no
   dependency on `App`.

## App mailer

### `MailMessage`

```nim
type MailMessage* = object
  fromName*, fromAddress*: string
  to*: seq[(string, string)]     ## (display name, email address)
  bcc*, cc*: seq[(string, string)]
  subject*: string
  html*: string
  text*: string
  headers*: seq[(string, string)]
  attachments*: seq[UploadedFile]
```

`UploadedFile` comes from `nimbase/tools/multipart` (`fieldName`, `filename`,
`contentType`, `content`, `originalName`). For `MailMessage.attachments` the mailer
uses `filename`, `contentType` and `content`; `inline`/`contentId` are only available
on the low-level `MailAttachment` type.

### Sending and transports

```nim
type MailTransportProc* = proc (app: App, msg: MailMessage) {.closure.}
var mailTransport*: MailTransportProc
proc sendMail*(app: App, msg: MailMessage)
```

`sendMail` triggers `onMailerSend` with `MailerEvent(app, message)`; the default final
callback calls `mailTransport(app, message)` if `mailTransport` is non-nil, otherwise
`defaultMailTransport(app, message)`. A handler that does not call `e.next()` prevents
the message from being sent; a handler may modify `e.message` first.

`defaultMailTransport` serializes the message and SMTP settings to a JSON string and
sends it to a lazily started background worker thread through a channel, so `sendMail`
returns immediately and never blocks the async event loop:

- If `app.settings.smtp.enabled` is true, it calls `sendSmtp` with:
  `host`, `port` (default 587), `username`, `password`, `authMethod`, `tls`,
  `localName` from settings. (Timeout fields are not read from settings by this
  path; `SmtpConfig` defaults apply: 30 s each.)
- Otherwise it calls `sendmail(msg)` using the default path `/usr/sbin/sendmail`.
- Errors in the worker thread are printed to stderr as `[nimbase] mailer error: ...`.
- Attachments are serialized with `inline = false` and empty `contentId` through this
  path (the background worker reconstructs `MailMessage` as a low-level `Message`).

Set `mailTransport` to a custom `proc (app: App, msg: MailMessage)` for tests,
in-process delivery or another provider; set it to `nil` to restore the default
transport. The transport is a global variable, not per `App`.

### Templates and placeholders

```nim
proc renderEmailTemplate*(app: App, authRecord: Record,
                          emailTemplate: JsonNode,
                          extraPlaceholders: seq[(string, string)]):
                          tuple[subject, body: string]
proc htmlEscape*(s: string): string
```

`renderEmailTemplate` resolves a `{subject, body}` template object and wraps the
resulting body in `EmailLayout` (HTML document with CSS from PocketBase) by replacing
`{{PB_EMAIL_CONTENT__}}`. Replacement applies to both `subject` and `body`.

Placeholders (first definition wins; `extraPlaceholders` are installed first and can
therefore override the built-ins):

| Placeholder | Value |
|---|---|
| `{APP_NAME}` | `settings.meta.appName` (default `"Acme"`) |
| `{APP_URL}` | `settings.meta.appURL` (default `"http://localhost:8090"`) |
| `{RECORD:<field>}` | `record.getString(field)` for every non-hidden field of the record's collection. Values are HTML-escaped with Go-compatible `htmlEscape` (`&`, `'`, `<`, `>`, `"`) except for `autodate`, `date`, `bool` and `number` fields |
| `{TOKEN}` | Provided by the caller (verification, password reset, email change) |
| `{OTP}`, `{OTP_ID}` | Provided by `sendRecordOTP` |
| `{ALERT_INFO}` | Provided pre-escaped by `sendRecordAuthAlert` |

Module constants: `EmailPlaceholderAppName`, `EmailPlaceholderAppURL`,
`EmailPlaceholderToken`, `EmailPlaceholderOTP`, `EmailPlaceholderOTPId`,
`EmailPlaceholderAlertInfo`, `EmailLayout` (and the default template subject/body
strings are exported from `core/collections`). Auth collections store their templates
in `authOptions`: `authAlert.emailTemplate`, `otp.emailTemplate`,
`verificationTemplate`, `resetPasswordTemplate`, `confirmEmailChangeTemplate`
(subject/body).

### Record email helpers

All record helpers construct a `MailMessage` from settings meta defaults
(`senderName = "Support"`, `senderAddress = "support@example.com"`), trigger the
corresponding tagged `MailerRecordEvent` hook, and call `sendMail` in the hook's final
callback. Hooks are tagged by `record.collection.id`/`name`; see
[Hooks reference](hooks.md).

| Proc | Template / token | `meta` | Notes |
|---|---|---|---|
| `sendRecordAuthAlert*(app, authRecord, info)` | `authOptions.authAlert.emailTemplate` + `{ALERT_INFO}` | `{"info": escapedInfo}` | `info` is HTML-escaped; to = `authRecord.email()` |
| `sendRecordOTP*(app, authRecord, otpId, pass)` | `authOptions.otp.emailTemplate` + `{OTP}`, `{OTP_ID}` | `{"otpId": otpId, "password": pass}` | After `sendMail`, if the OTP record exists and its `sentTo` is empty, sets `sentTo` to the first recipient address and saves the OTP record (logged errors on failure) |
| `sendRecordPasswordReset*(app, authRecord)` | `authOptions.resetPasswordTemplate`, token from `newPasswordResetToken(app, authRecord)` | `{"token": token}` | Raises `ValueError("cannot reset the password for the installer superuser")` for `_superusers` email `__pbinstaller@example.com` |
| `sendRecordVerification*(app, authRecord)` | `authOptions.verificationTemplate`, token from `newVerificationToken` | `{"token": token}` | |
| `sendRecordChangeEmail*(app, authRecord, newEmail)` | `authOptions.confirmEmailChangeTemplate`, token from `newEmailChangeToken(app, authRecord, newEmail)` | `{"token": token, "newEmail": newEmail}` | Recipient is `newEmail`, not the current email |

Default template subjects/bodies (exported from `core/collections`):
`DefaultVerificationSubject = "Verify your {APP_NAME} email"`,
`DefaultResetPasswordSubject = "Reset your {APP_NAME} password"`,
`DefaultConfirmEmailChangeSubject = "Confirm your {APP_NAME} new email address"`,
`DefaultOTPSubject = "OTP for {APP_NAME}"`,
`DefaultAuthAlertSubject = "Login from a new location"`. The links point at
`{APP_URL}/_/#/auth/confirm-verification/{TOKEN}`,
`.../confirm-password-reset/{TOKEN}` and `.../confirm-email-change/{TOKEN}`.

### App mailer example

```nim
import std/[json, strutils, times]
import nimbase
import nimbase/tools/mailer as lowMailer

let app = newApp(AppConfig(dataDir: "tmp/wiki_wiki-library-mailer"))
app.bootstrap()

# Replace the transport so nothing is sent in this example.
var sent: seq[MailMessage]
mailTransport = proc (app: App, msg: MailMessage) =
  sent.add(msg)

app.onMailerSend.bindFn(proc (e: MailerEvent) =
  e.message.subject = "[Test] " & e.message.subject
  e.next())

sendMail(app, MailMessage(
  fromName: "My App",
  fromAddress: "no-reply@example.com",
  to: @[("Alice", "alice@example.com")],
  subject: "Hello",
  html: "<p>Hello <b>Alice</b></p>",
  attachments: @[UploadedFile(filename: "note.txt", contentType: "text/plain",
                              content: "attached text")]))
echo sent.len, " ", sent[0].subject

# Low-level MIME builder + SMTP/sendmail helpers (no network used here).
let msg = lowMailer.Message(
  fromAddr: lowMailer.MailAddress(name: "My App", address: "no-reply@example.com"),
  to: @[lowMailer.MailAddress(address: "alice@example.com")],
  subject: "Grüße",
  html: "<p>Hi</p>",
  text: "Hi",
  headers: @[("X-Test", "1")],
  attachments: @[lowMailer.MailAttachment(filename: "a.txt", content: "abc")])
let mime = buildMime(msg)
echo "Subject: " in mime
let cfg = lowMailer.SmtpConfig(host: "127.0.0.1", port: 2525,
                               connectTimeoutMs: 5000, readTimeoutMs: 5000,
                               writeTimeoutMs: 5000)
# sendSmtp(cfg, msg) sends through the SMTP server described by cfg.
discard cfg

app.close()
```

## Low-level mailer

### Types

```nim
type
  MailAddress* = object
    name*: string             ## display name (may be empty)
    address*: string          ## e.g. "user@example.com"

  MailAttachment* = object
    filename*: string
    contentType*: string      ## auto-detected with detectMime when empty
    content*: string
    inline*: bool             ## inline disposition instead of attachment
    contentId*: string        ## cid: for inline attachments (angle brackets optional)

  Message* = object
    fromAddr*: MailAddress
    to*, cc*, bcc*: seq[MailAddress]
    subject*, html*, text*: string
    headers*: seq[(string, string)]     ## custom headers; Date/Message-ID override generated ones
    attachments*: seq[MailAttachment]

  SmtpConfig* = object
    host*: string
    port*: int
    username*, password*: string
    authMethod*: string       ## "PLAIN" (default) or "LOGIN"
    tls*: bool                ## implicit TLS from the start (e.g. port 465)
    localName*: string        ## EHLO/HELO name (default "localhost")
    connectTimeoutMs*, readTimeoutMs*, writeTimeoutMs*: int  ## 0/negative -> 30000 ms
```

Constants: `SmtpAuthPlain = "PLAIN"`, `SmtpAuthLogin = "LOGIN"`,
`DefaultTimeoutMs = 30_000`.

### MIME building

```nim
proc rfc2047Encode*(s: string): string
proc encodeHeaderValue*(s: string): string
proc formatAddress*(a: MailAddress, withName = true): string
proc formatAddresses*(list: seq[MailAddress], withName = true): string
proc qpEncode*(s: string): string
proc base64Wrapped*(s: string): string
proc dotStuffing*(payload: string): string
proc rfc5322Date*(dt: DateTime): string
proc buildMime*(m: Message): string
```

`buildMime` produces a full RFC 5322 / MIME message with CRLF line endings:

- `Date` and `Message-ID` are generated unless supplied in `m.headers`; custom header
  names must match `[A-Za-z0-9-]+` (otherwise `ValueError("invalid header name: ...")`)
  and header values are stripped of CR/LF.
- `From`, optional `To`, optional `Cc`, `Subject`, `MIME-Version` and remaining
  headers are emitted. `Bcc` recipients are never written as a header (they are only
  in the SMTP envelope/recipients built by `sendSmtp`).
- `Subject` and display names are RFC 2047 encoded (`=?UTF-8?Q?...?=`) when they
  contain non-ASCII/control bytes; `rfc2047Encode` folds words at 75 chars.
- With no attachments: HTML + text becomes `multipart/alternative`; when `text` is
  empty and `html` is non-empty, `html2Text(html)` generates the text part; HTML-only
  messages use the same alternative container. Without HTML, a single
  `text/plain` body is used.
- With attachments: wraps the body in `multipart/mixed`; each attachment is base64
  encoded with `Content-Type`, `Content-Disposition: inline|attachment` and filename;
  inline attachments with `contentId` get a `Content-ID: <id>` header. Text bodies are
  quoted-printable.
- Helpers: `rfc2047Encode`, `encodeHeaderValue` (returns printable ASCII unchanged),
  `formatAddress`/`formatAddresses` (quote/escape display names, omit name with
  `withName = false`), `qpEncode`, `base64Wrapped` (76-col lines), `dotStuffing`,
  `rfc5322Date`.

`html2Text` (in `tools/html2text`) is a rudimentary HTML-to-text converter ported
from PocketBase: it collapses whitespace, converts links to `[text](url)`, prefixes
`<li>` with `- `, ignores content of `style`, `script`, `iframe`, `applet`, `object`,
`svg`, `img`, `button`, `form`, `textarea`, `input`, `select`, `option`, `template`,
strips indentation, preserves trailing spaces, and collapses consecutive newlines
unless separated by `<br>`. It does not validate HTML.

### `sendmail` and SMTP

```nim
proc sendmail*(m: Message, path = "/usr/sbin/sendmail")
proc setSocketTimeouts*(sock: Socket, readMs, writeMs: int)
proc sendSmtp*(cfg: SmtpConfig, m: Message)
```

`sendmail` builds the MIME message and pipes it to `<path> -t -i` (recipients taken
from message headers). It raises `IOError` when the executable cannot be started,
writes fail, or it exits non-zero. Recommended only for development/testing.

`sendSmtp` sends synchronously:

- `cfg.host` must be non-empty (`ValueError("SMTP host must not be empty")`).
- TCP connect uses `connectTimeoutMs`; read waits use `readTimeoutMs`; writes use
  `writeTimeoutMs` (with `SO_RCVTIMEO`/`SO_SNDTIMEO` also bounding TLS handshakes).
  Any 0/negative value selects `DefaultTimeoutMs` (30 s). Timeouts raise `IOError`
  with a `"smtp: timeout ..."` message.
- If `cfg.tls` is true, implicit TLS is negotiated immediately after connect.
- Reads the greeting (must be 2xx), sends `EHLO <localName>` (default `"localhost"`).
  If `tls` is false and the server advertises `STARTTLS`, it sends `STARTTLS`, upgrades
  with certificate verification (`CVerifyPeer`), then sends `EHLO` again. TLS
  requires compiling with `-d:ssl`; otherwise `IOError("STARTTLS/implicit TLS requires
  compiling with -d:ssl")`.
- If `username` is non-empty, selects `PLAIN` (default or unrecognized `authMethod`) or
  `LOGIN` (case-insensitive `LOGIN`). Credentials are only sent over TLS (implicit or
  STARTTLS-upgraded) or to a localhost host (`localhost`, `127.0.0.1`, `::1`); other
  unencrypted connections raise `IOError("SMTP AUTH <method> over an unencrypted
  non-localhost connection: refusing to send credentials")`. The server must advertise
  `AUTH` and the selected method; otherwise `IOError("SMTP server does not advertise
  AUTH")` / `... does not advertise the AUTH <method> method`.
- Sends `MAIL FROM:<from>`, `RCPT TO:<addr>` for every `to`, `cc`, `bcc` recipient,
  `DATA` with dot-stuffed payload (`buildMime`), then `QUIT`. Any non-2xx/3xx reply
  raises `IOError` with the reply; certain failures mention the SMTP command ("SMTP
  command rejected (<cmd>): <code> <text>").

## See also

- [Email concept](../concepts/email.md)
- [Settings](../concepts/settings.md)
- [Hooks reference](hooks.md)
- [Tools (security, cron, datetime, ...)](tools.md)
