## Application logs stored in auxiliary.db `_logs` (PocketBase compatible).

import std/[json, times]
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

proc createLogsTable*(db: DbConn) =
  db.execScript(LogsTableDDL)

proc logsMinLevel(app: App): int =
  if app.settings.isNil: return LogLevelDebug
  app.settings{"logs", "minLevel"}.getInt(0)

proc logsMaxDays(app: App): int =
  if app.settings.isNil: return 5
  app.settings{"logs", "maxDays"}.getInt(5)

proc flushLogs*(app: App) =
  ## Writes buffered log entries to `_logs` in one transaction.
  if app.pendingLogs.len == 0 or app.auxDb.isNil: return
  let entries = app.pendingLogs
  app.pendingLogs.setLen(0)
  try:
    app.auxDb.transaction(proc () =
      for entry in entries:
        var data = if entry.data.isNil: newJObject() else: entry.data
        let created = data{"__created"}.getStr($nowPb())
        if data.kind == JObject and data.hasKey("__created"): data.delete("__created")
        discard app.auxDb.exec(
          "INSERT INTO `_logs` (`id`, `level`, `message`, `data`, `created`) VALUES (:id, :level, :message, :data, :created)",
          @[("id", dbValue(randomStringWithAlphabet(15, "abcdefghijklmnopqrstuvwxyz0123456789"))),
            ("level", dbValue(entry.level)),
            ("message", dbValue(entry.message)),
            ("data", dbValue($data)),
            ("created", dbValue(created))]))
  except CatchableError as e:
    stderr.writeLine("[nimbase] failed to write logs: ", e.msg)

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
