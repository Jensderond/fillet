#!/bin/bash
# Measures the two tables in the Supports guide anew: what the wall hook takes with each kind of
# support, and what the spacing does under a plain shelf. Slices with Bambu Studio's command line
# (scripts/slice-check.sh: A1 mini, 0.4 mm nozzle, 0.2 mm layers, PLA). Prints nothing on a printer.
#
#   swift build --product fillet && site/shots/supports/measure.sh
set -euo pipefail
cd "$(dirname "$0")/../../.."
F=${FILLET:-.build/debug/fillet}
D=$PWD/build/supports-guide
BAMBU=/Applications/BambuStudio.app/Contents/MacOS/BambuStudio
mkdir -p "$D"

slice() { nice scripts/slice-check.sh "$D/$1.3mf" --out "$D/$1" > "$D/$1.log" || { cat "$D/$1.log"; exit 1; }; }
row() { # name folder
    local g; g=$(ls "$D/$2"/*.gcode | head -1)
    printf '%-28s %-12s %s g%s\n' "$1" "$(sed -n 's/.*total estimated time: //p' "$g" | head -1)" \
        "$(sed -n 's/.*total filament weight \[g\] : //p' "$g" | head -1)" \
        "$(grep -q 'floating cantilever' "$D/$2"/slice.log && echo '  (warns about the overhangs)')"
}

echo "The wall hook"
"$F" run site/shots/supports/wall-hook.js -o "$D/hook.fillet" -- fins > /dev/null 2>&1
"$F" call export "{\"format\":\"3mf\",\"path\":\"$D/fins.3mf\"}" -f "$D/hook.fillet" > /dev/null
"$F" call export "{\"format\":\"3mf\",\"path\":\"$D/none.3mf\",\"supports\":false}" -f "$D/hook.fillet" > /dev/null
slice none; slice fins
for kind in tree normal; do
    mkdir -p "$D/$kind"
    python3 - "$D/none/profiles/process.json" "$D/$kind/process.json" "$kind(auto)" <<'PY'
import json, sys
settings = json.load(open(sys.argv[1]))
settings.update(enable_support="1", support_type=sys.argv[3])
json.dump(settings, open(sys.argv[2], "w"))
PY
    P=$D/none/profiles
    nice "$BAMBU" --debug 2 --load-settings "$P/machine.json;$D/$kind/process.json" --load-filaments "$P/filament.json" \
        --arrange 0 --orient 0 --slice 0 --outputdir "$D/$kind" "$D/none.3mf" > "$D/$kind/slice.log" 2>&1
done
row "No supports" none; row "Fillet's fins" fins; row "Bambu tree supports" tree; row "Bambu normal supports" normal

echo; echo "A shelf 60 mm wide, 19 mm deep and 30 mm up, by the fins' spacing"
for spacing in none 5 8 10; do
    "$F" run - -o "$D/shelf-$spacing.fillet" > /dev/null 2>&1 <<JS
fillet.primitive({ name: "Wall", kind: "box", dimensions: { width: 60, depth: 6, height: 40 }, at: [0, 12.5, 0] });
fillet.primitive({ name: "Shelf", kind: "box", dimensions: { width: 60, depth: 19, height: 5 }, at: [0, 0, 30], operation: "join", targets: "Wall" });
if ("$spacing" !== "none") fillet.supports({ name: "Supports", spacing: Number("$spacing") });
JS
    "$F" call export "{\"format\":\"3mf\",\"path\":\"$D/shelf-$spacing.3mf\"}" -f "$D/shelf-$spacing.fillet" > /dev/null
    slice "shelf-$spacing"
    row "$spacing" "shelf-$spacing"
    # The longest straight stretch of a line with nothing under it but the gap, over all layers.
    python3 scripts/support-check.py "$D/shelf-$spacing"/*.gcode --json | python3 -c '
import json, sys
layer = max(json.load(sys.stdin)["layers"], key=lambda l: l["2"]["span"]["length"])
print("    crosses at most %.1f mm, at z %.1f" % (layer["2"]["span"]["length"], layer["z"]))'
done
