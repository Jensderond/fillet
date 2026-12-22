// A ball on a flat of 14 mm: the underside slopes every way, so the fins stand in a star.
fillet.primitive({ name: "Ball", kind: "sphere", dimensions: { diameter: 50 }, at: [0, 0, 24] });
fillet.primitive({ name: "Below the bed", kind: "box", dimensions: { width: 60, depth: 60, height: 10 }, at: [0, 0, -10],
  operation: "cut", targets: "Ball" });

if (args[0] === "fins") fillet.supports({ name: "Supports" });
