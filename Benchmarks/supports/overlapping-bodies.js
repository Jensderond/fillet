// A signpost of separate bodies that run into each other, never joined: the overhangs are those of
// the whole, not of each body.
fillet.primitive({ name: "Foot", kind: "cylinder", dimensions: { diameter: 36, height: 5 }, at: [0, 0, 0] });
fillet.primitive({ name: "Post", kind: "cylinder", dimensions: { diameter: 12, height: 52 }, at: [0, 0, 3] });
fillet.primitive({ name: "Sign", kind: "box", dimensions: { width: 58, depth: 16, height: 6 }, at: [14, 0, 42] });
fillet.primitive({ name: "Knob", kind: "sphere", dimensions: { diameter: 18 }, at: [34, 0, 42] });

if (args[0] === "fins") fillet.supports({ name: "Supports" });
