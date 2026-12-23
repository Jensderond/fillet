#!/bin/bash
# Makes the calibration print again and checks it: run this after any change to the fins.
#
#   Benchmarks/supports/calibration/make.sh [--no-build]
#
# Builds the `fillet` command, writes snap-off-calibration.fillet and .3mf beside this script, slices the
# 3MF for an A1 mini (scripts/slice-check.sh), puts its minutes and grams in README.md and checks every
# ledge in the G-code (check.py). Pictures, G-code and logs go to build/calibration. Exit status 0 = ready to print.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
OUT="$ROOT/build/calibration"
mkdir -p "$OUT"
cd "$ROOT"

if [ "${1:-}" != "--no-build" ]; then
    nice swift build --product fillet > "$OUT/build.log" 2>&1 || { grep "error:" "$OUT/build.log" | cut -c1-300; exit 1; }
fi
nice .build/debug/fillet run "$HERE/snap-off-calibration.js" -o "$HERE/snap-off-calibration.fillet" \
    -- "$HERE/snap-off-calibration.3mf" "$OUT" < /dev/null | tee "$OUT/run.log" | grep -v "^CELLS"
sed -n 's/^CELLS //p' "$OUT/run.log" > "$OUT/cells.json"
nice scripts/slice-check.sh "$HERE/snap-off-calibration.3mf" --out "$OUT/slice" | tee "$OUT/slice.log" | grep -E "^(PASS|FAIL)"
# README.md says what the print costs.
COST="$(sed -nE 's/^PASS .* layers, ((([0-9]+)h )?([0-9]+)m [0-9]+s), ([0-9.]+) g$/\3 \4 \5/p' "$OUT/slice.log" | awk '{ if (NF == 2) print $1, $2; else print 60 * $1 + $2, $3 }')"
if [ -n "$COST" ]; then
    sed -i '' -E "s/about [0-9]+ minutes and [0-9]+ g:/$(printf 'about %.0f minutes and %.0f g:' $COST)/" "$HERE/README.md"
fi
nice python3 "$HERE/check.py" "$OUT/slice/plate_1.gcode" "$OUT/cells.json" "$OUT/slice.log"
echo "pictures: $OUT/{piece,below,back,labels,tower}.png"
