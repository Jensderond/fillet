---
name: modeling
description: Coordinates, sketch planes, bodies and steps, and how to pick faces and edges that survive later changes.
---

# Modelling in Fillet

Sizes are millimetres and degrees. Z is up. The printer's bed is the XY plane at z = 0, centred on the origin. Model parts standing on it.

## Steps and bodies

A design is a timeline of steps. Give each step a `name`: a body goes by the name of the step that made it, and you use that name wherever a tool takes a body. `join`, `cut` and `intersect` change an existing body, which keeps its name. Copies that a pattern makes as separate bodies get names of their own, such as `Body 5`: read them from `get_design().bodies`.

A name is used once. To change a step, call its tool again with the same name and `replace: true`: the step keeps its place, and the steps after it follow. Without it, a name that's taken is refused. Tools that work on an existing step, such as `delete_feature`, take its name too.

```js
fillet.create_sketch({ name: "Badge", shapes: [{ type: "circle", center: [0, 0], diameter: 20 }] });
fillet.extrude({ name: "Badge body", sketch: "Badge", distance: 3 });
fillet.create_sketch({ name: "Badge", replace: true, shapes: [
  { type: "polygon", center: [0, 0], sides: 6, radius: 12, inscribed: true, angle: 0 }] });
```

## Sketch planes

| `plane` | u is | v is | It extrudes towards |
| --- | --- | --- | --- |
| `"xy"` | +X | +Y | +Z |
| `"xz"` | +X | +Z | −Y |
| `"yz"` | +Y | +Z | +X |
| `{ body, face }` | see below | see below | out of the body |

`offset` moves an origin plane along its direction, so `"xz"` with `offset: 10` lies at y = −10. On a face, the origin is the world origin projected onto it. On an upright face v runs up; on a top face u is +X and v is +Y.

`symmetric: true` splits an extrusion to both sides, which saves working out the direction.

## Pick a way to build it

| Shape | Use |
| --- | --- |
| Box, cylinder, sphere, cone, torus | `primitive`, with `at: [x, y, z]` for the centre of its base |
| Any flat outline with a thickness | `create_sketch`, then `extrude` |
| Round about an axis | Half the outline on `"xz"` with u ≥ 0, then `revolve` around `"y"` |
| Horn, tail, limb, curl | `loft` through circles or ellipses |
| Hollow | `shell`, with `remove_faces` for the opening |
| The same thing several times | `pattern` with `features`, so the copies follow the original |

A sketch with a shape inside another has several regions. `extrude` takes them all unless you give `regions`, so pick the ring to keep the hole:

```js
fillet.create_sketch({ name: "Ring", shapes: [
  { type: "circle", center: [0, 0], diameter: 30 },
  { type: "circle", center: [0, 0], diameter: 20 }] });
fillet.extrude({ name: "Ring body", sketch: "Ring", distance: 8, regions: [[12.5, 0]] });
```

## Sizes that can change

A part should survive the user changing a parameter. Steps remember the regions, faces and edges they found when they were made, so build in a way that keeps those in place:

- Draw one closed outline per sketch, such as a `polyline`. Shapes that overlap split into regions that disappear or move when a size changes.
- Make a boss, a lip or a recess as a step of its own, not as another region of the same sketch.
- Use `pattern` for repeats, with a parameter for the count or the spacing.
- Round and chamfer last.

Then try it. This changes a size both ways and puts it back:

```js
fillet.set_parameter({ name: "width", expression: 60 });
fillet.create_sketch({ name: "Outline", shapes: [{ type: "polyline", closed: true,
  vertices: [["-width/2", -15], ["width/2", -15], ["width/2", 15], ["-width/2", 15]] }] });
fillet.extrude({ name: "Plate", sketch: "Outline", distance: 5 });
fillet.chamfer({ name: "Foot", body: "Plate", distance: 0.5, edges: { extreme: "-z", tangent_chain: true } });

for (const width of [45, 90, 60]) fillet.set_parameter({ name: "width", expression: width });
```

A size that can't work is refused with the step that breaks.

## Pick faces and edges

Indices change after every step, so use a filter in scripts. It's looked up once, when the step is made:

| Filter | Picks |
| --- | --- |
| `{ extreme: "+z" }` | What lies furthest up |
| `{ type: "plane", normal: [0, 0, 1] }` | Flat faces that point up |
| `{ type: "circle", radius: 2.5 }` | Round edges of that radius |
| `{ near: [x, y, z], limit: 1 }` | The one whose middle is nearest that point |
| `{ within: { min: […], max: […] } }` | What lies inside a box |
| `{ created_by: "Join arm" }` | What that step made: the seam of a join, the rim of a cut |

For edges, `{ chain_of: 12 }` takes the smooth outline edge 12 is part of, and `{ loop_of_face: 4 }` the outline of face 4. `tangent_chain: true` grows any filter into whole outlines.

`near` looks at the middle of each face or edge, not at its surface. A point on a large face can be nearer to the middle of a small one beside it, so add a `type`, a `normal` or an `extreme`. When a tool takes one face and the filter finds several, it uses the first without a warning: check the plane it returns.

```js
fillet.primitive({ name: "Block", kind: "box", dimensions: { width: 40, depth: 30, height: 12 }, at: [0, 0, 0] });
fillet.fillet({ name: "Upright edges", body: "Block", radius: 4, edges: { type: "line", parallel_to: [0, 0, 1] } });
fillet.chamfer({ name: "Top rim", body: "Block", distance: 1, edges: { extreme: "+z", tangent_chain: true } });
print(fillet.list_faces({ body: "Block", filter: { extreme: "+z" } }).faces);
```

## Expressions

Sizes can be text: `"width / 2 + 3"`, `"wall * cos(25deg)"`. Points that only pick something (`near`, `regions`, a hole's `points`) take plain numbers; a hole's `centers` takes expressions. Expressions know `+ - * / ^`, `mm cm in deg rad`, `pi`, `sqrt`, `sin`, `cos`, `tan`, `asin`, `acos`, `atan`, `min`, `max`, `abs`, `round`, `floor` and `ceil`.

## Look at it

- `render_view({ view: "iso" })` shows the whole design. Other views are `front`, `back`, `left`, `right`, `top` and `bottom`.
- `target: [x, y, z]` with `size: 15` is a close-up 15 mm across.
- `section: { normal: "+y" }` with `projection: "orthographic"` cuts the part open, true to scale.
- `measure({ body: "A", to: "B" })` gives the gap between two bodies. 0 means they touch or overlap: `fits-and-fasteners` shows how to tell which.
