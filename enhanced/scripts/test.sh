#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p build/tmp
export TMPDIR="$PWD/build/tmp/" PYTHONDONTWRITEBYTECODE=1
bin=build/Checks
xcrun swiftc -D TESTS -target arm64-apple-macos15 -module-cache-path build/module-cache app/[A-Z]*.swift tests/*.swift -o "$bin"
if [ "$1" = meter ]; then exec "$bin" meter "$2"; fi
if [ "$1" = migration ]; then exec "$bin" migration; fi
if [ "$1" = shortcuts ]; then exec "$bin" shortcuts; fi
if [ "$1" = render ]; then exec "$bin" render "$PWD/docs"; fi
root=$(cd "$1" && pwd)
env="$root/runtime-$(shasum -a 256 engine/requirements.txt | cut -d ' ' -f 1)"
test -f "$env/.ready" || { echo "Run first-time setup before testing." >&2; exit 1; }
"$env/bin/python" tests/test_engine.py "$root/models" -v
tmp=$(mktemp -d "$TMPDIR/check.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
ln -s "$root/models" "$tmp/models"
ln -s "$env" "$tmp/$(basename "$env")"
ln -sfn ../engine build/engine
"$bin" "$tmp" "$2"
