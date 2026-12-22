#!/usr/bin/env python3
"""Measures what a sliced print hangs on: how much of every layer has nothing under it.

    scripts/support-check.py plate_1.gcode [other.gcode] [--box x0,y0,z0,x1,y1,z1]
                             [--worst 5] [--cell 0.1] [--json]
                             [--png DIR --layers 30.2,30.4]

Reads the G-code of Bambu Studio (scripts/slice-check.sh leaves it in its output folder), draws
every layer's extrusions on a grid of 0.1 mm cells and compares each layer with the ones below.
Every number comes twice: "1" needs material in the layer directly below, "2" also accepts it one
layer lower, across a one-layer air gap such as the one between a support and the part.

  float    area (mm2) of the layer with nothing below it
  reach    the cantilever: how far (mm, through the layer's own material) the loose cell that is
           furthest away lies from the nearest carried one
  run      the longest stretch (mm) along one extrusion path with nothing under any of its width
  span     the same, but cut where the path has turned over 30 degrees: the real bridging distance
  islands  separate pieces of the layer that rest on nothing at all

The space between infill lines counts as filled, so what lies on infill isn't reported.
With two files the summaries are printed side by side. `--box` looks only at a region (in G-code
coordinates; the report prints the print's bounds) and adds how many lines the slicer laid side by
side there, layer by layer, and how far they overlap: is a thin wall printed everywhere, as one line
or two? `--png` draws layers from above: grey is the layer below, light grey the one under that;
paths are blue where they rest on something, orange over a one-layer gap and red over nothing.
"""
import argparse
import json
import math
import os
import re
import struct
import sys
import zlib

SKIPPED = {"Custom"}   # the machine's own start and end code
WORD = re.compile(r"([A-Z])(-?\d*\.?\d+)")


# --- Reading the G-code

class Layer:
    def __init__(self):
        self.z = 0.0
        self.paths = []     # [[(x0, y0, x1, y1, width, feature), …], …]: runs without a travel move
        self.rows = None    # the printed cells: one integer per grid row, a bit per cell
        self.solid = None   # the same with the space between infill lines filled


def arc_points(x, y, x1, y1, i, j, clockwise):
    """The arc from (x, y) to (x1, y1) about (x + i, y + j), as points about 0.2 mm apart."""
    cx, cy, radius = x + i, y + j, math.hypot(i, j)
    start, end = math.atan2(y - cy, x - cx), math.atan2(y1 - cy, x1 - cx)
    sweep = (start - end if clockwise else end - start) % (2 * math.pi) or 2 * math.pi
    steps = max(2, math.ceil(sweep * radius / 0.2))
    turn = (-sweep if clockwise else sweep) / steps
    points = [(cx + radius * math.cos(start + turn * n), cy + radius * math.sin(start + turn * n))
              for n in range(1, steps)]
    return points + [(x1, y1)]


def read_gcode(path):
    layers, layer = [], None
    x = y = e = 0.0
    absolute, absolute_e = True, True
    feature, width = "", 0.42
    moving = False              # the last move extruded, so the next one continues its path
    with open(path, errors="replace") as file:
        for line in file:
            if line.startswith(";"):
                key, _, value = line[1:].strip().partition(":")
                if key == "CHANGE_LAYER":
                    layer, moving = Layer(), False
                    layers.append(layer)
                elif key == "Z_HEIGHT" and layer:
                    layer.z = round(float(value), 3)
                elif key == "FEATURE":
                    feature = value.strip()
                elif key == "LINE_WIDTH":
                    width = float(value)
                continue
            code = line.split(";", 1)[0].split(None, 1)
            if not code:
                continue
            command, rest = code[0], code[1] if len(code) > 1 else ""
            if command == "G90":
                absolute = absolute_e = True
            elif command == "G91":
                absolute = absolute_e = False
            elif command == "M82":
                absolute_e = True
            elif command == "M83":
                absolute_e = False
            elif command == "G92":
                e = float(dict(WORD.findall(rest)).get("E", e))
            elif command in ("G0", "G1", "G2", "G3"):
                words = {k: float(v) for k, v in WORD.findall(rest)}
                x1, y1 = words.get("X"), words.get("Y")
                x1 = x if x1 is None else (x1 if absolute else x + x1)
                y1 = y if y1 is None else (y1 if absolute else y + y1)
                fed = 0.0
                if "E" in words:
                    fed = words["E"] - e if absolute_e else words["E"]
                    e = words["E"] if absolute_e else e + words["E"]
                curved = command in ("G2", "G3") and ("I" in words or "J" in words)
                travels = curved or (x1, y1) != (x, y)
                if travels and fed > 0 and layer and feature not in SKIPPED:
                    points = [(x1, y1)]
                    if curved:
                        points = arc_points(x, y, x1, y1, words.get("I", 0), words.get("J", 0), command == "G2")
                    if not moving:
                        layer.paths.append([])
                    for px, py in points:
                        layer.paths[-1].append((x, y, px, py, width, feature))
                        x, y = px, py
                    moving = True
                elif travels or fed < 0:
                    moving = False
                x, y = x1, y1
    layers = [l for l in layers if l.paths]
    if not layers:
        sys.exit(f"{path}: no Bambu Studio layers with extrusions")
    return layers


# --- Cells: a layer is a list of integers, one per row of the grid, one bit per cell

class Grid:
    def __init__(self, layers, cell):
        segments = [s for l in layers for p in l.paths for s in p]
        pad = max(s[4] for s in segments) / 2 + 3 * cell
        self.cell = cell
        self.bounds = (min(min(s[0], s[2]) - s[4] / 2 for s in segments), min(min(s[1], s[3]) - s[4] / 2 for s in segments),
                       max(max(s[0], s[2]) + s[4] / 2 for s in segments), max(max(s[1], s[3]) + s[4] / 2 for s in segments))
        self.x0 = math.floor((self.bounds[0] - pad) / cell) * cell
        self.y0 = math.floor((self.bounds[1] - pad) / cell) * cell
        self.nx = math.ceil((self.bounds[2] + pad - self.x0) / cell)
        self.ny = math.ceil((self.bounds[3] + pad - self.y0) / cell)
        self.full = (1 << self.nx) - 1

    def empty(self):
        return [0] * self.ny

    def draw(self, rows, x0, y0, x1, y1, radius):
        """Sets the cells whose centre is within `radius` of the segment."""
        cell, length = self.cell, math.hypot(x1 - x0, y1 - y0)
        nx, ny = (-(y1 - y0) / length * radius, (x1 - x0) / length * radius) if length else (0, 0)
        first = math.ceil((min(y0, y1) - radius - self.y0) / cell - 0.5)
        last = math.floor((max(y0, y1) + radius - self.y0) / cell - 0.5)
        for row in range(first, last + 1):
            y = self.y0 + (row + 0.5) * cell
            lo, hi = math.inf, -math.inf
            for ex, ey in ((x0, y0), (x1, y1)):
                rest = radius * radius - (y - ey) * (y - ey)
                if rest >= 0:
                    half = math.sqrt(rest)
                    lo, hi = min(lo, ex - half), max(hi, ex + half)
            if y0 != y1:
                for side in (1, -1):
                    t = (y - y0 - side * ny) / (y1 - y0)
                    if 0 <= t <= 1:
                        ex = x0 + side * nx + t * (x1 - x0)
                        lo, hi = min(lo, ex), max(hi, ex)
            if lo > hi:     # only grazed, within rounding
                continue
            a = math.ceil((lo - self.x0) / cell - 0.5)
            b = math.floor((hi - self.x0) / cell - 0.5)
            if b >= a:
                rows[row] |= ((1 << (b - a + 1)) - 1) << a

    def box(self, x0, y0, x1, y1):
        """The cells of a rectangle, for restricting a check to a region."""
        a, b = (min(max(round((x - self.x0) / self.cell), 0), self.nx) for x in (x0, x1))
        c, d = (min(max(round((y - self.y0) / self.cell), 0), self.ny) for y in (y0, y1))
        return [((1 << (b - a)) - 1) << a if c <= row < d and b > a else 0 for row in range(self.ny)]

    def area(self, rows):
        return sum(r.bit_count() for r in rows) * self.cell * self.cell

    def reversed(self, row):
        return int(format(row, f"0{self.nx}b")[::-1], 2)

    def flood_row(self, seeds, free):
        """Every run of set bits in `free` that holds a seed. The carry of an addition runs to the
        end of a run; the mirrored row does the other direction."""
        seeds &= free
        if not seeds:
            return 0
        up = (free & ~(free + seeds)) | seeds
        seeds, free = self.reversed(seeds), self.reversed(free)
        return up | self.reversed((free & ~(free + seeds)) | seeds)

    def flood(self, seeds, free):
        """The cells of `free` connected to a seed."""
        found = self.empty()
        order = range(self.ny)
        changed = True
        while changed:
            changed, before = False, 0
            for row in order:
                grown = self.flood_row(seeds[row] | found[row] | before, free[row])
                if grown != found[row]:
                    found[row], changed = grown, True
                before = grown
            order = order[::-1]
        return found


def grow(rows, diagonal):
    """One step outwards, to the 4 or the 8 neighbours."""
    wide = [r | r << 1 | r >> 1 for r in rows]
    side = wide if diagonal else rows
    last = len(rows) - 1
    return [wide[n] | (side[n - 1] if n else 0) | (side[n + 1] if n < last else 0) for n in range(len(rows))]


def both(a, b):
    return [p & q for p, q in zip(a, b)]


def either(a, b):
    return [p | q for p, q in zip(a, b)]


def without(a, b):
    return [p & ~q for p, q in zip(a, b)]


def rasterise(layers, grid):
    """Draws the layers. An empty spot counts as inside the part when no outer wall borders it, as
    between infill lines, or when sparse infill does."""
    border = [grid.full if row in (0, grid.ny - 1) else 1 | 1 << (grid.nx - 1) for row in range(grid.ny)]
    for layer in layers:
        if layer.rows:
            continue
        rows, sparse, outer = grid.empty(), grid.empty(), grid.empty()
        for path in layer.paths:
            features = {s[5] for s in path}
            outside = "Outer wall" in features or "Overhang wall" in features and "Inner wall" not in features
            for x0, y0, x1, y1, width, feature in path:
                grid.draw(rows, x0, y0, x1, y1, width / 2)
                if feature == "Sparse infill":
                    grid.draw(sparse, x0, y0, x1, y1, width / 2)
                elif outside:
                    grid.draw(outer, x0, y0, x1, y1, width / 2)
        free = [~r & grid.full for r in rows]
        inside = without(free, grid.flood(both(either(grow(outer, False), border), free), free))
        if any(sparse):
            inside = either(inside, grid.flood(both(grow(sparse, False), free), free))
        layer.rows, layer.solid = rows, either(rows, inside)


# --- Measuring

def reach(grid, carried, rows, loose):
    """The distance from the furthest loose cell to a carried one, through the layer's material.
    Steps alternate between 4 and 8 neighbours, which is right to about 5%. Pieces that touch
    nothing carried are left out; they're the islands."""
    steps, found = 0, carried
    while any(p & ~q for p, q in zip(loose, found)):
        grown = both(grow(found, steps % 2 == 1), rows)
        if grown == found:
            break
        found, steps = grown, steps + 1
    return steps * grid.cell


def islands(grid, rows, carried, region=None):
    """The pieces of the layer without a single carried cell: the area and centre of each."""
    left = without(rows, grid.flood(carried, rows))
    pieces = []
    for row in range(grid.ny):
        while left[row]:
            seed = grid.empty()
            seed[row] = left[row] & -left[row]
            piece = grid.flood(seed, left)
            left = without(left, piece)
            if region and not any(both(piece, region)):
                continue
            low = min((r & -r).bit_length() for r in piece if r)
            high = max(r.bit_length() for r in piece)
            filled = [n for n, r in enumerate(piece) if r]
            pieces.append({"area": round(grid.area(piece), 2),
                           "x": round(grid.x0 + (low + high - 1) / 2 * grid.cell, 1),
                           "y": round(grid.y0 + (filled[0] + filled[-1] + 1) / 2 * grid.cell, 1)})
    return pieces


def samples(grid, path, box=None):
    """Points every cell along a path, as (x, y, step, heading, cells): `cells` are the grid
    cells across the line's width there."""
    for x0, y0, x1, y1, width, _ in path:
        length = math.hypot(x1 - x0, y1 - y0)
        if not length:
            continue
        count = max(1, round(length / grid.cell))
        dx, dy = (x1 - x0) / length, (y1 - y0) / length
        side = max(width / 2 - grid.cell / 2, 0)
        for n in range(count):
            x, y = x0 + (n + 0.5) * length / count * dx, y0 + (n + 0.5) * length / count * dy
            if box and not (box[0] <= x <= box[2] and box[1] <= y <= box[3]):
                continue
            cells = [(int((x + s * dy - grid.x0) / grid.cell), int((y - s * dx - grid.y0) / grid.cell))
                     for s in (0, side / 2, -side / 2, side, -side)]
            yield x, y, length / count, (dx, dy), cells


def loose_runs(grid, layer, below, box):
    """The longest stretch without anything below: along the path, and along one straight."""
    run_best = {"length": 0.0}
    span_best = {"length": 0.0}
    for path in layer.paths:
        run = span = 0.0
        heading = last = None
        for x, y, step, direction, cells in samples(grid, path, box):
            apart = last and math.hypot(x - last[0], y - last[1]) > 3 * grid.cell   # left the box and came back
            last = (x, y)
            if any(below[row] >> column & 1 for column, row in cells):
                run = span = 0.0
                heading = None
                continue
            if apart:
                run = span = 0.0
            if not heading or heading[0] * direction[0] + heading[1] * direction[1] < math.cos(math.radians(30)):
                heading, span = direction, 0.0
            run += step
            span += step
            if run > run_best["length"]:
                run_best = {"length": run, "x": x, "y": y}
            if span > span_best["length"]:
                angle = math.degrees(math.atan2(direction[1], direction[0])) % 180
                span_best = {"length": span, "x": x, "y": y, "angle": round(angle) % 180}
    return ({k: round(v, 2) for k, v in best.items()} for best in (run_best, span_best))


def lines_across(layer, box):
    """How many lines run side by side along the box's longer side: the median of 9 cross sections."""
    along = 0 if box[3] - box[0] >= box[4] - box[1] else 1
    low, high = box[along], box[along + 3]
    other = 1 - along
    counts = []
    for n in range(9):
        at, count = low + (high - low) * (n + 0.5) / 9, 0
        for path in layer.paths:
            for s in path:
                a, b = s[along], s[along + 2]
                if min(a, b) <= at < max(a, b):
                    crossing = s[other] + (at - a) / (b - a) * (s[other + 2] - s[other])
                    count += box[other] <= crossing <= box[other + 3]
        counts.append(count)
    return sorted(counts)[4]


def clipped(segment, box):
    """The length of a segment inside the box."""
    x0, y0, x1, y1 = segment[:4]
    enter, leave = 0.0, 1.0
    for start, change, low, high in ((x0, x1 - x0, box[0], box[3]), (y0, y1 - y0, box[1], box[4])):
        if change:
            a, b = sorted(((low - start) / change, (high - start) / change))
            enter, leave = max(enter, a), min(leave, b)
        elif not low <= start <= high:
            return 0.0
    return max(0.0, leave - enter) * math.hypot(x1 - x0, y1 - y0)


def lines_in(layer, box, area):
    """What the slicer laid in the box: how many lines side by side, their widths, and how often
    they lie over each other (1 is right, 2 is twice the plastic)."""
    inside = [(clipped(s, box), s[4]) for path in layer.paths for s in path]
    laid = sum(length * width for length, width in inside)
    return {"lines": lines_across(layer, box), "widths": sorted({width for length, width in inside if length > 0.05}),
            "overlap": round(laid / area, 1) if area else 0.0}


def check(path, cell, box=None):
    """Everything about one file, plus the layers and the grid for drawing."""
    layers = read_gcode(path)
    grid = Grid(layers, cell)
    region = grid.box(box[0], box[1], box[3], box[4]) if box else None
    flat = (box[0], box[1], box[3], box[4]) if box else None
    report = []
    for n, layer in enumerate(layers):
        if box and not box[2] < layer.z <= box[5] + 1e-6:
            continue
        rasterise(layers[max(n - 2, 0):n + 1], grid)
        rows = both(layer.rows, region) if box else layer.rows
        entry = {"z": layer.z, "area": round(grid.area(rows), 2)}
        if box:
            entry.update(lines_in(layer, box, grid.area(rows)))
        for depth in (1, 2):
            loose, below = grid.empty(), None
            if n:       # the first layer lies on the bed
                below = layers[n - 1].solid
                if depth == 2:
                    below = either(below, layers[n - 2].solid) if n > 1 else [grid.full] * grid.ny
                loose = without(rows, below)
            values = {"float": round(grid.area(loose), 2), "reach": 0.0, "run": {"length": 0.0},
                      "span": {"length": 0.0}, "islands": []}
            if any(loose):
                values["reach"] = round(reach(grid, both(layer.solid, below), layer.solid, loose), 2)
                values["run"], values["span"] = loose_runs(grid, layer, below, flat)
                values["islands"] = islands(grid, layer.rows, both(layer.rows, below), region)
            entry[str(depth)] = values
        report.append(entry)
    if not report:
        sys.exit(f"{path}: no layers in the box; the print spans z {layers[0].z} to {layers[-1].z}")
    text = open(path, errors="replace").read(4000)
    found = {key: re.search(pattern, text) for key, pattern in
             (("time", r"total estimated time: *(.+)"), ("grams", r"total filament weight \[g\] : *([\d.]+)"))}
    result = {"file": path, "bounds": [round(v, 2) for v in grid.bounds] + [layers[-1].z],
              "layer_count": len(layers), "layers": report, **{key: match.group(1) if match else "?" for key, match in found.items()}}
    result["worst"] = {depth: worst(report, depth) for depth in ("1", "2")}
    return result, layers, grid


def size(entry, depth, key):
    value = entry[depth][key]
    return value["length"] if isinstance(value, dict) else len(value) if isinstance(value, list) else value


def worst(report, depth):
    """The highest value of every measure and the layer it's in; islands are counted over all layers."""
    result = {}
    for key in ("float", "reach", "run", "span"):
        entry = max(report, key=lambda l: size(l, depth, key))
        result[key] = {"value": size(entry, depth, key), "z": entry["z"]}
    result["islands"] = {"value": sum(size(l, depth, "islands") for l in report),
                         "z": next((l["z"] for l in report if l[depth]["islands"]), None)}
    return result


# --- Showing it

def summary(results):
    units = {"float": "mm2", "reach": "mm", "run": "mm", "span": "mm", "islands": ""}
    for r in results:
        b = r["bounds"]
        count = f"{len(r['layers'])} of " if len(r["layers"]) < r["layer_count"] else ""
        print(f"{r['file']}: {count}{r['layer_count']} layers, x {b[0]}..{b[2]}, y {b[1]}..{b[3]}, z to {b[4]}, {r['time']}, {r['grams']} g")
    print(f"{'worst layer':<12}" + "".join(f"{'  below within 1 layer':<26}{'  within 2':<26}" for _ in results))
    for key, unit in units.items():
        row = f"  {key:<10}"
        for r in results:
            for depth in ("1", "2"):
                w = r["worst"][depth][key]
                at = f" at z {w['z']}" if w["value"] else ""
                row += f"{w['value']:>9.4g} {unit:<3}{at:<13}"
        print(row)


def layer_table(result, count):
    order = sorted(result["layers"], key=lambda l: (size(l, "1", "reach"), size(l, "1", "float")), reverse=True)
    chosen = [l for l in order if l["1"]["float"]][:count]
    if not chosen:
        return
    print("  z        area   float1 float2  reach1 reach2    run1   run2   span1  span2 (angle)  islands1/2")
    for l in sorted(chosen, key=lambda l: l["z"]):
        a, b = l["1"], l["2"]
        angle = f"({a['span']['angle']}°)" if "angle" in a["span"] else ""
        print(f"  {l['z']:<7} {l['area']:>6.0f}  {a['float']:>6.1f} {b['float']:>6.1f}  {a['reach']:>6.1f} {b['reach']:>6.1f}"
              f"  {a['run']['length']:>6.1f} {b['run']['length']:>6.1f}  {a['span']['length']:>6.1f} {b['span']['length']:>6.1f}"
              f" {angle:<8} {len(a['islands']):>4}/{len(b['islands'])}")


def line_table(result):
    """Consecutive layers with the same number of lines in the box, on one row."""
    groups = []
    for l in result["layers"]:
        key = (l["lines"], tuple(l["widths"]), l["overlap"])
        if groups and groups[-1][0] == key:
            groups[-1][2] = l["z"]
        else:
            groups.append([key, l["z"], l["z"]])
    print("  lines side by side in the box:")
    for (lines, widths, times), first, last in groups:
        print(f"    z {first} to {last}: {lines or ('only in places' if widths else 'nothing')}"
              + (f", {' / '.join(map(str, widths))} mm wide, {times}x the plastic of their footprint" if widths else ""))


def write_png(path, width, height, pixels):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    lines = b"".join(b"\0" + bytes(pixels[y * width * 3:(y + 1) * width * 3]) for y in range(height))
    with open(path, "wb") as file:
        file.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
                   + chunk(b"IDAT", zlib.compress(lines, 6)) + chunk(b"IEND", b""))


def draw_layer(path, layers, grid, z, box=None, across=1400):
    index = min(range(len(layers)), key=lambda n: abs(layers[n].z - z))
    rasterise(layers[max(index - 2, 0):index + 1], grid)
    x0, y0, x1, y1 = (box[0], box[1], box[3], box[4]) if box else grid.bounds
    x0, y0, x1, y1 = x0 - 1, y0 - 1, x1 + 1, y1 + 1
    scale = across / max(x1 - x0, y1 - y0)
    width, height = round((x1 - x0) * scale), round((y1 - y0) * scale)
    below = layers[index - 1].solid if index else grid.empty()
    lower = layers[index - 2].solid if index > 1 else grid.empty()
    pixels = bytearray()
    for py in range(height):
        row = math.floor((y1 - py / scale - grid.y0) / grid.cell)
        near, far = (below[row], lower[row]) if 0 <= row < grid.ny else (0, 0)
        for px in range(width):
            column = math.floor((x0 + px / scale - grid.x0) / grid.cell)
            inside = 0 <= column < grid.nx
            shade = 165 if inside and near >> column & 1 else 220 if inside and far >> column & 1 else 255
            pixels += bytes((shade, shade, shade))
    pen = max(1, round(scale * 0.12))
    for route in layers[index].paths:
        for x, y, _, _, cells in samples(grid, route):
            carried = [any(rows[row] >> column & 1 for column, row in cells) for rows in (below, lower)]
            colour = (20, 90, 200) if carried[0] or index == 0 else (240, 140, 0) if carried[1] else (215, 25, 25)
            px, py = round((x - x0) * scale - pen / 2), round((y1 - y) * scale - pen / 2)
            if 0 <= px < width - pen and 0 <= py < height - pen:
                for line in range(py, py + pen):
                    pixels[(line * width + px) * 3:(line * width + px + pen) * 3] = bytes(colour) * pen
    write_png(path, width, height, pixels)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("gcode", nargs="+")
    ap.add_argument("--box", help="x0,y0,z0,x1,y1,z1 in G-code coordinates")
    ap.add_argument("--worst", type=int, default=5, help="layers in the table (default 5)")
    ap.add_argument("--cell", type=float, default=0.1, help="size of a grid cell in mm (default 0.1)")
    ap.add_argument("--json", action="store_true", help="everything, every layer, as JSON")
    ap.add_argument("--png", metavar="DIR", help="folder for pictures of --layers")
    ap.add_argument("--layers", default="", help="heights to draw, e.g. 30.2,30.4")
    a = ap.parse_args()
    if len(a.gcode) > 2:
        ap.error("one or two G-code files")
    box = [float(v) for v in a.box.split(",")] if a.box else None
    if box and len(box) != 6:
        ap.error("--box needs six numbers")
    results = []
    for number, path in enumerate(a.gcode, 1):
        result, layers, grid = check(path, a.cell, box)
        results.append(result)
        if a.png:
            os.makedirs(a.png, exist_ok=True)
            name = os.path.basename(os.path.dirname(os.path.abspath(path))) or "layer"
            name += f"-{number}" if len(a.gcode) > 1 else ""
            for z in filter(None, a.layers.split(",")):
                picture = os.path.join(a.png, f"{name}-z{z}.png")
                draw_layer(picture, layers, grid, float(z), box)
                print(picture, file=sys.stderr)
    if a.json:
        print(json.dumps(results if len(results) > 1 else results[0], indent=1))
        return
    summary(results)
    for result in results:
        print(f"\n{result['file']}" if len(results) > 1 else "")
        layer_table(result, a.worst)
        if box:
            line_table(result)


if __name__ == "__main__":
    main()
