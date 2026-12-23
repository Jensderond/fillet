#!/usr/bin/env python3
"""Checks the sliced calibration print, ledge by ledge: make.sh runs this.

    check.py plate_1.gcode cells.json [slice.log]

cells.json is what snap-off-calibration.js says it made. In the G-code, every ledge must have all its
teeth, as separate dots; its first layer's lines must cross the fins; no line there may hang free for
much more than the distance between two fins; and no piece of a layer may start in the air. Exit status
0 = all of it is so and the slicer didn't warn.
"""
import importlib.util
import json
import math
import os
import re
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "..")
spec = importlib.util.spec_from_file_location("support_check", os.path.join(ROOT, "scripts", "support-check.py"))
sc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sc)

SPINE = 3.0         # half its thickness
LAYER = 0.2
FREE = 8.5          # mm a line may hang free: fins stand 8 mm apart at most
problems = []


def pieces(grid, rows):
    """The separate pieces of a layer: the area of each, in mm2."""
    left, found = rows[:], []
    for row in range(grid.ny):
        while left[row]:
            seed = grid.empty()
            seed[row] = left[row] & -left[row]
            piece = grid.flood(seed, left)
            left = sc.without(left, piece)
            found.append(grid.area(piece))
    return found


def lines(layer, box):
    """The direction most of a layer's lines in the box run in, degrees from X, and their share."""
    turns = {}
    for path in layer.paths:
        for s in path:
            length = sc.clipped(s, (box[0], box[1], 0, box[2], box[3], 0))
            if length > 1:
                turn = round(math.degrees(math.atan2(s[3] - s[1], s[2] - s[0]))) % 180
                turns[turn] = turns.get(turn, 0) + length
    best = max(turns, key=turns.get, default=None)
    return best, turns.get(best, 0) / max(sum(turns.values()), 1e-9)


def main():
    gcode, told = sys.argv[1], json.load(open(sys.argv[2]))
    layers = sc.read_gcode(gcode)
    grid = sc.Grid(layers, 0.1)
    at = {round(l.z, 2): n for n, l in enumerate(layers)}

    # The slicer puts the piece somewhere on its plate. Above the fins its outline is the design's.
    whole = [s for p in layers[at[14.0]].paths for s in p]
    left = min(min(s[0], s[2]) - s[4] / 2 for s in whole) + told["extent"][0] / 2
    front = min(min(s[1], s[3]) - s[4] / 2 for s in whole) + told["extent"][1] / 2

    def layer(z):
        n = at[round(z, 2)]
        sc.rasterise(layers[n:n + 1], grid)
        return layers[n]

    print("ledge  fins  teeth: made, in G-code  toes: made, in G-code  lines across  hang free  tied")
    for c in told["cells"]:
        name, side = c["letter"], 1 if c["y"] > 0 else -1
        near, far = side * (SPINE + 0.2), side * (SPINE + c["depth"] + 0.2)
        box = (left + c["x"] - c["width"] / 2 - 0.2, front + min(near, far), left + c["x"] + c["width"] / 2 + 0.2, front + max(near, far))
        region = grid.box(*box)

        def dots(z):
            """Contact points: the small separate pieces of a layer under the ledge."""
            return sum(0.1 < a < 6 for a in pieces(grid, sc.both(layer(z).rows, region)))
        if c.get("sloped"):
            # Under a slope the ledge itself is in these layers too; the dots are in one of them.
            steps = range(round((c["under"] - 5) / LAYER), round(c["under"] / LAYER) + 1)
            teeth = max(dots(n * LAYER) for n in steps)
        else:
            teeth = dots(c["under"])
        toes = dots(c["base"] + LAYER) if c.get("base") else 0

        first = layer(c["under"] + LAYER)
        turn, share = lines(first, box)
        gap = 2 if name == "C" else 1
        below = layer(c["under"] - gap * LAYER).solid
        _, span = sc.loose_runs(grid, first, below, box)
        tied = " and ".join(map(str, c.get("tied") or [])) or "–"
        print(f"  {name}    {c['fins']:>3}  {c['teeth']:>11}, {teeth:<9}  {c.get('foot_teeth') or 0:>10}, {toes:<9}  "
              + ("a slope: its layers carry each other" if c.get("sloped") else f"{turn}° ({share:.0%})   {span['length']:>5.1f} mm   {tied}"))

        if not c["fins"] or c["left"]:
            problems.append(f"{name}: {c['left']} mm² without fins")
        if teeth != c["teeth"]:
            problems.append(f"{name}: {teeth} of {c['teeth']} teeth in the G-code")
        if toes != (c.get("foot_teeth") or 0):
            problems.append(f"{name}: {toes} of {c.get('foot_teeth')} toes in the G-code")
        if not c.get("sloped"):
            if turn not in (0, 1, 179) or share < 0.7:
                problems.append(f"{name}: the first layer's lines run at {turn}°, not across the fins")
            if span["length"] > FREE:
                problems.append(f"{name}: a line hangs free for {span['length']} mm")

    # Pieces that start in the air, anywhere: a gap of one layer below them is fine.
    air = []
    for n in range(2, len(layers)):
        sc.rasterise(layers[n - 2:n + 1], grid)
        if any(sc.without(layers[n].rows, sc.either(layers[n - 1].solid, layers[n - 2].solid))):
            below = sc.either(layers[n - 1].solid, layers[n - 2].solid)
            air += [(layers[n].z, p["x"], p["y"]) for p in sc.islands(grid, layers[n].rows, sc.both(layers[n].rows, below))]
    for z, x, y in air[:5]:
        problems.append(f"something starts in the air at z {z}, x {x - left:.0f}, y {y - front:.0f}")
    if told["open"] or not told["watertight"]:
        problems.append(f"check_print: {told['open']} mm² that nothing holds up, watertight: {told['watertight']}")
    if len(sys.argv) > 3:
        problems.extend(sorted(set(re.findall(r"slicing warnings: *(.+)", open(sys.argv[3], errors="replace").read()))))
    for p in problems:
        print(f"PROBLEM {p}")
    print("FAIL" if problems else "PASS every ledge: all teeth, lines across the fins, nothing starts in the air, no slicer warning")
    sys.exit(1 if problems else 0)


main()
