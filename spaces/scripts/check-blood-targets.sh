#!/bin/bash
# Exercise the release branch in a throwaway tree. Never compile or launch Polycarp.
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

# A zero exit alone cannot establish freshness. Use real Mach-O signatures and exports.
lib=libPolycarpBlood.dylib
mkdir -p good blood/lib
for name in LICENSE THIRD-PARTY-NOTICES.md UNICODE-LICENSE.txt; do echo fixture > "good/$name"; done
fixture() {
  local dir=$1 arch=$2 symbol=$3 id=$4 hash
  mkdir -p "$dir"
  echo "int polycarp_windows(void){return 0;} int $symbol(void){return 0;}" |
    command xcrun clang -arch "$arch" -dynamiclib -x c - -o "$dir/$lib"
  codesign --force --sign - --identifier "$id" "$dir/$lib"
  hash=$(codesign -dvvv "$dir/$lib" 2>&1 | sed -n 's/^CDHash=//p')
  printf '#define POLYCARP_BLOOD_CDHASH "%s"\n' "$hash" > "$dir/PolycarpBlood.h"
}
fixture good arm64 blood_last_trap_code com.baney.polycarp.blood
fixture exports arm64 wrong_export com.baney.polycarp.blood
fixture identity arm64 blood_last_trap_code wrong.identifier
fixture intel x86_64 blood_last_trap_code com.baney.polycarp.blood
cp good/* blood/lib/
cat > scripts/build-blood.sh <<'BUILDER'
#!/bin/bash
set -eu
trap 'echo "$mode $?" > builder-status' EXIT
dir=${2:-blood/lib}
[ "$mode" != stale ] || exit 0
rm -f "$dir/libPolycarpBlood.dylib"
cp good/* "$dir/"
case "$mode" in
  missing) rm "$dir/libPolycarpBlood.dylib" ;;
  invalid) echo invalid > "$dir/libPolycarpBlood.dylib" ;;
  corrupt) printf x | dd of="$dir/libPolycarpBlood.dylib" bs=1 seek=4096 conv=notrunc 2>/dev/null ;;
  pin) cp exports/PolycarpBlood.h "$dir/" ;;
  header) echo invalid > "$dir/PolycarpBlood.h" ;;
  link) ln -sf "$PWD/good/libPolycarpBlood.dylib" "$dir/libPolycarpBlood.dylib" ;;
  exports|identity|intel) cp "$mode/"* "$dir/" ;;
  license) : > "$dir/LICENSE" ;;
esac
BUILDER
failures=0
for mode in stale missing invalid corrupt pin header link exports identity intel license good; do
  export mode
  status=0
  scripts/bundle.sh > output 2>&1 || status=$?
  echo "reader $mode: exit $status"
  grep -Fxq "$mode 0" builder-status || { cat output >&2; exit 1; }
  if [ "$mode" = good ]; then
    [ "$status" = 42 ] && grep -Fxq '1 build -c release --arch arm64' output &&
      cmp "good/$lib" "build/Polycarp.app/Contents/Frameworks/$lib" || { cat output >&2; exit 1; }
  elif [ "$status" = 0 ] || [ "$status" = 42 ]; then
    echo "accepted $mode reader" >&2
    failures=$((failures + 1))
  fi
done
[ "$failures" = 0 ]

# Simulate a cached Swift executable built against a different header.
printf '#!/bin/bash\nexit 0\n' > scripts/check-date-imports.sh
chmod +x scripts/check-date-imports.sh
swift() { echo "$PWD"; }
cargo() { exit 44; }
export -f swift cargo
touch baneyspaces-cli
for image in exports good; do
  cp "$image/PolycarpBlood.h" BaneySpaces
  status=0
  scripts/bundle.sh > output 2>&1 || status=$?
  echo "embedded pin from $image: exit $status"
  if [ "$image" = good ]; then
    [ "$status" = 44 ] || { cat output >&2; exit 1; }
  else
    [ "$status" = 1 ] && grep -q 'app does not contain the staged Blood pin' output || { cat output >&2; exit 1; }
  fi
done
