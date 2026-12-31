#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
name='SayMore Enhanced'
app="build/$name.app"
archive=dist/SayMore-Enhanced-arm64.zip
test -x "$app/Contents/MacOS/$name" || sh scripts/build.sh
mkdir -p dist
sh scripts/sign.sh "$app"
ditto -c -k --norsrc --keepParent "$app" "$archive"
unzip -tq "$archive"
shasum -a 256 "$archive"
