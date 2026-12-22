# Snap-off supports

The **Supports** step stands thin fins under a part's overhangs. They are part of the design, so the
part prints with the slicer's own supports off, and they break off by hand afterwards.

This page says what the fins look like and why, how Fillet decides where they go, and how the step
fits the rest of the app. Numbers are for a 0.4 mm nozzle, 0.2 mm layers and PLA. "Measured" means
sliced with Bambu Studio 02.09.02.65 on the "0.20mm Standard @BBL A1M" profile, not printed.

## The fin

```
        part ███████████████████████████████████
  tooth ▸     ▐█▌        ▐█▌        ▐█▌     ▐█▌    1 mm wide, every 5 mm, one layer high
              ████████████████████████████████████ ◂ top follows the overhang, one layer below it
              ████████████████████████████████████
   wall ██ ▸ ◂ side gap                          ▏ ◂ ends flush with the free edge
        ██    ████████████████████████████████████
        ██  ════════════════════════════════════════ ◂ foot on the bed
```

| What | Default | Why |
| --- | --- | --- |
| Thickness | 0.8 mm | Two bonded lines. The A1 mini profile drops walls of 0.40 mm and thinner, and lays 0.42 to 0.6 mm twice (measured). |
| Spacing | 6 mm, centre to centre | The overhang's first layer bridges from fin to fin: 5.2 mm in the air at 6 mm, 6.6 at 8 (measured). Up to 5 mm doesn't sag, 10 mm is the usual limit. |
| Gap | 0.2 mm: one layer | The first layer lands on the fin without welding to it, like a slicer's top distance. Use the layer height you print with: at 0.2 mm layers a gap of 0.15 to 0.3 always gives exactly one empty layer, 0.1 can weld, 0.4 leaves two. PETG sticks harder: use two. |
| Teeth | 1 mm wide, every 5 mm, the end ones 1.5 mm back from a free edge | They hold the fin and the overhang to each other. Small enough to snap, big enough to print (0.45 mm gets 37 % of its plastic, measured). Right at a free edge they can turn the slicer's lines along the fins, and they'd leave their mark where it shows. |
| Side gap | 0.4 mm | Keeps a fin's end and flanks off the walls beside it. Slicers use 0.35 mm. |
| Foot | 0.4 mm high, a sixth of the fin's height wide, 3 to 6 mm | Bed grip: 55 instead of 15 mm² per fin (measured). Once a tooth touches the part Bambu adds no brim of its own. Never wider than leaves a side gap to the next fin's foot and to the part. A fin on the part has no foot, but the same gap and teeth as at its top, so it snaps off there too. |

**Teeth are what clear Bambu's warning.** "Floating cantilever" looks at the layer directly below an
overhang. With only an air gap that layer is empty and the warning stays, however many fins there are.
A tooth counts when it is wider than 0.42 mm both ways, and every corner of the overhang's outline has
to be within 6.5 mm of one. The warning only tests corners, so a long bare span between two fins also
clears it: a design without the warning isn't yet a design that prints. The spacing is what makes it print.

**On a slope teeth would weld.** A tooth that follows a slope touches the part's outer wall in every
layer it is high, and the slicer draws one wall around both: 7 layers at 60° from vertical, 16 at 45°
(measured). So a tooth under a slope has a flat top and touches with its highest corner only, and a fin
under a slope gets just one, which also keeps Bambu from putting a wide brim around a loose fin. Slopes
of 2° and more never warn, with or without fins.

**Snapping off.** Rock a fin sideways about its top line until the teeth let go. The teeth are the only
contact, so what's left is a few 1 mm dots.

## Where fins go

Everything works on the bodies' meshes, through *columns*: the solid and free stretches along a vertical
line, over all bodies at once. Bodies that overlap or stand inside each other, like the frog's, then
read as one solid, without a boolean.

1. **Find the overhangs.** A downward surface leaning out more than the *overhang angle* (55° from
   vertical, an A1 mini prints that without help) with free space below it. Touching ones form one
   region, whatever faces they are on. With faces picked, only what lies on them counts.
2. **Leave out what prints anyway**: a lip that reaches less than 2 mm, a ceiling whose span between
   supported sides is no more than the spacing (the top of a small sideways hole), and anything less
   than 1 mm above what's below it. The step says what it left out and why.
3. **Choose a direction.** Fins must cross the lines the slicer lays, because a line along a fin has
   nothing under it.
   - *Flat ceilings* are bridged in the direction that leaves the fewest line ends in the air: Fillet
     adds up the free edges' lengths across each direction, as Bambu does, and turns the fins square
     to the winner. A shelf on one wall that is more than twice as long as it is deep gets fins that
     stick out from the wall; a short, deep one gets fins along it; a bridge gets fins across it.
   - *Slopes and arches*: fins run down the slope, across the layers' edges.
   - *Round bellies and domes* slope every way: fins stand in a star around the lowest point.
   - A typed direction overrides all of this.
4. **Place them.** The outermost fins stand flush under the free side edges, the rest divide the space
   between, never further apart than the spacing. Along a wall the first fin stands one spacing away.
   Every *island*, a lowest point where printing would start in the air, gets a fin and a tooth right
   under it.
5. **Shape each one.** The top follows the lowest surface over the fin's whole width, less the gap. The
   bottom is the bed, or the surface below plus the gap. Where a wall comes within the side gap the fin
   stops. A very short fin is lengthened so it doesn't topple.
6. **Tall fins** get ribs square to them, up to 85 % of their height.

## Why the fins are a body of their own

Joined to the part, fins would change its solid: later fillets and measurements would run into them,
"export without fins" would need a second model, and undoing one tooth would mean another boolean. As
their own body the part's shape stays the very same object, which also keeps its meshes cached while
fins are edited. The body has its own colour and eye button in the browser, and is left out when a later
step joins or cuts "everything it touches".

In a 3MF it is a part of the same object as the design. That matters: as a separate object Bambu judges
the design alone, and warns. *Export without supports* leaves the body out.

## The print check

An overhang that fins carry is no longer a problem, so the check counts it apart: "carried by Supports"
instead of an overhang. What the step left out because it prints anyway doesn't count either.

A texture's relief is added to the mesh after the fins are made for the plain shape, and knitting 0.6 mm
deep closes a 0.2 mm gap. The step warns when a face it carries has a texture.

## The step

`FeatureKind.supports(Supports)`, tag `"supports"` in the file. Everything but the kind may be missing.

| Key | Meaning |
| --- | --- |
| `bodies` | Whose overhangs; empty = all bodies |
| `faces` | Picked faces (found again by signature, like a texture's); empty = Fillet finds the overhangs |
| `angle`, `spacing`, `thickness`, `gap`, `sideGap` | As above, expressions |
| `toothWidth`, `toothSpacing` | The contact points |
| `foot` | Width of the foot; missing = by height, 0 = none |
| `direction` | Degrees from X the fins run along; missing = chosen per overhang |

It works on the bodies as they are at its place in the timeline and is recomputed like any step. When a
later step changes the part, the step warns that its fins are for the shape before it. No overhangs is not
an error: the step makes no body and says so, since a parameter may bring them back.

## Speed

A value that only shapes the fins must not analyse the part again. The evaluator keeps the part's mesh
and its columns per shape, and the regions per angle and pick, so spacing, thickness or a tooth only
places and builds. Typing waits for a pause like the texture fields, and the inspector says
"Updating supports…" on the line being edited.
