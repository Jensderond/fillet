// A small print to find out which fins snap off best: eight ledges on one spine, each with a Supports
// step of its own. README.md beside this says how to print and judge it; make.sh builds and checks it.
//
//   fillet run snap-off-calibration.js -o snap-off-calibration.fillet -- snap-off-calibration.3mf

const spine = 6, usual = { under: 12, top: 15 };
// Fins stick out from the spine under a ledge more than twice as wide as deep. Four of them, 8 mm apart.
const width = 24.7, depth = 12, pitch = 42;
const slope = 70;                             // degrees from upright: steep enough to get fins by itself

// Two rows, one thing changed in each. Everything else keeps the step's standard values.
const cells = [
  { letter: "A", value: "0.8", row: 0, step: "Fins A, standard", values: {} },
  { letter: "B", value: "1.2", row: 0, step: "Fins B, thickness 1.2", values: { thickness: 1.2 } },
  { letter: "C", value: "0.4", row: 0, step: "Fins C, gap of 2 layers", values: { gap: "2 * layer" } },
  // Back to back on a tower: fins too high to stand alone, so tied, and low ones on the part instead of the bed.
  { letter: "D", value: "TIE", row: 0, step: "Fins D, high and tied", values: {}, under: 36, top: 39 },
  { letter: "E", value: "TOE", row: 1, step: "Fins E, standing on the part", values: {}, under: 18, top: 21, base: 4 },
  { letter: "F", value: "0.6", row: 1, step: "Fins F, tooth width 0.6", values: { tooth_width: 0.6 } },
  { letter: "G", value: "1.5", row: 1, step: "Fins G, tooth width 1.5", values: { tooth_width: 1.5 } },
  { letter: "H", value: "70", row: 1, step: "Fins H, slope of 70°", values: {}, sloped: true },
];
// Each row reads from left to right as you look at it: the second from the other side.
const count = [0, 0];
for (const c of cells) {
  c.under ??= usual.under;
  c.top ??= usual.top;
  c.side = c.row === 0 ? 1 : -1;
  c.x = c.side * (count[c.row]++ - 1.5) * pitch;
  c.y = -c.side * (spine + depth) / 2;
}
const ledge = (c, name, from, to) => fillet.primitive({ name, kind: "box", dimensions: { width, depth: depth + 1, height: to - from },
  at: [c.x, c.y + c.side / 2, from], operation: "join", targets: "Piece" });

fillet.set_parameter({ name: "layer", expression: 0.2, comment: "Layer height in the slicer; the gap follows it" });
fillet.primitive({ name: "Piece", kind: "box", dimensions: { width: 3 * pitch + width, depth: spine, height: usual.top }, at: [0, 0, 0] });
const tower = cells.filter(c => c.top > usual.top);
fillet.primitive({ name: "Tower", kind: "box", dimensions: { width, depth: spine, height: Math.max(...tower.map(c => c.top)) },
  at: [tower[0].x, 0, 0], operation: "join", targets: "Piece" });
for (const c of cells) {
  if (c.sloped) {
    const s = -c.side, out = spine / 2 + depth, rise = depth / Math.tan(slope * Math.PI / 180), foot = usual.under - rise;
    c.near = foot + rise / 2;
    fillet.create_sketch({ name: `Ledge ${c.letter} profile`, plane: "yz", offset: c.x, shapes: [{ type: "polyline", closed: true,
      vertices: [[s * (spine / 2 - 1), c.top], [s * (spine / 2 - 1), foot], [s * spine / 2, foot], [s * out, usual.under], [s * out, c.top]] }] });
    fillet.extrude({ name: `Ledge ${c.letter}`, sketch: `Ledge ${c.letter} profile`, distance: width, symmetric: true,
      operation: "join", targets: "Piece" });
  } else {
    if (c.base) ledge(c, `Base ${c.letter}`, 0, c.base);
    ledge(c, `Ledge ${c.letter}`, c.under, c.top);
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
  I: [rect(0, 0, T, H)],
  T: [[[(W - T) / 2, 0], [(W + T) / 2, 0], [(W + T) / 2, H - T], [W, H - T], [W, H], [0, H], [0, H - T], [(W - T) / 2, H - T]]],
  ".": [rect(0, 0, 1.4, 1.4)],
};
glyphs.O = glyphs[0];
glyphs[7] = [[[1, 0], [2.3, 0], [W, H - T], [W, H], [0, H], [0, H - T], [3.2, H - T]]];
// A point in the stroke, to pick what to cut; the first is for most of them.
const stroke = { "": [T / 2, 2], 1: [2.3, 1], 7: [1, H - T / 2], T: [W / 2, 2], 2: [1, T / 2], 4: [W - T / 2, 1], 5: [1, T / 2], ".": [0.7, 0.7] };
const wide = { ".": 1.4, I: T, " ": 0.8 };
const advance = g => (wide[g] ?? W) + 1;
for (const top of new Set(cells.map(c => c.top))) {
  const shapes = [], strokes = [], insides = [], own = cells.filter(c => c.top === top);
  for (const c of own) {
    const text = [...(c.letter + " " + c.value)];
    let u = -(text.reduce((sum, g) => sum + advance(g), 0) - 1) / 2;
    const place = ([x, y]) => [c.x + c.side * (u + x), c.y + c.side * (y - H / 2)];
    for (const g of text) {
      for (const outline of glyphs[g] ?? []) shapes.push({ type: "polyline", closed: true, vertices: outline.map(place) });
      if (glyphs[g]) strokes.push(place(stroke[g] ?? stroke[""]));
      for (const [corner, , opposite] of (glyphs[g] ?? []).slice(1)) insides.push(place([(corner[0] + opposite[0]) / 2, (corner[1] + opposite[1]) / 2]));
      u += advance(g);
    }
  }
  const name = own.length > 1 ? "Labels" : `Label ${own[0].letter}`;
  fillet.create_sketch({ name, plane: "xy", offset: top, shapes });
  fillet.extrude({ name: `Engrave ${name}`, sketch: name, regions: strokes, distance: -0.6, operation: "cut", targets: "Piece" });
  // Cutting several regions at once takes the insides of 0, A and the like along; this puts them back.
  if (insides.length) fillet.extrude({ name: `Insides of ${name}`, sketch: name, regions: insides, distance: -0.6, operation: "join", targets: "Piece" });
}

for (const c of cells) {
  const z = c.near ?? c.under;
  const { supports } = fillet.supports({ name: c.step, bodies: "Piece", gap: "layer", ...c.values,
    faces: { type: "plane", near: [c.x, c.y, z], within: { min: [-99, -99, z - 4], max: [99, 99, z + 1] }, limit: 1 } });
  c.made = supports;
  print(`${c.step}: ${supports.fins} fins, ${supports.teeth} teeth${supports.tied_groups ? `, tied in groups of ${supports.tied_groups.join(" and ")}` : ""}`);
}
const check = fillet.check_print();
print(`${check.open_overhang_area_mm2} mm² that nothing holds up, watertight: ${check.watertight}, ${check.size.join(" × ")} mm`);
if (args[0]) fillet.export({ format: "3mf", path: args[0] });

// For make.sh: pictures, and what check.py should find in the sliced file.
if (args[1]) {
  fillet.render_view({ path: `${args[1]}/piece.png`, width: 1600, height: 1000, yaw: 30, pitch: 35 });
  fillet.render_view({ path: `${args[1]}/below.png`, width: 1600, height: 1000, yaw: 30, pitch: -30 });
  fillet.render_view({ path: `${args[1]}/back.png`, width: 1600, height: 1000, yaw: 160, pitch: 15, target: [20, 5, 14], size: 90 });
  fillet.render_view({ path: `${args[1]}/labels.png`, width: 1600, height: 700, view: "top" });
  fillet.render_view({ path: `${args[1]}/tower.png`, width: 1100, height: 1000, view: "right" });
  print("CELLS " + JSON.stringify({ open: check.open_overhang_area_mm2, watertight: check.watertight, extent: [3 * pitch + width, spine + 2 * depth],
    cells: cells.map(({ letter, x, y, under, top, base, sloped, values, made }) => ({ letter, x, y, under, top, base, sloped, values,
      fins: made.fins, teeth: made.teeth, foot_teeth: made.foot_teeth, tied: made.tied_groups, left: made.unsupported_area_mm2, width, depth })) }));
}
