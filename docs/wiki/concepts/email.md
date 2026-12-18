# Email

Source: `src/nimbase/core/mails.nim`, `src/nimbase/tools/mailer.nim`, `src/nimbase/tools/html2text.nim`, `src/nimbase/tools/mime.nim`, `src/nimbase/core/collections.nim`, `src/nimbase/core/settings.nim`, `src/nimbase/apis/settings.nim`, `src/nimbase/apis/records_auth.nim`, `src/nimbase/core/app.nim`

NimBase uses email for auth flows: verification, password reset, email change confirmation, OTP delivery and login alerts. Mail is rendered from per-collection templates, passed through hooks, and sent asynchronously through SMTP or a local `sendmail` pipe. This page documents the mail transport, message/MIME format, templates and placeholders, and the auth mail triggers. The `POST /api/settings/test/email` endpoint currently uses a pluggable stub (see [Settings](settings.md)).

## Configuration

Mail settings live in `settings.meta` and `settings.smtp` (see [Settings](settings.md) for the full settings model):

| Setting | Default | Used for |
|---|---|---|
| `meta.senderName` | `"Support"` | Default `From` display name of all app-generated messages. |
| `meta.senderAddress` | `"support@example.com"` | Default `From` address. |
| `meta.appName` | `"Acme"` | `{APP_NAME}` placeholder in templates. |
| `meta.appURL` | `"http://localhost:8090"` | `{APP_URL}` placeholder in templates. |
| `smtp.enabled` | `false` | `true`: send via `sendSmtp`; `false`: pipe to `/usr/sbin/sendmail -t -i` (`sendmail`). |
| `smtp.host` | `"smtp.example.com"` | SMTP server host name / IP. |
| `smtp.port` | `587` | SMTP port. |
| `smtp.username` | `""` | If non-empty, authenticate using SMTP AUTH. |
| `smtp.password` | `""` | SMTP AUTH password. |
| `smtp.authMethod` | `""` | SMTP AUTH method; `"LOGIN"` (case-insensitive) selects LOGIN, anything else selects PLAIN. |
| `smtp.tls` | `false` | `true`: implicit TLS immediately after connect (e.g. port 465). `false`: opportunistic STARTTLS if the server advertises it. |
| `smtp.localName` | `""` | EHLO name; defaults to `"localhost"` when empty. |

The settings model has no SMTP timeout fields. `SmtpConfig` in `tools/mailer.nim` has `connectTimeoutMs`, `readTimeoutMs`, and `writeTimeoutMs` (each `0` selects `DefaultTimeoutMs = 30_000` ms); the app's mail transport does not set them, so all three use 30 seconds. TLS requires building with `-d:ssl` (the repository's `config.nims` switches it on for the project).

## Mail sending pipeline

App emails flow through two hook layers:

1. A specific sender function (for example `sendRecordVerification(app, record)`) renders the template, builds a `MailMessage`, and triggers its record mailer hook with a `MailerRecordEvent` containing `app`, `message`, `record`, and `meta`.
2. The hook finalizer calls `sendMail(app, message)`, which triggers the global `onMailerSend` hook with a `MailerEvent` (`app`, `message`). The finalizer calls `mailTransport(app, message)` if the package variable `mailTransport` is non-nil, otherwise `defaultMailTransport`.
3. A hook that modifies `e.message` changes the sent message; a hook that does not call `e.next()` swallows the mail (the finalizer/next stage is not run).

| Hook | Event `meta` | Triggered by |
|---|---|---|
| `onMailerRecordVerificationSend` | `{"token": "..."}` | `sendRecordVerification` |
| `onMailerRecordPasswordResetSend` | `{"token": "..."}` | `sendRecordPasswordReset` |
| `onMailerRecordEmailChangeSend` | `{"token": "...", "newEmail": "..."}` | `sendRecordChangeEmail` |
| `onMailerRecordOTPSend` | `{"otpId": "...", "password": "..."}` | `sendRecordOTP` |
| `onMailerRecordAuthAlertSend` | `{"info": "<escaped info>"}` | `sendRecordAuthAlert` |
| `onMailerSend` | — | `sendMail` (all messages) |

`mailTransport` is an exported package variable (`proc (app: App, msg: MailMessage) {.closure.}`) replacing the default transport, useful for tests and custom delivery.

### Default background transport

`defaultMailTransport` produces an app message with `fromName`/`fromAddress` from `meta`, `to`/`cc`/`bcc` address arrays, subject, html, text, headers and attachments, plus a snapshot of the current `settings.smtp` values. It serializes the message and SMTP config as JSON (plain strings) and pushes it to a lazily started worker thread over a `Channel[string]`. The worker calls `sendSerializedMail`:

- If `smtp.enabled`: constructs an `SmtpConfig` and calls `sendSmtp`.
- Otherwise: calls `sendmail(message)` which runs `/usr/sbin/sendmail -t -i` with the MIME message on stdin (recipients come from headers).
- Any exception in the worker is caught and written to stderr as `[nimbase] mailer error: <message>`. There is no retry queue and no delivery status persistence.

The core `MailMessage.attachments` type is `seq[UploadedFile]` (filename/contentType/content only) and the default transport serializes every attachment with `inline: false` and `contentId: ""`. Inline attachments with content IDs are only supported through the lower-level `tools/mailer` `Message`/`MailAttachment` API when used directly.

### SMTP client (`sendSmtp`)

Conversation implemented by `tools/mailer.nim`:

1. TCP connect with `connectTimeoutMs` (default 30 s). `smtp.host` empty raises `ValueError("SMTP host must not be empty")`.
2. Set socket `SO_RCVTIMEO`/`SO_SNDTIMEO` to read/write timeouts.
3. If `cfg.tls` is true, immediately upgrade to TLS (certificate verification `CVerifyPeer`, SNI/hostname `host`).
4. Read greeting; require a 2xx reply (`IOError("SMTP server rejected the connection: ...")` otherwise).
5. Send `EHLO <localName or "localhost">`; require a 2xx/3xx reply.
6. If not implicit TLS and the EHLO response advertises `STARTTLS`, send `STARTTLS`, upgrade with certificate verification, and send `EHLO` again.
7. If `cfg.username` is non-empty:
   - refuse to send credentials when neither implicit TLS nor STARTTLS is active and the host is not `localhost`, `127.0.0.1`, or `::1` (error `"SMTP AUTH <method> over an unencrypted non-localhost connection: refusing to send credentials"`);
   - require the server to advertise `AUTH` and the selected method (`PLAIN` or `LOGIN`);
   - `AUTH PLAIN <base64("\0user\0pass")>` or `AUTH LOGIN` followed by base64 username and password commands.
8. `MAIL FROM:<sender>`, `RCPT TO:<addr>` for every recipient in `to`, `cc`, and `bcc`, `DATA`, dot-stuffed MIME payload terminated by `.\r\n`, then `QUIT` (a missing QUIT reply is tolerated; an explicit non-2xx QUIT rejection is an error).
9. Timeouts raise `IOError` messages such as `"smtp: timeout connecting to server host:port (N ms)"`, `"smtp: timeout waiting for server response (N ms)"`, `"smtp: timeout writing to the server (N ms)"`.

The sendmail transport raises `IOError` if starting `sendmail` fails, if writing/reading the pipe fails, or if the process exits non-zero (`"sendmail exited with code N"`). It is recommended for development/testing.

## Message model and MIME format

`MailMessage` (core) / `Message` (mailer):

| Field | Description |
|---|---|
| `fromName`, `fromAddress` | Sender display name and address. |
| `to`, `cc`, `bcc` | Sequences of `(name, address)` pairs. `bcc` recipients are used for SMTP `RCPT TO` / sendmail envelope but are never written to headers. |
| `subject` | Subject; RFC 2047 Q-encoded when it contains non-ASCII or control characters. |
| `html`, `text` | Body alternatives. If `html` is set and `text` is empty, `buildMime` generates a plain-text part from the HTML with `html2text`. |
| `headers` | Custom `(name, value)` headers. Header names are validated to `[a-zA-Z0-9-]`; CR/LF are stripped from values; `Date` and `Message-ID` supplied here override the generated ones. |
| `attachments` | `UploadedFile` objects (`filename`, `contentType`, `content`); content type is auto-detected when empty. |

`buildMime` produces an RFC 5322/2045 message with CRLF endings:

- Generates `Date` (`rfc5322Date`, numeric UTC offset) and `Message-ID` (`<random15@from-domain>` when the from address has exactly one `@`) unless overridden.
- Emits `From`, optional `To`/`Cc`, `Subject`, `MIME-Version`, and custom headers.
- Without attachments: `multipart/alternative` with `text/plain` and `text/html` parts when `html` is present, otherwise a single `text/plain` part.
- With attachments: `multipart/mixed` wrapping the alternative/plain body and base64-encoded attachment parts with `Content-Disposition: attachment` or `inline` (and `Content-ID: <...>` for inline attachments with a contentId).
- Text bodies are quoted-printable encoded (76-char soft wraps), attachment bodies base64 wrapped at 76 chars.

## Templates and placeholders

Auth email templates are stored in the collection's `authOptions` and rendered by `renderEmailTemplate`:

| Template key | Where | Default subject |
|---|---|---|
| `verificationTemplate` | top-level `authOptions` | `"Verify your {APP_NAME} email"` |
| `resetPasswordTemplate` | top-level `authOptions` | `"Reset your {APP_NAME} password"` |
| `confirmEmailChangeTemplate` | top-level `authOptions` | `"Confirm your {APP_NAME} new email address"` |
| `otp.emailTemplate` | nested `authOptions.otp` | `"OTP for {APP_NAME}"` |
| `authAlert.emailTemplate` | nested `authOptions.authAlert` | `"Login from a new location"` |

Each template is an object with string `subject` and `body`. If a template or a `subject`/`body` key is missing or not a string, the default subject/body is substituted. Collection validation validates template structure (`validateEmailTemplate`). The default bodies are the PocketBase templates defined in `core/collections.nim`; they wrap and link to the admin UI auth routes:

- verification: `{APP_URL}/_/#/auth/confirm-verification/{TOKEN}`
- password reset: `{APP_URL}/_/#/auth/confirm-password-reset/{TOKEN}`
- email change: `{APP_URL}/_/#/auth/confirm-email-change/{TOKEN}`
- OTP: displays `{OTP}`
- login alert: displays `{ALERT_INFO}`

Placeholders are simple literal replacements (all occurrences, no formatting syntax):

| Placeholder | Value |
|---|---|
| `{APP_NAME}` | `meta.appName` (fallback `"Acme"`) |
| `{APP_URL}` | `meta.appURL` (fallback `"http://localhost:8090"`) |
| `{TOKEN}` | Token string (added by verification/reset/email-change senders) |
| `{OTP}` | One-time password digits (OTP sender) |
| `{OTP_ID}` | OTP record id (OTP sender) |
| `{ALERT_INFO}` | HTML-escaped alert info (login alert sender) |
| `{RECORD:<field>}` | Value of each non-hidden collection field on the auth record |

Rules:

- Extra placeholders from the sender are installed first; then `{APP_NAME}`/`{APP_URL}` are added only if not already present; then `{RECORD:<field>}` placeholders are added only if not already present. Therefore sender-provided values win over system values, which win over record values (keys don't collide in normal use except custom names).
- For `{RECORD:<field>}` values: fields marked `hidden` are skipped; `autodate`, `date`, `bool`, and `number` field values are inserted as-is; all other values (text, email, select, relation, json/file converted via `getString`, etc.) are HTML-escaped with Go-style escaping (`&`, `'`, `<`, `>`, `"`).
- The rendered HTML body is wrapped in the shared `EmailLayout` HTML document (doctype, head with meta viewport and inline CSS, `{{PB_EMAIL_CONTENT__}}` replaced by the body).
- Messages generated by auth senders set only `html` (no `text`); the MIME builder derives the plain-text alternative from the HTML.
- Message `From` uses `meta.senderName` / `meta.senderAddress`; `To` uses the auth record email (or `newEmail` for email-change requests, or the changed `To` address after hooks).

## Auth mail triggers

| Function | Recipient | Token type / claims | Template | Post-send behavior |
|---|---|---|---|---|
| `sendRecordVerification(app, record)` | record `email` | `verificationToken` config; JWT `verification` with `email` claim | `verificationTemplate` | none |
| `sendRecordPasswordReset(app, record)` | record `email` | `passwordResetToken`; JWT `passwordReset` with `email` claim | `resetPasswordTemplate` | Raises `ValueError` for the installer superuser `__pbinstaller@example.com` (`"cannot reset the password for the installer superuser"`), so password-reset requests for it never send. |
| `sendRecordChangeEmail(app, record, newEmail)` | `newEmail` | `emailChangeToken`; JWT `emailChange` with `email` (current) and `newEmail` claims | `confirmEmailChangeTemplate` | none |
| `sendRecordOTP(app, record, otpId, pass)` | record `email` | no token; email placeholders `{OTP_ID}`, `{OTP}` | `otp.emailTemplate` | After `sendMail`, reads the first `To` address; if non-empty and the `_otps` record's `sentTo` is still empty, saves `sentTo = address` (errors logged as warning/error). If the hook swallows the mailer hook, `sendMail` is not called and `sentTo` is not updated. |
| `sendRecordAuthAlert(app, record, info)` | record `email` | no token; `{ALERT_INFO}` = escaped `info` | `authAlert.emailTemplate` | none |

`sendRecordOTP`'s `sendMail` call and the `sentTo` update both happen inside the `onMailerRecordOTPSend` hook finalizer; a custom hook that returns without calling `e.next()` prevents both delivery and `sentTo` updating.

How auth flows call these functions:

- Verification request sends a verification email (with resend throttling; see [Authentication](authentication.md)).
- Password reset request sends a reset email; a missing record or resend-throttled request sends nothing.
- Email change request sends a confirmation email to the new address with an `emailChange` token; confirmation requires the account password.
- `request-otp` creates an `_otps` record and sends the OTP email; `sendRecordOTP` updates `sentTo` after delivery.
- Successful login with a non-empty auth method creates an auth origin and sends a login alert when the origin is new and not the first login; alert failures are logged as warnings and never fail login.

Mail failures in the HTTP auth handlers are generally logged and swallowed (or surface as a `400` only where the handler explicitly wraps the send call, such as email-change request). The background transport itself only writes errors to stderr.

### Test email endpoint

`POST /api/settings/test/email` validates `email`, `template` (one of `verification`, `password-reset`, `email-change`, `otp`, `login-alert`) and optional `collection`, then calls the pluggable `testEmailImpl` variable. Its default implementation returns `"SMTP is not configured."`, so the endpoint answers `400 "Failed to send the test email. Raw error: \nSMTP is not configured."` unless embedding code replaces `testEmailImpl`. See [Settings](settings.md#post-apisettingstestemail).

## Examples

Sending mail through the library API:

```nim
import nimbase/core/types
from nimbase/core/app import newApp, bootstrap, close
from nimbase/core/mails import sendMail, mailTransport

var sent: seq[MailMessage]
mailTransport = proc (a: App, m: MailMessage) =
  sent.add(m)

let application = newApp(AppConfig(dataDir: "tmp/mail_example"))
application.bootstrap()

sendMail(application, MailMessage(
  fromName: "Support",
  fromAddress: "support@example.com",
  to: @[("", "user@example.com")],
  subject: "Hello",
  html: "<p>Hello from NimBase</p>",
))

application.close()
```

A typical SMTP-enabled settings patch:

```bash
curl -s -X PATCH http://127.0.0.1:8090/api/settings \
  -H "Authorization: Bearer $SUPERUSER_TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{
    "meta": {"senderName": "Support", "senderAddress": "support@example.com"},
    "smtp": {"enabled": true, "host": "smtp.example.com", "port": 587,
             "username": "user", "password": "secret", "authMethod": "PLAIN"}
  }'
```

## See also

- [Authentication](authentication.md)
- [Settings](settings.md)
- [Mailer library reference](../library/mailer.md)
- [Hooks reference](../library/hooks.md)
- [HTTP API: Settings](../api/settings.md)
- [Tools (security, cron, datetime, ...)](../library/tools.md)
