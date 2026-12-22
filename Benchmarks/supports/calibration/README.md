# Which fins snap off best on your printer?

Fillet's snap-off supports are tuned on sliced files. How well a fin really breaks off, only a print can tell. This one takes about an hour and 23 g: eight small ledges on one spine, each held up by fins with other settings.

## The eight ledges

This is where they are, seen from above. On the piece the back row is upside down: turn it round to read it.

```
   H 60     G 1.5     F 1.0     E 0.6
  ═══════════════ spine ═══════════════
   A 0.8    B 1.0     C 1.2     D 0.4
```

| Ledge | Changed value | Setting in the Supports step |
| --- | --- | --- |
| **A 0.8** | the standard fin | Thickness 0.8 mm |
| **B 1.0** | thicker fins | Thickness 1.0 mm |
| **C 1.2** | thicker still | Thickness 1.2 mm |
| **D 0.4** | two layers of air instead of one | Gap 0.4 mm |
| **E 0.6** | narrow teeth | Tooth width 0.6 mm |
| **F 1.0** | the standard fin again | Tooth width 1.0 mm |
| **G 1.5** | wide teeth | Tooth width 1.5 mm |
| **H 60** | a sloped ledge, 60° from upright | all standard |

Everything else is standard: thickness 0.8, tooth width 1.0, gap 0.2, a fin about every 5 mm. A and F are the same on purpose. If those two behave differently, small differences between the others mean nothing.

## Print it

1. Open `snap-off-calibration.3mf` in Bambu Studio. It may say that the file holds only geometry; that's fine. Don't split it: the fins belong to the piece.
2. Choose the A1 mini with the 0.4 mm nozzle, **0.20mm Standard**, and PLA.
3. Turn **supports off**. Leave the brim on Auto.
4. Slice. There should be no warning about floating parts.

Let the plate cool down before you take the piece off. Lift it by the spine, and note which fins stay behind on the plate.

## Snap them off

Do one ledge at a time. Start with an outer fin: push it sideways, away from the others, and back again until it lets go. Then the next one. Use small pliers where your finger doesn't fit.

Write down for each ledge:

| | A | B | C | D | E | F | G | H |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Fins that fell over or let go while printing | | | | | | | | |
| How they snap: 1 = by themselves, 3 = just right, 5 = only with pliers | | | | | | | | |
| Fins that break in two instead of at the top | | | | | | | | |
| Underside: dots only, stumps, or torn holes | | | | | | | | |
| Lines that sag between the fins | | | | | | | | |

A photo of the undersides helps too.

## What to change afterwards

Take the ledge you like best, and give its value to the Supports step of your own designs: select the step in the timeline and type it in. If something is still wrong:

| What you saw | Try |
| --- | --- |
| Fins hold too tight or tear holes | A smaller **Tooth width** (E), or a larger **Tooth spacing** |
| Still too tight, or PETG | A **Gap** of two layers (D), if D's underside looks good enough |
| Fins let go while printing | A larger **Tooth width** (G) |
| Fins fell over | A wider **Foot** |
| Fins break in two | More **Thickness** (B or C) |
| Lines sag between the fins | A smaller **Spacing** |

The gap has to be a whole number of layers. In this design it follows the parameter `layer`, so change that one if you print with other layers than 0.2 mm.

## Change the print itself

Open `snap-off-calibration.fillet` in Fillet. The steps are called after their ledge, such as “Fins C, thickness 1.2”. The numbers on the ledges are shapes in the sketch “Labels”, and don't change along.

Both files are made by `snap-off-calibration.js`:

```sh
fillet run snap-off-calibration.js -o snap-off-calibration.fillet -- snap-off-calibration.3mf
```
