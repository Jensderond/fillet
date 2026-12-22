---
name: fixing-failures
description: What to do when a fillet, boolean or shell is refused, a step lands on the wrong edges, or a part isn't watertight.
---

# When a step is refused

A refused step changes nothing, and the message says why. Read it before you try again: for a fillet it names the edges in the way and the largest size the others take.

## A step that did nothing

A join inside the body, or a cut that misses it, is made with a warning: `“Miss” changed nothing`. Look at the step's position and direction, and run it again with `replace: true`. A usual reason is a sketch on `"xz"`, which extrudes towards −Y.

## Fillets and chamfers

| Reason | What to do |
| --- | --- |
| The radius is larger than a face next to the edge | Make it smaller. It must fit the narrowest face it touches. |
| Several parts meet in one spot | Fillet each join's seam before you join the next part. |
| One edge in the group fails | Round the others first, then that one with a smaller radius. |
| The edges are left over from an earlier cut | Move the fillet before the cut: round first, then cut. |

To use the largest radius that works:

```js
fillet.primitive({ name: "Knob", kind: "cylinder", dimensions: { diameter: 30, height: 6 }, at: [0, 0, 0] });
for (let radius = 8; radius >= 0.5; radius -= 0.5) {
  try {
    fillet.fillet({ name: "Rim", body: "Knob", radius, edges: { extreme: "+z" } });
    print(`rounded with ${radius} mm`);
    break;
  } catch (error) {
    if (radius === 0.5) throw error;
  }
}
```

## Booleans

- The bodies must overlap. Two that only touch along a face or an edge often fail, or leave a part that isn't solid. Push one 0.1 mm into the other.
- Make a cutting body stick out past what it cuts. A cut that ends exactly on a face leaves a skin of zero thickness.
- When `cut` fails, the message says whether cutting the other way round works.

## Shells

The wall can't be thicker than the smallest inside radius. Shell first and round afterwards, or use a thinner wall.

## Warnings about later steps

A change can go through with `warnings`: a later fillet, hole or shell now finds its edges somewhere else. Look at that step with `render_view`. If it's wrong, point it at the right edges in one call. They're picked on the body as it was just before that step:

```js
fillet.primitive({ name: "Base", kind: "box", dimensions: { width: 30, depth: 30, height: 10 }, at: [0, 0, 0] });
fillet.primitive({ name: "Post", kind: "cylinder", dimensions: { diameter: 10, height: 20 }, at: [0, 0, 5],
  operation: "join", targets: "Base" });
fillet.fillet({ name: "Foot", body: "Base", radius: 2, edges: { created_by: "Post", type: "circle", near: [0, 0, 10], limit: 1 } });
fillet.edit_feature({ feature: "Foot", edges: { type: "circle", near: [0, 0, 10], limit: 1 } });
```

## Going back

- In a script that writes a new file, fix the script and run it again. That beats repairing a design by hand.
- `undo` takes back the last change, in a script, in the REPL and live. `fillet call undo -f part.fillet` can't: a file has no undo history. Use `delete_feature`.
- `replace: true` puts a better step in the place of one with the same name. Add `allow_failures: true` when later steps can't work until you've changed them too.
- `delete_feature` removes one step, wherever it is. It's refused when later steps need it; with `cascade: true` those go too, so deleting a sketch takes its extrude along.
