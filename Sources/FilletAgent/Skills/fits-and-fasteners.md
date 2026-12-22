---
name: fits-and-fasteners
description: Screw holes, heat-set inserts, and gaps for parts that slide, press or snap together on a printer.
---

# Fits and fasteners

## Screw holes

`hole` knows M2, M2.5, M3, M4, M5 and M6. Give the preset instead of a diameter:

| Preset | For |
| --- | --- |
| `m3-clearance` | A screw that passes through |
| `m3-counterbore` | A cap screw with its head sunk in |
| `m3-countersink` | A flat-head screw flush with the face |
| `m3-tap` | A screw that cuts its own thread in the plastic |
| `m3-insert` | A heat-set insert |

Clearance, counterbore and countersink holes add the design's `clearance` parameter (0.2 mm to start), so the user can tune every screw hole to their printer in one place.

A hole goes straight into the face you pick. Place it with `points` on the face (plain numbers), or with `centers` in the face's own coordinates, which take expressions and so move with your parameters. `through_all: true` goes right through; otherwise `depth` is the full-width part. Leave at least 1.5 times the screw's diameter between the centre of a hole and an edge.

```js
fillet.primitive({ name: "Lid", kind: "box", dimensions: { width: 60, depth: 40, height: 4 }, at: [0, 0, 0] });
const corners = [[-25, -15], [25, -15], [25, 15], [-25, 15]];
fillet.hole({ name: "Lid screws", body: "Lid", preset: "m3-countersink", through_all: true,
  face: { type: "plane", extreme: "+z" }, points: corners.map(([x, y]) => [x, y, 4]) });
```

## Gaps between printed parts

These suit a 0.4 mm nozzle and PLA. Printers differ, so make the gap a parameter and say so to the user.

| Fit | Gap on each side |
| --- | --- |
| Pressed together | 0.05–0.1 mm |
| Slides, comes apart by hand | 0.15–0.2 mm |
| Moves freely, or a lid | 0.25–0.4 mm |
| Printed in place, moving | 0.4 mm or more |

```js
fillet.set_parameter({ name: "gap", expression: 0.2, comment: "Between box and lid, on each side" });
fillet.primitive({ name: "Box", kind: "box", dimensions: { width: 40, depth: 30, height: 20 }, at: [0, 0, 0] });
fillet.shell({ name: "Hollow", body: "Box", thickness: 2, remove_faces: { extreme: "+z" } });
fillet.primitive({ name: "Plug", kind: "box",
  dimensions: { width: "40 - 4 - 2 * gap", depth: "30 - 4 - 2 * gap", height: 5 }, at: [0, 0, 15] });
print(fillet.measure({ body: "Box", to: "Plug" }).distance);
```

## Check that parts fit

Check three things with the parts in place:

1. **The gap.** Measure between the two faces that slide past each other, with `face` and `to_face`. Between whole bodies you get 0 as soon as they rest on each other anywhere.
2. **No overlap.** `measure` also says 0 when bodies run into each other. Try to intersect them instead: it's refused when they don't overlap.
3. **The picture.** Look at a cut through both: `fillet.render_view({ section: { normal: "+y" }, projection: "orthographic" })`

```js
function overlaps(a, b) {
  try {
    fillet.combine({ name: "Overlap", operation: "intersect", target: a, tools: b, keep_tools: true });
  } catch (error) {
    if (error.message.includes("do not overlap")) return false;
    throw error;
  }
  fillet.undo({ expect: "Overlap" });
  return true;
}

fillet.primitive({ name: "Tray", kind: "box", dimensions: { width: 40, depth: 30, height: 10 }, at: [0, 0, 0] });
fillet.primitive({ name: "Cover", kind: "box", dimensions: { width: 40, depth: 30, height: 3 }, at: [0, 0, 10] });
print("rests on it:", overlaps("Tray", "Cover"));
fillet.primitive({ name: "Peg", kind: "cylinder", dimensions: { diameter: 5, height: 6 }, at: [0, 0, 8] });
print("runs into it:", overlaps("Tray", "Peg"));
```

If you model something the part holds, such as a phone, hide it with `set_body_visibility` before you check and export.
