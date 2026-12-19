#!/usr/bin/env bash
# Runs every top-level tests/test_*.nim suite (non-test helpers such as
# tests/fakes3.nim and tests/dsl_migration_probe.nim don't match the glob);
# prints a summary and exits non-zero if any failed.
# Suites are COMPILED in parallel (JOBS, default: number of CPUs), each with its
# own nimcache, then RUN one at a time (suites share tmp/ paths and ports).
cd "$(dirname "$0")/.." || exit 1
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 2)}"
mkdir -p tmp/nc/run_all tmp/run_all_bin
suites=(tests/test_*.nim)

compile_one() {
  local f="$1" name
  name="$(basename "$f" .nim)"
  if nim c --hints:off --warnings:off --nimcache:"tmp/nc/run_all/$name" \
       -o:"$PWD/tmp/run_all_bin/$name" "$f" > "tmp/nc/run_all/$name.compile.log" 2>&1; then
    echo ok > "tmp/nc/run_all/$name.compile.status"
  else
    echo fail > "tmp/nc/run_all/$name.compile.status"
  fi
}
export -f compile_one
printf '%s\n' "${suites[@]}" | xargs -P "$JOBS" -I{} bash -c 'compile_one "$1"' _ {}

failed=()
total=0
passed=0
for f in "${suites[@]}"; do
  total=$((total + 1))
  name="$(basename "$f" .nim)"
  if [ "$(cat "tmp/nc/run_all/$name.compile.status" 2>/dev/null)" != ok ]; then
    echo "FAIL $f (compile)"; grep -E "Error" "tmp/nc/run_all/$name.compile.log" | head -10
    failed+=("$f"); continue
  fi
  if out=$("tmp/run_all_bin/$name" 2>&1); then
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
