#!/usr/bin/env python3
"""Cuts the captures in build/docs-shots/supports/ into the Supports guide's images.

    site/shots/supports/publish.py          after running the specs (reshoot.sh does both)

Panel crops are found through each capture's accessibility dump (the .txt beside it), from one label
to the next, so a taller panel or a new row needs no new numbers. A label that is gone stops the
script and names it. Views of the part come from fixed cameras, so their crops are fixed too.
Everything here is in points, at 2 pixels each.
"""
import os
import re
import subprocess
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "../../.."))
RAW = os.path.join(ROOT, "build/docs-shots/supports")
SCREENS = os.path.join(ROOT, "site/src/assets/screens")
# The window: the inspector's left edge, and what lies between the tool strip and the timeline.
PANEL, RIGHT, TOP, BOTTOM = 1048, 1366, 156, 924
# Under this the inspector's own Cancel and Done cover what scrolls.
FOLD = 856


def labels(capture):
    """Every element with a label in a capture's dump: (label, x, y, width, height)."""
    with open(os.path.join(RAW, capture + ".txt")) as f:
        found = re.findall(r"\{\{(-?[\d.]+), (-?[\d.]+)\}, \{([\d.]+), ([\d.]+)\}\}.*?label: '(.*?)'(?:, |$)", f.read(), re.M)
    return [(label, *map(float, frame)) for *frame, label in found]


def find(capture, label, panel=True):
    """The first element with that label (or starting with it, when it ends in "…"), in the inspector."""
    for name, x, y, w, h in labels(capture):
        if (name.startswith(label[:-1]) if label.endswith("…") else name == label) and (x >= PANEL or not panel):
            return x, y, w, h
    return None


def need(capture, label, **k):
    return find(capture, label, **k) or sys.exit(f"No “{label}” in {capture}.txt: has the app's wording changed?")


def cut(capture, out, left, top, right, bottom, width=None):
    path = os.path.join(SCREENS, out)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    x, y, w, h = (round(v * 2) for v in (left, top, right - left, bottom - top))
    command = ["magick", os.path.join(RAW, capture + ".png"), "-crop", f"{w}x{h}+{x}+{y}", "+repage"]
    if width and width < w:
        command += ["-resize", f"{width}x"]
    subprocess.run(command + ["-strip", "-define", "png:compression-level=9", path], check=True)
    size = subprocess.run(["magick", "identify", "-format", "%wx%h", path], check=True, capture_output=True, text=True).stdout
    print(f"{out}  {size}")


def section(captures, out, first, after):
    """The inspector from one title to the next, from the first capture that shows all of it."""
    for capture in captures:
        a, b = find(capture, first), find(capture, after)
        if a and b and a[1] - 12 >= TOP and b[1] - 6 <= FOLD:
            return cut(capture, out, PANEL, a[1] - 12, RIGHT, b[1] - 6)
    sys.exit(f"No capture shows all of “{first}” up to “{after}”: change the scroll steps in the spec")


def bottom(capture, label, **k):
    x, y, w, h = need(capture, label, **k)
    return y + h


# The part and the inspector beside it.
cut("check", "supports/check.png", 0, TOP, RIGHT, BOTTOM, 1600)
cut("check", "supports/check-phone.png", 290, 250, 900, 830)
cut("fins", "supports/fins.png", 0, TOP, RIGHT, BOTTOM, 1600)
cut("fins", "supports/fins-phone.png", 300, 250, 900, 850)
cut("picked", "supports/picked.png", 0, TOP, RIGHT, BOTTOM, 1600)
cut("picked", "supports/picked-phone.png", 300, 250, 900, 850)
cut("stale", "supports/stale.png", 0, TOP, RIGHT, BOTTOM, 1600)
cut("stale", "supports/stale-phone.png", PANEL, TOP, RIGHT, bottom("stale", "Refit after…") + 16)

# Where Add supports is.
cut("check", "supports/add-print-check.png", PANEL, TOP, RIGHT, bottom("check", "Add supports…") + 16)
cut("underside", "supports/add-underside.png", PANEL, TOP, RIGHT, bottom("underside", "Add supports") + 5)

# The inspector in parts.
scrolled = ["fins"] + [f"scroll-{n}" for n in range(1, 11)]
cut("fins", "supports/panel.png", PANEL, TOP, RIGHT, need("fins", "Hold up from")[1] - 14)
section(scrolled, "supports/panel-fins.png", "Fins", "Snapping off")
section(scrolled, "supports/panel-teeth.png", "Snapping off", "Standing")

# A part that falls over, and its braces.
cut("falls", "supports/falls.png", 0, TOP, RIGHT, BOTTOM, 1600)
cut("falls", "supports/falls-phone.png", 300, 250, 900, 850)
cut("braces", "supports/braces.png", 0, TOP, RIGHT, BOTTOM, 1600)
cut("braces", "supports/braces-phone.png", 230, 270, 850, 890)
scrolled = ["braces"] + [f"brace-scroll-{n}" for n in range(1, 6)]
section(scrolled, "supports/panel-upright.png", "Keep upright", "Taking off")
section(scrolled, "supports/panel-frame.png", "Taking off", "Brace height")

# Close up: the teeth, tall fins from the side, and the calibration piece.
cut("teeth", "supports/teeth.png", 0, 400, 925, 690, 1600)
cut("tied", "supports/tied.png", 110, TOP, 890, BOTTOM)

cut("calibration", "supports/calibration.png", 50, 408, 1040, 850, 1600)
cut("export-menu", "supports/export-menu.png", 995, 26, RIGHT, bottom("export-menu", "Include supports", panel=False) + 22)
