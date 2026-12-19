import std/[unittest, strutils]
from std/times import initDuration, initTimeInterval

import coronet/tools/datetime

suite "datetime":
  test "layout constant and zero value":
    check PbDateLayout == "yyyy-MM-dd HH:mm:ss'.'fff'Z'"
    let d = default(PbDateTime)
    check not d.isSet
    check $d == ""
    check d == parsePbDate("")
    check not parsePbDate("").isSet

  test "PB format parse and format":
    let d = parsePbDate("2022-01-01 11:23:45.678Z")
    check d.isSet
    check $d == "2022-01-01 11:23:45.678Z"
    check toUnix(d) == 1641036225

  test "RFC3339 and ISO inputs normalize to UTC":
    check $parsePbDate("2024-01-02T15:04:05Z") == "2024-01-02 15:04:05.000Z"
    check $parsePbDate("2024-01-02T15:04:05.123Z") == "2024-01-02 15:04:05.123Z"
    check $parsePbDate("2024-01-02T15:04:05.1Z") == "2024-01-02 15:04:05.100Z"
    check $parsePbDate("2024-01-02T15:04:05.123456Z") == "2024-01-02 15:04:05.123Z"
    check $parsePbDate("2024-01-02T15:04:05+02:00") == "2024-01-02 13:04:05.000Z"
    check $parsePbDate("2024-01-02T15:04:05-05:00") == "2024-01-02 20:04:05.000Z"
    check $parsePbDate("2024-01-02T15:04:05+0200") == "2024-01-02 13:04:05.000Z"
    check $parsePbDate("2024-01-02T15:04:05-05") == "2024-01-02 20:04:05.000Z"
    check $parsePbDate("2024-01-02T15:04:05.500+00:00") == "2024-01-02 15:04:05.500Z"

  test "space and date-only inputs":
    check $parsePbDate("2024-01-02 15:04:05") == "2024-01-02 15:04:05.000Z"
    check $parsePbDate("2022-01-01 11:23:45.678") == "2022-01-01 11:23:45.678Z"
    check $parsePbDate("2024-01-02") == "2024-01-02 00:00:00.000Z"
    check $parsePbDate("2024-01-02 15:04:05.5") == "2024-01-02 15:04:05.500Z"

  test "unix seconds":
    check $parsePbDate("1641024040") == "2022-01-01 08:00:40.000Z"
    check $fromUnix(1641024040) == "2022-01-01 08:00:40.000Z"
    check $fromUnix(0) == "1970-01-01 00:00:00.000Z"
    check toUnix(parsePbDate("2022-01-01 11:23:45.678Z")) == 1641036225

  test "invalid inputs raise ValueError":
    for s in ["invalid", "2024-02-30", "2024-13-01", "2024-01-02T25:00:00Z",
              "2024-01-02T10:00:00+99:00", "2024-01-02T10:00:00.abc",
              "2024-01-02T10:00:00+02:00junk", "2024-1-2", "not-a-date"]:
      expect ValueError:
        discard parsePbDate(s)

  test "nowPb":
    let n = nowPb()
    check n.isSet
    check ($n).endsWith("Z")
    let parsed = parsePbDate($n)
    check parsed.isSet
    let diff = toUnix(parsed) - toUnix(n)
    check diff >= -1 and diff <= 1

  test "comparisons":
    let a = parsePbDate("2024-01-01 10:00:00.123Z")
    let b = parsePbDate("2024-01-02 10:00:00.123Z")
    let c = parsePbDate("2024-01-01T12:00:00.123+02:00")
    let unset = parsePbDate("")
    check a < b
    check not (b < a)
    check a == c
    check a != b
    check unset < a
    check not (a < unset)
    check unset == PbDateTime()
    check a <= c
    check b > a

  test "add duration and timeinterval":
    let d = parsePbDate("2024-01-01 10:00:00.123Z")
    let d2 = d.add(initDuration(hours = 1))
    check $d == "2024-01-01 10:00:00.123Z"
    check $d2 == "2024-01-01 11:00:00.123Z"
    let d3 = d.add(initTimeInterval(days = 2, hours = 3))
    check $d3 == "2024-01-03 13:00:00.123Z"
    check $d == "2024-01-01 10:00:00.123Z"
