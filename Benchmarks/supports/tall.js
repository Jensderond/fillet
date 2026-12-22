// An arm 110 mm up: fins this high need a wide foot and ribs.
fillet.primitive({ name: "Foot", kind: "box", dimensions: { width: 40, depth: 36, height: 4 }, at: [0, 0, 0] });
fillet.primitive({ name: "Column", kind: "box", dimensions: { width: 14, depth: 14, height: 116 }, at: [-8, 0, 0],
  operation: "join", targets: "Foot" });
fillet.primitive({ name: "Arm", kind: "box", dimensions: { width: 44, depth: 20, height: 6 }, at: [7, 0, 110],
  operation: "join", targets: "Foot" });

if (args[0] === "fins") fillet.supports({ name: "Supports" });
