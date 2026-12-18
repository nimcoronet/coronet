## PocketBase-compatible date/time values.
##
## Internally a `PbDateTime` stores a `Time` instant (always interpreted as UTC)
## plus an `isSet` flag. The zero value represents an empty/unset date and
## serializes to `""`.

import std/[times, strutils]

const PbDateLayout* = "yyyy-MM-dd HH:mm:ss'.'fff'Z'"

type
  PbDateTime* = object
    t*: Time
    isSet*: bool

proc isDigitAscii(c: char): bool {.inline.} =
  c >= '0' and c <= '9'

proc allDigits(s: string, start, count: int): bool =
  if start < 0 or count < 0 or start + count > s.len:
    return false
  for i in start ..< start + count:
    if not isDigitAscii(s[i]):
      return false
  true

proc parseDigits(s: string, start, count: int): int =
  result = 0
  for i in start ..< start + count:
    result = result * 10 + (ord(s[i]) - ord('0'))

proc isUnixNumber(s: string): bool =
  if s.len == 0:
    return false
  var i = 0
  if s[0] == '+' or s[0] == '-':
    inc i
  if i >= s.len:
    return false
  var digits = 0
  var dots = 0
  while i < s.len:
    if isDigitAscii(s[i]):
      inc digits
    elif s[i] == '.':
      inc dots
      if dots > 1:
        return false
    else:
      return false
    inc i
  digits > 0

proc parsePbDate*(s: string): PbDateTime =
  ## Parses a PocketBase date string, RFC3339/ISO-8601 date, plain date or
  ## unix timestamp (seconds). The result is normalized to UTC.
  if s.len == 0:
    return PbDateTime(isSet: false)

  if isUnixNumber(s):
    if s.contains('.'):
      let f = parseFloat(s)
      return PbDateTime(t: times.fromUnixFloat(f), isSet: true)
    else:
      let secs = parseBiggestInt(s)
      return PbDateTime(t: times.fromUnix(secs), isSet: true)

  if s.len < 10 or
     not allDigits(s, 0, 4) or s[4] != '-' or
     not allDigits(s, 5, 2) or s[7] != '-' or
     not allDigits(s, 8, 2):
    raise newException(ValueError, "invalid date: " & s)

  let year = parseDigits(s, 0, 4)
  let month = parseDigits(s, 5, 2)
  let day = parseDigits(s, 8, 2)

  var hour = 0
  var minute = 0
  var second = 0
  var nanosecond = 0
  var offsetSecs = 0
  var pos = 10

  if pos < s.len:
    if s[pos] != 'T' and s[pos] != 't' and s[pos] != ' ':
      raise newException(ValueError, "invalid date: " & s)
    inc pos

    if pos + 8 > s.len or
       not allDigits(s, pos, 2) or s[pos + 2] != ':' or
       not allDigits(s, pos + 3, 2) or s[pos + 5] != ':' or
       not allDigits(s, pos + 6, 2):
      raise newException(ValueError, "invalid time: " & s)
    hour = parseDigits(s, pos, 2)
    minute = parseDigits(s, pos + 3, 2)
    second = parseDigits(s, pos + 6, 2)
    pos += 8

    if pos < s.len and (s[pos] == '.' or s[pos] == ','):
      inc pos
      let fracStart = pos
      while pos < s.len and isDigitAscii(s[pos]):
        inc pos
      if pos == fracStart:
        raise newException(ValueError, "invalid fraction: " & s)
      var ns = 0
      for i in 0 ..< 9:
        ns *= 10
        if fracStart + i < pos:
          ns += ord(s[fracStart + i]) - ord('0')
      nanosecond = ns

    if pos < s.len:
      if s[pos] == 'Z' or s[pos] == 'z':
        inc pos
      elif s[pos] == '+' or s[pos] == '-':
        let sign = if s[pos] == '-': -1 else: 1
        inc pos
        if pos + 2 > s.len or not allDigits(s, pos, 2):
          raise newException(ValueError, "invalid timezone offset: " & s)
        let oh = parseDigits(s, pos, 2)
        pos += 2
        var om = 0
        if pos < s.len:
          if s[pos] == ':':
            inc pos
            if pos + 2 > s.len or not allDigits(s, pos, 2):
              raise newException(ValueError, "invalid timezone offset: " & s)
            om = parseDigits(s, pos, 2)
            pos += 2
          elif isDigitAscii(s[pos]):
            if pos + 2 > s.len or not allDigits(s, pos, 2):
              raise newException(ValueError, "invalid timezone offset: " & s)
            om = parseDigits(s, pos, 2)
            pos += 2
        if oh > 23 or om > 59:
          raise newException(ValueError, "invalid timezone offset: " & s)
        offsetSecs = sign * (oh * 3600 + om * 60)

    if pos != s.len:
      raise newException(ValueError, "invalid date: " & s)

  if year < 1 or year > 9999:
    raise newException(ValueError, "invalid year: " & s)
  if month < 1 or month > 12:
    raise newException(ValueError, "invalid month: " & s)
  let m = Month(month)
  if day < 1 or day > getDaysInMonth(m, year):
    raise newException(ValueError, "invalid day: " & s)
  if hour > 23 or minute > 59 or second > 59:
    raise newException(ValueError, "invalid time: " & s)

  let dt = dateTime(year, m, MonthdayRange(day), HourRange(hour),
                    MinuteRange(minute), SecondRange(second),
                    NanosecondRange(nanosecond), utc())
  var t = dt.toTime()
  if offsetSecs != 0:
    t = t - initDuration(seconds = offsetSecs)
  PbDateTime(t: t, isSet: true)

proc nowPb*(): PbDateTime =
  PbDateTime(t: getTime(), isSet: true)

proc `$`*(d: PbDateTime): string =
  if not d.isSet:
    return ""
  format(d.t, PbDateLayout, utc())

proc toUnix*(d: PbDateTime): int64 =
  if not d.isSet:
    # Matches Go's zero time.Time Unix value.
    return -62135596800'i64
  d.t.toUnix()

proc fromUnix*(s: int64): PbDateTime =
  PbDateTime(t: times.fromUnix(s), isSet: true)

proc `<`*(a, b: PbDateTime): bool =
  if a.isSet != b.isSet:
    return not a.isSet
  if not a.isSet:
    return false
  a.t < b.t

proc `==`*(a, b: PbDateTime): bool =
  if a.isSet != b.isSet:
    return false
  if not a.isSet:
    return true
  a.t == b.t

proc `<=`*(a, b: PbDateTime): bool =
  a < b or a == b

proc add*(d: PbDateTime, dur: Duration): PbDateTime =
  result = d
  result.t = d.t + dur

proc add*(d: PbDateTime, interval: TimeInterval): PbDateTime =
  result = d
  result.t = (d.t.utc + interval).toTime()
