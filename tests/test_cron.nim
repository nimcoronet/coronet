import std/[asyncdispatch, sets, times, unittest]
import nimbase/tools/cron

proc utcDate(year: int, month: Month, day: int, hour = 0, minute = 0): DateTime =
  dateTime(year, month, day, hour, minute, 0, 0, utc())

suite "cron parser":
  test "invalid expressions":
    for expr in [
      "invalid",
      "* * * *",
      "* * * * * *",
      "2/3 * * * *",
      "-1 * * * *",
      "60 * * * *",
      "* -1 * * *",
      "* 24 * * *",
      "* * 0 * *",
      "* * 32 * *",
      "* * * 0 *",
      "* * * 13 *",
      "* * * * -1",
      "* * * * 7",
      "*/0 * * * *",
      "*/61 * * * *",
      "1-2-3 * * * *",
      "1- * * * *",
      "",
    ]:
      expect ValueError:
        discard parseCron(expr)

  test "valid wildcard and stepping":
    let s = parseCron("* * * * *")
    check s.minutes.len == 60
    check s.hours.len == 24
    check s.days.len == 31
    check s.months.len == 12
    check s.daysOfWeek.len == 7
    check 0 in s.minutes and 59 in s.minutes
    check 0 in s.hours and 23 in s.hours
    check 1 in s.days and 31 in s.days
    check 1 in s.months and 12 in s.months
    check 0 in s.daysOfWeek and 6 in s.daysOfWeek

    let s2 = parseCron("*/2 */3 */5 */4 */2")
    check s2.minutes == toHashSet([0, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24, 26, 28, 30, 32, 34, 36, 38, 40, 42, 44, 46, 48, 50, 52, 54, 56, 58])
    check s2.hours == toHashSet([0, 3, 6, 9, 12, 15, 18, 21])
    check s2.days == toHashSet([1, 6, 11, 16, 21, 26, 31])
    check s2.months == toHashSet([1, 5, 9])
    check s2.daysOfWeek == toHashSet([0, 2, 4, 6])

  test "lists and ranges":
    let s = parseCron("1,2,5,7,40-50/2 * * * *")
    check s.minutes == toHashSet([1, 2, 5, 7, 40, 42, 44, 46, 48, 50])

    let s2 = parseCron("* 3,4,8-16/3,7 * * *")
    check s2.hours == toHashSet([3, 4, 7, 8, 11, 14])

    let s3 = parseCron("* * 5,6,20-30/3,1 * *")
    check s3.days == toHashSet([1, 5, 6, 20, 23, 26, 29])

    let s4 = parseCron("* * * 1,4,5-10/2 *")
    check s4.months == toHashSet([1, 4, 5, 7, 9])

    let s5 = parseCron("* * * * 1,2-5/2")
    check s5.daysOfWeek == toHashSet([1, 2, 4])

  test "single values":
    check parseCron("0 * * * *").minutes == toHashSet([0])
    check parseCron("59 * * * *").minutes == toHashSet([59])
    check parseCron("* 0 * * *").hours == toHashSet([0])
    check parseCron("* 23 * * *").hours == toHashSet([23])
    check parseCron("* * 1 * *").days == toHashSet([1])
    check parseCron("* * 31 * *").days == toHashSet([31])
    check parseCron("* * * 1 *").months == toHashSet([1])
    check parseCron("* * * 12 *").months == toHashSet([12])
    check parseCron("* * * * 0").daysOfWeek == toHashSet([0])
    check parseCron("* * * * 6").daysOfWeek == toHashSet([6])

  test "macros":
    let yearly = parseCron("@yearly")
    check yearly.rawExpr == "0 0 1 1 *"
    check yearly.minutes == toHashSet([0])
    check yearly.hours == toHashSet([0])
    check yearly.days == toHashSet([1])
    check yearly.months == toHashSet([1])
    check yearly.daysOfWeek.len == 7
    check parseCron("@annually").rawExpr == "0 0 1 1 *"

    let monthly = parseCron("@monthly")
    check monthly.rawExpr == "0 0 1 * *"
    check monthly.days == toHashSet([1])
    check monthly.months.len == 12

    let weekly = parseCron("@weekly")
    check weekly.rawExpr == "0 0 * * 0"
    check weekly.daysOfWeek == toHashSet([0])
    check weekly.days.len == 31

    check parseCron("@daily").rawExpr == "0 0 * * *"
    check parseCron("@midnight").rawExpr == "0 0 * * *"
    check parseCron("@hourly").rawExpr == "0 * * * *"

suite "cron schedule isDue":
  test "matches minute/hour/day/month/weekday":
    # 2023-05-09 is a Tuesday -> Go/PocketBase weekday 2
    check isDue(parseCron("* * * * *"), utcDate(2023, mMay, 9, 15, 20))
    check not isDue(parseCron("5 * * * *"), utcDate(2023, mMay, 9, 15, 20))
    check isDue(parseCron("20 * * * *"), utcDate(2023, mMay, 9, 15, 20))
    check isDue(parseCron("20 15 9 5 2"), utcDate(2023, mMay, 9, 15, 20))
    check not isDue(parseCron("20 15 9 5 1"), utcDate(2023, mMay, 9, 15, 20))

  test "hour range and weekday list":
    # 2023-05-09 Tuesday (2)
    check isDue(parseCron("* 2-6 * * 2,3"), utcDate(2023, mMay, 9, 2, 1))
    check not isDue(parseCron("* 2-6 * * 2,3"), utcDate(2023, mMay, 9, 1, 1))
    # 2023-05-14 Sunday -> weekday 0
    check isDue(parseCron("* * * * 0"), utcDate(2023, mMay, 14, 12, 0))
    check not isDue(parseCron("* * * * 1"), utcDate(2023, mMay, 14, 12, 0))

  test "day list and step range":
    # 2023-05-17 day 17 -> matches 15-18/2 (15, 17)
    check isDue(parseCron("* * 1,2,5,15-18/2 * *"), utcDate(2023, mMay, 17, 1, 1))
    check not isDue(parseCron("* * 1,2,5,15-18/2 * *"), utcDate(2023, mMay, 18, 1, 1))
    check isDue(parseCron("* * 1,2,5,15-18/2 * *"), utcDate(2023, mMay, 2, 1, 1))
    check not isDue(parseCron("* * 1,2,5,15-18 * *"), utcDate(2023, mMay, 6, 1, 1))

suite "cron registry":
  test "add and remove":
    let c = newCron()
    var noFn: proc () = nil
    expect ValueError:
      c.add("test0", "* * * * *", noFn)
    expect ValueError:
      c.add("test1", "invalid", proc () = discard)

    c.add("test2", "* * * * *", proc () = discard)
    c.add("test3", "* * * * *", proc () = discard)
    c.add("test4", "* * * * *", proc () = discard)
    c.add("test2", "1 2 3 4 5", proc () = discard)
    c.add("test5", "1 2 3 4 5", proc () = discard)
    c.remove("test4")
    c.remove("missing")

    check c.jobs == @[
      ("test2", "1 2 3 4 5"),
      ("test3", "* * * * *"),
      ("test5", "1 2 3 4 5"),
    ]

    c.removeAll()
    check c.jobs.len == 0

  test "jobs sorted by id":
    let c = newCron()
    c.add("b", "2 * * * *", proc () = discard)
    c.add("a", "1 * * * *", proc () = discard)
    c.add("b", "3 * * * *", proc () = discard)
    check c.jobs == @[("a", "1 * * * *"), ("b", "3 * * * *")]

  test "run now":
    let c = newCron()
    var calls = ""
    c.add("a", "1 * * * *", proc () = calls.add "a")
    c.add("b", "2 * * * *", proc () = calls.add "b")
    c.run("a")
    c.run("b")
    check calls == "ab"
    expect KeyError:
      c.run("missing")

  test "tick runs due jobs and catches errors":
    let c = newCron()
    var calls = ""
    c.add("a", "* * * * *", proc () = calls.add "a")
    c.add("b", "1 2 3 4 5", proc () = calls.add "b")
    c.add("broken", "* * * * *", proc () = raise newException(ValueError, "boom"))
    c.add("c", "* * * * *", proc () = calls.add "c")

    tick(c, utcDate(2023, mMay, 9, 15, 20))
    check calls == "ac"

  test "start and stop do not fire immediately":
    let c = newCron()
    var called = false
    c.add("a", "* * * * *", proc () = called = true)
    c.start()
    waitFor sleepAsync(20)
    check not called
    c.stop()
    waitFor sleepAsync(5)
