# Package
version       = "0.1.0"
author        = "Naman"
description   = "NimBase: a PocketBase-compatible backend (SQLite + REST + realtime + admin UI) in a single binary, usable as a Nim library"
license       = "MIT"
srcDir        = "src"
installExt    = @["nim", "c", "h"]
bin           = @["nimbase_main"]
namedBin      = {"nimbase_main": "nimbase"}.toTable

# Dependencies
requires "nim >= 2.2.0"
requires "nimcrypto >= 0.7.0"
requires "regex >= 0.26.0"

task test, "Run all unit test suites (tests/test_*.nim)":
  exec "bash tests/run_all.sh"

task ui, "Build the admin UI (requires node)":
  exec "cd ui && npm install && npm run build"

task release, "Build the optimized single binary ./nimbase (builds the UI first if node is available)":
  if dirExists("ui/node_modules") or findExe("npm").len > 0:
    exec "cd ui && npm install --silent && npm run build"
  exec "nim c -d:release --opt:speed -o:nimbase src/nimbase_main.nim"
