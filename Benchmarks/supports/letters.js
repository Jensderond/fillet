// Four standing letters in a row, each a part of its own and 6 mm from the next: too close for a frame around
// each, so they share one. The bar of the H is short enough to bridge, so nothing here needs fins.
const height = 70, depth = 8, stroke = 7, gap = 6;
const letters = {
  H: { width: 22, bars: [[0, 0, stroke, height], [22 - stroke, 0, stroke, height], [stroke, 32, 22 - 2 * stroke, stroke]] },
  I: { width: stroke, bars: [[0, 0, stroke, height]] },
  L: { width: 20, bars: [[0, 0, stroke, height], [stroke, 0, 20 - stroke, stroke]] },
};
const word = [..."HILL"];
let left = -(word.reduce((sum, letter) => sum + letters[letter].width + gap, -gap)) / 2;
word.forEach((letter, i) => {
  const name = `${letter}${i + 1}`;
  // The H is two uprights until its bar joins them.
  letters[letter].bars.forEach(([x, z, width, tall], k) => fillet.primitive({
    name: k ? `${name} ${letter === "H" ? ["right", "bar"][k - 1] : "foot"}` : name, kind: "box",
    dimensions: { width, depth, height: tall }, at: [left + x + width / 2, 0, z],
    ...(k ? { operation: "join", targets: name } : {}) }));
  left += letters[letter].width + gap;
});

if (args[0] === "fins") fillet.supports({ name: "Supports" });
