#!/bin/bash
# Compile only at build time, from pinned tools in a fresh directory.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/.build/launcher"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P)
version=0.0.22
name=blood-$version-macos-arm64
sha=c25990eff1787df0a1be04a66173f5f46c32d0c9c90766ec3b28a70d6f17d5c4
if [ -n "${LAUNCHER_BLOOD_ARCHIVE:-}" ]; then
  cp "$LAUNCHER_BLOOD_ARCHIVE" "$tmp/compiler.tgz"
else
  curl -q --proto '=https' --proto-redir '=https' -fsSL --retry 3 \
    "https://github.com/anomalyco/blood/releases/download/v$version/$name.tar.gz" -o "$tmp/compiler.tgz"
fi
echo "$sha  $tmp/compiler.tgz" | shasum -a 256 -c
tar xzf "$tmp/compiler.tgz" -C "$tmp"
mkdir -p "$out"
cat "$tmp"/{LICENSE,THIRD-PARTY-NOTICES.md,UNICODE-LICENSE.txt} > "$out/blood-licenses.txt"
cd launcher-blood
MACOSX_DEPLOYMENT_TARGET=13.0 "$tmp/blood" --db "$tmp/db" build launcher --target macos-arm64 \
  --emit staticlib --opt 3 --emit-header "$out/launcher.h" -o "$out/liblauncher.a"
printf 'module BloodLauncher { header "launcher.h" export * }\n' > "$out/module.modulemap"
