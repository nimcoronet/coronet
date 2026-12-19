import std/[unittest, json, os]
import coronet/core/[types, app, settings, filesystem]
import coronet/tools/hook

suite "onSettingsReload":
  let dir = "tmp/test_settings_reload"
  removeDir(dir)
  let a = newApp(AppConfig(dataDir: dir))
  var fired = 0
  a.onSettingsReload.bindFn(proc (e: SettingsReloadEvent) =
    inc fired
    e.next())
  a.bootstrap()

  test "fires on load and on save":
    check fired >= 1
    let before = fired
    var s = a.settings.copy
    s["meta"]["appName"] = %"Reloaded"
    a.saveSettings(s)
    check fired == before + 1
    check a.settings["meta"]["appName"].getStr == "Reloaded"

  test "library saveSettings switches the storage filesystem":
    check a.filesystem of LocalFileSystem
    var s = a.settings.copy
    s["s3"] = %*{"enabled": true, "bucket": "b", "region": "us-east-1",
                 "endpoint": "http://127.0.0.1:1", "accessKey": "k",
                 "secret": "s", "forcePathStyle": true}
    a.saveSettings(s)
    check a.filesystem of S3FileSystem
    s["s3"]["enabled"] = %false
    a.saveSettings(s)
    check a.filesystem of LocalFileSystem

  a.close()
  removeDir(dir)
