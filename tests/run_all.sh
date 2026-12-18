#!/usr/bin/env bash
# Runs every tests/test_*.nim suite; prints failures and exits non-zero if any failed.
cd "$(dirname "$0")/.." || exit 1
failed=()
for f in tests/test_*.nim; do
  if out=$(nim c -r --hints:off --warnings:off "$f" 2>&1); then
    echo "ok   $f ($(grep -c '\[OK\]' <<<"$out") tests)"
  else
    echo "FAIL $f"; echo "$out" | grep -E "FAILED|Error|Check failed" | head -10
    failed+=("$f")
  fi
done
if [ ${#failed[@]} -gt 0 ]; then echo "FAILED: ${failed[*]}"; exit 1; fi
echo "All test suites passed."
