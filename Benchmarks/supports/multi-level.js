// Four arms at four heights. The one at 25.3 mm isn't a whole number of 0.2 mm layers up, so its gap
// is where rounding would show.
fillet.primitive({ name: "Column", kind: "box", dimensions: { width: 16, depth: 16, height: 52 }, at: [0, 0, 0] });
fillet.primitive({ name: "Arm at 15", kind: "box", dimensions: { width: 32, depth: 14, height: 4 }, at: [20, 0, 15],
  operation: "join", targets: "Column" });
fillet.primitive({ name: "Arm at 25.3", kind: "box", dimensions: { width: 14, depth: 32, height: 4 }, at: [0, -20, 25.3],
  operation: "join", targets: "Column" });
fillet.primitive({ name: "Arm at 35", kind: "box", dimensions: { width: 32, depth: 14, height: 4 }, at: [-20, 0, 35],
  operation: "join", targets: "Column" });
fillet.primitive({ name: "Arm at 48", kind: "box", dimensions: { width: 14, depth: 32, height: 4 }, at: [0, 20, 48],
  operation: "join", targets: "Column" });

if (args[0] === "fins") fillet.supports({ name: "Supports" });
