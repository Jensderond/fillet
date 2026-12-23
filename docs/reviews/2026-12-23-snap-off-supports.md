# Snap-off supports: report of the night (2026-12-23)

Fillet has a new step, **Supports**. It stands thin fins under a part's overhangs, as part of the
design. They carry the overhang while it prints with Bambu's own supports off, and you snap them off
by hand. It works on iPad and Mac, for agents, in the `fillet` command and in the REPL.

**Nothing has been printed yet.** Every number here comes from sliced files or calculations. How well
the fins snap off, and what they leave behind, only a print can tell.

![The test parts with their fins, seen from below, after the last round](2026-12-23-snap-off-supports/round-r3-parts.jpg)

## Try this first

**On the printer**

1. `Benchmarks/supports/calibration/snap-off-calibration.3mf`: eight labelled ledges, each
   held up by other fins. About 1 h 9 min and 25 g. Bambu's supports off, 0.2 mm layers, PLA. The
   `README.md` beside it says what to look for in each and which value to change after that.

   ![The calibration print](2026-12-23-snap-off-supports/calibration.jpg)

2. Then a real part with a straight ledge or a bridge. Leave figures to Bambu's tree supports.

**On the iPad**

1. Open a part with an overhang, look at the Print check and tap **Add supports**.
2. Tap a fin: its overhang is dropped. Switch it on again in the list.
3. Change **Spacing** on something heavy and orbit while it computes: does it stay smooth?
4. Type a value with the on-screen keyboard, also a wrong one (50 for the spacing).
5. Cut a hole through a held-up face afterwards, and look at what the Print check says.

**In Bambu Studio's window**: open the calibration file and one of your own exports. I only used Bambu's command line. That check is still open.

## What was built

- **The fins**: 0.8 mm thick, 8 mm apart, one layer below the overhang, touching it with 1 mm teeth. They
  cross the lines the slicer lays, follow slopes and arches, stand in a star under round shapes, and
  stand on the part where the bed isn't below. Tall ones are tied in twos and threes. Why each number is
  what it is: [docs/snap-off-supports.md](../snap-off-supports.md).
- **The app**: the step in the tool strip, the Design menu (**U**), the Print check and on a picked
  underside. A panel that says what it did and what still hangs, with a switch per overhang.
- **Export** with or without the fins. The part's own shape never changes: they are a body of their own.
- **Agents**: the tool `supports`, `check_print` with the same verdict as the app, a guide
  (`fillet skills supports`), and all of it in scripts and the REPL.
- **Documentation**: a guide page on the site with links from the others, and the README.
- **What's New**: people who already used Fillet see once what a new version brings, when they open it.
  It closes with one tap and has *Never show again*. More [below](#whats-new).

## Three rounds

Each round built, sliced and measured the test parts, and let a critic judge the result without knowing
how it was made. The first two critics were one agent; the third was new and brought its own parts.

| | First version | Round 1 | Round 2 | Round 3 |
| --- | --- | --- | --- | --- |
| Bambu warns, of 17 parts (11 without fins) | 1 | 0 | 0 | 0, also of the 4 added |
| The critic would print | 9 | 13 | 15 | not judged again |
| Shelf: extra weight and time | 13.8 g, 24 min | 10.8 g, 18 min | 10.8 g, 18 min | 10.8 g, 19 min |
| Tall arm (110 mm) | 21.0 g, 25 min | 10.7 g, 10 min | 10.6 g, 10 min | 10.6 g, 11 min |
| Frog | 44.7 g, 150 min | 30.8 g, 128 min | 29.0 g, 121 min | 32.4 g, 115 min |

**The first version** put the fins in the right direction from the start: across the lines the slicer lays.
But they were loose sheets, some without a foot.

![The test parts after the first version](2026-12-23-snap-off-supports/round-v1-parts.jpg)
![The shelf's first layer from above: the lines (red) cross the fins (grey) and their teeth (blue)](2026-12-23-snap-off-supports/lines-over-fins.jpg)
![The step on the iPad with the first real fins](2026-12-23-snap-off-supports/ipad-round-1.jpg)

**Round 1: make them stand.** The first critic calculated that a 110 mm fin would bend 2 cm under the
nozzle's drag. Now every piece has to be stiff enough, and weak neighbours are tied with small arches.

![The tall part in the first version, round 1 and round 2](2026-12-23-snap-off-supports/tall-by-round.jpg)

**Round 2: make them hold and come off.** Thin posts got real feet. Fins that stand on the part used to
break above their contact and leave lumps; now the contact is the weakest place. A separate critic used
the app for 25 runs and found that it contradicted itself about what needs supports, and that a wrong
value silently became another one. Both are fixed.

![The hook in the first version, round 1 and round 2](2026-12-23-snap-off-supports/hook-by-round.jpg)
![Tapping a fin drops the overhang it holds](2026-12-23-snap-off-supports/ipad-round-2-picking.jpg)
![The frog's hat brim, shown from below](2026-12-23-snap-off-supports/ipad-round-2-frog.jpg)

**Round 3: be honest.** The new critic's thumb wheel, box with a lip and lid with bosses broke the fins,
and the step said all was well. On a round disc the slicer's lines ran almost along the fins. Discs now
get a star, lips are held on every side, bosses get a cross, and whatever still hangs is measured and
shown.

![Under a disc the lines (red) ran along the fins](2026-12-23-snap-off-supports/disc-before.jpg)
![The same disc after round 3](2026-12-23-snap-off-supports/disc-after.jpg)
![The panel says what still hangs, and shows it in red](2026-12-23-snap-off-supports/ipad-round-3-still-hangs.jpg)

## Checked

- **The part isn't touched.** Its shape is the very same object before and after. The shared volume of
  part and fins is 0 on every test part except the frog, which is checked on its mesh. Moved up by
  0.1 mm, the shelf's fins share 5.6 mm³ with it: exactly its 70 teeth of 1 × 0.8 × 0.1 mm.
- **The lines cross the fins.** The longest line without a fin under it went from 100 to 6.9 mm on the
  shelf and from 56 to 7.6 mm on the bridge.
- **Speed.** What a change waits for while you edit, final version, median, on a very busy Mac:

  | Part | Step added | New spacing | New tooth width |
  | --- | ---: | ---: | ---: |
  | shelf | 19 ms | 4 ms | 14 ms |
  | tall (tied fins) | 128 ms | 95 ms | 125 ms |
  | hook | 88 ms | 29 ms | 65 ms |
  | sphere | 111 ms | 1 ms | 1 ms |
  | frog | 2.3 s | 0.9 s | 0.9 s |

  Against the first version, measured in turns through the whole `fillet` command (best of 3, step added /
  spacing / tooth): the frog went from 3.8 / 1.5 / 1.5 s to 2.4 / 1.2 / 1.2 s, the shelf from 104 / 92 /
  114 to 76 / 53 / 69 ms. **Slower than at first**: tall (76 / 61 / 59 to 217 / 85 / 209 ms) and hook's
  tooth change (90 to 287 ms). Tying fins together costs time, and round 1 was slower than the first
  version nearly everywhere. My aim of half a second on the frog isn't reached at this load.
- **File size**: the step adds about 0.5 kB to a `.fillet` file, and 2 to 33 kB to a `.3mf`. On the frog
  that is 209 kB on 9.3 MB.
- **Tests**: 754, there were 626. All pass except
  `movesOnWhenThePortIsTaken`, about the agent server's port. That isn't from this work: run in turns this
  morning it failed 6 of 6 times both here and at the commit this started from; during the night it passed
  most of the time. It restarts a server at once and the port isn't free yet. `findsTheAppForTheBridge`
  beside it fails now and then too.
- **Apps**: the iPad and the Mac app build. On the iPad simulator the script for supports passes (86 checks),
  so does the app's full end-to-end script (194), and a run through the real document window works. The
  Mac app was built but never opened.

## Still weak

- **Never printed.** Snap-off forces, ties and toes are calculated.
- **Round figures.** The frog needs about fifty fins and more plastic than Bambu's trees (23 g, 95 min).
  The step says so itself.
- **Some longer lines remain** that the step counts as held: 19 mm on rounded-belly (a wall that hangs only
  0.4 mm out), 16 on side-holes (its 8 mm hole, left alone on purpose), 15 on boss-lid (a 1.5 mm strip beside
  a boss), 14 on tall (narrow strips beside a wall) and 13 under the frog's chin.
- **A window in a thin wall** gets no fin over it. The step says so.
- **The gap must match your layer height**, and Fillet doesn't know that height. The panel explains it.
- **Textures** on a held-up face can reach the fins. The step warns.

## What's New

![What's New on the iPad's launch screen](2026-12-23-snap-off-supports/whats-new-ipad.jpg)
![What's New on the Mac, light and dark](2026-12-23-snap-off-supports/whats-new-mac.jpg)

- **Who sees it**: people who used an earlier version, once, with everything new since theirs. A fresh
  install doesn't. It appears on the iPad's launch screen, or in its own window beside the Mac's empty
  design, never over work.
- **Never show again** counts however you close it. You reopen the notice, and turn it back on, under
  **More ▸ What's New** on the iPad and **Help ▸ What's New** on the Mac.
- **After an update through the Mac's updater**, which already shows the release notes, only a toolbar
  button points to it.
- **It belongs to 0.11.0**, so today's version doesn't show it. To see it in a debug build, start it with
  `-whatsNewAsVersion 0.11.0 -whatsNewSeen 0.10.1`.
- A next release only adds an entry to `Sources/FilletCore/WhatsNew/WhatsNewItem.swift`.
- **Known limits**: with an iPad keyboard, Escape and Return don't close it. A Mac that never checked for
  updates misses this first notice. On the iPad, *Acknowledgements* moved into the same **More** menu.

## For you to decide

1. **Publish the site before 0.11.0.** The notice, the README and the guide link to
   `fillet.jsdr.dev/guides/supports/`, which doesn't exist until then. The guide's links to the calibration
   print work once this branch is on `master`.
2. **A line for `CLAUDE.md`**, under Releasing. I didn't add it, since that file steers every agent:
   > A release with something new needs an entry in `Sources/FilletCore/WhatsNew/WhatsNewItem.swift` with
   > its version, and its guide page online before you publish.
3. **After the calibration print**: which tooth width and gap become the default.

## Found on the way, not part of this

- Extruding two or more sketch regions at once fills their holes (two 10 mm squares with 6 mm holes give
  200 mm³ instead of 128). It was there before tonight. I left it alone.
- A script can lock up while a tool is working, because its JavaScript runs on the main thread. It hung a
  test twice. Also from before.
- Fixed, because it blocked the work: the app crashed when the iPad turned while a design was opening, and
  the docs screenshots didn't work on iOS 27.
