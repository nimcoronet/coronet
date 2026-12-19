## Application logs stored in auxiliary.db `_logs` (PocketBase compatible).

import std/[json, times, strutils]
import types
import ../tools/[datetime, security]

const
  LogLevelDebug* = -4
  LogLevelInfo* = 0
  LogLevelWarn* = 4
  LogLevelError* = 8

const LogsTableDDL* = """
CREATE TABLE IF NOT EXISTS `_logs` (
  `id`      TEXT PRIMARY KEY DEFAULT ('r'||lower(hex(randomblob(7)))) NOT NULL,
  `level`   INTEGER DEFAULT 0 NOT NULL,
  `message` TEXT DEFAULT "" NOT NULL,
  `data`    JSON DEFAULT "{}" NOT NULL,
  `created` TEXT DEFAULT (strftime('%Y-%m-%d %H:%M:%fZ')) NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_logs_level on `_logs` (`level`);
CREATE INDEX IF NOT EXISTS idx_logs_message on `_logs` (`message`);
CREATE INDEX IF NOT EXISTS idx_logs_created_hour on `_logs` (strftime('%Y-%m-%d %H:00:00', `created`));
"""

const LogsBatchSize = 200
const DefaultMaxLogDataSize = 16 * 1024
const DefaultMaxLogMessageSize = 8000

proc createLogsTable*(db: DbConn) =
  db.execScript(LogsTableDDL)

proc logsMinLevel(app: App): int =
  if app.settings.isNil: return LogLevelDebug
  app.settings{"logs", "minLevel"}.getInt(0)

proc logsMaxDays(app: App): int =
  if app.settings.isNil: return 5
  app.settings{"logs", "maxDays"}.getInt(5)

proc skipJsonWs(s: string, i: var int) =
  while i < s.len and s[i] in {' ', '\t', '\n', '\r'}:
    inc i

proc scanJsonString(s: string, i: var int): bool =
  if i >= s.len or s[i] != '"': return false
  inc i
  while i < s.len:
    if s[i] == '\\':
      inc i
      if i >= s.len: return false
      inc i
    elif s[i] == '"':
      inc i
      return true
    else:
      inc i
  false

proc skipJsonValue(s: string, i: var int): bool =
  if i >= s.len: return false
  case s[i]
  of '"':
    scanJsonString(s, i)
  of '{', '[':
    let openCh = s[i]
    let closeCh = if openCh == '{': '}' else: ']'
    var depth = 0
    var inStr = false
    var esc = false
    while i < s.len:
      let ch = s[i]
      if inStr:
        if esc: esc = false
        elif ch == '\\': esc = true
        elif ch == '"': inStr = false
      else:
        if ch == '"': inStr = true
        elif ch == openCh: inc depth
        elif ch == closeCh:
          dec depth
          if depth == 0:
            inc i
            return true
      inc i
    false
  else:
    let start = i
    while i < s.len and s[i] notin {',', '}', ']', ' ', '\t', '\n', '\r'}:
      inc i
    i > start

proc truncateLogData(rawData: string, maxDataSize: int): string =
  ## Approximates PocketBase's JSONMap truncation: decode as many complete
  ## top-level members as fit in the first `maxDataSize` bytes, then mark the
  ## result with `__pb_truncated__: true`.
  let limit = if maxDataSize <= 0 or maxDataSize >= rawData.len:
    rawData.len else: maxDataSize
  let slice = rawData[0 ..< limit]
  var lastGood: JsonNode = newJObject()
  if slice.len > 0 and slice[0] == '{':
    var i = 1
    skipJsonWs(slice, i)
    while i < slice.len:
      skipJsonWs(slice, i)
      if i >= slice.len or slice[i] != '"': break
      var j = i
      if not scanJsonString(slice, j): break
      i = j
      skipJsonWs(slice, i)
      if i >= slice.len or slice[i] != ':': break
      inc i
      skipJsonWs(slice, i)
      j = i
      if not skipJsonValue(slice, j): break
      i = j
      let candidate = slice[0 ..< i] & "}"
      try:
        let parsed = parseJson(candidate)
        if parsed.kind == JObject:
          lastGood = parsed
      except CatchableError:
        discard
      skipJsonWs(slice, i)
      if i >= slice.len: break
      if slice[i] == ',':
        inc i
        continue
      elif slice[i] == '}':
        try:
          let parsed = parseJson(slice[0 .. i])
          if parsed.kind == JObject:
            lastGood = parsed
        except CatchableError:
          discard
        break
      else:
        break
  if lastGood.kind != JObject:
    lastGood = newJObject()
  lastGood["__pb_truncated__"] = newJBool(true)
  $lastGood

proc flushLogs*(app: App) =
  ## Writes buffered log entries to `_logs` in one transaction.
  if app.pendingLogs.len == 0 or app.auxDb.isNil: return
  let entries = app.pendingLogs
  app.pendingLogs.setLen(0)
  try:
    app.auxDb.transaction(proc () =
      let maxDataSize =
        if app.settings.isNil: DefaultMaxLogDataSize
        else:
          let configured = app.settings{"logs", "maxDataSize"}.getInt(0)
          if configured == 0: DefaultMaxLogDataSize else: configured
      for entry in entries:
        var data = if entry.data.isNil: newJObject() else: entry.data.copy
        let created = data{"__created"}.getStr($nowPb())
        if data.kind == JObject and data.hasKey("__created"): data.delete("__created")

        let message =
          if entry.message.len > DefaultMaxLogMessageSize:
            entry.message[0 ..< DefaultMaxLogMessageSize]
          else:
            entry.message

        var dataStr = $data
        if data.kind != JObject or data.len > 0:
          if int64(dataStr.len) > int64(maxDataSize):
            dataStr = truncateLogData(dataStr, maxDataSize)

        discard app.auxDb.exec(
          "INSERT INTO `_logs` (`id`, `level`, `message`, `data`, `created`) VALUES (:id, :level, :message, :data, :created)",
          @[("id", dbValue(randomStringWithAlphabet(15, "abcdefghijklmnopqrstuvwxyz0123456789"))),
            ("level", dbValue(entry.level)),
            ("message", dbValue(message)),
            ("data", dbValue(dataStr)),
            ("created", dbValue(created))]))
  except CatchableError as e:
    stderr.writeLine("[coronet] failed to write logs: ", e.msg)

proc log*(app: App, level: int, message: string, data: JsonNode = nil) =
  ## Buffers a log entry (flushed every LogsBatchSize entries and by a timer).
  if app.logsMaxDays <= 0: return
  if level < app.logsMinLevel: return
  if app.config.isDev:
    let lvl = case level
      of LogLevelDebug: "DEBUG"
      of LogLevelInfo: "INFO"
      of LogLevelWarn: "WARN"
      else: "ERROR"
    stderr.writeLine("[", lvl, "] ", message, (if data.isNil: "" else: " " & $data))
  var d = if data.isNil: newJObject() else: data.copy
  d["__created"] = %($nowPb())
  app.pendingLogs.add LogEntry(level: level, message: message, data: d)
  if app.pendingLogs.len >= LogsBatchSize:
    app.flushLogs()

proc logInfo*(app: App, message: string, data: JsonNode = nil) = app.log(LogLevelInfo, message, data)
proc logWarn*(app: App, message: string, data: JsonNode = nil) = app.log(LogLevelWarn, message, data)
proc logError*(app: App, message: string, data: JsonNode = nil) = app.log(LogLevelError, message, data)
proc logDebug*(app: App, message: string, data: JsonNode = nil) = app.log(LogLevelDebug, message, data)

proc logsCleanup*(app: App) =
  ## Deletes logs older than settings.logs.maxDays (all logs if maxDays == 0).
  app.flushLogs()
  let days = app.logsMaxDays
  let cutoff = if days <= 0: $nowPb() else: $datetime.fromUnix(getTime().toUnix - days.int64 * 86400)
  discard app.auxDb.exec("DELETE FROM `_logs` WHERE `created` <= :c", @[("c", dbValue(cutoff))])
