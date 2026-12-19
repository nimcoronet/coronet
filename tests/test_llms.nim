import std/[unittest, os, strutils]
import std/json
import coronet/core/[types, app, settings]
import coronet/apis/[server, llms]

suite "llm.txt":
  let doc = llmDocument()

  test "document structure":
    check doc.startsWith("# Coronet\n")
    check "\n## Contents\n" in doc
    check "\n## Specifications and design records\n" in doc
    # every page heading is followed by its Path line, and the file exists
    let lines = doc.splitLines
    var pages = 0
    var inCode = false
    for i, line in lines:
      if line.strip.startsWith("```"): inCode = not inCode
      if not inCode and line.startsWith("### ") and i + 1 < lines.len and
          lines[i + 1].startsWith("Path: `"):
        inc pages
        let path = lines[i + 1]["Path: `".len ..< lines[i + 1].len - 1]
        check fileExists(path)
    check pages > 10
    check not inCode                       # fences balanced

  test "links between documents point at existing files":
    var i = 0
    while true:
      let j = doc.find("](docs/", i)
      if j < 0: break
      let k = doc.find(')', j)
      let target = doc[j + 2 ..< k].split('#')[0]
      check fileExists(target)
      i = k
    check "](../" notin doc

  test "pocketbase-ref and queued requests are not included":
    check "Path: `docs/pocketbase-ref/" notin doc
    check "Path: `docs/queued/" notin doc

  test "served at /llm.txt, /llms.txt and /llms-full.txt":
    let dir = "tmp/test_llms"
    removeDir(dir)
    let a = newApp(AppConfig(dataDir: dir))
    a.bootstrap()
    bindLlmText(a)
    for path in ["/llm.txt", "/llms.txt", "/llms-full.txt"]:
      let res = a.testRequest("GET", path)
      check res.status == 200
      check res.headers["Content-Type"] == "text/plain; charset=utf-8"
      check res.body == doc
    a.close()
    removeDir(dir)

  test "the llms.enabled setting switches the route off and on":
    let dir = "tmp/test_llms_toggle"
    removeDir(dir)
    let a = newApp(AppConfig(dataDir: dir))
    a.bootstrap()
    bindLlmText(a)
    check a.settings["llms"]["enabled"].getBool          # on by default
    var s = a.settings.copy
    s["llms"]["enabled"] = %false
    a.saveSettings(s)
    for path in ["/llm.txt", "/llms.txt", "/llms-full.txt"]:
      let res = a.testRequest("GET", path)
      check res.status == 404
      check "File not found." in res.body
    # survives a reload from the database
    a.loadSettings()
    check not a.llmTextEnabled
    s = a.settings.copy
    s["llms"]["enabled"] = %true
    a.saveSettings(s)
    check a.testRequest("GET", "/llm.txt").status == 200
    a.close()
    removeDir(dir)
