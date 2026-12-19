#!/usr/bin/env bash
# Builds the reference PocketBase binary used by the differential e2e harness and the
# Kotlin smoke test. PocketBase v0.43.x is developed at ganigeorgiev.com/git and has no
# downloadable release assets there (GitHub releases stop at v0.40.x), so CI builds it
# from source at the commit the local reference was built from.
#   PB_REF_SHA   commit to build (default below)
#   PB_REF_OUT   output binary (default tmp/pocketbase-ref)
set -euo pipefail
cd "$(dirname "$0")/.."
SHA="${PB_REF_SHA:-2b49b9b1d555e43ff827ba6d94f4d42fedd9589b}"
OUT="${PB_REF_OUT:-tmp/pocketbase-ref}"
SRC="tmp/pocketbase-src"
REPO="https://ganigeorgiev.com/git/pocketbase/pocketbase"
mkdir -p tmp
if [ ! -d "$SRC/.git" ]; then
  git init -q "$SRC"
  git -C "$SRC" remote add origin "$REPO"
fi
if ! git -C "$SRC" fetch -q --depth 1 origin "$SHA" 2>/dev/null; then
  git -C "$SRC" fetch -q origin   # server refused fetching a bare sha: full fetch
fi
git -C "$SRC" checkout -q --detach "$SHA"
(cd "$SRC/examples/base" && CGO_ENABLED=0 go build -trimpath -o "$OLDPWD/$OUT" .)
"$OUT" --version
