import std/[unittest, json, os]
import coronet/core/[types, app, records, collections_db]
import coronet/db/sqlite
import coronet/tools/[cron, datetime]

suite "expired MFA/OTP cleanup crons":
  let dir = "tmp/test_auth_cleanup"
  removeDir(dir)
  let a = newApp(AppConfig(dataDir: dir))
  a.bootstrap()
  let users = a.findCollection("users")

  proc addRow(table, id, created: string) =
    discard a.db.exec("INSERT INTO `" & table & "` (`id`, `collectionRef`, `recordRef`, `created`, `updated`" &
      (if table == "_otps": ", `password`, `sentTo`" else: ", `method`") &
      ") VALUES (:id, :c, 'u1', :t, :t" & (if table == "_otps": ", 'x', ''" else: ", 'password'") & ")",
      @[("id", dbValue(id)), ("c", dbValue(users.id)), ("t", dbValue(created))])

  test "jobs are registered and delete only expired rows":
    var ids: seq[string]
    for (id, _) in a.cron.jobs(): ids.add id
    check "__pbMFACleanup__" in ids
    check "__pbOTPCleanup__" in ids
    let old = $fromUnix(nowPb().toUnix - 100_000)
    let fresh = $nowPb()
    addRow("_mfas", "mfaold", old)
    addRow("_mfas", "mfafresh", fresh)
    addRow("_otps", "otpold", old)
    addRow("_otps", "otpfresh", fresh)
    a.cron.run("__pbMFACleanup__")
    a.cron.run("__pbOTPCleanup__")
    check a.db.scalar("SELECT COUNT(*) FROM `_mfas`").getInt == 1
    check a.db.scalar("SELECT COUNT(*) FROM `_otps`").getInt == 1
    check a.db.scalar("SELECT `id` FROM `_mfas`").getStr == "mfafresh"
    check a.db.scalar("SELECT `id` FROM `_otps`").getStr == "otpfresh"

  a.close()
  removeDir(dir)
