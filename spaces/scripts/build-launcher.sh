#!/bin/bash
# Build the Blood matcher for Apple silicon. Release builders need only Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/.build/launcher"
mkdir -p "$out"
version=0.0.22
name=blood-$version-macos-arm64
sha=c25990eff1787df0a1be04a66173f5f46c32d0c9c90766ec3b28a70d6f17d5c4
archive="$out/$name.tar.gz"
if [ ! -f "$archive" ]; then
  curl -fsSL --retry 3 "https://github.com/anomalyco/blood/releases/download/v$version/$name.tar.gz" -o "$archive.part"
  mv "$archive.part" "$archive"
fi
echo "$sha  $archive" | shasum -a 256 -c
mkdir -p "$out/$name"
tar xzf "$archive" -C "$out/$name"
cat "$out/$name"/{LICENSE,THIRD-PARTY-NOTICES.md,UNICODE-LICENSE.txt} > "$out/blood-licenses.txt"
cd blood
"$out/$name/blood" build launcher --emit staticlib --opt 3 --emit-header "$out/launcher.h" -o "$out/liblauncher.a"
printf 'module BloodLauncher { header "launcher.h" export * }\n' > "$out/module.modulemap"
