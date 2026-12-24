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
     In the middle they cross, and the cross stands by itself. Around a stem they don't: there they are one piece
     only where ties or feet join them. A level overhang with a round outline, like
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

## Braces

Fins hold up what hangs. A part that would fall over needs something else: upright plates against its sides,
tied together by rails on the bed. They are part of the same step, because they stand on the same bed, must
keep clear of the fins and come off the same way.

### When a part tips

`Stance` and `StandingPart` follow the print from the bed up, a millimetre at a time, and judge every piece that
stands by itself at that height. The legs of an arch are loose posts until they meet at the top, however firm the
finished arch is. The model is PrusaSlicer's for finding what comes loose, with its numbers for PLA:

- **What holds**: the bed's grip, 0.02 N/mm² at the edge of the footprint, times the section modulus of the
  cross-section 0.1 mm above the bed in its weakest direction, and the weight.
- **What tips**: the nozzle catching on the top layer with 10 gram-force, the bed throwing the plastic about at
  6 m/s², and the weight where its middle lies to the side it falls to. The plastic is 0.87 mm along every
  surface and 15 % of what is left.

`hold` is the first divided by the second, the least at any height from 15 mm up. What that means depends on how high
it is by then, because something low hardly sways and people print pins, standoffs and brackets that hold no more
every day:

| Loose up to | hold below 0.7 | 0.7 to 1 |
| --- | --- | --- |
| 40 mm or higher | **likely to tip**: `automatic` braces it | may tip: the print check says so |
| 30 to 40 mm | may tip | nothing |
| below 30 mm | nothing | nothing |

Thin plates, rods and tall letters come out at 0.1 to 0.7, a wall 6 mm thick and 70 high at 1.07, a 20 mm cube at 8.7
(all calculated). The order can be trusted, the scale less: the constants are careful guesses, and the limits come from
parts that are known to fall or to print. A brim isn't counted, since Fillet can't see how the slicer is set.
`StanceTests` compares common shapes with a separate calculation of the same model.

**Fins hold too.** From the height of the first tooth that touches it, a part stands on the feet of those fins as well.
Until that tooth it has to stand by itself: a tall loose leg under a high ceiling still counts, and so does a wall whose
fins only pass close over a lip at its foot. A part that is likely to tip by itself only goes without braces when it holds
at least 2 times with its fins, at its worst moment. The wall hook in the guide goes from 0.5 to 3.1, with a first tooth
at 20 mm (calculated), and the report says `heldByFins`. Below 2 it gets braces, and without them the step and the print
check say that it may tip. The margin is there because teeth count as full welds and how far thin fins bend isn't counted.

This goes for the step's own fins, for those of an earlier step and in the print check, as long as they are printed along
and what they hold is as it was. What stands on fins alone isn't judged: those are made to hold that.

**A bed that stays still.** The beds of the A1 mini, A1 and Prusa MK4 go back and forth, and Fillet takes that for a custom
printer too. Those of the P1P, P1S, X1 Carbon, X1E, H2D and Core One only go up and down (`PrinterPreset.bedMoves`).
There the 6 m/s² isn't counted. A plate 3 mm thick and 60 high then holds 0.52 instead of 0.37, a wall 5 thick and 70
high 1.24 instead of 0.77 (calculated). The rest is a choice: what is likely to tip on a bed that moves is called "may
tip" here, whatever its number, and `automatic` makes no braces (`stillBed` in the report). What may tip there still
may here only when its own number says so. The reason for it is that everything we know of parts that fell, and the one
frame that held, comes from printers whose bed moves. **Nobody has tested a part or a brace on a bed that stays still**,
so Fillet doesn't say that it stands by itself. Braces that someone turns on are the same ones on every printer; only the
number beside them doesn't count the shaking.

What stands on a point or a sharp edge holds nothing at all, so it is likely to tip as soon as it is 40 mm high. Braces
keep it upright, but its first layers are too thin to print: Bambu finds a "floating region" there (measured on a point of
0.2 mm), and the step says to cut a little off.

Every part is judged for its own height, and weighed with its own infill, whatever else is on the bed.

**What it doesn't see**: a thin stem on a good foot. A rod of 4 mm, 100 high, on a foot of 24 mm holds 2.6 times and
won't come loose, but it sways 2 mm under the same push (calculated), and may well fail for that. `on` gives it a good
frame when nothing else in the step may tip. It takes the part as rigid. A tall slim part can swing on a bed that moves back and forth, and a nozzle that hits a
curled edge pushes much harder; neither is counted.

This is a stricter rule than the one for fins above, which are low, stand in tied groups and are held by their
teeth in the end. The two numbers aren't meant to be compared.

### The brace

```
            ██          ◂ 2 mm wide at the top, 57 % of the part's height up
     part  ▐███         ◂ tooth: 1 mm high, as wide as the plate, one every 8 mm
      ██   ▐ ███
      ██    █████       ◂ 0.3 mm beside the part, 1.6 mm thick
      ██   ▐███████
      ██    ████████
      ██     ███▓█████▓ ◂ rails, 4 mm high outside and 6 through the plates
     ═════════════════════
           ▴ 0.8 mm for the first millimetre
```

| What | Size | Why |
| --- | --- | --- |
| Plate | 1.6 mm thick, 57 % of the part's height, a foot 57 % of its own height deep | A hand-made frame with these sizes held a tall, thin part in one print, and its teeth let go easily. Nothing is made weaker than that without a reason here. |
| Gap | 0.3 mm | The same frame. |
| Gap at the bed | 0.8 mm up to 1 mm high, then back to 0.3 at 45° | Wider than that frame's 0.3: a squashed first layer bulges into that. It costs no hold (calculated). |
| Teeth | As wide as the plate, 1 mm high, 0.05 mm into the part; the first 6 mm up, the last 2 mm below the top, at most 8 mm apart | The same frame, whose teeth went 0.1 mm in and let go easily. Every tooth that touches is a full weld: part and plate are one outline in all its layers, whether it goes 0.02 or 0.2 mm in (measured). On a side that is turned a bit it goes up to 0.2 mm in, so all of its width touches; turned more than 7° part of it does. Smaller ones, 0.8 by 0.6, hold the part as stiffly and leave a third of the mark (calculated), but nobody printed those. A part under 7 mm both ways, like a thin rod or leg, gets them, since the big ones could break it first, and so does a wall under 3 mm. There the teeth on both sides stand half a step apart in height: opposite each other they cut a wall of 0.8 mm in two (measured). |
| Rails | 1.6 mm wide, 4 high around the outside, 6 through a row of plates, a third of the way from the part to the outer one | The same frame. The inner one is half of the stiffness along the part, where the plates only bend over their 1.6 mm (2.1 against 1.0 N/mm; calculated). Half-way, where it stood first, a plate twists more between it and its teeth: on a part with three legs, 6 mm further out cost each of them 15 to 25 % (calculated). It still goes half-way where a hub, a foot or a fin is in the way. The outer one is 3 mm wide where the foot can't be deep enough. |
| Necks | 0.8 mm wide, 1 high and 1 long, in the middle of both ends, with 4 mm behind the rail for a finger | That frame was one closed ring, which is hard to get off around a part. Ours comes apart at the necks: one breaks at about 2 N when someone pushes the middle of an end rail sideways, long before a tooth or anything of the part does (calculated). The hold is calculated without counting on them. |

**By construction every side of the frame goes straight out.** A brace's inner edge stays outside everything of the
part in its strip, at every height, all the way out. So whatever steps, leans or curves the part has, nothing of the
frame is behind any of it, and nothing goes through a hole. The rails run outside everything that is low, and none
stands behind a fin. The tests move every piece out a
millimetre at a time past the part, the other pieces and the fins. Another part that stands beside it comes off the
bed with the rest and is out of the way by then.

Where the part steps back, like above a hub, the edge follows at 45° at most and needs nothing below it. Teeth only
stand where the plate faces the surface squarely, within 37°.

**Taking it off.** The frame first, then the fins. All forces are calculated, and can be off by half:

1. Push the middle of each end rail outwards until its neck snaps, at about 2 N.
2. Push each brace sideways, along the part, near its top. Its teeth let go one by one from the top down at 14 to 19 N,
   within 1 or 2 mm. How many braces there are makes no difference. So Fillet keeps 2.5 mm free on both sides of the
   upper half of every plate from fins and other bodies, and on one side at least from the part itself, where there is a
   choice.
3. Lift each side of the frame away from the part.

Pulling a side straight off takes ten times as much, because the teeth of a whole row have to go at once, and that can
break a thin part.

### Where they go

1. **Which way**: square to a long side of the part's outline as a whole, seen from above, where it has sides to lean
   on. So a fluted panel is braced square to the panel and not to its flutes. A plate with a boss in the middle leans as
   a whole, but it has one flat side to go by. Along the bed's X and Y when it hardly
   matters, like for a round part. When that gives nothing, one side only or less than the aim, Fillet tries square to
   it, the bed's axes and the diagonals, and keeps what holds best. The fins under a
   figure's arms stand on both sides of it, so its braces go to its front and back.
2. **Pairs** opposite each other: one at every loose piece that holds less than 1, one 5 mm in from each end, and
   more between them where they are over 35 mm apart. On a side under 15 mm long one pair is enough. A place counts
   where a brace gets nearly as high as it can and has teeth all the way up: a leg that leans is held where the plate
   stays on it from the bed to its top. A leg with one free side gets one brace there, and its opposite stands against
   the rest of the part. When all of that is within 15 mm, a lower brace further on is better than none.
3. **How deep**: 57 % of their height, deeper when something still holds less than 3 times over, shallower (down to
   15 %) where another part or the fins are in the way, or everything together gets bigger than the bed.
4. **Slim both ways**: when two sides aren't enough, or their braces stand within 15 mm of each other, braces on all
   four. The frame then comes off in four pieces. A plate of one side never stands in the way of another side's. A post
   without opposite sides, like a triangular one, gets a brace against each of its sides.
5. **One side only** when the other has no room. The teeth then have to hold the part back. The report has why there are
   none on the other side.
6. **Less than the aim** when there is no room for more, like for a high leg with fins on three sides. Braces that hold
   less than 3 times are made all the same, and the step says so.
   A frame that hardly helps isn't made: when the part stays likely to tip with it, or holds less than 1 and not twice
   what it did. The step then says what is in the way, like the fins all round a loose leg, or that the foot is too
   small, like that of a ball on a thin stem.
7. **No room around the ends**: next to another part, or on a part as wide as the bed, the rails around the ends are
   left out. Each side then holds together by itself, and all of them by the part. A single plate stands on a rail of its
   own, a bit longer than its foot is deep.
8. **Parts close together**, like letters in a row: where the frames of two parts would meet they get what holds best, one
   each or one for all, with a pair at each part. Four letters 70 mm high and 6 mm apart hold 3.2 times in one frame
   (calculated). Three things count for half here: braces on one side of a part, single plates that no rail ties to
   another, and frames that stand around each other.
9. **Firm neighbours**: a slim part between firm ones, like the I in a word, may have no room for a good frame of its own.
   Then its neighbours share one with it, and get plates too, so the frame stays in one piece.

A **texture** is added to the mesh at the very end, wherever it is in the timeline. Plates keep their gap from the
highest of it, and the teeth reach through to the lowest, so each of them touches in a hollow as well. How far it goes out
and in is looked up in the pattern itself. From 0.6 mm out or past 1 mm in that is too far for a tooth; the part then gets
no braces, and the step says why.

**What it holds with braces.** The teeth are full welds, so all of a part and every side of the frame with teeth on it
count as one, once the part's pieces have met. Below its first tooth a piece still stands alone. A piece that is still
loose, like a leg of an arch or one of several letters in a frame, only has its own plates. It holds the least of:

- **Falling the way its plates stand**: its own foot, those of its plates and 8 mm of rail on both sides of each, as one
  stiff foot on the bed.
- **Falling square to them**, when they are all in one row: its own foot, and what the plates push back by bending over
  their 1.6 mm when its top has moved a millimetre. PLA across its layers counts for 2400 N/mm² there. A slim part alone
  in its frame turns on a single pair like that too.

The aim is 3 for all of them. The arch in the tests goes from 0.4 to 4.6 (calculated). The tests measure the same on the
finished solids, for every loose piece, and the report may not say more than that.

Why not the whole frame: rails of 4 to 6 mm high bend, and the bed near the loaded plates lets go first. Counted as one
block with its frame that arch would hold 20.9. A separate model of part and frame, as thousands of elastic bricks on a
bed that lets go at 0.02 N/mm², gives 5.5 for the legs of an arch much like it, and 4.0 for a gate for which this rule says
4.2 (all calculated). A hand-made frame with these sizes held a tall, thin part in one print, and its teeth let go easily.
By this rule Fillet's frames aren't weaker for each leg than that one. The aim of 3 stays a judgement.

The rule is known to be on the high side for legs that meet below 40 mm, whose low plates are so stiff that the bed gives
way first (24 where the bricks say 8), a bit for the narrow leg of an uneven pair falling the way its plates stand, and for
a table's leg whose own foot has already let go (2.9 against 1.9). How springy the bed's grip is, is a guess: it moves the
numbers for falling along the frame by a factor of about 2.

**Nobody has printed these braces yet.** How hard they snap off and what marks they leave isn't known.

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

A part that may fall over is in the check too (`EvaluatedModel.tipVerdict`): how firmly it stands at its worst
moment, and the step whose braces or fins hold it, as long as they are printed along and fit the part as it is now.
`EvaluatedModel.remedy` has the way out for both: switch braces on in the step that looks after the part, show the
ones that are hidden, say why a step can't, or add one. A step that can't is a dead end by itself, so every reason has
a way out that Fillet can start (`TipRemedy.WayOut`): move the parts apart, a shallower texture, fewer fins, lay it down.
A brim is the slicer's and comes last. After such a change the step comes too early in the timeline, and the way out is
to put it behind the change (`refit`). In the app *Show* turns the view beside the part and draws a
ghost of what would fall, one leg when it is a leg (`FallingPart`).

The step's panel shows how firmly a part stands by itself, with its fins and with braces as bars, on a scale where every
step is twice as firm and the mark in the middle is a hold of 1 (`StandingMeter`). It never shows the number: its order
can be trusted, its size can't. For the same reason nothing says that a part stays up: with braces it *should* hold,
in the panel, in the print check and in `check_print`, until somebody has printed them.

Another printer can take automatic braces away or bring them (`DesignSession.choosePrinter`). A message says so, with
*Keep braces*, which turns them on in the same undo step as the switch. The step and the print check give the reason too.

How braces come off is said twice: in the step's panel, and in the print check under *Taking off*, for whoever comes back
with the print in hand (`BracesOff`). Both say what not to do, a straight pull, as that is what everybody tries first.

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
| `braces` | `automatic` (a new step): for parts that are likely to tip, on a printer whose bed moves back and forth; `on`: for every part that may tip, on any printer, and for all of them when none may; `off`. Missing = off: a design from before there were braces must not change |
| `braceHeight` | How high braces reach, 10 mm at least and no higher than the part; missing = 57 % of the part's height. The report has both what was typed and what they reach |
| `braceSpacing` | From pair to pair at most; missing = 35 mm |

It works on the bodies as they are at its place in the timeline and is recomputed like any step. When a
later step changes the part, the step warns that its fins are for the shape before it. No overhangs is not
an error: the step makes no body and says so, since a parameter may bring them back. When Fillet can't build the
fins it planned, a step with braces keeps those and says so; one without any fails.

Hidden bodies aren't printed or exported, so a step passes them by, unless it names them or everything is hidden.
Showing or hiding a body recomputes the steps after it, and nothing else. Braces also depend on the size of the bed
and on whether it moves, so another printer recomputes a step that has them.

With faces picked, the report says what became of each: too steep to need fins (`steep`), left out for a reason, or
held by an earlier step's fins already (`LeftOut.held`).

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
