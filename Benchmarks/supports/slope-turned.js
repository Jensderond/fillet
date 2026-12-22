// The slope part turned 30° about Z, so nothing lines up with the axes.
fillet.create_sketch({ name: "Profile", plane: "yz", shapes: [{ type: "polyline", closed: true, vertices: [
  [16, 0], [6, 0], [6, 10], [-28, 10 + 34 / Math.tan(70 * Math.PI / 180)], [-28, 33.6], [16, 33.6]] }] });
fillet.extrude({ name: "Wedge", sketch: "Profile", distance: 36, symmetric: true });
fillet.move_bodies({ name: "Turn", bodies: "Wedge", rotate: { axis: "z", angle: 30 } });

if (args[0] === "fins") fillet.supports({ name: "Supports" });
