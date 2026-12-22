// A block with all its edges rounded by 12 mm, on a short neck: around the flat middle the underside
// is cylinders and ball corners, and the neck stands in the way of the fins.
fillet.primitive({ name: "Pebble", kind: "box", dimensions: { width: 60, depth: 42, height: 26 }, at: [0, 0, 12] });
fillet.fillet({ name: "Rounding", body: "Pebble", radius: 12, edges: "all" });
fillet.primitive({ name: "Neck", kind: "cylinder", dimensions: { diameter: 18, height: 16 }, at: [0, 0, 0],
  operation: "join", targets: "Pebble" });

if (args[0] === "fins") fillet.supports({ name: "Supports" });
