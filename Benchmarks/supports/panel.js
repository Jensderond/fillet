// A thin panel that prints on its edge, 90 mm high and 2.4 mm thick: braces with small teeth that aren't
// opposite each other, or they'd cut it in two. A raised rim stands in the way of plates close to its ends.
fillet.primitive({ name: "Panel", kind: "box", dimensions: { width: 110, depth: 2.4, height: 90 }, at: [0, 0, 0] });
for (const [name, x] of [["Left rim", -52], ["Right rim", 52]])
  fillet.primitive({ name, kind: "box", dimensions: { width: 6, depth: 5, height: 90 }, at: [x, 0, 0], operation: "join", targets: "Panel" });

if (args[0] === "fins") fillet.supports({ name: "Supports" });
