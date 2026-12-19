#!/usr/bin/env bash
# Simulates a library install: copies only the files `nimble install` would
# install (everything under src/ whose extension is listed in `installExt` in
# coronet.nimble) into a clean temporary directory, then compiles and runs a
# tiny program that imports `coronet` and bootstraps a throwaway app there.
# Catches references to files outside src/ (such as the old ../../../vendor
# path) that break once the package is installed.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/coronet-install-check.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/pkg/src" "$WORK/app" "$WORK/data"

python3 - "$ROOT/coronet.nimble" "$ROOT/src" "$WORK/pkg/src" <<'PY'
import os
import re
import shutil
import sys

nimble_path, src_root, dst_root = sys.argv[1:4]
text = open(nimble_path, encoding="utf-8").read()
match = re.search(r"^\s*installExt\s*=\s*@\[(.*?)\]", text, re.S | re.M)
if not match:
    sys.exit(f"coronet.nimble: could not find installExt")
exts = set(re.findall(r'"([^"]+)"', match.group(1)))
if not exts:
    sys.exit(f"coronet.nimble: empty installExt")

count = 0
for dirpath, _dirnames, filenames in os.walk(src_root):
    for filename in filenames:
        ext = filename.rsplit(".", 1)[1] if "." in filename else ""
        if ext not in exts:
            continue
        src = os.path.join(dirpath, filename)
        rel = os.path.relpath(src, src_root)
        dst = os.path.join(dst_root, rel)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.copy2(src, dst)
        count += 1
if count == 0:
    sys.exit("no files copied according to installExt")
print(f"install-check: copied {count} files (extensions: {', '.join(sorted(exts))})")
PY

test -f "$WORK/pkg/src/coronet.nim"
test -f "$WORK/pkg/src/coronet/ui_dist/index.html"

cat > "$WORK/app/install_check.nim" <<'NIM'
import std/os
import coronet

let dataDir = getEnv("CORONET_INSTALL_DATA")
doAssert dataDir.len > 0, "CORONET_INSTALL_DATA is not set"
let app = newApp(AppConfig(dataDir: dataDir, hideStartBanner: true))
app.bootstrap()
doAssert app.bootstrapped, "app failed to bootstrap"
doAssert app.findCollection("users") != nil, "system collection users missing"
doAssert app.findCollection("_superusers") != nil, "_superusers missing"
app.close()
echo "install-check: import coronet + app bootstrap OK"
NIM

cd "$WORK/app"
nim c --mm:orc -d:ssl --hints:off --warnings:off \
  --path:"$WORK/pkg/src" --nimcache:"$WORK/nimcache" \
  -o:"$WORK/install_check" "$WORK/app/install_check.nim"
CORONET_INSTALL_DATA="$WORK/data" "$WORK/install_check"
