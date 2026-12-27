#!/bin/bash
# Exercise the real release branch in a throwaway tree. Stop at the first compiler call.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/scripts"
cp VERSION "$tmp/"
cp scripts/{bundle.sh,product.env} "$tmp/scripts/"
cd "$tmp"
export POLYCARP_RELEASE=1 BANEYSPACES_ADHOC=1
unset BANEYSPACES_ARM64_ONLY POLYCARP_SIGNING_IDENTITY
uname() { echo "$cpu"; }
sw_vers() { echo "$os"; }
xcrun() { return 0; }
swift() { echo "$POLYCARP_BLOOD $*"; exit 42; }
export -f uname sw_vers xcrun swift
check() {
  export cpu=$1 os=$2
  local status=0
  scripts/bundle.sh > output 2>&1 || status=$?
  [ "$status" = 42 ] && grep -Fxq "0 build -c release $3" output || { cat output >&2; exit 1; }
}
# Universal releases use Swift on both slices, including when built on Apple silicon.
check arm64 15 '--arch arm64 --arch x86_64'
check x86_64 15 '--arch arm64 --arch x86_64'
export BANEYSPACES_ARM64_ONLY=1
check arm64 14 '--arch arm64'
check x86_64 15 '--arch arm64'

# A supported release must fail if the reader cannot build.
printf '#!/bin/bash\nexit 43\n' > scripts/build-blood.sh
chmod +x scripts/build-blood.sh
export cpu=arm64 os=15
status=0
scripts/bundle.sh > output 2>&1 || status=$?
[ "$status" = 43 ] || { cat output >&2; exit 1; }
