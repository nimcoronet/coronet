# Package
version       = "0.1.0"
author        = "Naman"
description   = "NimBase: a PocketBase-compatible backend (SQLite + REST + realtime + admin UI) in a single binary, usable as a Nim library"
license       = "MIT"
srcDir        = "src"
installExt    = @["nim", "c", "h"]
bin           = @["nimbase"]
namedBin      = {"nimbase": "nimbase"}.toTable

# Dependencies
requires "nim >= 2.2.0"
requires "nimcrypto >= 0.7.0"
requires "regex >= 0.26.0"

task test, "Run all unit tests":
  exec "nim r --hints:off tests/runall.nim"

task ui, "Build the admin UI (requires node)":
  exec "cd ui && npm install && npm run build"
