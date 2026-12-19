## Serves the admin UI (src/coronet/ui_dist, built from ui/ and committed) at /_/. The files are embedded into the binary at
## compile time (rebuild after `npm run build`). Define `-d:coronetUiDir=/abs/path`
## to embed another build, or `-d:coronetNoUi` to skip embedding. The old
## `-d:nimbaseUiDir` / `-d:nimbaseNoUi` names are still accepted (deprecated).

import std/[os, strutils, tables, json]
import ../core/[types, request]
import ../tools/mime

const
  nimbaseUiDir {.strdefine.} = ""   ## deprecated alias of coronetUiDir
  coronetUiDir {.strdefine.} =
    if nimbaseUiDir.len > 0: nimbaseUiDir
    else: currentSourcePath().parentDir / ".." / "ui_dist"

proc collectUiFiles(dir: string): seq[(string, string)] {.compileTime.} =
  when defined(coronetNoUi) or defined(nimbaseNoUi):
    discard
  else:
    if not dirExists(dir): return
    for path in walkDirRec(dir, relative = true):
      let rel = path.replace('\\', '/')
      result.add((rel, staticRead(dir / path)))

const embeddedUiFiles = collectUiFiles(coronetUiDir)

proc uiFilesTable(): Table[string, string] =
  for (k, v) in embeddedUiFiles: result[k] = v

let uiFiles = uiFilesTable()

const missingUiPage = """<!DOCTYPE html><html><head><title>Coronet</title></head>
<body style="font-family:sans-serif;padding:2rem">
<h1>Coronet</h1><p>The admin UI was not embedded in this build.
Run <code>cd ui &amp;&amp; npm install &amp;&amp; npm run build</code> and recompile.</p></body></html>"""

proc hasEmbeddedUi*(): bool = uiFiles.len > 0

proc serveAdminUi*(e: RequestEvent) =
  ## GET /_/{path...}
  if e.request.path == "/_":
    # relative asset urls need the trailing slash; a relative Location keeps
    # the redirect correct under a tenant path prefix (/t/acme/_ -> /t/acme/_/)
    e.redirect(307, "_/")
    return
  var path = e.pathParam("path")
  if path.len == 0 or path.endsWith("/"): path.add "index.html"
  if uiFiles.len == 0:
    e.html(200, missingUiPage)
    return
  var content: string
  var name = path
  if uiFiles.hasKey(path):
    content = uiFiles[path]
  elif path.startsWith("assets/"):
    raise notFoundError()
  else:
    # SPA fallback (hash routing makes this rare, but keep it for deep links)
    name = "index.html"
    content = uiFiles.getOrDefault("index.html")
  let ext = splitFile(name).ext
  var ct = mimeFromExt(ext)
  if ct.len == 0 or ct == "application/octet-stream": ct = detectMime(content, name)
  if ct.startsWith("text/") or ct in ["application/javascript", "application/json", "image/svg+xml"]:
    if "charset" notin ct: ct.add "; charset=utf-8"
  if name.startsWith("assets/"):
    e.setHeader("Cache-Control", "max-age=1209600, stale-while-revalidate=86400")
  else:
    e.setHeader("Cache-Control", "no-cache")
  e.setHeader("X-Frame-Options", "sameorigin")
  e.blob(200, ct, content)

proc bindAdminUi*(app: App) =
  discard app.router.get("/_/{path...}", serveAdminUi)
