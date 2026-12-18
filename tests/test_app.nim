import std/[unittest, os, json, options, strutils]
import nimbase/core/[app, collections_db, collections, logs]

suite "app bootstrap":
  test "fresh bootstrap creates system collections":
    let dir = "tmp/test_app_data"
    removeDir(dir)
    let a = newApp(AppConfig(dataDir: dir))
    var hookRan = false
    discard a.onBootstrap.bindFn(proc (e: BootstrapEvent) =
      hookRan = true
      e.next())
    a.bootstrap()
    check hookRan
    check a.bootstrapped
    for name in ["_superusers", "users", "_mfas", "_otps", "_authOrigins", "_externalAuths"]:
      let c = a.findCollection(name)
      check not c.isNil
      check a.db.tableExists(name)
    check a.findCollection("users").id == "_pb_users_auth_"
    check a.findCollection("_superusers").id == "pbc_3142635823"
    check a.db.tableColumns("users").len == 10
    check not a.hasSuperuser()
    a.log(LogLevelInfo, "hello", %*{"x": 1})
    a.close()
    # second bootstrap must be idempotent
    let b = newApp(AppConfig(dataDir: dir))
    b.bootstrap()
    check b.findCollection("users") != nil
    check b.auxDb.scalar("SELECT COUNT(*) FROM _logs").getInt == 1
    b.close()
