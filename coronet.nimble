# Package
version       = "0.1.1"
author        = "Naman"
description   = "Coronet: a PocketBase-compatible backend (SQLite + REST + realtime + admin UI) in a single binary, usable as a Nim library"
license       = "MIT"
srcDir        = "src"
installExt    = @["nim", "c", "h", "html", "js", "css", "svg", "woff", "woff2"]  # sources, vendored C, built admin UI (src/coronet/ui_dist)
bin           = @["coronet_main"]
namedBin      = {"coronet_main": "coronet"}.toTable

# Dependencies
requires "nim >= 2.4.0"
requires "nimcrypto >= 0.7.0"
requires "regex >= 0.26.0"

task test, "Run all unit test suites (tests/test_*.nim)":
  exec "bash tests/run_all.sh"

task ui, "Build the admin UI into src/coronet/ui_dist (requires node; commit the result)":
  exec "cd ui && npm install && npm run build"

task release, "Build the optimized single binary ./coronet (builds the UI first if node is available)":
  if dirExists("ui/node_modules") or findExe("npm").len > 0:
    exec "cd ui && npm install --silent && npm run build"
  exec "nim c -d:release --opt:speed -o:coronet src/coronet_main.nim"

task dist, "Build the GitHub release binary dist/coronet-v<version>-<os>-<cpu> (UI embedded from src/coronet/ui_dist)":
  if not fileExists("src/coronet/ui_dist/index.html"):
    quit "src/coronet/ui_dist is missing: run `nimble ui` first"
  mkDir "dist"
  let ext = if hostOS == "windows": ".exe" else: ""
  let exe = "dist/coronet-v" & version & "-" & hostOS & "-" & hostCPU & ext
  exec "nim c -d:release --opt:speed -o:" & exe & " src/coronet_main.nim"
