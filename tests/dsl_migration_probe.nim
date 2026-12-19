## Helper compiled by tests/test_dsl.nim to check that changing a declaration
## changes its generated migration file name. Kept as a standalone program so
## the same collection can be declared with two different bodies in separate
## compilations (the macro rejects two declarations of the same name in one
## program).

import std/[os, strutils]
import coronet, coronet/dsl

when defined(dsl_probe_changed):
  collection migration_probe, base:
    title: text
    views: number(min = 0)
    extra: bool
else:
  collection migration_probe, base:
    title: text
    views: number(min = 0)

when isMainModule:
  for m in registeredMigrations():
    if "_migration_probe_" in m.file:
      echo m.file
