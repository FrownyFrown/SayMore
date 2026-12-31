#!/bin/sh
set -eu
identity=${SAYMORE_SIGN_IDENTITY:-}
if [ -z "$identity" ]; then
  # Use the fingerprint for an exact name match. Never fall back after a signing error.
  identity=$(security find-identity -p codesigning |
    awk -F '"' '$2 == "SayMore Enhanced Local Dev" { split($1,a," "); print a[2]; exit }')
fi
codesign --force --sign "${identity:--}" "$1"
codesign --verify --deep --strict "$1"
