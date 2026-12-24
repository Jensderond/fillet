# Fillet

Offline, parametric CAD for 3D-printable parts — native SwiftUI for iPad and Mac,
built on the OpenCascade 8 geometry kernel. Design with sketches and features on a
Fusion-style timeline, save as a normal `.fillet` file (Files / iCloud Drive), and
export 3MF for Bambu Studio.

When part of a design hangs in the air whichever way you turn it, Fillet stands thin fins under it that
you snap off after printing. The part then prints with the slicer's own supports off. For a tall, thin part
that may fall over while it prints, the same step makes braces, in a frame made to snap off by hand. More in the guide:
[Hold up overhangs and keep tall parts upright](https://fillet.jsdr.dev/guides/supports/).

![Fillet on macOS in light and dark mode: a filleted bracket in the viewport, with the browser, print check and timeline](docs/screenshots/mac-light-dark.png)

The user guide is at **[fillet.jsdr.dev](https://fillet.jsdr.dev)**.

## Install

**Mac** (Apple silicon, macOS 15 or later; Intel Macs aren't supported):

1. Download the newest `Fillet-<version>.dmg` from [Releases](https://github.com/Jensderond/fillet/releases/latest).
2. Open it and drag **Fillet** into **Applications**.
3. Open Fillet. It is signed with a Developer ID and notarized, so macOS opens it directly.

Each release lists the DMG's SHA-256 under *Checksum*; compare it with
`shasum -a 256 ~/Downloads/Fillet-<version>.dmg`.

**iPad** (iPadOS 18 or later): Fillet isn't on the App Store or TestFlight. Build it from source
(below) and run it on your iPad from Xcode. With a free Apple Account the app stops opening after
seven days; run it from Xcode again to renew it.

More in the guide: [Install Fillet](https://fillet.jsdr.dev/guides/install/).

## Build

Requirements: Xcode 27, CMake (`brew install cmake`), XcodeGen (`brew install xcodegen`).

```sh
scripts/build-occt.sh          # once: builds OpenCascade as OCCT.framework for macOS, iOS and the iOS simulator (~30 min)
swift test                     # kernel, core and viewport tests
cd App && xcodegen generate    # creates App/Fillet.xcodeproj
open Fillet.xcodeproj          # pick the Fillet scheme, a Mac or your iPad, Run
```

To run on an iPad, put your team in `App/Local.xcconfig` (gitignored): `DEVELOPMENT_TEAM = ABCDE12345`.
A team picked under *Signing & Capabilities* is lost on the next `xcodegen generate`; this one isn't.

`scripts/release.sh 0.2.0` builds the Mac release: `build/release/Fillet-0.2.0.dmg`, with the
`fillet` command inside the app (set the version in `App/project.yml` first). It signs with the
keychain's "Developer ID Application" identity (`$FILLET_SIGN_IDENTITY` overrides it), notarizes
and staples the app and the DMG with the `notarytool` keychain profile `$FILLET_NOTARY_PROFILE`
(default `fillet`), and checks both with Gatekeeper. Store the profile once with
`xcrun notarytool store-credentials fillet --apple-id <apple id> --team-id <team id>`.

### OpenCascade

Fillet uses [Open CASCADE Technology](https://github.com/Open-Cascade-SAS/OCCT) 8.0.2 under the
GNU LGPL 2.1 with the Open CASCADE exception. To keep it replaceable, `scripts/build-occt.sh` links
all of OCCT into one dynamic framework, `vendor/OCCT.xcframework` (`@rpath/OCCT.framework/OCCT`,
arm64 only, with a dSYM per platform), which the app embeds in `Contents/Frameworks` (Mac) or
`Frameworks` (iPad). The script resets `vendor/occt-src` to a clean `V8_0_2` tree and applies
Fillet's changes to OCCT from [`scripts/occt-patches`](scripts/occt-patches/README.md) before
every build. The app shows the licence texts under *Fillet ▸ Acknowledgements* (Mac) and on the
launch screen (iPad).

### Updates (Mac)

The Mac app updates itself from this repository's GitHub releases. Once a day (while *Check for
updates automatically* is on) and from *Fillet ▸ Check for Updates…*, it looks for the newest
release with a version above its own: a `v0.3.2` tag (prereleases count) with the DMG attached.
A new version shows as an orange *Update* button in the window toolbar. *Install Update* downloads
the DMG, checks it against the SHA-256 GitHub lists for the asset, checks that the app in it is
signed with Fillet's Developer ID (`FilletUpdateRequirement` in `App/project.yml`), and stages it; it
replaces the old one when Fillet quits (*Relaunch Now* quits and reopens). The swap is done by
`FilletUpdater.xpc` (`App/Updater`), which runs outside the app's sandbox. Where Fillet can't
replace itself (run from the DMG or a folder it can't write to, or macOS's App Management
refuses), the DMG opens for the usual drag to Applications. Offline, checks fail quietly.

To publish an update: run `scripts/release.sh`, then attach the DMG to a (pre)release tagged
`v<version>`. Release notes come from the release body; its *Install* and *Checksum* sections are left
out of the in-app notes. `FILLET_UPDATE_AS_VERSION=0.3.0` makes a build act as that version, to try an update.

### What's new

The first launch of a version with something new shows it once to people who used Fillet before: on the
iPad's launch screen, or on the Mac in a window next to the empty design a launch starts with. A Mac
launch that opens a design has an orange *What's New* button in the toolbar instead, and so has the
launch right after *Install Update*, which already showed the release notes. *Never show again* turns
it off for later versions too. *Help ▸ What's New* (Mac) and *More ▸ What's New* on the launch screen
(iPad) always have it, with the same switch.

A release with something new needs an entry in `Sources/FilletCore/WhatsNew/WhatsNewItem.swift`; the
comment there says what goes in it. The rules are in `WhatsNew.swift` next to it. To see the notice
before the version is bumped, start a debug build with these launch arguments (a scheme's *Arguments*,
`simctl launch`, or `launchArguments` in a docs-shot spec):

- `-whatsNewAsVersion 0.11.0` makes the notice act as that version.
- `-whatsNewSeen 0.10.1` makes it act as if this device last had that one, at every launch. Without
  it, what the device really remembers counts.

A launch with any `FILLET_…` variable (the automation, the UI tests, `scripts/docs-shot.sh`) never
shows the notice, unless `-whatsNewAsVersion` asks for it.

## Layout

| Path | What |
|---|---|
| `Sources/CFilletKernel` | C++ bridge to OpenCascade behind a small C API (`include/FilletKernel.h`) |
| `Sources/FilletKernel` | Swift wrapper: `Shape`, `SketchRegions`, `Mesh`, geometry types |
| `Sources/FilletCore` | Document model, expressions & parameters, sketch shapes & tools, persistent references, recompute engine, print analysis, 3MF/STL export |
| `Sources/FilletViewport` | Metal renderer, camera, picking, touch/Pencil/mouse input |
| `Sources/FilletAgent` | MCP server for AI agents: modelling tools, HTTP + stdio transports, headless workspace |
| `Sources/FilletScript` | JavaScript that calls the agent tools (`fillet run`, the REPL, `run_script`) |
| `Sources/fillet-cli` | The `fillet` command: scripts, REPL, single tools, skills, setup, and the MCP server over stdio |
| `App/` | The SwiftUI app (XcodeGen `project.yml`); `App/Updater` is the Mac updater's XPC service |
| `docs/design.md` | Design and architecture |
| `docs/icon/` | App icon sources (`build.sh` regenerates everything) |

## Command line

`fillet` designs without a window: people and AI agents write a short script, and Fillet's own
engine builds it into a `.fillet` file that opens in the app with every step editable. It's inside
the Mac app; set it up once:

```sh
/Applications/Fillet.app/Contents/Helpers/fillet setup
```

This links `fillet` into a folder on your PATH and installs a skill for Claude Code
(`~/.claude/skills`) and, where it's used, `~/.agents/skills`. After that an agent in any folder can
design in Fillet; there is no MCP server to add. Both point into the app, so updates need no new setup.

```js
// part.js
fillet.primitive({ name: "Base", kind: "box", dimensions: { width: 40, depth: 40, height: 6 }, at: [0, 0, 0] });
fillet.fillet({ name: "Corners", body: "Base", radius: 5, edges: { type: "line", parallel_to: [0, 0, 1] } });
for (const x of [-12, 12])
  fillet.hole({ body: "Base", preset: "m3-clearance", through_all: true, face: { extreme: "+z" }, points: [[x, 0, 6]] });
print(fillet.check_print());
fillet.render_view({ path: "part.png" });
fillet.export({ format: "3mf", path: "part.3mf" });
```

| Command | |
| --- | --- |
| `fillet run part.js -o part.fillet` | Build a new design; `-f` changes an existing one, `--live` works in the open window |
| `fillet call check_print -f part.fillet` | One tool, its answer as JSON |
| `fillet repl part.fillet` | JavaScript a line at a time; each step prints what it did, and variables stay |
| `fillet tools [name]` | The tools and their arguments (the same ones as over MCP) |
| `fillet skills [name]` | Guides for agents: scripting, picking edges, organic shapes, fits, printing, snap-off supports, failures |

A tool that refuses a step throws, with the kernel's reason, so scripts can try another size. When a
script fails, you get its line and nothing is saved. The REPL saves after every step; piped in, it stops at
the first error. `--load helpers.js` brings your own functions to both. A step's name is used once:
`replace: true` changes the step that has it in place. A step that changes nothing, such as a cut that
misses, is made with a warning. `--live` needs *Design ▸ Allow Agent
Connections*; each step then undoes like your own. Commands that change the same file wait for each
other. From a checkout, `swift build -c release --product fillet` builds `.build/release/fillet`.

The guides are the Markdown files in `Sources/FilletAgent/Skills`. The tests run every ` ```js `
example in them, so they can't fall behind the tools.

## Agents (MCP)

For agents that can't run commands, or to connect one to the app over HTTP: AI agents can design in
Fillet through its [MCP](https://modelcontextprotocol.io) server, while you watch: every step lands in the open window and undoes like your own. The tools cover the whole
modelling workflow (sketch, extrude, revolve, loft, primitives, fillet, booleans, move/scale/mirror,
parameters, colours, snap-off supports, print check, export) and `render_view` returns an image so the agent can look
at its work (`presentation: true` for a product-shot look; `target` and `size` for a close-up,
`projection: "orthographic"`, and a `section` cut that shows how parts fit inside). Agents can hide
bodies like the eye in the browser (`set_body_visibility`), or give `check_print` and `export` a
`bodies` list. A step that fails or breaks later steps
is refused with the kernel's reason instead of being added (so is a name that's taken, unless `replace` says to change that step in place), and so is one that leaves a body that
isn't a valid closed solid (a failed cut also says whether cutting the other way round works). A change that still works but makes a
later fillet, chamfer, shell or lay-flat find its edges or faces somewhere else comes back with a
warning naming that step; `edit_feature` with `edges` or `faces` points it at the right ones again,
picked on the body as it is just before that step. A fillet or chamfer that fails says which edges can't take the size and
the largest size the others take. `undo` and `redo` say exactly what they took back (a new step, an
edit, a parameter…), take an optional `expect: "Edit Hat"` guard, and never undo one of your own
changes in the app unless the agent names it. `scale_bodies` can scale along turned axes (the
inspector then shows the turn under *Axes turned about*). `hole` takes screw presets (`"preset": "m3-clearance"`;
M2–M6 clearance, counterbore, countersink, tap or heat-set insert); clearance fits add the design's `clearance`
parameter (0.2 mm to start), so setting it once fits every screw hole to your printer. `supports` stands
snap-off fins under overhangs and says, for each one, how many fins carry it or why it got none, and it
can brace a part that may tip over; `check_print` says whether anything still needs that, and
`export` leaves it all out with `supports: false` ([how the fins work](docs/snap-off-supports.md)).

Faces and edges are picked by index or by a filter that survives renumbering, such as
`{"created_by": "Join arm"}`: what that step made (here the seam the join left, ready to fillet).
Edges can also be picked as `{"chain_of": 12}` (edge 12's tangent chain, like a tap in Fillet),
`{"loop_of_face": 4}` (the face's outer boundary; `"loop": 1` for its first hole), or any filter
with `"tangent_chain": true`.

Agents get the guides here too (`get_skill`), and through the helper (Claude Desktop, headless) also
`run_script`: a whole script in one call.

**Live, in the app.** Turn on *Design ▸ Allow Agent Connections* (or the ✦ toolbar button, whose
popover shows the setup for your copy). Then connect an agent:

- **Claude Code** talks to the app over HTTP:

  ```sh
  claude mcp add --transport http fillet http://127.0.0.1:7878/mcp
  ```

- **Claude Desktop** (stdio only) uses the helper inside the app, which bridges to the running
  Fillet. *Copy Claude Desktop config* in the ✦ popover copies the entry for
  `claude_desktop_config.json` (Settings ▸ Developer ▸ Edit Config):

  ```json
  {"mcpServers":{"fillet":{"command":"/Applications/Fillet.app/Contents/Helpers/fillet-mcp","args":["--connect"]}}}
  ```

The server prefers port 7878. When that is taken (another app, or a second copy of Fillet) it
uses the first free port of 7879–7888 and remembers it for the next launch; the popover always
shows the actual address. `fillet-mcp --connect` finds the app by itself: it reads the endpoint
the Mac app writes to its Application Support folder, then looks on 127.0.0.1:7878–7888, then for
an iPad over Bonjour. `--connect http://…/mcp` connects to an exact address.
`FILLET_MCP=1` turns the server on at launch and `FILLET_MCP_PORT` forces one port (no fallback).

On iPad the server listens on the network and needs the token shown in the ✦ popover
(`--header "Authorization: Bearer …"`, or `--token` / `FILLET_MCP_TOKEN` for `fillet-mcp --connect`).

**Headless**, no window, saving to a file after every step, with the helper from the app:

```sh
claude mcp add fillet-headless -- /Applications/Fillet.app/Contents/Helpers/fillet-mcp ~/Designs/bracket.fillet
```

The helper isn't sandboxed, so it can open and save `.fillet` files anywhere. From a checkout,
`swift build -c release --product fillet-mcp` builds the same command as `.build/release/fillet-mcp`.
It is `fillet` under its old name: `fillet mcp` does the same.

The tools live in `Sources/FilletAgent` (protocol, transports, tools, headless workspace);
the app hosts them in `App/Sources/Agent`.

## End-to-end check (Mac)

A debug build can drive a full workflow (sketch → extrude → fillet → sketch on
face → pocket → parametric change → export) through the real UI code paths and
snapshot every step:

```sh
FILLET_AUTOMATION=1 build/dd/Build/Products/Debug/Fillet.app/Contents/MacOS/Fillet
# results: ~/Library/Containers/app.fillet.Fillet/Data/tmp/fillet-automation/
```

`FILLET_SCENARIO=selection` runs only the selection checks (tangent chains, loops, click and tap
rules, window and crossing boxes); `FILLET_SCENARIO=featurePattern` only the feature pattern;
`FILLET_SCENARIO=supports` only snap-off supports, `FILLET_SCENARIO=braces` only braces for a part that may tip over.
`FILLET_SCENARIO=section` runs only Section view (picking a plane, pressing and dragging the arrow
and a tilt grip as a pointer does, flip, typed values, 2D section view and Section only, Escape, off
and on); add
`FILLET_SECTION_FIXTURE=<file.step or .fillet>` to log the frame times while dragging a cut through
it (frames on screen a second, CPU and GPU time, input → screen, p50/p95, and how many scenes the
drag rebuilt; see `docs/performance.md`), then snapshot it in 2D and Section only. Every run quits when it's done; launch with `-ApplePersistenceIgnoreState YES` so windows left
by a killed run aren't restored (the script would drive one of those).
