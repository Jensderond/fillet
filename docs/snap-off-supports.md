# Snap-off supports

The **Supports** step stands thin fins under a part's overhangs. They are part of the design, so the
part prints with the slicer's own supports off, and they break off by hand afterwards.

This page says what the fins look like and why, how Fillet decides where they go, and how the step
fits the rest of the app. Numbers are for a 0.4 mm nozzle, 0.2 mm layers and PLA. "Measured" means
sliced with Bambu Studio 02.09.02.65 on the "0.20mm Standard @BBL A1M" profile, not printed.
`Benchmarks/supports/calibration` is a small print that shows how the fins really hold and break.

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
| Spacing | 8 mm, centre to centre | The overhang's first layer bridges from fin to fin: 6.6 to 7.5 mm in the air at 8 mm, 5.2 at 6 (measured). PLA bridges 10 mm without help, and every fin less saves about 0.8 g and 1.3 minutes. |
| Gap | 0.2 mm: one layer | The first layer lands on the fin without welding to it, like a slicer's top distance. Use the layer height you print with: at 0.2 mm layers a gap of 0.15 to 0.3 always gives exactly one empty layer, 0.1 can weld, 0.4 leaves two. PETG sticks harder: use two. |
| Teeth | 1 mm wide, at most 5 mm apart, the end ones 1.5 mm back from a free edge | They hold the fin and the overhang to each other. Small enough to snap, big enough to print (0.45 mm gets 37 % of its plastic, measured). Right at a free edge they can turn the slicer's lines along the fins, and they'd leave their mark where it shows. |
| Side gap | 0.4 mm | Keeps a fin's end and flanks off the walls beside it. Slicers use 0.35 mm. |
| Foot | 0.4 mm high, a sixth of the fin's height wide, 3 to 6 mm | Bed grip: 55 instead of 15 mm² per fin (measured). Once a tooth touches the part Bambu adds no brim of its own. It keeps 0.8 mm from the part and from the next foot, sideways and ahead: nearer, a squashed first layer joins them. |
| Toes | 1 mm along the fin, 0.8 to 1.7 mm across, 7 mm apart | What a fin on the part stands on instead of a foot, see *Standing on the part*. |

A fin's top and bottom keep a hair (0.0001 mm) more or less than the gap. A slicer cuts at the middle of
a layer, and the part often has a face exactly there (25.3 mm at 0.2 mm layers): without the hair the
fin's top comes out in shreds or a layer off (measured at 25.1 and 25.3 mm).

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

**Snapping off.** Outer fin first, foot outward: pull its foot away from the others until its teeth let
go, then take the next one. Tied fins come apart one tie at a time that way. The teeth are the only
contact, so what's left is a few 1 mm dots.

## Standing up while it prints

A tall fin is a loose sheet until its last layer, and the nozzle pushes it. Two rules decide whether
something may stand; everything Fillet makes meets both, and a test holds all bench parts to them.

- **Stiff enough**: the top pushes back with at least 0.15 N/mm. A sheet *L* long, *t* thick and *H* high
  does 3·E·I / H³ with I = L·t³ / 12, so 19 mm long and 30 mm high gives 0.27, and 60 mm high 0.03.
- **Held**: a knock of 0.3 N at the top asks at most 1 N/mm² of the bed at the edge of the footprint
  (moment over section modulus, in the weakest direction), or 9 N/mm² of toes on the part, a third of
  what a layer bond takes.

What doesn't meet them gets, in this order:

1. **A wider foot.** Crosses, stars and sticks get a square one, a quarter of their height wide where there
   is room; a fin shorter than that has a foot that goes on past its ends.
2. **Ties** to its neighbours: arches 2 mm high that lean on both fins at 45°, so they print without
   anything below, every 15 mm up to 9 mm below the top. The last stretch stays free, so the teeth still
   snap. Two or three fins in a group and about 12 teeth, or it doesn't come off by hand. An arch breaks at about
   8 N when the fins are pulled apart at the foot (calculated; 3 mm high took twice that). The stiffness
   counts how much the arches bend.
3. **A wall across it**, when it has no neighbour.
4. Nothing: the fin is left out, and the step says how many spots have none. The report has their places.

One exception: under a lowest point, where printing would start in the air, a fin that meets only half of a
rule still stands when nothing better fits. Without it that spot fails for certain. The step's warning names
the height: "The fin under the overhang at 107.5 mm stands on little: check that spot".

## Standing on the part

A fin with the part below it stands on toes, with arches at 45° from one to the next. The contact is the
weakest place of the whole fin: one layer high and as small as the rule above allows, then it flares out
and runs up into the fin within 3 mm, so it breaks at the surface. A fin 36 mm high and 28 long breaks
there at 1.1 N at its top and just above the toes at 2.2 N (calculated). Before the toes were made this
way it broke above them at 0.9 N, and they stayed on the part. Low fins manage with toes no wider than
themselves. No fin runs into the part: on a slope or in a bore a toe is level and touches with its highest
edge only, and only that edge counts for how well it holds.

## Where fins go

Everything works on the bodies' meshes, through *columns*: the solid and free stretches along a vertical
line, over all bodies at once. Bodies that overlap or stand inside each other, like the frog's, then
read as one solid, without a boolean.

1. **Find the overhangs.** A downward surface leaning out more than the *overhang angle* (60° from
   vertical, an A1 mini prints that without help) with free space below it. Touching ones form one
   region, whatever faces they are on. With faces picked, only what lies on them counts.
2. **Leave out what prints anyway**: a lip that reaches less than 3 mm; a ceiling the slicer bridges
   between two held sides, no farther apart than the spacing (the top of a small sideways hole); and a
   rounded underside that grows out of the bed or the part in steps smaller than a line. Also anything
   less than 1 mm above what's below it, which does need help. The step says what it left out and why.
3. **Choose a direction.** Fins must cross the lines the slicer lays, because a line along a fin has
   nothing under it.
   - *Flat ceilings* are bridged in the direction that leaves the fewest line ends in the air: Fillet
     adds up the free edges' lengths across each direction, as Bambu does, and turns the fins square
     to the winner. A shelf on one wall that is more than twice as long as it is deep gets fins that
     stick out from the wall; a short, deep one gets fins along it; a bridge gets fins across it.
   - *Slopes and arches*: fins run down the slope, across the layers' edges.
   - *Round bellies, domes and brims* slope every way: fins stand in a star, with more rays further out.
     In the middle they cross, and the cross stands by itself. A level overhang with a round outline, like
     a wheel on its hub, gets the same; a small one that hangs, like a screw boss, gets just the cross.
   - *Round and square outlines* leave as many line ends in the air whichever way the slicer goes, so
     nobody knows what it picks. There every fin has arms, small brackets to both sides about a spacing
     apart that reach just past the middle to the next fin. No line in any direction is longer than 12 mm
     then (checked every 15°).
   - A typed direction overrides all of this.
4. **Place them.** The outermost fins stand flush under the free side edges, the rest divide the space
   between, never further apart than the spacing. Along a wall the first fin stands one spacing away. A
   line that would stand on the part moves up to 2 mm aside when it then stands on the bed.
   Every *island*, a lowest point where printing would start in the air, gets a fin and a tooth right
   under it.
5. **Shape each one.** The top follows the lowest surface over the fin's whole width, less the gap. The
   bottom is the bed, or the surface below plus the gap. Where a wall comes within the side gap the fin
   stops. A very short fin is lengthened so it doesn't topple.
6. **Add ribs** where the slicer's outer walls run along the fins instead of across: at round corners, the
   ends of a belly, a strip along a wall too narrow for a fin across it. A rib sticks out from a fin like
   a shelf bracket. An edge that ends at a wall within 1.2 times the spacing needs none.
   Ribs also go under anything a fin still doesn't reach, see *What is really carried*.
7. **Steady them**, see above.
8. **Leave out what can't come out again.** A piece is moved about as it stands, leaning over by up to
   35°, until it is clear of the part or can go straight up or down. When it can't, like in a closed box,
   a pocket with a small mouth or a jar with a narrow neck, it isn't made and the step says so. Turning
   isn't tried, and an opening under 3 mm counts as closed. A fin that is only too long for the opening
   over it, like under the rim of a tray, is made in two or more.

**What is really carried.** An overhang with fins isn't carried all over. In the end Fillet measures it: a
place counts when it is within 0.75 times the spacing of a fin, a rib or an edge that holds, and the free
outline may hang for 1.3 times the spacing. What is left is in the report (`bareArea`, `bareSpots`), in the
step's warning with its area and place, and in the print check as an overhang. Layers of a slope steeper
than 25° carry each other and don't count.

**When not to use fins.** Under a figure like the frog, round all over and high above the bed, they make a
fence of fifty sticks. Bambu's own tree supports carry it with 23 g and 95 minutes, fins take 32 g and 113 minutes.
From 30 fins, more than half of the area they carry being round, the step says so.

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
instead of an overhang. What the step left out because it prints anyway doesn't count either. The app
and `check_print` give the same verdict (`EvaluatedModel.overhangVerdict`): past 60° something has to be
under it, from 45° to 60° it usually prints without.

Of an overhang that hangs free for a part only that part counts as open. The report has its area and its
worst place, not its outline, so the app marks as much of the surface as that around the place, in the
print check and in the step's panel (`OverhangPatch`).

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

A value that only shapes the fins must not analyse the part again. `SupportEngine` keeps, for the bodies
it saw last: their meshes, the columns, the overhangs per angle and pick, the cross-sections along every
line it looked at, and every piece it built. So

- a new **tooth width** reads all sections back and builds the pieces again,
- a new **spacing** makes new sections, and only builds pieces it hasn't seen: in a row of equal fins none.

The meshes are 0.015 mm off the real surface at most, a bit coarser than what is exported: half the time
and half the triangles for a difference that is nothing beside a layer. A section merges mesh corners up
to 0.5 mm apart when the heights between them run straight.

The print check keeps what it knows about each body's mesh, so after a change to the fins only theirs is
new: 45 instead of 200 ms on the frog.

`scripts/supports-speed.py` times versions of the command in turns, `fillet-bench --supports` shows the stages.
In December 2026, on a busy Mac, best of several runs in ms:

| Part | Step added | New spacing | New tooth width |
| --- | ---: | ---: | ---: |
| shelf, 14 fins | 12 | 1 | 7 |
| tall, 110 mm high, tied | 89 | 2 to 77 | 82 |
| hook | 83 | 2 to 15 | 64 |
| sphere, no fins | 75 | 0 | 0 |
| frog, 65 fins | 1450 | 490 | 465 |

Of what is left most is the kernel joining tied fins into one solid. Ties that end at the fins' sides
instead of in their middle, and are glued on, halved that.
