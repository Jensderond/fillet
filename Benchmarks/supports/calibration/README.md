# Which fins snap off best on your printer?

Fillet's snap-off supports are tuned on sliced files. How well a fin really breaks off, only a print can tell. This one takes about 64 minutes and 24 g: eight ledges on one spine, each held up by other fins.

## The eight ledges

This is where they are, seen from above. On the piece the back row is upside down: turn it round to read it.

```
   H 70     G 1.5     F 0.6     E TOE
  ═══════════════ spine ═══════════════
   A 0.8    B 1.2     C 0.4     D TIE
```

| Ledge | What is different | In the Supports step |
| --- | --- | --- |
| **A 0.8** | the standard fin, to compare the others with | all standard |
| **B 1.2** | thicker fins | Thickness 1.2 mm |
| **C 0.4** | two layers of air instead of one | Gap 0.4 mm |
| **D TIE** | fins 36 mm high, tied in pairs by small arches | all standard |
| **E TOE** | fins that stand on the piece itself, on small toes | all standard |
| **F 0.6** | narrow teeth | Tooth width 0.6 mm |
| **G 1.5** | wide teeth | Tooth width 1.5 mm |
| **H 70** | a sloped ledge, 70° from upright | all standard |

Standard is: thickness 0.8, tooth width 1.0, gap 0.2, a fin every 8 mm. D and E say most: how tied fins and toes break has only been calculated so far.

## Print it

1. Open `snap-off-calibration.3mf` in Bambu Studio. It may say that the file holds only geometry; that's fine. Don't split it: the fins belong to the piece.
2. Choose the A1 mini with the 0.4 mm nozzle, **0.20mm Standard**, and PLA.
3. Turn **supports off**. Leave the brim on Auto.
4. Slice. There should be no warning about floating parts.

Let the plate cool down before you take the piece off. Lift it by the spine, and note which fins stay behind on the plate.

## Snap them off

Do one ledge at a time, and A first. Start with an outer fin: pull its foot outward, away from the others, until its teeth let go at the top. Then the next one. Use small pliers where your finger doesn't fit.

- **D**: pull an outer fin's foot outward too. The arches to its neighbour should let go one by one, the lowest first.
- **E**: the fins have no foot to pull. Push them sideways just above their toes. They should break at both ends and leave dots above and below.

Write down for each ledge:

| | A | B | C | D | E | F | G | H |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Fins that fell over or let go while printing | | | | | | | | |
| How they snap: 1 = by themselves, 3 = just right, 5 = only with pliers | | | | | | | | |
| Fins that break in two instead of at the top | | | | | | | | |
| Stumps of toes left on the piece | – | – | – | – | | – | – | – |
| Underside: dots only, stumps, or torn holes | | | | | | | | |
| Lines that sag between the fins | | | | | | | | |

A photo of the undersides helps too.

## What to change afterwards

Take the ledge you like best, and give its value to the Supports step of your own designs: select the step in the timeline and type it in. If something is still wrong:

| What you saw | Try |
| --- | --- |
| Fins hold too tight or tear holes | A smaller **Tooth width** (F), or a larger **Tooth spacing** |
| Still too tight, or PETG | A **Gap** of two layers (C), if C's underside looks good enough |
| Fins let go while printing | A larger **Tooth width** (G) |
| Fins fell over | A wider **Foot** |
| Fins break in two | More **Thickness** (B) |
| Tied fins (D) don't come apart, or toes (E) stay behind | Nothing in the step changes that. Keep the piece: Fillet's own numbers need changing. |
| Lines sag between the fins | A smaller **Spacing** |

The gap has to be a whole number of layers. In this design it follows the parameter `layer`, so change that one if you print with other layers than 0.2 mm.

## Change the print itself

Open `snap-off-calibration.fillet` in Fillet. The steps are called after their ledge, such as “Fins B, thickness 1.2”. The numbers on the ledges are shapes in the “Label” sketches, and don't change along.

`snap-off-calibration.js` makes both files. After a change to it, or to how Fillet makes fins, run:

```sh
Benchmarks/supports/calibration/make.sh
```

It makes the files again, slices them, and checks every ledge in the G-code: all teeth are there, the slicer's lines cross the fins, nothing starts in the air, and Bambu Studio doesn't warn. It also puts the new minutes and grams at the top of this page.
