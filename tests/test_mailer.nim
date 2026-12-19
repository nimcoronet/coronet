import std/[base64, net, os, sequtils, strutils, times, typedthreads, unittest]

import coronet/tools/[html2text, mailer]

# ---------------------------------------------------------------------------
# parsing helpers for MIME structure assertions
# ---------------------------------------------------------------------------

proc headerBlock(mime: string): string =
  ## The header section (unfolded), without the trailing blank line.
  let idx = mime.find("\r\n\r\n")
  let head = if idx < 0: mime else: mime[0 ..< idx]
  head.replace("\r\n ", " ") # unfold continuation lines

proc headerValue(mime: string, name: string): string =
  for l in headerBlock(mime).split("\r\n"):
    if l.toLowerAscii.startsWith(name.toLowerAscii & ":"):
      return l[name.len + 1 ..^ 1].strip()
  ""

proc hasHeader(mime: string, name: string): bool =
  headerValue(mime, name).len > 0 or
    headerBlock(mime).split("\r\n").anyIt(it.toLowerAscii.startsWith(name.toLowerAscii & ":"))

proc bodyBlock(mime: string): string =
  let idx = mime.find("\r\n\r\n")
  if idx < 0: "" else: mime[idx + 4 ..^ 1]

proc boundaryOf(contentType: string): string =
  let marker = "boundary=\""
  let i = contentType.find(marker)
  if i < 0:
    return ""
  let k = i + marker.len
  let e = contentType.find('"', k)
  if e < 0:
    return ""
  contentType[k ..< e]

proc splitParts(body, boundary: string): seq[string] =
  ## Splits a multipart body into raw chunks (headers + blank line + body),
  ## boundary lines removed.
  result = @[]
  var
    cur: seq[string] = @[]
    started = false
  for l in body.split("\r\n"):
    if l == "--" & boundary:
      if started:
        result.add cur.join("\r\n")
      cur = @[]
      started = true
      continue
    if l == "--" & boundary & "--":
      if started:
        result.add cur.join("\r\n")
      return
    if started:
      cur.add l

proc partHeader(chunk, name: string): string =
  let idx = chunk.find("\r\n\r\n")
  let head = if idx < 0: chunk else: chunk[0 ..< idx]
  for l in head.split("\r\n"):
    if l.toLowerAscii.startsWith(name.toLowerAscii & ":"):
      return l[name.len + 1 ..^ 1].strip()
  ""

proc partBody(chunk: string): string =
  let idx = chunk.find("\r\n\r\n")
  if idx < 0: "" else: chunk[idx + 4 ..^ 1]

proc hasHeaderPart(chunk, name: string): bool =
  partHeader(chunk, name).len > 0

proc hval(c: char): int =
  case c
  of '0'..'9': ord(c) - ord('0')
  of 'a'..'f': ord(c) - ord('a') + 10
  of 'A'..'F': ord(c) - ord('A') + 10
  else: -1

proc qpDecode(s: string): string =
  ## Minimal quoted-printable decoder for test assertions.
  result = ""
  var i = 0
  let n = s.len
  while i < n:
    if s[i] == '=':
      if i + 2 < n and hval(s[i + 1]) >= 0 and hval(s[i + 2]) >= 0:
        result.add char(hval(s[i + 1]) * 16 + hval(s[i + 2]))
        inc i, 3
      elif i + 2 < n and s[i + 1] == '\r' and s[i + 2] == '\n':
        inc i, 3 # soft break
      else:
        result.add s[i]
        inc i
    else:
      result.add s[i]
      inc i

proc b64DecodeLines(s: string): string =
  decode(s.replace("\r\n", ""))

proc unstuff(s: string): string =
  ## Removes SMTP dot-stuffing.
  s.split("\r\n").mapIt(
    if it.startsWith(".."): it[1 ..^ 1] else: it).join("\r\n")

proc normBoundaries(mime: string): string =
  ## Replaces every random MIME boundary with a fixed token so two
  ## independently generated messages can be compared byte for byte.
  result = mime
  var bs: seq[string] = @[]
  var i = 0
  while true:
    let j = result.find("boundary=\"", i)
    if j < 0:
      break
    let k = j + 10
    let e = result.find('"', k)
    bs.add result[k ..< e]
    i = e + 1
  for idx, b in bs:
    result = result.replace(b, "BNDB" & $idx)

proc allLinesCrlf(s: string): bool =
  for i, c in s:
    if c == '\n' and (i == 0 or s[i - 1] != '\r'):
      return false
  true

# ---------------------------------------------------------------------------
# fake SMTP server (background thread) + scenario runner
# ---------------------------------------------------------------------------

const
  smNormal = 0       # happy path, advertises AUTH PLAIN LOGIN
  smRejectMail = 1   # rejects MAIL FROM with 550
  smAdvertiseTls = 2 # advertises STARTTLS but answers 454
  smNoAuth = 3       # does not advertise AUTH at all
  smSilent = 4       # accepts the connection and never sends a byte
  smStallAfterEhlo = 5 # answers the greeting + EHLO, then goes silent
  smStallInData = 6  # answers through "354 go ahead", then stops reading

var fakeCh: Channel[string]
fakeCh.open()

## smStallInData servers block on this channel (without reading their
## socket) until the test releases them.
var stallCh: Channel[string]
stallCh.open()

proc idxStartingWith(xs: seq[string], prefix: string, exact = false): int =
  for i, x in xs:
    if (if exact: x == prefix else: x.startsWith(prefix)):
      return i
  -1

proc srvRecv(client: Socket): tuple[line: string, alive: bool] =
  ## Reads one CRLF-terminated line. `alive=false` means the client is gone.
  ##
  ## NB: std/net's recvLine yields the bare "\r\n" itself for empty lines and
  ## "" when the socket is disconnected.
  var l = ""
  try:
    l = client.recvLine(timeout = 15_000)
  except CatchableError:
    return ("", false)
  if l.len == 0:
    return ("", false) # disconnected
  if l == "\r\n":
    return ("", true) # empty line
  if l.endsWith("\r"):
    l.setLen(l.len - 1)
  (l, true)

proc fakeSmtpServer(mode: int) {.thread.} =
  var server = newSocket()
  var client: owned(Socket) = nil
  defer:
    fakeCh.send("END")
    if client != nil:
      client.close()
    server.close()
  try:
    server.bindAddr(Port(0))
    server.listen()
    let (_, port) = server.getLocalAddr()
    fakeCh.send("PORT " & $port)
    var address = ""
    server.acceptAddr(client, address)
    if mode != smSilent:
      client.send("220 fake.local ESMTP Coronet-test\r\n")
    var stall = false # smStallAfterEhlo turns this on after its EHLO reply
    while true:
      let (line, alive) = srvRecv(client)
      if not alive:
        break
      if stall:
        # keep draining whatever the client sends, but never reply again
        continue
      if line.startsWith("EHLO"):
        fakeCh.send("CMD " & line)
        var exts = @["250-fake.local"]
        if mode == smAdvertiseTls:
          exts.add "250-STARTTLS"
        if mode != smNoAuth:
          exts.add "250-AUTH PLAIN LOGIN"
        exts.add "250 8BITMIME"
        client.send(exts.join("\r\n") & "\r\n")
        if mode == smStallAfterEhlo:
          stall = true # one EHLO reply, then silence
      elif line.startsWith("STARTTLS"):
        fakeCh.send("CMD " & line)
        client.send("454 TLS not available\r\n")
      elif line.startsWith("AUTH PLAIN"):
        fakeCh.send("CMD " & line)
        client.send("235 2.7.0 accepted\r\n")
      elif line.startsWith("AUTH LOGIN"):
        fakeCh.send("CMD " & line)
        client.send("334 " & encode("Username:") & "\r\n")
        let (u, alive1) = srvRecv(client)
        fakeCh.send("CMD " & u)
        if not alive1:
          break
        client.send("334 " & encode("Password:") & "\r\n")
        let (pw, alive2) = srvRecv(client)
        fakeCh.send("CMD " & pw)
        if not alive2:
          break
        client.send("235 2.7.0 accepted\r\n")
      elif line.startsWith("MAIL FROM"):
        fakeCh.send("CMD " & line)
        if mode == smRejectMail:
          client.send("550 5.7.1 relaying denied\r\n")
        else:
          client.send("250 ok\r\n")
      elif line.startsWith("RCPT TO"):
        fakeCh.send("CMD " & line)
        client.send("250 ok\r\n")
      elif line.startsWith("DATA"):
        fakeCh.send("CMD " & line)
        if mode == smStallInData:
          # reply 354, then stop reading the socket entirely: the client's
          # buffers fill up and its SO_SNDTIMEO write timeout must fire.
          # Block on the channel (not the socket) until the test releases us.
          client.send("354 go ahead\r\n")
          fakeCh.send("STALLED")
          discard stallCh.recv()
          break
        client.send("354 go ahead\r\n")
        var data = ""
        while true:
          let (l, alive) = srvRecv(client)
          if not alive:
            break
          if l == ".":
            break
          data.add l
          data.add "\r\n"
        fakeCh.send("DATA " & encode(data))
        client.send("250 message accepted\r\n")
      elif line.startsWith("QUIT"):
        fakeCh.send("CMD " & line)
        client.send("221 bye\r\n")
        break
      else:
        fakeCh.send("CMD " & line)
        client.send("250 ok\r\n")
  except CatchableError:
    discard # the transcript + END are still delivered via the defer

type
  Scenario = tuple[cmds: seq[string], data: string, errMsg: string]

proc runScenario(mode: int, cfg: var SmtpConfig, m: Message): Scenario =
  ## Runs `fakeSmtpServer` in the background, executes the client call and
  ## returns the recorded transcript. Client errors are captured in `errMsg`
  ## (empty on success) so failure scenarios can be asserted too.
  while fakeCh.ready():
    discard fakeCh.recv() # drop leftovers from earlier scenarios
  var t: Thread[int]
  createThread(t, fakeSmtpServer, mode)
  let portLine = fakeCh.recv()
  doAssert portLine.startsWith("PORT "), "unexpected channel message: " & portLine
  cfg.port = portLine[5 ..^ 1].parseInt
  var errMsg = ""
  try:
    sendSmtp(cfg, m)
  except CatchableError as e:
    errMsg = e.msg
  joinThread(t)
  var
    cmds: seq[string] = @[]
    data = ""
  while true:
    let msg = fakeCh.recv()
    if msg == "END":
      break
    if msg.startsWith("CMD "):
      cmds.add msg[4 ..^ 1]
    elif msg.startsWith("DATA "):
      data = decode(msg[5 ..^ 1])
  result = (cmds, data, errMsg)

# ---------------------------------------------------------------------------
# shared fixtures
# ---------------------------------------------------------------------------

proc fixedTestMessage(): Message =
  ## Message with a fixed Date/Message-ID so generated output is byte-stable
  ## (boundaries are still random; use `normBoundaries` to compare).
  Message(
    fromAddr: MailAddress(name: "Coronet", address: "noreply@coronet.test"),
    to: @[MailAddress(name: "To One", address: "to1@example.com"),
          MailAddress(address: "to2@example.com")],
    cc: @[MailAddress(address: "cc@example.com")],
    bcc: @[MailAddress(address: "bcc@example.com")],
    subject: "Test subject",
    html: "<p>Hello <b>world</b>!</p>",
    # a line starting with "." exercises the SMTP dot-stuffing
    text: ".first line starts with a dot\r\nsecond line",
    headers: @{"Date": "Thu, 18 Dec 2026 10:20:30 +0000",
               "Message-ID": "<fixed-id@coronet.test>"},
  )

proc plainConfig(): SmtpConfig =
  SmtpConfig(host: "127.0.0.1", username: "testuser", password: "secret")

# ===========================================================================
# buildMime
# ===========================================================================

suite "mailer address formatting":
  test "formatAddress mirrors Go's addressesToStrings":
    let addrs = @[MailAddress(name: "John Doe", address: "test1@example.com"),
                  MailAddress(name: "Jane Doe", address: "test2@example.com")]
    check formatAddresses(addrs) ==
      "\"John Doe\" <test1@example.com>, \"Jane Doe\" <test2@example.com>"
    check formatAddresses(addrs, withName = false) ==
      "test1@example.com, test2@example.com"

  test "bare addresses when the name is empty":
    check formatAddress(MailAddress(name: "", address: "x@example.com")) ==
      "x@example.com"
    check formatAddress(MailAddress(name: "", address: "x@example.com"),
        withName = false) == "x@example.com"

  test "atext names stay unquoted":
    check formatAddress(MailAddress(name: "support", address: "x@example.com")) ==
      "support <x@example.com>"

  test "quotes and backslashes in names are escaped":
    check formatAddress(MailAddress(name: "Weird \"Name\"", address: "x@y.zz")) ==
      "\"Weird \\\"Name\\\"\" <x@y.zz>"

  test "non-ASCII display names are RFC 2047 encoded":
    check formatAddress(MailAddress(name: "Ünïcode 名前", address: "x@y.zz")) ==
      "=?UTF-8?Q?=C3=9Cn=C3=AFcode_=E5=90=8D=E5=89=8D?= <x@y.zz>"

suite "mailer encodings":
  test "rfc5322Date":
    let dt = dateTime(2026, mDec, 18, 10, 20, 30, 0, utc())
    check rfc5322Date(dt) == "Fri, 18 Dec 2026 10:20:30 +0000"
    # dates built by buildMime are always UTC
    let d = headerValue(buildMime(Message(
      fromAddr: MailAddress(address: "a@b.c"),
      subject: "s")), "Date")
    check d.len == 31 and d[3] == ',' and d.endsWith(" +0000")

  test "qpEncode basics":
    check qpEncode("Hello world") == "Hello world"
    check qpEncode("a=b") == "a=3Db"
    check qpEncode("résumé") == "r=C3=A9sum=C3=A9"
    # only the trailing whitespace needs protection from MTA stripping
    check qpEncode("trailing spaces  ") == "trailing spaces=20=20"
    check qpEncode("tab\there") == "tab=09here"

  test "qpEncode normalizes line endings and hard breaks reset the counter":
    check qpEncode("one\ntwo") == "one\r\ntwo"
    check qpEncode("one\r\ntwo") == "one\r\ntwo"
    check qpEncode("one\r\ntwo\r\n") == "one\r\ntwo\r\n"

  test "qpEncode wraps at 76 chars with soft breaks":
    let long = 'a'.repeat(100)
    let enc = qpEncode(long)
    let lines = enc.split("\r\n")
    check lines.len == 2
    check lines[0].len == 76 # 75 literals + '='
    check lines[0][^1] == '='
    check lines[1] == 'a'.repeat(25)
    check qpDecode(enc) == long
    for l in qpEncode('x'.repeat(500)).split("\r\n"):
      check l.len <= 76

  test "base64Wrapped wraps at 76 chars":
    let raw = "z".repeat(200)
    let enc = base64Wrapped(raw)
    let lines = enc.split("\r\n")
    for l in lines:
      check l.len <= 76
    check b64DecodeLines(enc) == raw
    check base64Wrapped("") == ""

  test "rfc2047Encode":
    check encodeHeaderValue("plain subject") == "plain subject"
    check encodeHeaderValue("Grüße") == "=?UTF-8?Q?Gr=C3=BC=C3=9Fe?="
    # CR/LF must never pass through (header injection guard)
    check encodeHeaderValue("a\r\nb: x") == "=?UTF-8?Q?a=0D=0Ab:_x?="
    # like Go's mime.QEncoding, pure printable ASCII passes through as-is
    check encodeHeaderValue("has?special=chars_") == "has?special=chars_"
    # long non-ASCII values fold into multiple encoded-words
    let longEnc = rfc2047Encode("é".repeat(60))
    for w in longEnc.split("\r\n "):
      check w.len <= 75
      check w.startsWith("=?UTF-8?Q?") and w.endsWith("?=")
    let unfolded = longEnc.replace("=?UTF-8?Q?", "").replace("?=", "")
      .replace("\r\n ", "")
    # 60 x 2-byte UTF-8 runes encoded as =XX=XX triples
    check unfolded.len == 60 * 2 * 3

  test "dotStuffing":
    check dotStuffing("a\r\nb") == "a\r\nb"
    check dotStuffing(".a\r\n.b\r\nc") == "..a\r\n..b\r\nc"
    check dotStuffing(".first") == "..first"
    check dotStuffing("no dot here ..\r\nstill no") == "no dot here ..\r\nstill no"
    check dotStuffing("") == ""
    check unstuff(dotStuffing(".a\r\n..b\r\nnormal")) == ".a\r\n..b\r\nnormal"

suite "mailer buildMime":
  test "text-only message":
    let m = Message(fromAddr: MailAddress(address: "a@b.c"),
                    to: @[MailAddress(address: "t@x.y")],
                    subject: "plain", text: "just text")
    let mime = buildMime(m)
    check mime.startsWith("Date: ")
    check hasHeader(mime, "Message-ID")
    check headerValue(mime, "Message-ID") == "<" &
      headerValue(mime, "Message-ID")[1 ..^ 1] # angle-bracketed
    let msgId = headerValue(mime, "Message-ID")
    check msgId[0] == '<' and msgId[^1] == '>'
    check msgId[1 ..^ 1].split('@') == @["15chars", "b.c"] or
      msgId.endsWith("@b.c>")
    check msgId[1 .. msgId.find('@') - 1].len == 15
    check headerValue(mime, "From") == "a@b.c"
    check headerValue(mime, "To") == "t@x.y"
    check headerValue(mime, "Subject") == "plain"
    check headerValue(mime, "MIME-Version") == "1.0"
    check headerValue(mime, "Content-Type") == "text/plain; charset=UTF-8"
    check headerValue(mime, "Content-Transfer-Encoding") == "quoted-printable"
    check qpDecode(bodyBlock(mime)) == "just text\r\n" # body ends with CRLF
    check allLinesCrlf(mime)

  test "message-id is skipped when the from address has no domain":
    let mime = buildMime(Message(fromAddr: MailAddress(address: "nodomain"),
        subject: "s"))
    check not hasHeader(mime, "Message-ID")

  test "Date and Message-ID headers can be overridden":
    let m = Message(fromAddr: MailAddress(address: "a@b.c"),
                    subject: "s", text: "x",
                    headers: @{"Date": "Mon, 01 Jan 2024 00:00:00 +0000",
                               "Message-ID": "<custom@id>"})
    let mime = buildMime(m)
    check headerValue(mime, "Date") == "Mon, 01 Jan 2024 00:00:00 +0000"
    check headerValue(mime, "Message-ID") == "<custom@id>"
    check mime.count("Message-ID: ") == 1
    check mime.count("Date: ") == 1

  test "custom headers are appended":
    let m = Message(fromAddr: MailAddress(address: "a@b.c"), subject: "s",
                    text: "x", headers: @{"X-Mailer": "coronet", "Reply-To": "r@b.c"})
    let mime = buildMime(m)
    check headerValue(mime, "X-Mailer") == "coronet"
    check headerValue(mime, "Reply-To") == "r@b.c"

  test "invalid custom header names raise ValueError":
    expect ValueError:
      discard buildMime(Message(fromAddr: MailAddress(address: "a@b.c"),
          subject: "s", text: "x", headers: @{"Bad Header": "v"}))

  test "header injection is blocked":
    let m = Message(fromAddr: MailAddress(address: "a@b.c"), subject: "s",
                    text: "x",
                    headers: @{"X-Evil": "v\r\nBcc: evil@attacker.example"})
    let mime = buildMime(m)
    check not mime.contains("\r\nBcc: evil@attacker.example")

  test "bcc recipients never appear in the generated headers":
    let m = Message(fromAddr: MailAddress(address: "a@b.c"),
                    to: @[MailAddress(address: "t@x.y")],
                    bcc: @[MailAddress(address: "secret@hidden.z")],
                    subject: "s", text: "x")
    let mime = buildMime(m)
    check not mime.contains("secret@hidden.z")
    check not mime.contains("Bcc")

  test "html + auto-generated text build a multipart/alternative body":
    let m = Message(fromAddr: MailAddress(address: "a@b.c"),
                    to: @[MailAddress(address: "t@x.y")],
                    subject: "s", html: "<p>Hello <b>world</b>!</p><p>Bye</p>")
    let mime = buildMime(m)
    let ct = headerValue(mime, "Content-Type")
    check ct.startsWith("multipart/alternative; boundary=\"")
    let b = boundaryOf(ct)
    check b.len > 0
    let parts = splitParts(bodyBlock(mime), b)
    check parts.len == 2
    check partHeader(parts[0], "Content-Type") == "text/plain; charset=UTF-8"
    check partHeader(parts[0], "Content-Transfer-Encoding") == "quoted-printable"
    check qpDecode(partBody(parts[0])) == html2Text(m.html)
    check partHeader(parts[1], "Content-Type") == "text/html; charset=UTF-8"
    check qpDecode(partBody(parts[1])) == m.html

  test "explicit text is used as-is":
    let m = Message(fromAddr: MailAddress(address: "a@b.c"), subject: "s",
                    html: "<p>h</p>", text: "explicit")
    let mime = buildMime(m)
    let b = boundaryOf(headerValue(mime, "Content-Type"))
    let parts = splitParts(bodyBlock(mime), b)
    check qpDecode(partBody(parts[0])) == "explicit"

  test "non-ASCII subjects get RFC 2047 encoded":
    let m = Message(fromAddr: MailAddress(address: "a@b.c"),
                    subject: "Grüße aus München", text: "x")
    let mime = buildMime(m)
    check headerValue(mime, "Subject") == "=?UTF-8?Q?Gr=C3=BC=C3=9Fe_aus_M=C3=BCnchen?="

  test "attachments wrap the alternative part in multipart/mixed":
    let png = "\x89PNG\r\n\x1a\n" & "0123456789abcdef".repeat(10)
    let m = Message(fromAddr: MailAddress(address: "a@b.c"), subject: "s",
                    html: "<p>h</p>",
                    attachments: @[
                      MailAttachment(filename: "pic.png", contentType: "",
                        content: png),
                      MailAttachment(filename: "data.bin", contentType: "",
                        content: "\x00\x01\x02raw", inline: true,
                        contentId: "<cid-1>")])
    let mime = buildMime(m)
    let mixB = boundaryOf(headerValue(mime, "Content-Type"))
    check mixB.len > 0
    let parts = splitParts(bodyBlock(mime), mixB)
    check parts.len == 3
    # first sub-part is the alternative body
    check partHeader(parts[0], "Content-Type").startsWith("multipart/alternative")
    let altB = boundaryOf(partHeader(parts[0], "Content-Type"))
    check splitParts(partBody(parts[0]), altB).len == 2
    # regular attachment
    check partHeader(parts[1], "Content-Type") == "image/png; name=\"pic.png\""
    check partHeader(parts[1], "Content-Transfer-Encoding") == "base64"
    check partHeader(parts[1], "Content-Disposition") ==
      "attachment; filename=\"pic.png\""
    check b64DecodeLines(partBody(parts[1])) == png
    check not hasHeaderPart(parts[1], "Content-ID")
    # inline attachment
    check partHeader(parts[2], "Content-Disposition") ==
      "inline; filename=\"data.bin\""
    check partHeader(parts[2], "Content-ID") == "<cid-1>"
    check b64DecodeLines(partBody(parts[2])) == "\x00\x01\x02raw"
    # base64 body lines respect the 76-char limit
    for l in partBody(parts[1]).split("\r\n"):
      check l.len <= 76

suite "mailer sendmail":
  test "pipes the message to sendmail -t -i":
    let m = fixedTestMessage()
    let suffix = "coronet_test_sendmail_" & $getCurrentProcessId() & ".txt"
    let outFile = getTempDir() / suffix
    let script = getTempDir() / ("coronet_test_sendmail_" &
      $getCurrentProcessId() & ".sh")
    defer:
      if fileExists(script): removeFile(script)
      if fileExists(outFile): removeFile(outFile)
    writeFile(script,
      "#!/bin/sh\n" &
      "echo \"$@\" > \"" & outFile & "\"\n" &
      "cat >> \"" & outFile & "\"\n")
    setFilePermissions(script, {fpUserRead, fpUserWrite, fpUserExec})
    sendmail(m, script)
    let content = readFile(outFile)
    let nl = content.find('\n')
    check content[0 ..< nl] == "-t -i"
    # the piped payload is the exact buildMime output (modulo random boundaries)
    check normBoundaries(content[nl + 1 ..^ 1]) == normBoundaries(buildMime(m))

  test "missing sendmail executable raises IOError":
    expect IOError:
      sendmail(fixedTestMessage(), "/nonexistent/coronet-sendmail-path")

# ===========================================================================
# sendSmtp end-to-end against the fake server
# ===========================================================================

suite "mailer sendSmtp":
  test "happy path: AUTH PLAIN, all recipients, dot-stuffed DATA":
    var cfg = plainConfig()
    let m = fixedTestMessage()
    let (cmds, data, errMsg) = runScenario(smNormal, cfg, m)
    checkpoint("errMsg: " & errMsg)
    check errMsg == ""

    # EHLO with the default localName
    check cmds.len > 0 and cmds[0] == "EHLO localhost"

    # AUTH PLAIN carries base64(\0user\0pass)
    let authIdx = idxStartingWith(cmds, "AUTH PLAIN ")
    check authIdx > 0
    check decode(cmds[authIdx][11 ..^ 1]) == "\x00testuser\x00secret"

    # envelope: MAIL FROM + RCPT TO for to, cc AND bcc, then DATA
    let mailIdx = idxStartingWith(cmds, "MAIL FROM:")
    let dataIdx = idxStartingWith(cmds, "DATA", exact = true)
    check mailIdx > authIdx and dataIdx > mailIdx
    check cmds[mailIdx] == "MAIL FROM:<noreply@coronet.test>"
    let rcpts = cmds.filterIt(it.startsWith("RCPT TO:"))
    check rcpts == @["RCPT TO:<to1@example.com>", "RCPT TO:<to2@example.com>",
                    "RCPT TO:<cc@example.com>", "RCPT TO:<bcc@example.com>"]
    check cmds[dataIdx + 1] == "QUIT" # everything after DATA is payload
    check cmds[^1] == "QUIT"

    # the DATA payload is the full buildMime output (modulo random boundaries)
    check normBoundaries(unstuff(data)) == normBoundaries(buildMime(m))

    # dot-stuffing on the wire: the ".first line..." text body line was stuffed
    check data.contains("\r\n\r\n..first line starts with a dot")
    check unstuff(data).contains("\r\n\r\n.first line starts with a dot")
    # Bcc stayed envelope-only
    check not data.contains("Bcc:")
    check not data.contains("bcc@example.com")
    check allLinesCrlf(data)

  test "without credentials no AUTH command is sent":
    var cfg = plainConfig()
    cfg.username = ""
    cfg.password = ""
    let (cmds, data, errMsg) = runScenario(smNormal, cfg, fixedTestMessage())
    check errMsg == ""
    check not cmds.anyIt(it.startsWith("AUTH"))
    check cmds.anyIt(it.startsWith("MAIL FROM:"))
    check data.len > 0

  test "AUTH LOGIN flow with custom EHLO name":
    var cfg = plainConfig()
    cfg.authMethod = "LOGIN"
    cfg.localName = "ehlo.coronet.test"
    let m = fixedTestMessage()
    let (cmds, data, errMsg) = runScenario(smNormal, cfg, m)
    check errMsg == ""
    check cmds[0] == "EHLO ehlo.coronet.test"
    let loginIdx = idxStartingWith(cmds, "AUTH LOGIN", exact = true)
    check loginIdx > 0
    check decode(cmds[loginIdx + 1]) == "testuser"
    check decode(cmds[loginIdx + 2]) == "secret"
    check normBoundaries(unstuff(data)) == normBoundaries(buildMime(m))

  test "server error replies raise IOError carrying the reply":
    var cfg = plainConfig()
    let (cmds, _, errMsg) = runScenario(smRejectMail, cfg, fixedTestMessage())
    check "550" in errMsg and "relaying denied" in errMsg
    check "MAIL FROM" in errMsg
    check cmds.anyIt(it.startsWith("AUTH PLAIN"))
    check cmds.anyIt(it.startsWith("MAIL FROM:"))

  test "STARTTLS is attempted when the server advertises it":
    var cfg = plainConfig()
    let (cmds, _, errMsg) = runScenario(smAdvertiseTls, cfg, fixedTestMessage())
    check "STARTTLS" in cmds
    check "454" in errMsg

  test "missing AUTH advertisement raises":
    var cfg = plainConfig()
    let (_, _, errMsg) = runScenario(smNoAuth, cfg, fixedTestMessage())
    check errMsg.len > 0
    check "does not advertise AUTH" in errMsg

  test "empty host raises ValueError":
    expect ValueError:
      sendSmtp(SmtpConfig(host: "", port: 1), fixedTestMessage())

  # -------------------------------------------------------------------
  # network timeouts
  # -------------------------------------------------------------------

  test "read timeout when the server accepts but never replies":
    var cfg = plainConfig()
    cfg.username = "" # no AUTH needed: the greeting wait is what stalls
    cfg.connectTimeoutMs = 1000
    cfg.readTimeoutMs = 1000
    cfg.writeTimeoutMs = 1000
    let t0 = epochTime()
    let (cmds, _, errMsg) = runScenario(smSilent, cfg, fixedTestMessage())
    let elapsed = epochTime() - t0
    check "smtp: timeout waiting for server response" in errMsg
    check cmds.len == 0 # the client gave up before sending any command
    check elapsed >= 0.8 # the ~1s timeout was actually waited, not skipped
    check elapsed <= 6.0 # and it is nowhere near a permanent hang

  test "read timeout when the server stalls after EHLO":
    var cfg = plainConfig()
    cfg.username = ""
    cfg.connectTimeoutMs = 1000
    cfg.readTimeoutMs = 1000
    cfg.writeTimeoutMs = 1000
    let t0 = epochTime()
    let (cmds, _, errMsg) = runScenario(smStallAfterEhlo, cfg, fixedTestMessage())
    let elapsed = epochTime() - t0
    check "smtp: timeout waiting for server response" in errMsg
    # EHLO went through, then the stall hit the MAIL FROM wait
    check cmds.len == 1 and cmds[0] == "EHLO localhost"
    check elapsed >= 0.8
    check elapsed <= 6.0

  test "write timeout when the peer stops reading its socket":
    # A server that answers through "354 go ahead" but never reads the DATA
    # payload lets the kernel buffers fill up; the SO_SNDTIMEO option set by
    # sendSmtp must turn that into a clear error instead of an infinite block.
    while fakeCh.ready():
      discard fakeCh.recv() # drop leftovers from earlier scenarios
    var t: Thread[int]
    createThread(t, fakeSmtpServer, smStallInData)
    let portLine = fakeCh.recv()
    doAssert portLine.startsWith("PORT "), "unexpected channel message: " & portLine

    var cfg = plainConfig()
    cfg.username = "" # no AUTH: straight to MAIL FROM + DATA
    cfg.port = portLine[5 ..^ 1].parseInt
    cfg.connectTimeoutMs = 2000
    cfg.readTimeoutMs = 2000
    cfg.writeTimeoutMs = 1000
    # far larger than any kernel send/receive buffer pair
    var m = fixedTestMessage()
    m.text = "t" # keep the auto-generated text part cheap
    m.html = "<p>" & 'x'.repeat(24_000_000) & "</p>"

    let t0 = epochTime()
    var errMsg = ""
    try:
      sendSmtp(cfg, m)
    except CatchableError as e:
      errMsg = e.msg
    let elapsed = epochTime() - t0

    # the scenario's own CMD messages are queued ahead of STALLED
    var stalledSig = ""
    while true:
      let msg = fakeCh.recv()
      if msg == "STALLED" or msg == "END":
        stalledSig = msg
        break
    doAssert stalledSig == "STALLED", "unexpected channel message: " & stalledSig
    stallCh.send("go")
    joinThread(t)
    doAssert fakeCh.recv() == "END"

    check errMsg.len > 0
    check "smtp:" in errMsg
    check elapsed >= 0.5 # the write had time to hit the 1s timeout
    check elapsed <= 15.0 # and it never blocked indefinitely
    checkpoint("write timeout error: " & errMsg & " (" & $elapsed & "s)")

  test "connect timeout is bounded":
    # 192.0.2.0/24 is TEST-NET-1 (RFC 5737), guaranteed not to route: the
    # connect either hangs (bounded by connectTimeoutMs) or is refused
    # immediately; both paths must stay well below the 30s default.
    var cfg = SmtpConfig(host: "192.0.2.1", port: 25,
      connectTimeoutMs: 1000, readTimeoutMs: 1000, writeTimeoutMs: 1000)
    let t0 = epochTime()
    var errMsg = ""
    try:
      sendSmtp(cfg, fixedTestMessage())
    except CatchableError as e:
      errMsg = e.msg
    let elapsed = epochTime() - t0
    check errMsg.len > 0
    check "connect" in errMsg.toLowerAscii
    check elapsed <= 6.0
    checkpoint("connect error: " & errMsg & " (" & $elapsed & "s)")
