// A toy castle gate that needs braces: each of its legs stands loose until the two meet, 62 mm up. The ledge
// under its battlements sticks out in front and behind, so it can't lie down. The opening closes at 45°, so
// nothing here needs fins.
const width = 76, depth = 9, height = 84, leg = 14, meet = 62;
const outside = width / 2, inside = outside - leg, slope = meet - inside;

// Three notches in the top, as wide as what stands between them.
const step = width / 7;
const battlements = [1, 3, 5].flatMap((n) => {
  const right = outside - n * step;
  return [[right, height], [right, height - 8], [right - step, height - 8], [right - step, height]];
});
fillet.rename_design({ name: "Castle gate" });
fillet.create_sketch({ name: "Gate outline", plane: "xz", shapes: [{ type: "polyline", closed: true, vertices: [
  [-outside, 0], [-inside, 0], [-inside, slope], [0, meet], [inside, slope], [inside, 0], [outside, 0],
  [outside, height], ...battlements, [-outside, height]] }] });
fillet.extrude({ name: "Gate", sketch: "Gate outline", distance: depth, symmetric: true });
const front = depth / 2, ledge = front + 4;
fillet.create_sketch({ name: "Ledge profile", plane: "yz", shapes: [{ type: "polyline", closed: true, vertices: [
  [-front, 65], [-ledge, 69], [-ledge, 72], [ledge, 72], [ledge, 69], [front, 65]] }] });
fillet.extrude({ name: "Ledge", sketch: "Ledge profile", distance: width, symmetric: true, operation: "join", targets: "Gate" });

if (args[0] === "fins") fillet.supports({ name: "Supports" });
