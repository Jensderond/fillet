#!/bin/bash
# Makes the fixtures of the Supports guide from wall-hook.js. Needs the command: swift build --product fillet
set -euo pipefail
cd "$(dirname "$0")/../../.."
F=${FILLET:-.build/debug/fillet}
O=site/shots/supports/fixtures
mkdir -p "$O"
rm -f "$O"/*.fillet
"$F" run site/shots/supports/wall-hook.js -o "$O/Wall hook.fillet"
"$F" run site/shots/supports/wall-hook.js -o "$O/Wall hook with fins.fillet" -- fins
"$F" run site/shots/supports/wall-hook.js -o "$O/Tall wall hook.fillet" -- fins tall
