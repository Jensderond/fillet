// A narrow, deep ledge, 28 mm wide and 42 mm deep: the slicer bridges out from the wall, so the
// fins should run along it.
fillet.primitive({ name: "Wall", kind: "box", dimensions: { width: 28, depth: 6, height: 42 }, at: [0, 21, 0] });
fillet.primitive({ name: "Ledge", kind: "box", dimensions: { width: 28, depth: 44, height: 4 }, at: [0, -2, 32],
  operation: "join", targets: "Wall" });

if (args[0] === "fins") fillet.supports({ name: "Supports" });
