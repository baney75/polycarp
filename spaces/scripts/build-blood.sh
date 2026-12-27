#!/bin/bash
# Build the Apple silicon window reader. --check also exercises the app's loader without a desktop.
# --live adds paired WindowServer measurements on a logged-in Mac. Nothing is installed.
set -euo pipefail
case "${1:-}" in ""|--check|--live) ;; *) echo "usage: $0 [--check|--live]" >&2; exit 2 ;; esac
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
lipo -verify_arch arm64 "$tmp/lib/$lib"
otool -L "$tmp/lib/$lib" > "$tmp/dependencies"
awk 'NR == 2 && $1 != "@rpath/libPolycarpBlood.dylib" {exit 1}
     NR > 2 && $1 !~ /^\/(usr\/lib|System\/Library)\// {exit 1}
     END {if (NR < 3) exit 1}' "$tmp/dependencies"

if [ -n "${1:-}" ]; then
  app=$tmp/Test.app/Contents
  mkdir -p "$app/MacOS" "$app/Frameworks"
  cp -R blood/Bridge "$tmp/Bridge"
  testbin=$app/MacOS/Test
  swiftc -O -target arm64-apple-macosx13.0 -I "$tmp/Bridge" blood/Mac/WindowRecords.swift blood/Original.swift blood/records-test.swift -o "$testbin"
  reader=$app/Frameworks/$lib
  "$testbin" --missing
  echo 'invalid library' > "$reader"
  "$testbin" --missing
  echo 'int unrelated(void) { return 0; }' | xcrun clang -dynamiclib -x c - -o "$reader"
  "$testbin" --missing
  ln -sf "$tmp/lib/$lib" "$reader"
  "$testbin" --missing
  rm "$reader"
  cp "$tmp/lib/$lib" "$reader"
  codesign --force --sign - "$reader"
  "$testbin" "$1"
fi
mkdir -p blood/lib
cp "$tmp/lib/"* blood/lib/
