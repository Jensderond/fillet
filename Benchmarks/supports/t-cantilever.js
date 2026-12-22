// A T: two arms of 30 mm from one post, each with three free sides.
fillet.primitive({ name: "Post", kind: "box", dimensions: { width: 12, depth: 22, height: 44 }, at: [0, 0, 0] });
fillet.primitive({ name: "Bar", kind: "box", dimensions: { width: 72, depth: 22, height: 5 }, at: [0, 0, 39],
  operation: "join", targets: "Post" });

if (args[0] === "fins") fillet.supports({ name: "Supports" });
