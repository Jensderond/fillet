// A double coat hook printed the way it hangs: the J starts in the air at its lowest point, and the
// round peg's fins have to stand inside the J's cup.
fillet.primitive({ name: "Plate", kind: "box", dimensions: { width: 30, depth: 6, height: 84 }, at: [0, 3, 0] });
fillet.create_sketch({ name: "J", plane: "yz", shapes: [
  { type: "arc", start: [3, 32], through: [-17, 12], end: [-37, 32] },
  { type: "line", a: [-37, 32], b: [-37, 44] },
  { type: "arc", start: [-37, 44], through: [-34, 47], end: [-31, 44] },
  { type: "line", a: [-31, 44], b: [-31, 32] },
  { type: "arc", start: [-31, 32], through: [-17, 18], end: [-3, 32] },
  { type: "line", a: [-3, 32], b: [3, 32] }] });
fillet.extrude({ name: "J hook", sketch: "J", distance: 16, symmetric: true, operation: "join", targets: "Plate" });
fillet.primitive({ name: "Peg", kind: "cylinder", dimensions: { diameter: 13, height: 47 }, plane: "xz", offset: -3,
  position: [0, 66], operation: "join", targets: "Plate" });
fillet.primitive({ name: "Knob", kind: "sphere", dimensions: { diameter: 19 }, at: [0, -44, 66], operation: "join", targets: "Plate" });
fillet.hole({ name: "Screws", body: "Plate", preset: "m4-countersink", through_all: true,
  face: { type: "plane", extreme: "-y", normal: [0, -1, 0], min_area: 200 }, points: [[0, 0, 7], [0, 0, 79]] });

if (args[0] === "fins") fillet.supports({ name: "Supports" });
