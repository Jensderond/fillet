---
name: printing
description: Shape parts so they print well without supports, check them, and export for a slicer.
---

# Parts that print well

## Decide how it lies on the bed

Do this before you model. The best side down is flat, large, and leaves few overhangs. Layers split more easily than they bend, so lay a hook or a clip on its side.

If you modelled it another way up, `lay_flat` turns the body so a face sits on the bed.

## Rules of thumb

These suit a 0.4 mm nozzle and 0.2 mm layers.

| What | Size |
| --- | --- |
| Wall | 1.2 mm or more; 2 mm for a part that takes force |
| Floor or lid | 0.8 mm or more |
| Overhang without support | Up to 45° from upright; an A1 mini manages 60° |
| Flat ceiling between two walls | Up to about 10 mm |
| Raised or sunken lettering | 0.6 mm wide, 0.4 mm deep |
| Upright pin | 3 mm or more across |

- Use a chamfer, not a fillet, on edges that touch the bed: the start of a fillet overhangs too far. 0.5 mm also hides the first layer's bulge.
- Round inside corners. A sharp one is where a part breaks.
- A round hole in an upright wall sags at the top. Up to about 8 mm across that's fine.

## Check it

```js
fillet.primitive({ name: "Shelf", kind: "box", dimensions: { width: 30, depth: 20, height: 30 }, at: [0, 0, 0] });
fillet.primitive({ name: "Notch", kind: "box", dimensions: { width: 30, depth: 12, height: 15 }, at: [0, -4, 0],
  operation: "cut", targets: "Shelf" });
const check = fillet.check_print();
print(check.watertight, check.fits_on_bed, check.needs_supports);
for (const o of check.overhangs ?? []) print(`${o.body}, face ${o.face}: ${o.area_mm2} mm² at ${o.angle}°, around ${o.center}`);
```

- `watertight` must be true. When it isn't, a step left a gap: render the design after each step to find it.
- `needs_supports` is the verdict on overhangs, and `next` says what to do. `open_overhang_area_mm2` is what leans out more than 60° from upright with nothing under it: aim for 0. `overhangs` says where: the faces, with their angle (90° is a flat ceiling) and middle, the ones that need something first. Turn the part, or add a chamfer under the ledge. If neither works, stand snap-off fins under it with `supports`: the `supports` guide shows how.
- `may_tip_over` means that a tall, thin part, or a leg that only meets the rest high up, may fall over while it prints, calculated without a brim. Lay it another way, give it a wider foot, or let a `supports` step brace it. `tipping` says which part, and `next` what to do.
- `gentle_overhang_area_mm2` leans out between 45° and 60°, like most chamfers and countersinks. It usually prints without supports, a bit rougher from below.
- `pla_grams` is for a solid part. With infill the slicer's number is much lower.
- `lowest_z` should be 0. A part that floats or sinks was placed wrong.

## Parts that go together

Design them in place, so you can check the fit. Then lay them out for printing as the last steps, each with its best side down. The user can delete those steps to see the parts together again:

```js
fillet.primitive({ name: "Tub", kind: "box", dimensions: { width: 40, depth: 30, height: 20 }, at: [0, 0, 0] });
fillet.primitive({ name: "Top", kind: "box", dimensions: { width: 40, depth: 30, height: 3 }, at: [0, 0, 20] });
fillet.lay_flat({ name: "Top upside down", body: "Top", face: { type: "plane", extreme: "+z" } });
fillet.move_bodies({ name: "Top beside it", bodies: "Top", translate: [45, 0, 0] });
print(fillet.check_print());
```

## Export

`fillet.export({ format: "3mf", path: "part.3mf" })`

| Format | For |
| --- | --- |
| `3mf` | Bambu Studio and other slicers. Bodies stay separate parts. |
| `stl` | Anything that doesn't read 3MF |
| `step` | Other CAD apps |
| `fillet` | Fillet itself, with every step editable |

Hidden bodies are left out. Give `bodies: ["Lid"]` to export just that one. Snap-off fins go along: tell the user to turn the slicer's own supports off. `supports: false` leaves the fins out.
