## Serves the NimBase documentation as one Markdown document for LLMs at
## `/llm.txt` (also `/llms.txt` and `/llms-full.txt`, the names used by the
## llms.txt convention).
##
## The document is built at compile time from `docs/`:
## 1. the wiki (`docs/wiki/`), in the order of `docs/wiki/Home.md`, nested as
##    `## section` > `### page` > the page's own headings (demoted to fit);
## 2. wiki pages not listed in Home.md;
## 3. the specifications and design records (`docs/*.md`, `docs/proposals/`).
## `docs/pocketbase-ref/` (notes about PocketBase itself) and `docs/queued/`
## (work requests) are left out. Links between documents are rewritten to
## repository paths, which each page states in its `Path:` line.
##
## The route can be switched off at runtime with the `llms.enabled` setting
## (Settings > Application > "LLM documentation" in the admin UI; on by
## default); it then answers 404 like any unknown path.
##
## Rebuild after changing the docs. `-d:nimbaseDocsDir=/abs/path` embeds
## another docs folder; `-d:nimbaseNoDocs` embeds nothing (the route then
## answers with a short note).

import std/[os, strutils, json]
import ../core/[types, request]

const nimbaseDocsDir {.strdefine.} =
  currentSourcePath().parentDir / ".." / ".." / ".." / "docs"

const SpecFiles = ["ARCHITECTURE.md", "CORE-SPEC.md", "API-SPEC.md", "UI-SPEC.md",
                   "S3-SPEC.md", "DSL-SPEC.md", "DECISIONS.md"]

type DocPage = object
  path: string      ## relative to the docs dir, e.g. "wiki/concepts/fields.md"
  title: string

proc isFence(line: string): bool {.compileTime.} =
  let s = line.strip(trailing = false)
  s.startsWith("```") or s.startsWith("~~~")

proc pageTitle(text, fallback: string): string {.compileTime.} =
  var inCode = false
  for line in text.splitLines:
    if line.isFence: inCode = not inCode
    elif not inCode and line.startsWith("# "): return line[2 .. ^1].strip
  fallback

proc resolveLink(fromPath, target: string): string {.compileTime.} =
  ## "wiki/api/records.md" + "../concepts/fields.md#x" -> "docs/wiki/concepts/fields.md#x"
  var t = target
  var frag = ""
  let h = t.find('#')
  if h >= 0:
    frag = t[h .. ^1]
    t = t[0 ..< h]
  var parts = fromPath.split('/')
  parts.setLen(parts.len - 1)                 # directory of the page
  for seg in t.split('/'):
    case seg
    of "", ".": discard
    of "..":
      if parts.len > 0: parts.setLen(parts.len - 1)
    else: parts.add seg
  "docs/" & parts.join("/") & frag

proc rewriteLinks(line, fromPath: string): string {.compileTime.} =
  ## Rewrites `](relative.md...)` links; absolute URLs and anchors stay.
  result = ""
  var i = 0
  while i < line.len:
    let j = line.find("](", i)
    if j < 0:
      result.add line[i .. ^1]
      break
    let k = line.find(')', j + 2)
    if k < 0:
      result.add line[i .. ^1]
      break
    let target = line[j + 2 ..< k]
    result.add line[i ..< j + 2]
    let bare = target.split('#')[0]
    if bare.endsWith(".md") and "://" notin target and not target.startsWith("/"):
      result.add resolveLink(fromPath, target)
    else:
      result.add target
    result.add ')'
    i = k + 1

proc renderPage(text, path: string, level: int): string {.compileTime.} =
  ## The page with its `# Title` as a heading of `level` and the rest of its
  ## headings shifted the same amount (capped at 6), code blocks untouched.
  let shift = level - 1
  var inCode = false
  var lines: seq[string]
  for line in text.splitLines:
    if line.isFence:
      inCode = not inCode
      lines.add line
      continue
    if not inCode and line.startsWith("#"):
      var n = 0
      while n < line.len and line[n] == '#': inc n
      if n < line.len and line[n] == ' ':
        let lvl = min(n + shift, 6)
        lines.add repeat('#', lvl) & line[n .. ^1].rewriteLinks(path)
        if n == 1: lines.add "Path: `docs/" & path & "`"
        continue
    lines.add(if inCode: line else: line.rewriteLinks(path))
  result = lines.join("\n").strip(leading = false) & "\n"

proc parseHome(text: string): seq[(string, seq[DocPage])] {.compileTime.} =
  ## Sections ("## 1. Title") and their linked pages, in order. A section
  ## heading that is itself a link ("## 7. [Contributing](contributing.md)")
  ## becomes a section with that one page.
  var inCode = false
  for line in text.splitLines:
    if line.isFence:
      inCode = not inCode
      continue
    if inCode: continue
    let s = line.strip
    let lb = s.find("](")
    if s.startsWith("## "):
      var title = s[3 .. ^1]
      var pages: seq[DocPage]
      if lb >= 0:
        let open = s.find('[')
        let close = s.find(')', lb)
        let label = s[open + 1 ..< lb]
        pages.add DocPage(path: "wiki/" & s[lb + 2 ..< close], title: label)
        title = s[3 ..< open] & label
      result.add (title.strip, pages)
    elif s.startsWith("- [") and lb >= 0 and result.len > 0:
      let close = s.find(')', lb)
      result[^1][1].add DocPage(path: "wiki/" & s[lb + 2 ..< close],
                                title: s[3 ..< lb])

proc buildLlmText(dir: string): string {.compileTime.} =
  when defined(nimbaseNoDocs):
    return ""
  else:
    if not dirExists(dir): return ""
    var sections: seq[(string, seq[DocPage])]
    var listed: seq[string]
    if fileExists(dir / "wiki" / "Home.md"):
      let home = staticRead(dir / "wiki" / "Home.md")
      sections = parseHome(home)
      for sec in mitems(sections):
        var present: seq[DocPage]
        for p in sec[1]:
          listed.add p.path
          if fileExists(dir / p.path): present.add p
        sec[1] = present
    # wiki pages that Home.md does not link
    var others: seq[DocPage]
    if dirExists(dir / "wiki"):
      var found: seq[string]
      for f in walkDirRec(dir / "wiki", relative = true):
        let rel = "wiki/" & f.replace('\\', '/')
        if rel.endsWith(".md") and rel != "wiki/Home.md" and rel notin listed: found.add rel
      for rel in found: others.add DocPage(path: rel)
    if others.len > 0: sections.add ("Other wiki pages", others)
    # specifications and design records
    var specs: seq[DocPage]
    for f in SpecFiles:
      if fileExists(dir / f): specs.add DocPage(path: f)
    if dirExists(dir / "proposals"):
      for f in walkDirRec(dir / "proposals", relative = true):
        if f.endsWith(".md"): specs.add DocPage(path: "proposals/" & f.replace('\\', '/'))
    if specs.len > 0: sections.add ("Specifications and design records", specs)

    var texts: seq[seq[string]]
    for sec in mitems(sections):
      var t: seq[string]
      for p in mitems(sec[1]):
        let text = staticRead(dir / p.path)
        t.add text
        if p.title.len == 0: p.title = pageTitle(text, p.path)
      texts.add t

    result = "# NimBase\n\n"
    result.add "> NimBase is a single-binary backend in Nim, compatible with PocketBase's REST and " &
      "realtime API (the official PocketBase JS SDK works against it), that runs as a standalone " &
      "server or embedded as a Nim library. This document is its complete documentation, served " &
      "by every NimBase server at /llm.txt and built from the repository's docs/ folder when the " &
      "binary was compiled.\n\n"
    result.add "Structure: `## section` > `### page` > the page's own headings. Each page " &
      "starts with a `Path:` line naming its file; links between pages use those paths.\n\n"
    result.add "## Contents\n\n"
    for sec in sections:
      if sec[1].len == 0: continue
      result.add "- " & sec[0] & "\n"
      for p in sec[1]: result.add "  - " & p.title & " (`docs/" & p.path & "`)\n"
    for i, sec in sections:
      if sec[1].len == 0: continue
      result.add "\n---\n\n## " & sec[0] & "\n"
      for j, p in sec[1]:
        result.add "\n" & renderPage(texts[i][j], p.path, 3)

const llmText = buildLlmText(nimbaseDocsDir)

const missingDocs = "# NimBase\n\nThe documentation was not embedded in this build " &
  "(compiled with -d:nimbaseNoDocs or without the docs/ folder). See the NimBase repository's " &
  "docs/ folder.\n"

proc llmDocument*(): string =
  ## The embedded documentation (what `/llm.txt` serves).
  if llmText.len > 0: llmText else: missingDocs

proc llmTextEnabled*(app: App): bool =
  ## The `llms.enabled` setting (Settings > Application in the admin UI);
  ## on by default.
  let v = app.settings{"llms", "enabled"}
  v.isNil or v.kind != JBool or v.getBool

proc serveLlmText*(e: RequestEvent) =
  ## GET /llm.txt, /llms.txt, /llms-full.txt. When `llms.enabled` is off the
  ## paths answer exactly like any unknown path.
  if not e.app.llmTextEnabled:
    raise notFoundError("File not found.")
  e.response.headers["Cache-Control"] = "public, max-age=3600"
  e.blob(200, "text/plain; charset=utf-8", llmDocument())

proc bindLlmText*(app: App) =
  for path in ["/llm.txt", "/llms.txt", "/llms-full.txt"]:
    discard app.router.get(path, serveLlmText)
