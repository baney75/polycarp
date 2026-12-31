#!/bin/bash
# Build the Apple silicon window reader. --check also exercises the app's loader without a desktop.
# --live adds paired WindowServer measurements on a logged-in Mac. Nothing is installed.
set -euo pipefail
output=blood/lib
case "${1:-}" in
  ""|--check|--live) ;;
  --stage) output=${2:?missing staging directory}; set -- ;;
  *) echo "usage: $0 [--check|--live|--stage DIR]" >&2; exit 2 ;;
esac
[ "$(uname -m)" = arm64 ] && [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 15 ] || {
  echo "Blood needs Apple silicon and macOS 15 or later" >&2; exit 1
}
tmp=$(mktemp -d)
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
archive=$tmp/compiler.tar.gz
if [ -n "${BLOOD_ARCHIVE:-}" ]; then
  cp "$BLOOD_ARCHIVE" "$archive"
else
  curl -q --proto '=https' --proto-redir '=https' -fsSL --retry 3 -o "$archive" \
    https://github.com/anomalyco/blood/releases/download/v0.0.23/blood-0.0.23-macos-arm64.tar.gz
fi
pin=f211878a859e2c230a952092a10b07979783afc18d68ab321f4ea927c3e34355
[ "$(shasum -a 256 "$archive" | cut -d' ' -f1)" = "$pin" ] || {
  echo "Blood compiler archive checksum mismatch" >&2; exit 1
}

cd "$(dirname "$0")/.."
mkdir "$tmp/tool" "$tmp/source" "$tmp/lib"
tar -xzf "$archive" -C "$tmp/tool"
cp blood/{package,windows}.blood "$tmp/source/"
lib=libPolycarpBlood.dylib
(
  cd "$tmp/source"
  compiler=("$tmp/tool/blood" --db "$tmp/db")
  "${compiler[@]}" test --release --engine native
  "${compiler[@]}" build polycarp.decode --release --emit cdylib --emit-header ../lib/PolycarpBlood.h -o "../lib/$lib"
)
cp "$tmp/tool/"{LICENSE,THIRD-PARTY-NOTICES.md,UNICODE-LICENSE.txt} "$tmp/lib/"
lipo "$tmp/lib/$lib" -verify_arch arm64
otool -L "$tmp/lib/$lib" > "$tmp/dependencies"
awk 'NR == 2 && $1 != "@rpath/libPolycarpBlood.dylib" {exit 1}
     NR > 2 && $1 !~ /^\/(usr\/lib|System\/Library)\// {exit 1}
     END {if (NR < 3) exit 1}' "$tmp/dependencies"

# Pin the final signed CodeDirectory in the app, including for ad-hoc CI builds.
source scripts/product.env
sign=(-)
if [ -n "${BLOOD_IDENT:-}" ]; then sign=("${BLOOD_IDENT%%$'\t'*}" --keychain "${BLOOD_IDENT#*$'\t'}"); fi
codesign --force --sign "${sign[@]}" --identifier "$BUNDLE_ID.blood" "$tmp/lib/$lib"
hash=$(codesign -dvvv "$tmp/lib/$lib" 2>&1 | sed -n 's/^CDHash=//p')
[[ "$hash" =~ ^[0-9a-f]{40}$ ]] || { echo "missing Blood CodeDirectory hash" >&2; exit 1; }
printf '\n#define POLYCARP_BLOOD_CDHASH "%s"\n' "$hash" >> "$tmp/lib/PolycarpBlood.h"

if [ -n "${1:-}" ]; then
  app=$tmp/Test.app/Contents
  mkdir -p "$app/MacOS" "$app/Frameworks"
  cp -R blood/Bridge "$tmp/Bridge"
  testbin=$app/MacOS/Test
  swiftc -O -D VERIFY_BLOOD_READER -target arm64-apple-macosx13.0 -I "$tmp/Bridge" blood/Mac/WindowRecords.swift blood/Original.swift blood/records-test.swift -o "$testbin"
  reader=$app/Frameworks/$lib
  "$testbin" --missing
  echo 'invalid library' > "$reader"
  "$testbin" --missing
  xcrun clang -dynamiclib -x c - -o "$reader" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
__attribute__((constructor)) static void init(void) { fclose(fopen(getenv("PROBE"), "w")); }
EOF
  codesign --force --sign - --identifier "$BUNDLE_ID.blood" "$reader"
  PROBE="$tmp/initialized" "$testbin" --missing
  [ ! -e "$tmp/initialized" ] || { echo "unexpected library initializer ran" >&2; exit 1; }
  # A changed code page keeps the expected CodeDirectory but invalidates the signature.
  cp "$tmp/lib/$lib" "$reader"
  python3 - "$reader" <<'PYCODE'
import sys
with open(sys.argv[1], "r+b") as image:
    image.seek(16384)
    byte = image.read(1)[0]
    image.seek(16384)
    image.write(bytes([byte ^ 1]))
PYCODE
  if codesign --verify --strict "$reader" 2>/dev/null; then exit 1; fi
  "$testbin" --missing
  ln -sf "$tmp/lib/$lib" "$reader"
  "$testbin" --missing
  rm "$reader"
  cp "$tmp/lib/$lib" "$reader"
  "$testbin" "$1"
fi
mkdir -p "$output"
cp "$tmp/lib/"* "$output/"
