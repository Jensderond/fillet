---
name: organic-shapes
description: Soft characters, figures, handles and vases from revolved profiles, lofts, squashed spheres and filleted joins.
---

# Organic shapes

Build soft forms from a few overlapping round bodies, join them one at a time, and round each seam straight after its join.

## Blocks to build with

- **Head, foot, pebble:** a sphere, then `scale_bodies` with `factors: [1.1, 0.95, 0.8]`. With `axes: { z: [0, -0.5, 0.87] }` the squash follows a tilted direction.
- **Body, vase, bottle:** half a profile with a spline on `"xz"`, closed along u = 0, revolved around `"y"`.
- **Arm, horn, tail:** a `loft` through circles whose centres follow a curve. A last section with diameter 0 ends in a point.

## A figure

```js
fillet.create_sketch({ name: "Body profile", plane: "xz", shapes: [
  { type: "spline", points: [[0, 0], [15, 1], [18, 14], [12, 28], [0, 32]] },
  { type: "line", a: [0, 32], b: [0, 0] }] });
fillet.revolve({ name: "Body", sketch: "Body profile", axis: "y" });

fillet.primitive({ name: "Head", kind: "sphere", dimensions: { diameter: 26 }, at: [0, 0, 38] });
fillet.scale_bodies({ name: "Squash head", bodies: "Head", factors: [1.1, 1, 0.85] });
fillet.combine({ name: "Join head", target: "Body", tools: "Head" });
fillet.fillet({ name: "Neck", body: "Body", radius: 2, edges: { created_by: "Join head" } });
```

## A curled tail or horn

Work the sections out with a loop. Keep neighbours close enough that their circles don't cross:

```js
const sections = [];
for (let i = 0; i <= 8; i++) {
  const t = i / 8, a = t * Math.PI * 0.75;
  sections.push({ center: [30 * Math.sin(a), 0, 30 * (1 - Math.cos(a)) + 5], diameter: 10 * (1 - t) });
}
fillet.loft({ name: "Horn", sections });
```

## Keep it printable and rounding

- Sink each part a good way into the next, about a quarter of its size. Parts that only touch leave a seam that can't be rounded.
- Join, fillet the seam, then join the next part. Where three parts meet in one spot, fillets fail.
- Start with a seam radius of a tenth of the smaller part, and go up while it works.
- Give the figure a flat base: cut everything below z = 0 with a large box, or sink the feet a little and cut there.
- Colours help the user tell parts apart, but only on separate bodies: keep parts that should print in another colour unjoined, and use `set_body_color`.
- `render_view({ presentation: true })` gives a clean picture to judge the shape by.
