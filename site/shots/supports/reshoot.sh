#!/bin/bash
# Re-shoots every image in the guide that shows the Supports step, and publishes them:
#
#   site/shots/supports/reshoot.sh [simulator]          (1-4, default 4; about 9 minutes)
#   site/shots/supports/reshoot.sh 4 add later          only these specs of this folder, then publish
#
# The Supports guide itself, the Print check's tour (it offers Add supports) and the window tour in
# Getting started (Supports is on the tool strip). docs-shot.sh rebuilds the app
# when its sources changed. The fixtures are made anew with the current `fillet` command, so their
# steps have today's defaults.
set -euo pipefail
cd "$(dirname "$0")/../../.."
SIM=${1:-4}
shift || true
shoot() { nice scripts/docs-shot.sh "site/shots/$1.json" "$SIM"; }

echo "Building the fillet command…"
nice swift build --product fillet 2>&1 | tail -1
site/shots/supports/fixtures.sh

if [ $# -gt 0 ]; then
    for name in "$@"; do shoot "supports/$name"; done
    site/shots/supports/publish.py
    exit
fi
for name in add pick fall tall later calibration; do shoot "supports/$name"; done
site/shots/supports/publish.py
shoot print-check-and-export/overhangs
# The same crop as in print-check-and-export/crops.sh, whose other pictures don't show the step.
magick build/docs-shots/print-check-and-export/overhangs.png -crop 2229x1400+503+312 +repage -resize 1600x -strip \
    site/src/assets/screens/print-check-and-export/overhangs.png
shoot getting-started/first-part
magick build/docs-shots/getting-started/fp-tour.png -resize 1600x -strip site/src/assets/screens/getting-started/window-tour.png
git status --short site
echo "Now look at the images, then: cd site && pnpm build"
