// The part in the Supports guide: a wall hook for headphones, with a peg on each side for keys or
// cables. It prints standing on the end of its plate. On its back the lips would hang in the air, on
// its side the arm and the pegs would, so turning it doesn't help.
//
//   .build/debug/fillet run site/shots/supports/wall-hook.js -o out.fillet             the hook
//   .build/debug/fillet run site/shots/supports/wall-hook.js -o out.fillet -- fins     with its fins
//   .build/debug/fillet run site/shots/supports/wall-hook.js -o out.fillet -- fins tall a tall one without
//                                                                                      pegs: its fins get tied
//
// The tall one would get braces too. It goes without, as its picture is about the ties between fins.
//
// fixtures.sh makes the guide's fixtures with it.
const tall = args.includes("tall");
const height = tall ? 72 : 40;  // of the arm's underside
const half = tall ? 23 : 42;    // the plate's width
const top = height + (tall ? 30 : 26);
const at = (x, z) => [x, z];

fillet.rename_design({ name: tall ? "Tall wall hook" : "Wall hook" });
fillet.create_sketch({ name: "Plate outline", plane: "xz", shapes: [
  { type: "rectangle", anchor: "corner", position: at(-half, 0), width: 2 * half, height: top }] });
fillet.extrude({ name: "Hook", sketch: "Plate outline", distance: -5 });
fillet.fillet({ name: "Plate corners", body: "Hook", radius: 14, edges: [-half, half].map((x) => (
  fillet.list_edges({ body: "Hook", filter: { type: "line", near: [x, 2.5, top], limit: 1 } }).edges[0].index)) });

// The arm: a rounded top for the headband, a flat underside and a lip at the end.
function rounded(name, offset, low, high) {
  fillet.create_sketch({ name, plane: "xz", offset, shapes: [
    { type: "line", a: at(-14, height), b: at(14, height) },
    { type: "line", a: at(14, height), b: at(14, low) },
    { type: "arc", start: at(14, low), through: at(0, high), end: at(-14, low) },
    { type: "line", a: at(-14, low), b: at(-14, height) }] });
}
rounded("Arm profile", 0, height + 4, height + 9);
fillet.extrude({ name: "Arm", sketch: "Arm profile", distance: 50, operation: "join", targets: "Hook" });
rounded("Lip profile", 45, height + 12, height + 17);
fillet.extrude({ name: "Lip", sketch: "Lip profile", distance: 5, operation: "join", targets: "Hook" });

const peg = height / 2;
for (const [name, x] of tall ? [] : [["Left peg", -29], ["Right peg", 29]]) {
  fillet.create_sketch({ name: `${name} profile`, plane: "yz", offset: x, shapes: [{ type: "polyline", closed: true, vertices: [
    at(0, peg), at(-20, peg), at(-20, peg + 10), at(-16, peg + 10), at(-16, peg + 6), at(0, peg + 6)] }] });
  fillet.extrude({ name, sketch: `${name} profile`, distance: 12, symmetric: true, operation: "join", targets: "Hook" });
}
fillet.hole({ name: "Screws", body: "Hook", preset: "m4-countersink", through_all: true,
  face: { type: "plane", extreme: "-y", normal: [0, -1, 0], min_area: 900 },
  points: tall ? [[0, 0, height + 20], [0, 0, 20]] : [[-29, 0, height + 7], [29, 0, height + 7]] });

if (args.includes("fins")) {
  const { supports } = fillet.supports({ name: "Supports 1", ...(tall ? { braces: "off" } : {}) });
  print(`${supports.fins} fins with ${supports.teeth} teeth, up to ${supports.tallest_mm} mm, ${supports.unsupported_area_mm2} mm² without`);
}
