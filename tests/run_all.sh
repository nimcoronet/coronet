#!/usr/bin/env bash
# Runs every top-level tests/test_*.nim suite (non-test helpers such as
# tests/fakes3.nim and tests/dsl_migration_probe.nim don't match the glob);
# prints a summary and exits non-zero if any failed. Each suite gets its own
# nimcache directory so runs are deterministic and safe in CI.
cd "$(dirname "$0")/.." || exit 1
mkdir -p tmp/nc/run_all
failed=()
total=0
passed=0
for f in tests/test_*.nim; do
  total=$((total + 1))
  name="$(basename "$f" .nim)"
  if out=$(nim c -r --hints:off --warnings:off --nimcache:"tmp/nc/run_all/$name" "$f" 2>&1); then
    passed=$((passed + 1))
    echo "ok   $f ($(grep -c '\[OK\]' <<<"$out") tests)"
  else
    echo "FAIL $f"; echo "$out" | grep -E "FAILED|Error|Check failed" | head -10
    failed+=("$f")
  fi
done
echo "Summary: $total suites, $passed passed, ${#failed[@]} failed"
if [ ${#failed[@]} -gt 0 ]; then echo "FAILED: ${failed[*]}"; exit 1; fi
echo "All test suites passed."
