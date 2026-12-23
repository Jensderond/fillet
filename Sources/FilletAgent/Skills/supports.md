---
name: supports
description: Snap-off fins under overhangs you can't design away. When to use them, how to check them, and slicing with supports off.
---

# Snap-off supports

`supports` stands thin fins under a part's overhangs. They hold on by small teeth, carry the overhang while it prints, and break off by hand. The part then prints with the slicer's own supports off.

## First try to do without

Fins cost plastic: under a 60 × 19 mm shelf 30 mm up they add 5 g and 7 minutes to a part of 11 g.

| The overhang | Do this |
| --- | --- |
| Is gone when the part lies another way | `lay_flat`. It costs nothing and keeps the surface clean. |
| Is a ledge you may change | A 45° `chamfer` under it |
| Leans out less than 60° from upright | Nothing. It usually prints without. |
| Is a flat ceiling between two walls, up to 8 mm wide | Nothing. The printer bridges it, and the step leaves it out. |
| Must stay as it is: a deep ledge, a wide ceiling, a round belly | `supports` |
| Is on a figure, round all over and high above the bed | The slicer's own tree supports. Under 30 or more fins that hold up mostly round shapes the step warns: delete it, and tell the user to turn on tree supports. |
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

What Fillet makes by itself:

- A fin about every 8 mm, 0.8 mm thick, on a foot 3 to 6 mm wide that keeps it on the bed.
- A fin too tall to stand alone is tied to its neighbours by small arches. Two or three then come off as one piece.
- A fin with the part below it stands on toes, 1 mm dots like the teeth at its top. They leave dots too.

## Read the answer

| Key | Meaning |
| --- | --- |
| `fins`, `teeth`, `tallest_mm` | What was made. The fins are a body with the step's name. |
| `pieces`, `pla_grams` | How many pieces to break off, and what they weigh. `tied_groups` lists the fins in each piece that has more than one. |
| `unsupported_area_mm2` | Overhang that needs fins and got none. Aim for 0. |
| `overhangs` | Every overhang with its `body`, `faces`, `center` and `height`, the ones without support first. `fins` is how many stand under it. |
| `left_out` | Why it got none. With `prints_without_fins: true` that's fine: a short lip or a narrow bridge. Otherwise `try` says what may help. |
| `bare_spots` | Places on an overhang with fins where one is missing: `at`, and `why`. Render each from below. A chamfer there, or another way up, solves it. |
| `hold`, `stiffness` | Only there when a fin may fall over while it prints, with what to change. |
| `directions`, `foot_mm` | Which way the fins run, in degrees from X, and how wide their feet are: what the arguments `direction` and `foot` change. |

A round underside that starts on the bed, such as a ball's, is too close to it for fins at first. The first layers curl less with a wider flat or a chamfer there.

Read the warnings too: they name what to check, and say why a step made no fins. Only what leans out more than `angle`, 60° from upright, gets them.

## Check them

```js
fillet.primitive({ name: "Back", kind: "box", dimensions: { width: 60, depth: 8, height: 40 }, at: [0, 10, 0] });
fillet.primitive({ name: "Shelf", kind: "box", dimensions: { width: 60, depth: 24, height: 5 }, at: [0, -2, 35],
  operation: "join", targets: "Back" });
fillet.supports({ name: "Fins" });

fillet.render_view({ path: "below.png", yaw: 30, pitch: -30 });
// A cut along the middle fin, and the same from close by.
const cut = { section: { origin: [0, 0, 0], normal: "+x" }, projection: "orthographic" };
fillet.render_view({ path: "section.png", ...cut });
fillet.render_view({ path: "teeth.png", ...cut, target: [0, -8, 35], size: 14 });
const check = fillet.check_print();
print(check.needs_supports, check.next ?? "nothing left to do");
```

- From below, the fins are green. Look for free edges, corners and lowest points without a fin near them.
- In the cut, a fin ends one layer below the overhang, and only its teeth cross that gap. The first tooth stands 1.5 mm back from a free edge. The fin stays clear of the walls. Under a slope each fin has a single tooth, since more would weld to the part.
- `needs_supports` must be false. When it isn't, `next` says what to do, and `overhangs` where.
- `fins_no_longer_fit` names fins that a later step left behind. Delete the Supports step and add it again. In the app the user can tap **Refit after …** instead.
- `fins_left_out` names fins that are hidden or that you didn't name: they hold nothing up.
- No warning in the slicer proves little. Bambu Studio only looks at the corners of an overhang, so it says nothing about a wide bridge or a slope, with or without fins.

## Slice and break off

Export a 3MF and tell the user three things:

1. Turn supports off in the slicer.
2. Print with layers as high as `gap`: 0.2 mm unless you changed it.
3. Keep the design one object. On its own the part gets an overhang warning.

Then tell them how the fins come off. Loose fins: rock each one sideways until its teeth let go. Tied fins: start with the outer one and pull its foot outward, away from the others; the arches let go one by one. Scrape off the dots with a knife.

`export` with `supports: false` writes the part without fins, for someone who wants the slicer's supports instead. When you name `bodies` to export or check, name the fins too, or they stay behind.

## Tune them

**The gap has to be the layer height.** The slicer leaves out whole layers, never part of one. A gap of 0.2 at 0.28 mm layers welds the fins to the part over their whole length; at 0.08 mm layers it leaves three empty layers instead of one. So ask which layer height the user prints with, and make it a parameter:

```js
fillet.primitive({ name: "Post", kind: "box", dimensions: { width: 12, depth: 30, height: 30 }, at: [-19, 0, 0] });
fillet.primitive({ name: "Arm", kind: "box", dimensions: { width: 50, depth: 30, height: 6 }, at: [0, 0, 24],
  operation: "join", targets: "Post" });
fillet.set_parameter({ name: "layer", expression: 0.2, comment: "Layer height set in the slicer" });
fillet.supports({ name: "Fins", gap: "layer" });

// For PETG, which sticks harder: two layers of air.
fillet.edit_feature({ feature: "Fins", changes: { kind: { gap: "2 * layer" } } });
```

| When | Change |
| --- | --- |
| The overhang sags between fins | `spacing: 6`. The lines then hang free for about 5 mm instead of 7, for a fifth more plastic. |
| The fins cost too much | `spacing: 10` saves about a fifth of their plastic. The lines hang free for 9 mm, about the most PLA bridges. |
| Fins come loose from the bed | `foot`: wider than `foot_mm` says. Never `foot: 0` for fins more than a few millimetres high. |
| A slope between 45° and 60° comes out rough | `angle: 50` |
| Fins are hard to break off | `tooth_spacing: 8` |
| The slicer lays its bridging lines along the fins | `direction`, a quarter turn from the one in `directions`. Fins have to cross those lines. |
| A 0.6 mm nozzle | `thickness: 1.2, tooth_width: 1.4`: two lines. Nobody has tried this yet. |

Leave `thickness` at 0.8 for a 0.4 mm nozzle: that is exactly two lines. From 0.42 to 0.6 mm the slicer lays them on top of each other, and 0.4 mm isn't printed at all. The same goes for teeth: keep `tooth_width` at 0.8 or more.

These numbers come from sliced files. How the marks look and how easily a fin snaps depends on the printer and the filament, so suggest a small test piece before a long print. Fillet's repository has one: `Benchmarks/supports/calibration`, eight labelled ledges in about an hour. Nobody has printed tied fins or toes yet: how they break is calculated.

## Common mistakes

- **Joining the fins to the part** with `combine`. They're then part of it and don't snap off.
- **Turning or moving the part afterwards.** The fins stay behind until the step is made again. Use `lay_flat` first.
- **Leaving the slicer's supports on.** It then puts its own between the fins.
- **Fins against a textured face.** The relief closes the gap. Leave the texture off faces that need fins.
