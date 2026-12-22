// A shelf bracket standing on its wall plate's end: the flange hangs in the air, has two screw holes
// through it, and a rounded inner corner. Fins have to keep clear of the holes' rims.
fillet.create_sketch({ name: "Profile", plane: "yz", shapes: [{ type: "polyline", closed: true, vertices: [
  [18, 0], [18, 50], [-22, 50], [-22, 45], [13, 45], [13, 0]] }] });
fillet.extrude({ name: "Bracket", sketch: "Profile", distance: 36, symmetric: true });
fillet.fillet({ name: "Inner corner", body: "Bracket", radius: 6, edges: { type: "line", near: [0, 13, 45], limit: 1 } });
fillet.hole({ name: "Shelf screws", body: "Bracket", preset: "m4-clearance", through_all: true,
  face: { type: "plane", extreme: "+z" }, points: [[-10, -10, 50], [10, -10, 50]] });
fillet.hole({ name: "Wall screw", body: "Bracket", preset: "m4-clearance", through_all: true,
  face: { type: "plane", extreme: "+y" }, points: [[0, 18, 20]] });

if (args[0] === "fins") fillet.supports({ name: "Supports" });
