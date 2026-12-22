// A ledge above the part's own base plate and a boss on it: the fins stand on the part, at two
// heights, and have to snap off there too.
fillet.primitive({ name: "Base", kind: "box", dimensions: { width: 56, depth: 44, height: 4 }, at: [0, 0, 0] });
fillet.primitive({ name: "Back", kind: "box", dimensions: { width: 56, depth: 6, height: 44 }, at: [0, 19, 0],
  operation: "join", targets: "Base" });
fillet.primitive({ name: "Boss", kind: "box", dimensions: { width: 20, depth: 16, height: 10 }, at: [8, -6, 2],
  operation: "join", targets: "Base" });
fillet.primitive({ name: "Ledge", kind: "box", dimensions: { width: 56, depth: 34, height: 4 }, at: [0, 5, 40],
  operation: "join", targets: "Base" });

if (args[0] === "fins") fillet.supports({ name: "Supports" });
