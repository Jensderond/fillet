// A long ledge on a wall, 100 mm wide and 22 mm deep: more than twice as long as deep, so the slicer
// bridges along the wall and the fins should stick out from it.
fillet.primitive({ name: "Wall", kind: "box", dimensions: { width: 100, depth: 6, height: 46 }, at: [0, 11, 0] });
fillet.primitive({ name: "Ledge", kind: "box", dimensions: { width: 100, depth: 24, height: 4 }, at: [0, -2, 36],
  operation: "join", targets: "Wall" });

if (args[0] === "fins") fillet.supports({ name: "Supports" });
