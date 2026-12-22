// An underside 70° from upright: too flat to print without help, though Bambu never warns about it.
// The fins run down the slope.
fillet.create_sketch({ name: "Profile", plane: "yz", shapes: [{ type: "polyline", closed: true, vertices: [
  [16, 0], [6, 0], [6, 10], [-28, 10 + 34 / Math.tan(70 * Math.PI / 180)], [-28, 33.6], [16, 33.6]] }] });
fillet.extrude({ name: "Wedge", sketch: "Profile", distance: 36, symmetric: true });

if (args[0] === "fins") fillet.supports({ name: "Supports" });
