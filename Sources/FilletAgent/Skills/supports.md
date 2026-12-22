---
name: supports
description: Snap-off fins under overhangs you can't design away. When to use them, how to check them, and slicing with supports off.
---

# Snap-off supports

`supports` stands thin fins under a part's overhangs. They hold on by small teeth, carry the overhang while it prints, and break off by hand. The part then prints with the slicer's own supports off.

## First try to do without

| The overhang | Do this |
| --- | --- |
| Is gone when the part lies another way | `lay_flat`. It costs nothing and keeps the surface clean. |
| Is a ledge you may change | A 45° `chamfer` under it |
| Is a flat ceiling between two walls, up to 8 mm wide | Nothing. The printer bridges it, and the step leaves it out. |
| Must stay as it is: a deep ledge, a wide ceiling, a round belly | `supports` |
| Is inside a space no hand gets into | Split the part. Fins can't come out of there. |
| Has to look perfect | Turn that face up or upright. Fins leave a row of small dots. |

## Add the fins last

They fit the part as it is when you add them. They follow when you change a parameter or an earlier step. If the part needs a new step, delete the Supports step first, do the work, and add it again.

```js
fillet.primitive({ name: "Stand", kind: "box", dimensions: { width: 50, depth: 30, height: 35 }, at: [0, 0, 0] });
fillet.primitive({ name: "Opening", kind: "box", dimensions: { width: 50, depth: 22, height: 25 }, at: [0, -4, 0],
  operation: "cut", targets: "Stand" });

const { supports } = fillet.supports({ name: "Fins" });
print(`${supports.fins} fins with ${supports.teeth} teeth, up to ${supports.tallest_mm} mm high`);
for (const o of supports.overhangs)
  if (!o.fins && !o.prints_without_fins) print(`${o.body} around ${o.center}: ${o.left_out}. Try ${o.try}`);
```

Without arguments Fillet finds the overhangs of every visible body, and chooses where the fins stand and which way they run. Limit it with `bodies: "Stand"`, or with `faces: { type: "plane", normal: [0, 0, -1] }`. Hide a body that isn't printed, such as a model of a phone, before you call it.

## Read the answer

| Key | Meaning |
| --- | --- |
| `fins`, `teeth`, `tallest_mm` | What was made. The fins are a body with the step's name. |
| `unsupported_area_mm2` | Overhang that needs fins and got none. It should be 0. |
| `overhangs` | Every overhang with its `body`, `faces`, `center` and `height`, the ones without support first. `fins` is how many stand under it. |
| `left_out` | Why it got none. With `prints_without_fins: true` that's fine: a short lip or a narrow bridge. |

Read the warnings too: they name what to check, and say why a step made no fins. Only what leans out more than `angle`, 55° from upright, gets them.

## Check them

```js
fillet.primitive({ name: "Back", kind: "box", dimensions: { width: 60, depth: 8, height: 40 }, at: [0, 10, 0] });
fillet.primitive({ name: "Shelf", kind: "box", dimensions: { width: 60, depth: 24, height: 5 }, at: [0, -2, 35],
  operation: "join", targets: "Back" });
fillet.supports({ name: "Fins" });

fillet.render_view({ path: "below.png", yaw: 30, pitch: -30 });
fillet.render_view({ path: "section.png", section: { origin: [0, 0, 0], normal: "+x" }, projection: "orthographic" });
fillet.render_view({ path: "teeth.png", view: "right", target: [30, -8, 35], size: 12 });
const check = fillet.check_print({ overhang_angle: 55 });
print(check.open_overhang_area_mm2, "mm² that nothing holds up");
```

- From below, the fins are green. Look for free edges, corners and lowest points without a fin near them.
- In the section and the close-up, a fin ends one layer below the overhang, and only its teeth cross that gap. It stays clear of the walls.
- `open_overhang_area_mm2` leaves out what fins hold up; `carried_by` in `overhangs` names the step. Give the angle the fins were made for: the standard 45° also counts slopes that print well.

## Slice and break off

Export a 3MF and tell the user two things: turn supports off in the slicer, and keep the design one object, because on its own the part gets an overhang warning.

After printing, rock each fin sideways about its top edge until its teeth let go. Scrape off the dots with a knife.

`export` with `supports: false` writes the part without fins, for someone who wants the slicer's supports instead. When you name `bodies` to export or check, name the fins too, or they stay behind.

## Tune them

| When | Change |
| --- | --- |
| PETG, which sticks harder | `gap` of two layers: 0.4 |
| Layers that aren't 0.2 mm | `gap` of one whole layer. Half a layer can weld the fins on. |
| A 0.6 mm nozzle | `thickness: 1.2, tooth_width: 1.2` |
| The overhang sags between fins | `spacing: 5` |
| Fins come loose or topple while printing | `tooth_spacing: 3.5`, or a wider `foot` |
| Fins are hard to break off | `tooth_spacing: 8` |
| Fins run along the lines the slicer lays on them | `direction`, in degrees from X |

Tie the gap to a parameter when the user prints with several layer heights:

```js
fillet.primitive({ name: "Post", kind: "box", dimensions: { width: 12, depth: 40, height: 30 }, at: [-20, 0, 0] });
fillet.primitive({ name: "Arm", kind: "box", dimensions: { width: 52, depth: 40, height: 6 }, at: [0, 0, 24],
  operation: "join", targets: "Post" });
fillet.set_parameter({ name: "layer", expression: 0.2, comment: "Layer height set in the slicer" });
fillet.supports({ name: "Fins", gap: "layer" });

// For PETG: two layers of air.
fillet.edit_feature({ feature: "Fins", changes: { kind: { gap: "2 * layer" } } });
```

## Common mistakes

- **Joining the fins to the part** with `combine`. They're then part of it and don't snap off.
- **Turning or moving the part afterwards.** The fins stay behind. Use `lay_flat` first.
- **Leaving the slicer's supports on.** It then puts its own between the fins.
- **Fins against a textured face.** The relief closes the gap. Leave the texture off faces that need fins.
