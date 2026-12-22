// Holes lying on their side: 4 and 8 mm print as they are, 20 mm and the wide slot need fins, which
// have to stand inside them.
fillet.primitive({ name: "Block", kind: "box", dimensions: { width: 96, depth: 16, height: 34 }, at: [0, 0, 0] });
[[-40, 4], [-28, 8], [-6, 20]].forEach(([x, diameter]) =>
  fillet.hole({ name: `Hole ${diameter}`, body: "Block", diameter, through_all: true,
    face: { type: "plane", extreme: "-y" }, points: [[x, -8, 17]] }));
fillet.create_sketch({ name: "Slot", plane: "xz", shapes: [{ type: "slot", a: [16, 17], b: [38, 17], width: 9 }] });
fillet.extrude({ name: "Slot cut", sketch: "Slot", distance: 20, symmetric: true, operation: "cut", targets: "Block" });

if (args[0] === "fins") fillet.supports({ name: "Supports" });
