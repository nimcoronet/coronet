#!/usr/bin/env bash
# Kotlin client smoke test runner.
#
# Compiles tests/kotlin/CoronetSmoke.kt with kotlinc, starts a fresh Coronet
# (with --anonymousAuth=users) and the reference PocketBase on free ports in
# 8950-8999 with temporary data dirs, creates a superuser on each via the CLI,
# runs the smoke test against both (anonymous checks only against Coronet),
# stops both servers and exits non-zero if either run fails.
#
# Environment overrides:
#   KOTLINC      path to kotlinc (default: tmp/tools/kotlinc/bin/kotlinc)
#   JAVA_HOME    JDK 21 home (default: first tmp/tools/jdk-* directory)
#   E2E_REF_BIN  reference PocketBase binary (default: tmp/pocketbase-ref)

set -u

cd "$(dirname "$0")/../.." || exit 1
ROOT="$(pwd)"

KOTLINC="${KOTLINC:-tmp/tools/kotlinc/bin/kotlinc}"
REF_BIN="${E2E_REF_BIN:-tmp/pocketbase-ref}"
CORONET_BIN="tmp/coronet-kotlin"

if [ -z "${JAVA_HOME:-}" ]; then
  for d in tmp/tools/jdk-*; do
    if [ -d "$d" ]; then
      JAVA_HOME="$d"
      break
    fi
  done
fi
if [ -n "${JAVA_HOME:-}" ]; then
  export JAVA_HOME
  PATH="$JAVA_HOME/bin:$PATH"
  export PATH
  JAVA="$JAVA_HOME/bin/java"
else
  JAVA="java"
fi

if ! command -v "$JAVA" >/dev/null 2>&1; then
  echo "Kotlin smoke: java not found (set JAVA_HOME to a JDK 21)" >&2
  exit 1
fi
if ! command -v "$KOTLINC" >/dev/null 2>&1; then
  echo "Kotlin smoke: kotlinc not found at '$KOTLINC' (set KOTLINC)" >&2
  exit 1
fi
if [ ! -x "$REF_BIN" ]; then
  echo "Kotlin smoke: reference PocketBase binary missing: $REF_BIN (set E2E_REF_BIN)" >&2
  exit 1
fi

mkdir -p tmp/kotlin tmp/nc/kotlin/bin

if [ ! -x "$CORONET_BIN" ]; then
  echo "Building Coronet into $CORONET_BIN ..."
  nim c -d:release --hints:off --warnings:off \
    --nimcache:tmp/nc/kotlin/bin -o:"$CORONET_BIN" src/coronet_main.nim || exit 1
fi

echo "Compiling tests/kotlin/CoronetSmoke.kt -> tmp/kotlin/smoke.jar ..."
"$KOTLINC" tests/kotlin/CoronetSmoke.kt -include-runtime -d tmp/kotlin/smoke.jar || exit 1

read -r REF_PORT CO_PORT < <(python3 - <<'PY'
import socket
ports = []
for p in range(8950, 9000):
    s = socket.socket()
    try:
        s.bind(("127.0.0.1", p))
        ports.append(p)
    except OSError:
        pass
    finally:
        s.close()
    if len(ports) == 2:
        break
print(ports[0] if len(ports) > 0 else "", ports[1] if len(ports) > 1 else "")
PY
)
if [ -z "$REF_PORT" ] || [ -z "$CO_PORT" ]; then
  echo "Kotlin smoke: could not find two free ports in 8950-8999" >&2
  exit 1
fi

CO_DIR="tmp/kotlin/co-data"
REF_DIR="tmp/kotlin/ref-data"
REF_MIG="tmp/kotlin/ref-migrations"
CO_LOG="tmp/kotlin/co.log"
REF_LOG="tmp/kotlin/ref.log"
rm -rf "$CO_DIR" "$REF_DIR" "$REF_MIG" "$CO_LOG" "$REF_LOG" \
  tmp/kotlin/ref-smoke.out tmp/kotlin/co-smoke.out
mkdir -p "$CO_DIR" "$REF_DIR" "$REF_MIG"

echo "Creating superusers ..."
"$CORONET_BIN" superuser upsert admin@example.com 1234567890 --dir="$CO_DIR" >/dev/null || exit 1
"$REF_BIN" superuser upsert admin@example.com 1234567890 --dir "$REF_DIR" >/dev/null || exit 1

CO_PID=""
REF_PID=""

stop_servers() {
  local pids=()
  [ -n "${CO_PID:-}" ] && pids+=("$CO_PID")
  [ -n "${REF_PID:-}" ] && pids+=("$REF_PID")
  for pid in "${pids[@]}"; do
    kill "$pid" 2>/dev/null || true
  done
  local deadline=$((SECONDS + 3))
  for pid in "${pids[@]}"; do
    while kill -0 "$pid" 2>/dev/null && [ "$SECONDS" -lt "$deadline" ]; do
      sleep 0.05
    done
    if kill -0 "$pid" 2>/dev/null; then
      kill -9 "$pid" 2>/dev/null || true
    fi
    wait "$pid" 2>/dev/null || true
  done
  CO_PID=""
  REF_PID=""
}
trap 'stop_servers' EXIT INT TERM

echo "Starting reference PocketBase on 127.0.0.1:$REF_PORT ..."
"$REF_BIN" serve --http "127.0.0.1:$REF_PORT" --dir "$REF_DIR" --migrationsDir "$REF_MIG" >"$REF_LOG" 2>&1 &
REF_PID=$!

echo "Starting Coronet on 127.0.0.1:$CO_PORT ..."
"$CORONET_BIN" serve --http="127.0.0.1:$CO_PORT" --dir="$CO_DIR" --anonymousAuth=users >"$CO_LOG" 2>&1 &
CO_PID=$!

wait_health() {
  local name="$1" port="$2" pid="$3" log="$4"
  local deadline=$((SECONDS + 30))
  while [ "$SECONDS" -lt "$deadline" ]; do
    if ! kill -0 "$pid" 2>/dev/null; then
      echo "Kotlin smoke: $name exited before becoming healthy" >&2
      tail -20 "$log" >&2
      return 1
    fi
    if curl -fsS "http://127.0.0.1:$port/api/health" >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.1
  done
  echo "Kotlin smoke: $name did not become healthy within 30s" >&2
  tail -20 "$log" >&2
  return 1
}

wait_health "reference PocketBase" "$REF_PORT" "$REF_PID" "$REF_LOG" || exit 1
wait_health "Coronet" "$CO_PORT" "$CO_PID" "$CO_LOG" || exit 1

REF_RC=0
CO_RC=0

echo "=== Kotlin smoke against reference PocketBase ==="
"$JAVA" -jar tmp/kotlin/smoke.jar \
  --base "http://127.0.0.1:$REF_PORT" \
  --email admin@example.com --password 1234567890 | tee tmp/kotlin/ref-smoke.out
REF_RC=${PIPESTATUS[0]}

echo "=== Kotlin smoke against Coronet (--anonymous) ==="
"$JAVA" -jar tmp/kotlin/smoke.jar \
  --base "http://127.0.0.1:$CO_PORT" \
  --email admin@example.com --password 1234567890 --anonymous | tee tmp/kotlin/co-smoke.out
CO_RC=${PIPESTATUS[0]}

stop_servers

if [ "$REF_RC" -ne 0 ] || [ "$CO_RC" -ne 0 ]; then
  echo "Kotlin smoke FAILED (reference rc=$REF_RC, coronet rc=$CO_RC)" >&2
  exit 1
fi
echo "Kotlin smoke passed against both servers."
exit 0
