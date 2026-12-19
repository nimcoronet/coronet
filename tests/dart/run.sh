#!/usr/bin/env bash
# Dart SDK client smoke test runner.
#
# Fetches the tests/dart package dependencies with `dart pub get` (offline when
# .dart_tool already exists), starts a fresh Coronet (with --anonymousAuth=users)
# and the reference PocketBase on free ports in 8650-8699 with temporary data
# dirs, creates a superuser on each via the CLI, runs the official Dart SDK
# smoke test against both (anonymous checks only against Coronet), stops both
# servers and exits non-zero if either run fails.
#
# Environment overrides:
#   DART         path to the dart binary (default: tmp/tools/dart-sdk/dart-sdk/bin/dart,
#                falling back to `dart` on PATH, e.g. from dart-lang/setup-dart in CI)
#   E2E_REF_BIN  reference PocketBase binary (default: tmp/pocketbase-ref)

set -u

cd "$(dirname "$0")/../.." || exit 1
ROOT="$(pwd)"

DART="${DART:-}"
REF_BIN="${E2E_REF_BIN:-tmp/pocketbase-ref}"
CORONET_BIN="tmp/coronet-dart"

if [ -z "$DART" ]; then
  if [ -x "tmp/tools/dart-sdk/dart-sdk/bin/dart" ]; then
    DART="tmp/tools/dart-sdk/dart-sdk/bin/dart"
  else
    DART="dart"
  fi
fi

DART_BIN="$(command -v "$DART" 2>/dev/null || true)"
if [ -z "$DART_BIN" ] || [ ! -x "$DART_BIN" ]; then
  echo "Dart smoke: dart not found at '$DART' (set DART)" >&2
  exit 1
fi
case "$DART_BIN" in
  /*) ;;
  *) DART_BIN="$ROOT/$DART_BIN" ;;
esac
if [ ! -x "$REF_BIN" ]; then
  echo "Dart smoke: reference PocketBase binary missing: $REF_BIN (set E2E_REF_BIN)" >&2
  exit 1
fi

mkdir -p tmp/dart tmp/nc/dart/bin

if [ -d tests/dart/.dart_tool ]; then
  echo "Resolving Dart dependencies (offline) ..."
  (cd tests/dart && "$DART_BIN" pub get --offline) || exit 1
else
  echo "Resolving Dart dependencies ..."
  (cd tests/dart && "$DART_BIN" pub get) || exit 1
fi

if [ ! -x "$CORONET_BIN" ]; then
  echo "Building Coronet into $CORONET_BIN ..."
  nim c -d:release --hints:off --warnings:off \
    --nimcache:tmp/nc/dart/bin -o:"$CORONET_BIN" src/coronet_main.nim || exit 1
fi

read -r REF_PORT CO_PORT < <(python3 - <<'PY'
import socket
ports = []
for p in range(8650, 8700):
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
  echo "Dart smoke: could not find two free ports in 8650-8699" >&2
  exit 1
fi

CO_DIR="tmp/dart/co-data"
REF_DIR="tmp/dart/ref-data"
REF_MIG="tmp/dart/ref-migrations"
CO_LOG="tmp/dart/co.log"
REF_LOG="tmp/dart/ref.log"
rm -rf "$CO_DIR" "$REF_DIR" "$REF_MIG" "$CO_LOG" "$REF_LOG" \
  tmp/dart/ref-smoke.out tmp/dart/co-smoke.out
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
      echo "Dart smoke: $name exited before becoming healthy" >&2
      tail -20 "$log" >&2
      return 1
    fi
    if curl -fsS "http://127.0.0.1:$port/api/health" >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.1
  done
  echo "Dart smoke: $name did not become healthy within 30s" >&2
  tail -20 "$log" >&2
  return 1
}

wait_health "reference PocketBase" "$REF_PORT" "$REF_PID" "$REF_LOG" || exit 1
wait_health "Coronet" "$CO_PORT" "$CO_PID" "$CO_LOG" || exit 1

REF_RC=0
CO_RC=0

echo "=== Dart smoke against reference PocketBase ==="
(cd tests/dart && "$DART_BIN" run bin/smoke.dart \
  --base "http://127.0.0.1:$REF_PORT" \
  --email admin@example.com --password 1234567890) | tee tmp/dart/ref-smoke.out
REF_RC=${PIPESTATUS[0]}

echo "=== Dart smoke against Coronet (--anonymous) ==="
(cd tests/dart && "$DART_BIN" run bin/smoke.dart \
  --base "http://127.0.0.1:$CO_PORT" \
  --email admin@example.com --password 1234567890 --anonymous) | tee tmp/dart/co-smoke.out
CO_RC=${PIPESTATUS[0]}

stop_servers

if [ "$REF_RC" -ne 0 ] || [ "$CO_RC" -ne 0 ]; then
  echo "Dart smoke FAILED (reference rc=$REF_RC, coronet rc=$CO_RC)" >&2
  exit 1
fi
echo "Dart smoke passed against both servers."
exit 0
