// A round arch, 54 mm across: only its crown leans out too far, and the fins' tops have to follow it.
fillet.primitive({ name: "Block", kind: "box", dimensions: { width: 68, depth: 24, height: 36 }, at: [0, 0, 0] });
fillet.create_sketch({ name: "Opening", plane: "xz", shapes: [{ type: "circle", center: [0, 4], diameter: 54 }] });
fillet.extrude({ name: "Arch", sketch: "Opening", distance: 30, symmetric: true, operation: "cut", targets: "Block" });

if (args[0] === "fins") fillet.supports({ name: "Supports" });
