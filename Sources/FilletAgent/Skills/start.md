---
name: start
description: Start here. Design 3D-printable parts with the fillet command, headless or live in the app, by script.
---

# Design with Fillet

Fillet is parametric CAD for 3D-printable parts. The `fillet` command runs its real engine. You don't need an MCP server, and for files you don't need the app open.

If `fillet` isn't found, call it by its full path: `{{fillet}}`

## Work this way

1. Write the part as a script, `part.js`. A script is easy to change and run again.
2. Run it: `fillet run part.js -o part.fillet`
3. Look at the picture it wrote, and read the print check.
4. Change the script and run it again until the part is right.

```js
// part.js: a wall bracket with two screw holes
const width = 40, thickness = 5;

fillet.set_parameter({ name: "width", expression: width });
fillet.create_sketch({ name: "Profile", plane: "xz", shapes: [
  { type: "polyline", closed: true, vertices: [
    [0, 0], [50, 0], [50, thickness], [thickness, thickness], [thickness, 45], [0, 45]] }] });
fillet.extrude({ name: "Bracket", sketch: "Profile", distance: "width", symmetric: true });
fillet.fillet({ name: "Inner corner", body: "Bracket", radius: 8,
  edges: { type: "line", near: [thickness, 0, thickness], limit: 1 } });
fillet.hole({ name: "Screws", body: "Bracket", preset: "m4-clearance", through_all: true,
  face: { type: "plane", near: [35, 0, thickness], normal: [0, 0, 1], limit: 1 },
  points: [-12, 12].map(y => [35, y, thickness]) });

print(fillet.check_print());
print(fillet.render_view({ path: "part.png" }).path);
```

Then open `part.png` and look at it. A script that ran isn't yet a part that is right.

## Commands

| Command | What it does |
| --- | --- |
| `fillet run part.js -o part.fillet` | Builds from nothing and saves when the script finishes. Replaces the file. |
| `fillet run change.js -f part.fillet` | Changes an existing design. |
| `fillet run part.js --live` | Builds in the open Fillet window while the user watches. |
| `fillet run - -o part.fillet` | Reads the script from standard input (a heredoc). |
| `fillet run part.js -o big.fillet -- 80` | Passes `80` to the script as `args[0]` (a string). |
| `fillet call check_print -f part.fillet` | Runs one tool on a file. |
| `fillet repl part.fillet` | A session that prints what each step did. See below. |
| `fillet tools` | Lists the tools. `fillet tools hole` shows every argument of one. |
| `fillet skills` | Lists guides like this one. `fillet skills fixing-failures` prints one. |

When a script fails, you get its line and the reason, and nothing is saved.

## In a script

- Every tool is `fillet.<name>({ … })`. Look the arguments up with `fillet tools <name>` instead of guessing them.
- Calls return values straight away; don't use `await`. A refused step throws, and the design stays as it was, so `try` and `catch` work for finding the largest fillet that fits.
- `print(…)` writes to standard output. `args` holds the words after `--`.
- `render_view` writes a PNG and returns its `path`. `export` takes `format` (`3mf`, `stl`, `step`) and `path`.
- Warnings, such as a cut that misses the body, go to standard error. Read them: the step was made, but did nothing.
- Use `fillet.set_parameter` and expressions (`"width / 2 + 3"`) for sizes the user will want to change in the app. Use JavaScript variables for the rest.

## Step by step in the REPL

Use the REPL to try things out or to change a few steps, and a script for a part you'll build again. It saves after every step, so several short sessions on one file work as well as a long one:

```sh
fillet repl part.fillet <<'EOF'
fillet.primitive({ name: "Base", kind: "box", dimensions: { width: 40, depth: 40, height: 6 }, at: [0, 0, 0] })
for (const x of [-12, 12]) fillet.hole({ name: "Hole " + x, body: "Base", diameter: 4, through_all: true, face: { extreme: "+z" }, points: [[x, 0, 6]] })
EOF
```

Each step prints one line, also inside a loop:

```text
✓ Base  new body  9,600 mm³  40 × 40 × 6 mm
✓ Hole -12  hole → Base  −75.4 mm³  40 × 40 × 6 mm
✓ Hole 12  hole → Base  −75.4 mm³  40 × 40 × 6 mm
```

- A line that starts with `!` has a warning under it, such as a join that added nothing. `±0 mm³` where you expected a change means the step missed.
- `print(…)` around a step shows its full answer.
- Piped input stops at the first error and names its line. The steps before it are kept, so continue from there.
- Variables and functions are gone after a session. Keep the ones you use often in a file and add `--load helpers.js`.

## File or live

- Work on a file unless the user wants to watch or already has the design open.
- `--live` needs Fillet open with **Design ▸ Allow Agent Connections** on. It works in the front window: call `fillet.new_design({ name: "Bracket" })` first unless you should change what is open there.
- Live, each step is one undo step for the user, and steps made before a failure stay.
- Don't change a file with `-f` while it's open in Fillet. Use `--live` for that design.

## Before you hand it over

- `check_print` says `watertight: true` and `fits_on_bed: true`.
- Nothing hangs in the air: turn the part, add a chamfer, or stand fins under what's left. `fillet skills supports` shows how.
- Every parameter still works when you change it a little both ways. `fillet skills modeling` shows how to build for that.
- You looked at a render from at least two sides, and at a `section` cut if parts fit together.
- You exported what the user needs: `fillet.export({ format: "3mf", path: "part.3mf" })`.
- You told the user where the `.fillet` file is. It opens in Fillet with every step editable.
