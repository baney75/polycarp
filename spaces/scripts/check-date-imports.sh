#!/bin/bash
# The macOS 27.2 beta SDK can weak-link Date <= and >= to symbols absent on
# the running OS. The app launches, then jumps to address zero on a comparison.
set -euo pipefail
[ "$#" -gt 0 ] || { echo "usage: $0 <Mach-O> ..." >&2; exit 2; }
for binary in "$@"; do
  imports=$(nm -arch all -u "$binary")
  if grep -Eq '_\$s10Foundation4DateV2[gl]eoiySbAC_ACtFZ' <<<"$imports"; then
    echo "$binary imports unavailable Date comparisons. Compare time intervals instead." >&2
    exit 1
  fi
done
