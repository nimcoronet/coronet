## Cron expression parser and scheduler (port of PocketBase `tools/cron`).

import std/[algorithm, asyncdispatch, sets, strutils, times]

type
  Schedule* = object
    minutes*: HashSet[int]
    hours*: HashSet[int]
    days*: HashSet[int]
    months*: HashSet[int]
    daysOfWeek*: HashSet[int]
    rawExpr*: string

  CronJob = ref object
    id: string
    expression: string
    schedule: Schedule
    fn: proc ()

  Cron* = ref object
    jobs: seq[CronJob]
    generation: int

proc parseCronSegment(segment: string, mn, mx: int): HashSet[int] =
  result = initHashSet[int]()

  for p in segment.split(','):
    let stepParts = p.split('/')

    var step = 1
    case stepParts.len
    of 1:
      step = 1
    of 2:
      let parsedStep =
        try:
          parseInt(stepParts[1])
        except ValueError:
          raise newException(ValueError, "invalid segment step")
      if parsedStep < 1 or parsedStep > mx:
        raise newException(ValueError,
          "invalid segment step boundary - the step must be between 1 and the " & $mx)
      step = parsedStep
    else:
      raise newException(ValueError,
        "invalid segment step format - must be in the format */n or 1-30/n")

    var rangeMin, rangeMax: int
    if stepParts[0] == "*":
      rangeMin = mn
      rangeMax = mx
    else:
      let rangeParts = stepParts[0].split('-')
      case rangeParts.len
      of 1:
        if step != 1:
          raise newException(ValueError,
            "invalid segment step - step > 1 could be used only with the wildcard or range format")
        let parsed =
          try:
            parseInt(rangeParts[0])
          except ValueError:
            raise newException(ValueError, "invalid segment value")
        if parsed < mn or parsed > mx:
          raise newException(ValueError,
            "invalid segment value - must be between the min and max of the segment")
        rangeMin = parsed
        rangeMax = rangeMin
      of 2:
        let parsedMin =
          try:
            parseInt(rangeParts[0])
          except ValueError:
            raise newException(ValueError, "invalid segment range minimum")
        if parsedMin < mn or parsedMin > mx:
          raise newException(ValueError,
            "invalid segment range minimum - must be between " & $mn & " and " & $mx)
        rangeMin = parsedMin

        let parsedMax =
          try:
            parseInt(rangeParts[1])
          except ValueError:
            raise newException(ValueError, "invalid segment range maximum")
        if parsedMax < parsedMin or parsedMax > mx:
          raise newException(ValueError,
            "invalid segment range maximum - must be between " & $rangeMin & " and " & $mx)
        rangeMax = parsedMax
      else:
        raise newException(ValueError,
          "invalid segment range format - the range must have 1 or 2 parts")

    var i = rangeMin
    while i <= rangeMax:
      result.incl i
      i += step

proc parseCron*(expr: string): Schedule =
  ## Parses a 5-field cron expression or a supported macro.
  var cronExpr = expr
  case cronExpr
  of "@yearly", "@annually": cronExpr = "0 0 1 1 *"
  of "@monthly": cronExpr = "0 0 1 * *"
  of "@weekly": cronExpr = "0 0 * * 0"
  of "@daily", "@midnight": cronExpr = "0 0 * * *"
  of "@hourly": cronExpr = "0 * * * *"
  else: discard

  let segments = cronExpr.split(' ')
  if segments.len != 5:
    raise newException(ValueError,
      "invalid cron expression - must be a valid macro or to have exactly 5 space separated segments")

  result.minutes = parseCronSegment(segments[0], 0, 59)
  result.hours = parseCronSegment(segments[1], 0, 23)
  result.days = parseCronSegment(segments[2], 1, 31)
  result.months = parseCronSegment(segments[3], 1, 12)
  result.daysOfWeek = parseCronSegment(segments[4], 0, 6)
  result.rawExpr = cronExpr

proc isDue*(s: Schedule, t: DateTime): bool =
  ## Checks whether `t` (converted to UTC) satisfies the schedule.
  let u = t.utc
  if int(u.minute) notin s.minutes:
    return false
  if int(u.hour) notin s.hours:
    return false
  if int(u.monthday) notin s.days:
    return false

  let wd = u.weekday
  # PocketBase/Go weekday numbering: 0 = Sunday, 1 = Monday, ... 6 = Saturday.
  let dayOfWeek = if wd == dSun: 0 else: ord(wd) + 1
  if dayOfWeek notin s.daysOfWeek:
    return false
  if ord(u.month) notin s.months:
    return false
  true

proc newCron*(): Cron =
  Cron(jobs: @[], generation: 0)

proc add*(c: Cron, id, expr: string, fn: proc ()) =
  ## Registers a cron job, replacing an existing one with the same `id`.
  if fn == nil:
    raise newException(ValueError,
      "failed to add new cron job: fn must be non-nil function")

  var schedule: Schedule
  try:
    schedule = parseCron(expr)
  except ValueError as e:
    raise newException(ValueError, "failed to add new cron job: " & e.msg)

  var idx = -1
  for i, job in c.jobs:
    if job.id == id:
      idx = i
      break
  if idx >= 0:
    c.jobs.delete(idx)

  c.jobs.add(CronJob(
    id: id,
    expression: schedule.rawExpr,
    schedule: schedule,
    fn: fn
  ))

proc remove*(c: Cron, id: string) =
  ## Removes a single cron job by its id (no-op if missing).
  var i = 0
  while i < c.jobs.len:
    if c.jobs[i].id == id:
      c.jobs.delete(i)
    else:
      inc i

proc removeAll*(c: Cron) =
  ## Removes all registered cron jobs.
  c.jobs.setLen(0)

proc jobs*(c: Cron): seq[(string, string)] =
  ## Returns (id, expression) pairs sorted by id.
  result = newSeqOfCap[(string, string)](c.jobs.len)
  for job in c.jobs:
    result.add((job.id, job.expression))
  result.sort(proc (a, b: (string, string)): int = cmp(a[0], b[0]))

proc run*(c: Cron, id: string) =
  ## Runs a job immediately. Raises `KeyError` if the job is missing.
  for job in c.jobs:
    if job.id == id:
      job.fn()
      return
  raise newException(KeyError, "cron job not found: " & id)

proc tick*(c: Cron, t: DateTime) {.gcsafe.} =
  ## Runs all jobs due at `t`. Job exceptions are caught and logged with echo.
  var snapshot = newSeq[CronJob](c.jobs.len)
  for i in 0 ..< c.jobs.len:
    snapshot[i] = c.jobs[i]

  for job in snapshot:
    if isDue(job.schedule, t):
      try:
        {.cast(gcsafe).}:
          job.fn()
      except CatchableError as e:
        echo "cron job '", job.id, "' failed: ", e.msg

proc msUntilNextMinute(): int =
  let t = getTime()
  let secInMinute = int(t.toUnix mod 60)
  let msInMinute = secInMinute * 1000 + int(nanosecond(t)) div 1_000_000
  let delay = 60_000 - msInMinute
  if delay <= 0: 60_000 else: delay

proc scheduleNext(c: Cron, generation: int) =
  let delay = msUntilNextMinute()
  addTimer(delay, true, proc (fd: AsyncFD): bool {.gcsafe.} =
    {.cast(gcsafe).}:
      if c.generation == generation:
        tick(c, now().utc)
        if c.generation == generation:
          scheduleNext(c, generation)
    true
  )

proc start*(c: Cron) =
  ## Starts the cron timer, aligned to the next minute boundary.
  ## Calling it again restarts the schedule.
  inc c.generation
  scheduleNext(c, c.generation)

proc stop*(c: Cron) =
  ## Stops any pending cron timer.
  inc c.generation
