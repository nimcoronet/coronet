## SMTP mail client, MIME message builder and `sendmail` pipe.
##
## Port of PocketBase's `tools/mailer` (mailer.go, smtp.go, sendmail.go):
## the message type and address formatting follow `mailer.go`, the SMTP
## conversation (EHLO / STARTTLS / AUTH PLAIN|LOGIN / MAIL FROM / RCPT TO /
## DATA with dot-stuffing) follows `smtp.go` (which uses Go's net/smtp +
## mailyak), and the sendmail pipe follows `sendmail.go`.
##
## The module is a plain "tools" leaf: it knows nothing about the App/core
## types. Slow outbound mail should be queued on a background thread by the
## caller (see docs/ARCHITECTURE.md).

import std/[base64, net, osproc, streams, strutils, times]

import ./html2text
import ./mime
from ./security import pseudorandomString

const
  SmtpAuthPlain* = "PLAIN"   ## default SMTP auth method
  SmtpAuthLogin* = "LOGIN"   ## obsolete, but required by some providers (e.g. Outlook)

  ## Fallback for every SmtpConfig timeout left at 0.
  DefaultTimeoutMs* = 30_000

type
  MailAddress* = object
    ## A named email address (`RFC 5322` mailbox), like Go's `net/mail.Address`.
    name*: string             ## display name, may be empty
    address*: string          ## email part, e.g. "user@example.com"

  MailAttachment* = object
    filename*: string         ## name used in the MIME part / Content-Disposition
    contentType*: string      ## auto-detected with `detectMime` when empty
    content*: string         ## raw bytes
    inline*: bool             ## inline disposition instead of attachment
    contentId*: string        ## cid: for inline attachments (angle brackets optional)

  Message* = object
    fromAddr*: MailAddress
    to*, cc*, bcc*: seq[MailAddress]
    subject*, html*, text*: string
    headers*: seq[(string, string)]     ## custom headers; Date and Message-ID
                                        ## override the generated ones
    attachments*: seq[MailAttachment]

  SmtpConfig* = object
    host*: string
    port*: int
    username*, password*: string
    authMethod*: string       ## "PLAIN" (default) or "LOGIN"
    tls*: bool                ## implicit TLS from the start (e.g. port 465)
    localName*: string        ## EHLO/HELO name; defaults to "localhost";
                              ## required by some servers such as Gmail SMTP-relay
    ## Network timeouts in milliseconds; 0 (the default) selects
    ## `DefaultTimeoutMs` (30s) so existing callers compile unchanged.
    ## `connectTimeoutMs` bounds the TCP connect, `readTimeoutMs` bounds every
    ## wait for a server reply, and `writeTimeoutMs` bounds writes when the
    ## peer stops reading its socket.
    connectTimeoutMs*: int
    readTimeoutMs*: int
    writeTimeoutMs*: int

proc resolvedTimeout(ms: int): int =
  ## 0 or negative selects the default timeout.
  if ms > 0: ms else: DefaultTimeoutMs

# ---------------------------------------------------------------------------
# header value encoding (RFC 2047 / 5322)
# ---------------------------------------------------------------------------

proc stripLineBreaks(s: string): string =
  ## Guards against header injection: CR/LF never survive into a header line.
  if '\r' notin s and '\n' notin s:
    return s
  result = newStringOfCap(s.len)
  for c in s:
    if c == '\r' or c == '\n':
      result.add ' '
    else:
      result.add c

proc rfc2047Encode*(s: string): string =
  ## Encodes `s` as one or more RFC 2047 encoded-words (`=?UTF-8?Q?...?=`),
  ## folded with CRLF + space once an encoded-word would exceed 75 chars.
  ## Non-ASCII subjects and display names must use this.
  const Prefix = "=?UTF-8?Q?"
  var
    words: seq[string] = @[]
    cur = Prefix
  for c in s:
    # Q-encoding: space -> '_', literal only for printable non-specials,
    # everything else (including '=', '?', '_' and 8-bit bytes) as =XX.
    let enc = ord(c) > 0x7E or ord(c) < 0x21 or c == '=' or c == '?' or c == '_'
    let width = if enc: 3 else: 1
    if cur.len + width + 2 > 75: # keep room for the closing "?="
      cur.add "?="
      words.add cur
      cur = Prefix
    if enc:
      if c == ' ':
        cur.add '_'
      else:
        cur.add '=' & toHex(ord(c), 2)
    else:
      cur.add c
  if cur.len > Prefix.len:
    cur.add "?="
    words.add cur
  if words.len == 0:
    words.add Prefix & "?="
  result = words.join("\r\n ")

proc encodeHeaderValue*(s: string): string =
  ## Returns `s` unchanged when it is pure printable ASCII (header-safe),
  ## otherwise RFC 2047 encodes it (which also neutralizes CR/LF).
  var plain = true
  for c in s:
    if ord(c) < 0x20 or ord(c) > 0x7E:
      plain = false
      break
  if plain: s else: rfc2047Encode(s)

proc isAtext(s: string): bool =
  ## True when `s` is a bare RFC 5322 atom-like token that needs no quoting.
  if s.len == 0:
    return false
  for c in s:
    if c notin {'a'..'z', 'A'..'Z', '0'..'9', '!', '#', '$', '%', '&', '\'',
                '*', '+', '-', '/', '=', '?', '^', '_', '`', '{', '|', '}', '~', '.'}:
      return false
  true

proc encodeDisplayName(name: string): string =
  ## RFC 5322 display-name: bare when atext, quoted when printable ASCII,
  ## RFC 2047 encoded when it contains 8-bit bytes (mirrors Go's
  ## net/mail.Address.String()).
  let sanitized = stripLineBreaks(name)
  if isAtext(sanitized):
    return sanitized
  var ascii = true
  for c in sanitized:
    if ord(c) < 0x20 or ord(c) > 0x7E:
      ascii = false
      break
  if ascii:
    var q = "\""
    for c in sanitized:
      if c == '"' or c == '\\':
        q.add '\\'
      q.add c
    q.add '"'
    return q
  rfc2047Encode(sanitized)

proc formatAddress*(a: MailAddress, withName = true): string =
  ## RFC 5322 rendering of `a`.
  ##
  ## `withName = false` (or an empty name) keeps only the email part, matching
  ## PocketBase's `addressesToStrings(addresses, withName)`.
  let emailPart = stripLineBreaks(a.address)
  if withName and a.name.len > 0:
    result = encodeDisplayName(a.name) & " <" & emailPart & ">"
  else:
    result = emailPart

proc formatAddresses*(list: seq[MailAddress], withName = true): string =
  ## Comma-joined `formatAddress` list.
  result = ""
  for i, a in list:
    if i > 0:
      result.add ", "
    result.add formatAddress(a, withName)

proc checkHeaderName(name: string): string =
  ## Validates a custom header name (RFC 5322 token characters).
  if name.len == 0:
    raise newException(ValueError, "empty header name")
  for c in name:
    if c notin {'a'..'z', 'A'..'Z', '0'..'9', '-'}:
      raise newException(ValueError, "invalid header name: " & name)
  name

# ---------------------------------------------------------------------------
# body encodings (RFC 2045)
# ---------------------------------------------------------------------------

proc qpEncodeLine(line: string): string =
  ## Quoted-printable-encodes a single (CR/LF free) line:
  ## - literals are printable ASCII except '='; controls and 8-bit bytes -> =XX
  ## - trailing spaces/tabs are encoded (=20/=09) so MTAs cannot strip them
  ## - lines are soft-wrapped with "=\r\n" before exceeding 76 chars
  var endTrim = line.len
  while endTrim > 0 and (line[endTrim - 1] == ' ' or line[endTrim - 1] == '\t'):
    dec endTrim
  var
    outp = ""
    count = 0
  proc emitEncoded(b: int, count: var int, outp: var string) =
    if count + 3 > 75:
      outp.add "=\r\n"
      count = 0
    outp.add '=' & toHex(b, 2)
    count += 3
  for idx in 0 ..< endTrim:
    let b = ord(line[idx])
    if b == 0x3D or b < 0x20 or b > 0x7E: # '=' plus controls/8-bit bytes
      emitEncoded(b, count, outp)
    else:
      if count + 1 > 75:
        outp.add "=\r\n"
        count = 0
      outp.add line[idx]
      count += 1
  for idx in endTrim ..< line.len:
    emitEncoded(ord(line[idx]), count, outp)
  outp

proc qpEncode*(s: string): string =
  ## RFC 2045 quoted-printable encoding with CRLF line endings.
  ##
  ## Input line endings are normalized to CRLF (they become hard breaks);
  ## overlong lines are soft-wrapped at 76 chars.
  let norm = s.replace("\r\n", "\n").replace("\r", "\n")
  let lines = norm.split('\n')
  result = ""
  for i, l in lines:
    if i > 0:
      result.add "\r\n"
    result.add qpEncodeLine(l)

proc base64Wrapped*(s: string): string =
  ## RFC 2045 base64 body: lines of at most 76 chars, CRLF separated.
  let enc = base64.encode(s)
  result = ""
  var i = 0
  while i < enc.len:
    if i > 0:
      result.add "\r\n"
    let e = min(i + 76, enc.len)
    result.add enc[i ..< e]
    i = e

proc dotStuffing*(payload: string): string =
  ## SMTP DATA transparency (RFC 5321 4.5.2): every line of `payload`
  ## (CRLF line endings) that starts with "." gets a second "." prepended.
  result = ""
  var
    i = 0
    lineStart = true
  let n = payload.len
  while i < n:
    if lineStart and payload[i] == '.':
      result.add ".."
      inc i
      lineStart = false
      continue
    if payload[i] == '\r' and i + 1 < n and payload[i + 1] == '\n':
      result.add "\r\n"
      inc i, 2
      lineStart = true
      continue
    result.add payload[i]
    lineStart = false
    inc i

proc stripAngleBrackets(s: string): string =
  let t = s.strip()
  if t.len >= 2 and t[0] == '<' and t[^1] == '>':
    t[1 ..^ 2]
  else:
    t

proc quoteMimeParam(v: string): string =
  ## Quoted-string for `name=`/`filename=` parameters (CR/LF stripped,
  ## quotes/backslashes escaped).
  result = "\""
  for c in v:
    if c == '\r' or c == '\n':
      continue
    if c == '"' or c == '\\':
      result.add '\\'
    result.add c
  result.add '"'

# ---------------------------------------------------------------------------
# date / message-id helpers
# ---------------------------------------------------------------------------

proc rfc5322Date*(dt: DateTime): string =
  ## RFC 5322 date-time, e.g. "Thu, 18 Dec 2026 10:20:30 +0000".
  ##
  ## Always with a numeric zone offset (std/times renders "Z" for UTC, which
  ## only qualifies as an RFC 5322 obs-zone).
  let base = format(dt, "ddd', 'dd MMM yyyy HH:mm:ss")
  let off = dt.utcOffset # seconds; east of UTC is negative
  let sign = if -off >= 0: '+' else: '-'
  let a = abs(off)
  base & " " & sign & (a div 3600).intToStr(2) & ((a div 60) mod 60).intToStr(2)

proc defaultMessageId(m: Message): string =
  ## PocketBase format: `<random-string@from-domain>`, only when the from
  ## address has exactly one "@".
  let parts = m.fromAddr.address.split('@')
  if parts.len == 2:
    "<" & pseudorandomString(15) & "@" & parts[1] & ">"
  else:
    ""

proc findHeader(m: Message, name: string): string =
  for (k, v) in m.headers:
    if cmpIgnoreCase(k, name) == 0:
      return v
  ""

# ---------------------------------------------------------------------------
# buildMime
# ---------------------------------------------------------------------------

proc writeTextBodyPart(outp: var string, contentType, body: string) =
  ## Appends a complete quoted-printable text part (headers, blank line, body).
  outp.add "Content-Type: " & contentType & "; charset=UTF-8\r\n"
  outp.add "Content-Transfer-Encoding: quoted-printable\r\n"
  outp.add "\r\n"
  outp.add qpEncode(body)
  outp.add "\r\n"

proc buildMime*(m: Message): string =
  ## Builds the full RFC 5322 / MIME (RFC 2045) message for `m` with CRLF line
  ## endings:
  ##
  ## - `Date` and `Message-ID` headers are generated unless overridden through
  ##   `m.headers`.
  ## - `From`, `To`, `Cc` headers are included; `Bcc` recipients never appear
  ##   (envelope only).
  ## - The `Subject` is RFC 2047 encoded when it contains non-ASCII bytes.
  ## - `html` + `text` form a multipart/alternative body; when `text` is empty
  ##   it is auto-generated from `html` via `html2Text`.
  ## - Attachments wrap the alternative part in multipart/mixed; inline
  ##   attachments get a `Content-ID` header.
  ## - Bodies are quoted-printable (text) or base64 (attachments), wrapped at
  ##   76 chars per line.
  var outp = ""
  template addLine(s: string) =
    outp.add s
    outp.add "\r\n"

  # --- headers ------------------------------------------------------------
  let dateVal = findHeader(m, "Date")
  if dateVal.len > 0:
    addLine("Date: " & stripLineBreaks(dateVal))
  else:
    addLine("Date: " & rfc5322Date(now().utc))

  let msgIdVal = findHeader(m, "Message-ID")
  if msgIdVal.len > 0:
    addLine("Message-ID: " & stripLineBreaks(msgIdVal))
  else:
    let gen = defaultMessageId(m)
    if gen.len > 0:
      addLine("Message-ID: " & gen)

  addLine("From: " & formatAddress(m.fromAddr))
  if m.to.len > 0:
    addLine("To: " & formatAddresses(m.to))
  if m.cc.len > 0:
    addLine("Cc: " & formatAddresses(m.cc))
  addLine("Subject: " & encodeHeaderValue(m.subject))
  addLine("MIME-Version: 1.0")
  for (k, v) in m.headers:
    if cmpIgnoreCase(k, "Date") == 0 or cmpIgnoreCase(k, "Message-ID") == 0:
      continue # consumed above
    addLine(checkHeaderName(k) & ": " & stripLineBreaks(v))

  # --- body ---------------------------------------------------------------
  var textBody = m.text
  if textBody.len == 0 and m.html.len > 0:
    # try to generate a plain text version of the HTML
    textBody = html2Text(m.html)

  let altBoundary = "=_nb_" & pseudorandomString(20)
  let mixedBoundary = "=_nbm_" & pseudorandomString(20)

  if m.attachments.len == 0:
    if m.html.len > 0:
      addLine("Content-Type: multipart/alternative; boundary=\"" & altBoundary & "\"")
      addLine("")
      addLine("--" & altBoundary)
      writeTextBodyPart(outp, "text/plain", textBody)
      addLine("--" & altBoundary)
      writeTextBodyPart(outp, "text/html", m.html)
      addLine("--" & altBoundary & "--")
    else:
      writeTextBodyPart(outp, "text/plain", textBody)
  else:
    addLine("Content-Type: multipart/mixed; boundary=\"" & mixedBoundary & "\"")
    addLine("")
    addLine("--" & mixedBoundary)
    if m.html.len > 0:
      addLine("Content-Type: multipart/alternative; boundary=\"" & altBoundary & "\"")
      addLine("")
      addLine("--" & altBoundary)
      writeTextBodyPart(outp, "text/plain", textBody)
      addLine("--" & altBoundary)
      writeTextBodyPart(outp, "text/html", m.html)
      addLine("--" & altBoundary & "--")
    else:
      writeTextBodyPart(outp, "text/plain", textBody)
    for a in m.attachments:
      addLine("--" & mixedBoundary)
      var ct = a.contentType
      if ct.len == 0:
        ct = detectMime(a.content, a.filename)
      addLine("Content-Type: " & ct & "; name=" & quoteMimeParam(a.filename))
      if a.inline and a.contentId.len > 0:
        addLine("Content-ID: <" & stripAngleBrackets(a.contentId) & ">")
      addLine("Content-Transfer-Encoding: base64")
      addLine("Content-Disposition: " &
        (if a.inline: "inline" else: "attachment") &
        "; filename=" & quoteMimeParam(a.filename))
      addLine("")
      outp.add base64Wrapped(a.content)
      outp.add "\r\n"
    addLine("--" & mixedBoundary & "--")
  result = outp

# ---------------------------------------------------------------------------
# sendmail (local pipe)
# ---------------------------------------------------------------------------

proc sendmail*(m: Message, path = "/usr/sbin/sendmail") =
  ## Sends `m` by piping the `buildMime` output to `sendmail -t -i` (recipients
  ## are taken from the message headers).
  ##
  ## Raises `IOError` when the executable cannot be started or exits with a
  ## non-zero status. Like PocketBase, this client is recommended only for
  ## development/testing.
  let mime = buildMime(m)
  var p: Process = nil
  try:
    p = startProcess(path, args = ["-t", "-i"], options = {poUsePath})
  except OSError as e:
    raise newException(IOError, "failed to start sendmail (" & path & "): " & e.msg)
  defer: p.close()
  try:
    p.inputStream.write(mime)
    p.inputStream.close() # EOF so sendmail can finish reading the message
    let code = p.waitForExit()
    if code != 0:
      raise newException(IOError, "sendmail exited with code " & $code)
  except OSError as e:
    raise newException(IOError, "sendmail pipe error: " & e.msg)

# ---------------------------------------------------------------------------
# SMTP client
# ---------------------------------------------------------------------------

# --- socket-level send/recv timeouts ---------------------------------------
#
# std/net only offers timeouts for reads (recvLine's timeout parameter) and
# for connect; there is no public API for send/recv timeouts. Those are set
# directly on the socket handle with a minimal platform binding. The options
# stay in effect after a STARTTLS or implicit-TLS upgrade because the handle
# is reused, which also bounds the TLS handshake itself.

when defined(windows):
  const
    NbSolSocket = 0xffff'i32       # winsock2.h SOL_SOCKET
    NbSoRcvTimeo = 0x1006'i32      # winsock2.h SO_RCVTIMEO (milliseconds)
    NbSoSndTimeo = 0x1005'i32      # winsock2.h SO_SNDTIMEO (milliseconds)
    NbWsaEwouldBlock = 10035'i32   # WSAEWOULDBLOCK
  proc nbSetSockOpt(fd: cint, level, name: cint, value: ptr cint,
                    len: cuint): cint {.importc: "setsockopt", header: "winsock2.h".}
  proc nbGetLastError(): cint {.importc: "WSAGetLastError", header: "winsock2.h".}

  proc nbSetTimeOpt(fd: cint, name: cint, ms: int) =
    var v = cint(ms)
    if nbSetSockOpt(fd, NbSolSocket, name, addr v, sizeof(v).cuint) != 0:
      raise newException(OSError, "setsockopt(SO_*TIMEO) failed")

  proc nbWouldBlock(): bool =
    nbGetLastError() == NbWsaEwouldBlock
else:
  type
    NbTimeVal {.importc: "struct timeval", header: "<sys/time.h>".} = object
      sec {.importc: "tv_sec".}: clong
      usec {.importc: "tv_usec".}: clong
  # Read-only C symbols. Nim's own std/posix_other_consts.nim binds these
  # constants the same way for platforms without generated consts tables.
  var
    NbSolSocket {.importc: "SOL_SOCKET", header: "<sys/socket.h>".}: cint
    NbSoRcvTimeo {.importc: "SO_RCVTIMEO", header: "<sys/socket.h>".}: cint
    NbSoSndTimeo {.importc: "SO_SNDTIMEO", header: "<sys/socket.h>".}: cint
    NbErrno {.importc: "errno", header: "<errno.h>".}: cint
    NbEagain {.importc: "EAGAIN", header: "<errno.h>".}: cint
    NbEwouldBlock {.importc: "EWOULDBLOCK", header: "<errno.h>".}: cint
  proc nbSetSockOpt(fd: cint, level, name: cint, value: ptr NbTimeVal,
                    len: cuint): cint {.importc: "setsockopt", header: "<sys/socket.h>".}

  proc nbSetTimeOpt(fd: cint, name: cint, ms: int) =
    var tv: NbTimeVal
    tv.sec = clong(ms div 1000)
    tv.usec = clong((ms mod 1000) * 1000)
    if nbSetSockOpt(fd, NbSolSocket, name, addr tv, sizeof(tv).cuint) != 0:
      raise newException(OSError, "setsockopt(SO_*TIMEO) failed")

  proc nbWouldBlock(): bool =
    NbErrno == NbEagain or NbErrno == NbEwouldBlock

proc setSocketTimeouts*(sock: Socket, readMs, writeMs: int) =
  ## Bounds every raw syscall on the socket: the TLS handshake and any write
  ## to a peer that stopped reading (read waits are bounded separately by the
  ## explicit `recvLine` timeouts). Both values are in milliseconds.
  nbSetTimeOpt(sock.getFd().cint, NbSoRcvTimeo, readMs)
  nbSetTimeOpt(sock.getFd().cint, NbSoSndTimeo, writeMs)

type
  SmtpReply = tuple[code: int, text: string]

proc readReply(sock: Socket, timeoutMs: int): SmtpReply =
  ## Reads one (possibly multi-line) SMTP reply and returns its code + text.
  ## Raises a clear `IOError` when the server stays silent past `timeoutMs`.
  var
    code = -1
    lines: seq[string] = @[]
  while true:
    var line = ""
    try:
      line = sock.recvLine(timeout = timeoutMs)
    except TimeoutError:
      raise newException(IOError,
        "smtp: timeout waiting for server response (" & $timeoutMs & " ms)")
    except CatchableError as e:
      raise newException(IOError, "failed to read SMTP reply: " & e.msg)
    if line.len == 0:
      raise newException(IOError, "SMTP connection closed while waiting for a reply")
    if line.len < 3:
      raise newException(IOError, "malformed SMTP reply: " & line)
    var c = 0
    try:
      c = parseInt(line[0 .. 2])
    except ValueError:
      raise newException(IOError, "malformed SMTP reply: " & line)
    if code == -1:
      code = c
    elif c != code:
      raise newException(IOError, "inconsistent SMTP reply codes: " & line)
    if line.len == 3:
      break
    if line[3] == '-':
      if line.len > 4: lines.add line[4 ..^ 1] else: lines.add ""
      continue
    if line[3] == ' ':
      if line.len > 4: lines.add line[4 ..^ 1] else: lines.add ""
      break
    raise newException(IOError, "malformed SMTP reply: " & line)
  result = (code, lines.join("\n"))

proc expectReply(sock: Socket, cmd: string, timeoutMs: int): SmtpReply =
  ## Reads a reply and raises `IOError` (with the server reply) unless it is
  ## a 2xx/3xx code.
  result = readReply(sock, timeoutMs)
  let cls = result.code div 100
  if cls != 2 and cls != 3:
    raise newException(IOError, "SMTP command rejected (" & cmd & "): " &
      $result.code & " " & result.text)

proc sendCmd(sock: Socket, data: string, writeTimeoutMs: int) =
  ## Writes all of `data` to the socket.
  ##
  ## Uses the low-level `send` (raw result, no internal retry loop) together
  ## with the SO_SNDTIMEO socket option set in `sendSmtp`, so a peer that
  ## stops reading turns into EAGAIN/WSAEWOULDBLOCK and a clear timeout error
  ## instead of blocking the caller forever. Partial writes are resumed.
  var offset = 0
  while offset < data.len:
    let n = sock.send(cast[pointer](unsafeAddr data[offset]), data.len - offset)
    if n <= 0:
      if nbWouldBlock():
        raise newException(IOError, "smtp: timeout writing to the server (" &
          $writeTimeoutMs & " ms)")
      raise newException(IOError,
        "smtp: connection error while writing to the server")
    inc offset, n

proc parseEhloExtensions(text: string): seq[(string, string)] =
  ## Splits an EHLO reply text into (extension, params) pairs, keys uppercased.
  result = @[]
  for l in text.split('\n'):
    if l.len == 0:
      continue
    let sp = l.find(' ')
    if sp < 0:
      result.add (l.toUpperAscii, "")
    else:
      result.add (l[0 ..< sp].toUpperAscii, l[sp + 1 ..^ 1])

proc extParams(exts: seq[(string, string)], name: string): string =
  for (k, v) in exts:
    if k == name:
      return v
  ""

proc hasExtension(exts: seq[(string, string)], name: string): bool =
  for (k, _) in exts:
    if k == name:
      return true
  false

proc isLocalhostName(name: string): bool =
  name == "localhost" or name == "127.0.0.1" or name == "::1"

proc startTlsUpgrade(sock: Socket, host: string) =
  ## Upgrades an established connection with STARTTLS (opportunistic,
  ## certificate-verified). The socket-level SO_*TIMEO options set by
  ## `setSocketTimeouts` bound the handshake as well.
  when defined(ssl):
    let ctx = newContext(verifyMode = CVerifyPeer)
    try:
      ctx.wrapConnectedSocket(sock, handshakeAsClient, host)
    except CatchableError as e:
      raise newException(IOError,
        "smtp: TLS handshake with " & host & " failed: " & e.msg)
  else:
    raise newException(IOError,
      "STARTTLS/implicit TLS requires compiling with -d:ssl")

proc sendSmtp*(cfg: SmtpConfig, m: Message) =
  ## Sends `m` through the SMTP server described by `cfg` (blocking).
  ##
  ## Conversation: greeting <- EHLO (STARTTLS + re-EHLO when the server
  ## advertises it and `cfg.tls` is false) <- AUTH PLAIN/LOGIN when
  ## `cfg.username` is set <- MAIL FROM <- RCPT TO for every to/cc/bcc
  ## recipient <- dot-stuffed DATA payload <- QUIT.
  ##
  ## Credentials are only sent over TLS (implicit or STARTTLS-upgraded) or to
  ## a localhost host, mirroring Go's net/smtp behavior. Raises `IOError` with
  ## the server reply on any non-2xx/3xx response.
  ##
  ## Timeouts: `cfg.connectTimeoutMs` bounds the TCP connect and
  ## `cfg.readTimeoutMs`/`cfg.writeTimeoutMs` bound every wait for a server
  ## reply / every write, on the plain connection and after a STARTTLS or
  ## implicit-TLS upgrade. Any 0 value selects `DefaultTimeoutMs` (30s).
  ## A timed-out step raises `IOError` ("smtp: timeout ...").
  if cfg.host.len == 0:
    raise newException(ValueError, "SMTP host must not be empty")

  let connectTimeoutMs = resolvedTimeout(cfg.connectTimeoutMs)
  let readTimeoutMs = resolvedTimeout(cfg.readTimeoutMs)
  let writeTimeoutMs = resolvedTimeout(cfg.writeTimeoutMs)

  var sock = newSocket()
  defer: sock.close()
  try:
    sock.connect(cfg.host, Port(cfg.port), connectTimeoutMs)
  except TimeoutError:
    raise newException(IOError, "smtp: timeout connecting to server " &
      cfg.host & ":" & $cfg.port & " (" & $connectTimeoutMs & " ms)")
  except OSError as e:
    raise newException(IOError, "failed to connect to SMTP server " &
      cfg.host & ":" & $cfg.port & ": " & e.msg)

  # SO_RCVTIMEO/SO_SNDTIMEO on the handle: bounds the TLS handshake and any
  # write to a peer that stopped reading (replies are bounded separately by
  # the explicit recvLine timeouts below, and stay bounded after a TLS
  # upgrade since the handle is reused).
  try:
    setSocketTimeouts(sock, readTimeoutMs, writeTimeoutMs)
  except OSError as e:
    raise newException(IOError,
      "failed to set SMTP socket timeouts: " & e.msg)

  if cfg.tls:
    # implicit TLS (e.g. port 465): handshake right after connect
    startTlsUpgrade(sock, cfg.host)

  let greeting = readReply(sock, readTimeoutMs)
  if greeting.code div 100 != 2:
    raise newException(IOError, "SMTP server rejected the connection: " &
      $greeting.code & " " & greeting.text)

  let localName =
    if cfg.localName.len > 0: cfg.localName
    else: "localhost"

  sendCmd(sock, "EHLO " & localName & "\r\n", writeTimeoutMs)
  var ehloReply = expectReply(sock, "EHLO", readTimeoutMs)
  var exts = parseEhloExtensions(ehloReply.text)

  var startTlsDone = false
  if not cfg.tls and hasExtension(exts, "STARTTLS"):
    sendCmd(sock, "STARTTLS\r\n", writeTimeoutMs)
    discard expectReply(sock, "STARTTLS", readTimeoutMs)
    startTlsUpgrade(sock, cfg.host)
    startTlsDone = true
    # the extension list can change after the upgrade: EHLO again
    sendCmd(sock, "EHLO " & localName & "\r\n", writeTimeoutMs)
    ehloReply = expectReply(sock, "EHLO (after STARTTLS)", readTimeoutMs)
    exts = parseEhloExtensions(ehloReply.text)

  if cfg.username.len > 0:
    let authMethod =
      if cmpIgnoreCase(cfg.authMethod, SmtpAuthLogin) == 0: SmtpAuthLogin
      else: SmtpAuthPlain
    if not (cfg.tls or startTlsDone or isLocalhostName(cfg.host)):
      raise newException(IOError, "SMTP AUTH " & authMethod &
        " over an unencrypted non-localhost connection: refusing to send credentials")
    let authExt = extParams(exts, "AUTH")
    if authExt.len == 0:
      raise newException(IOError, "SMTP server does not advertise AUTH")
    if authMethod notin authExt.split():
      raise newException(IOError,
        "SMTP server does not advertise the AUTH " & authMethod & " method")
    if authMethod == SmtpAuthPlain:
      sendCmd(sock, "AUTH PLAIN " &
        base64.encode("\x00" & cfg.username & "\x00" & cfg.password) & "\r\n",
        writeTimeoutMs)
      discard expectReply(sock, "AUTH PLAIN", readTimeoutMs)
    else:
      sendCmd(sock, "AUTH LOGIN\r\n", writeTimeoutMs)
      discard expectReply(sock, "AUTH LOGIN", readTimeoutMs)
      sendCmd(sock, base64.encode(cfg.username) & "\r\n", writeTimeoutMs)
      discard expectReply(sock, "AUTH LOGIN (username)", readTimeoutMs)
      sendCmd(sock, base64.encode(cfg.password) & "\r\n", writeTimeoutMs)
      discard expectReply(sock, "AUTH LOGIN (password)", readTimeoutMs)

  sendCmd(sock, "MAIL FROM:<" & m.fromAddr.address & ">\r\n", writeTimeoutMs)
  discard expectReply(sock, "MAIL FROM", readTimeoutMs)

  for r in m.to & m.cc & m.bcc:
    sendCmd(sock, "RCPT TO:<" & r.address & ">\r\n", writeTimeoutMs)
    discard expectReply(sock, "RCPT TO", readTimeoutMs)

  sendCmd(sock, "DATA\r\n", writeTimeoutMs)
  discard expectReply(sock, "DATA", readTimeoutMs) # 354

  let payload = dotStuffing(buildMime(m))
  if payload.endsWith("\r\n"):
    sendCmd(sock, payload & ".\r\n", writeTimeoutMs)
  else:
    sendCmd(sock, payload & "\r\n.\r\n", writeTimeoutMs)
  discard expectReply(sock, "end of DATA", readTimeoutMs)

  sendCmd(sock, "QUIT\r\n", writeTimeoutMs)
  # some servers close right after the DATA terminator; tolerate a missing
  # QUIT reply but not an explicit rejection
  var quitLine = ""
  try:
    quitLine = sock.recvLine(timeout = readTimeoutMs)
  except CatchableError:
    quitLine = "" # transport went away; the message is already accepted
  if quitLine.len >= 3:
    var code = -1
    try:
      code = parseInt(quitLine[0 .. 2])
    except ValueError:
      discard # lenient about a trailing malformed line
    if code > 0 and code div 100 != 2:
      raise newException(IOError, "SMTP QUIT rejected: " & quitLine)
