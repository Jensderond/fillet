// A small print to find out which fins snap off best: eight ledges on one spine, each with a Supports
// step of its own. README.md beside this says how to print and judge it.
//
//   fillet run snap-off-calibration.js -o snap-off-calibration.fillet -- snap-off-calibration.3mf

const spine = 6, top = 15, height = 12;       // the ledges' undersides are at `height`
const width = 26, depth = 12, pitch = 42;     // more than twice as wide as deep, so fins stick out from the spine
const slope = 60;                             // degrees from upright

// Two rows, one thing changed in each. Everything else keeps the step's standard values.
const cells = [
  { letter: "A", value: "0.8", row: 0, step: "Fins A, thickness 0.8", values: { thickness: 0.8 } },
  { letter: "B", value: "1.0", row: 0, step: "Fins B, thickness 1.0", values: { thickness: 1 } },
  { letter: "C", value: "1.2", row: 0, step: "Fins C, thickness 1.2", values: { thickness: 1.2 } },
  { letter: "D", value: "0.4", row: 0, step: "Fins D, gap of 2 layers", values: { gap: "2 * layer" } },
  { letter: "E", value: "0.6", row: 1, step: "Fins E, tooth width 0.6", values: { tooth_width: 0.6 } },
  { letter: "F", value: "1.0", row: 1, step: "Fins F, tooth width 1.0", values: { tooth_width: 1 } },
  { letter: "G", value: "1.5", row: 1, step: "Fins G, tooth width 1.5", values: { tooth_width: 1.5 } },
  { letter: "H", value: "60", row: 1, step: "Fins H, slope of 60°", values: {}, sloped: true },
];
// Each row reads from left to right as you look at it: the second from the other side.
const count = [0, 0];
for (const c of cells) {
  c.side = c.row === 0 ? 1 : -1;
  c.x = c.side * (count[c.row]++ - 1.5) * pitch;
  c.y = -c.side * (spine + depth) / 2;
}

fillet.set_parameter({ name: "layer", expression: 0.2, comment: "Layer height in the slicer; the gap follows it" });
fillet.primitive({ name: "Piece", kind: "box", dimensions: { width: 3 * pitch + width, depth: spine, height: top }, at: [0, 0, 0] });
for (const c of cells) {
  if (c.sloped) {
    const s = -c.side, out = spine / 2 + depth, rise = depth / Math.tan(slope * Math.PI / 180);
    fillet.create_sketch({ name: `Ledge ${c.letter} profile`, plane: "yz", offset: c.x, shapes: [{ type: "polyline", closed: true,
      vertices: [[s * (spine / 2 - 1), top], [s * (spine / 2 - 1), 6], [s * spine / 2, 6], [s * out, 6 + rise], [s * out, top]] }] });
    fillet.extrude({ name: `Ledge ${c.letter}`, sketch: `Ledge ${c.letter} profile`, distance: width, symmetric: true,
      operation: "join", targets: "Piece" });
  } else {
    fillet.primitive({ name: `Ledge ${c.letter}`, kind: "box", dimensions: { width, depth: depth + 1, height: top - height },
      at: [c.x, c.y + c.side / 2, height], operation: "join", targets: "Piece" });
  }
}

// Letters and digits as outlines, 4.6 × 7.5 mm with strokes 1.2 mm wide, each followed by its insides.
const W = 4.6, H = 7.5, T = 1.2, C = 1, M = (H - T) / 2, N = (H + T) / 2;
const rect = (x0, y0, x1, y1) => [[x0, y0], [x1, y0], [x1, y1], [x0, y1]];
const round = [[C, 0], [W - C, 0], [W, C], [W, H - C], [W - C, H], [C, H], [0, H - C], [0, C]];
const flatLeft = [[0, 0], [W - C, 0], [W, C], [W, H - C], [W - C, H], [0, H]];
const low = rect(T, T, W - T, M), high = rect(T, N, W - T, H - T);
const glyphs = {
  0: [round, rect(T, T, W - T, H - T)],
  1: [[[1.7, 0], [2.9, 0], [2.9, H], [1.7, H], [0.5, H - 1.2], [0.5, H - 2.7], [1.7, H - 1.5]]],
  2: [[[0, 0], [W, 0], [W, T], [T, T], [T, M], [W, M], [W, H], [0, H], [0, H - T], [W - T, H - T], [W - T, N], [0, N]]],
  4: [[[W - T, 0], [W, 0], [W, H], [W - T, H], [W - T, N], [T, N], [T, H], [0, H], [0, M], [W - T, M]]],
  5: [[[0, 0], [W, 0], [W, N], [T, N], [T, H - T], [W, H - T], [W, H], [0, H], [0, M], [W - T, M], [W - T, T], [0, T]]],
  6: [[[C, 0], [W - C, 0], [W, C], [W, N], [T, N], [T, H - T], [W, H - T], [W, H], [C, H], [0, H - C], [0, C]], low],
  8: [round, low, high],
  A: [[[0, 0], [T, 0], [T, M - 0.6], [W - T, M - 0.6], [W - T, 0], [W, 0], [W, H - C], [W - C, H], [C, H], [0, H - C]],
      rect(T, M + 0.6, W - T, H - T)],
  B: [flatLeft, low, high],
  C: [[[C, 0], [W, 0], [W, T], [T, T], [T, H - T], [W, H - T], [W, H], [C, H], [0, H - C], [0, C]]],
  D: [flatLeft, rect(T, T, W - T, H - T)],
  E: [[[0, 0], [W, 0], [W, T], [T, T], [T, M], [W - 0.8, M], [W - 0.8, N], [T, N], [T, H - T], [W, H - T], [W, H], [0, H]]],
  F: [[[0, 0], [T, 0], [T, M], [W - 0.8, M], [W - 0.8, N], [T, N], [T, H - T], [W, H - T], [W, H], [0, H]]],
  G: [[[C, 0], [W, 0], [W, N], [2.2, N], [2.2, M], [W - T, M], [W - T, T], [T, T], [T, H - T], [W, H - T], [W, H], [C, H], [0, H - C], [0, C]]],
  H: [[[0, 0], [T, 0], [T, M], [W - T, M], [W - T, 0], [W, 0], [W, H], [W - T, H], [W - T, N], [T, N], [T, H], [0, H]]],
  ".": [rect(0, 0, 1.4, 1.4)],
};
// A point in the stroke, to pick what to cut; the first is for most of them.
const stroke = { "": [T / 2, 2], 1: [2.3, 1], 2: [1, T / 2], 4: [W - T / 2, 1], 5: [1, T / 2], ".": [0.7, 0.7] };
const shapes = [], strokes = [], insides = [];
for (const c of cells) {
  const text = [...(c.letter + " " + c.value)];
  const advance = g => g === " " ? 2.2 : (g === "." ? 1.4 : W) + 1;
  let u = -(text.reduce((sum, g) => sum + advance(g), 0) - 1) / 2;
  const place = ([x, y]) => [c.x + c.side * (u + x), c.y + c.side * (y - H / 2)];
  for (const g of text) {
    for (const outline of glyphs[g] ?? []) shapes.push({ type: "polyline", closed: true, vertices: outline.map(place) });
    if (glyphs[g]) strokes.push(place(stroke[g] ?? stroke[""]));
    for (const [corner, , opposite] of (glyphs[g] ?? []).slice(1)) insides.push(place([(corner[0] + opposite[0]) / 2, (corner[1] + opposite[1]) / 2]));
    u += advance(g);
  }
}
fillet.create_sketch({ name: "Labels", plane: "xy", offset: top, shapes });
fillet.extrude({ name: "Engrave labels", sketch: "Labels", regions: strokes, distance: -0.6, operation: "cut", targets: "Piece" });
// Cutting several regions at once takes the insides of 0, A and the like along; this puts them back.
fillet.extrude({ name: "Insides of letters", sketch: "Labels", regions: insides, distance: -0.6, operation: "join", targets: "Piece" });

for (const c of cells) {
  const { supports } = fillet.supports({ name: c.step, bodies: "Piece", gap: "layer", ...c.values,
    faces: { type: "plane", near: [c.x, c.y, c.sloped ? 9.5 : height], within: { min: [-99, -99, 5], max: [99, 99, 13] }, limit: 1 } });
  print(`${c.step}: ${supports.fins} fins, ${supports.teeth} teeth`);
}
const check = fillet.check_print();
print(`${check.open_overhang_area_mm2} mm² that nothing holds up, watertight: ${check.watertight}, ${check.size.join(" × ")} mm`);
if (args[0]) fillet.export({ format: "3mf", path: args[0] });
