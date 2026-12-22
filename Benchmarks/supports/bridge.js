// A flat deck between two walls with 56 mm of air between them: no free end, but far too wide to
// bridge. Fins should run along the walls.
fillet.primitive({ name: "Left wall", kind: "box", dimensions: { width: 5, depth: 26, height: 34 }, at: [-30.5, 0, 0] });
fillet.primitive({ name: "Deck", kind: "box", dimensions: { width: 66, depth: 26, height: 4 }, at: [0, 0, 30],
  operation: "join", targets: "Left wall" });
fillet.primitive({ name: "Right wall", kind: "box", dimensions: { width: 5, depth: 26, height: 34 }, at: [30.5, 0, 0],
  operation: "join", targets: "Left wall" });

if (args[0] === "fins") fillet.supports({ name: "Supports" });
