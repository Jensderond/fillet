#!/usr/bin/env python3
"""One round of the supports benchmark: every part with and without fins and braces, sliced and measured.

    scripts/supports-bench.py [PART …] [--round NAME] [--no-build] [--no-timing]
                              [--support-check scripts/support-check.py]

The parts are Benchmarks/supports/*.js. Each is built twice with `fillet run`, plain and with the
Supports step at its defaults, exported as 3MF, sliced with Bambu Studio for an A1 mini
(scripts/slice-check.sh, one at a time), checked for what hangs in the air (scripts/support-check.py)
and rendered. Naming parts does only those; in a round that exists already the others keep their rows.

Everything goes to build/fins/<round> (default: the date and time):

  results.md     one table, and under it what the step and the slicer said
  results.json   the same with more digits, and the measures the table leaves out
  index.png      every part in a grid: from below, or from above when it only has braces (needs ImageMagick)
  <part>/        plain.fillet, fins.fillet, the 3MFs, plain-below.png, fins-below.png, -above, -front, -right,
                 -section (through the largest fin or brace) and -teeth (its top, close up),
                 slice-plain/ and slice-fins/ with the G-code, log.txt with every command's output

In the table "a → b" is without → with fins. Run, span and reach are support-check.py's worst layer,
where a one-layer gap counts as carried: the longest stretch along a line with nothing under it, the
same up to where the line turns, and how far the material sticks out from what is carried. Holds is
how many times over the least firm part holds the bed, by itself → with its braces (calculated). Recompute
is the best of 3 cold recomputes of the whole design (fillet-bench), the step itself the median.
Exit status: 0 = every part was built and sliced (whatever the slicer warns about), 1 = not, 2 = usage.
"""
import argparse
import datetime
import glob
import json
import os
import re
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PARTS = os.path.join(ROOT, "Benchmarks", "supports")
# Parts that start from a design instead of from nothing.
STARTS = {"frog": os.path.join(ROOT, "Benchmarks", "frog-wizard.fillet")}
FONT = "/System/Library/Fonts/Helvetica.ttc"   # montage finds none by itself on a Mac
SIDES = ("plain", "fins")

# Exports, renders and describes the design; prints one line of JSON.
REPORT = """
const [folder, side] = args;
const picture = (name, view) => fillet.render_view({ path: `${folder}/${side}-${name}.png`, width: 900, height: 700, ...view });
const out = { export: fillet.export({ format: "3mf", path: `${folder}/${side}.3mf` }), check: fillet.check_print({ overhang_angle: 55 }) };
picture("below", { yaw: 30, pitch: -30 });
if (side === "fins") {
  const step = fillet.get_feature({ feature: "Supports" });
  Object.assign(out, { status: step.status, supports: step.supports, warnings: step.warnings ?? [] });
  picture("above", { yaw: 32, pitch: 22 });
  picture("front", { view: "front" });
  picture("right", { view: "right" });
  if (fillet.get_design().bodies.some(b => b.snap_off_fins && b.name === "Supports")) {
    // The largest upright face is the side of a fin or a brace; a bit further in is about its middle.
    const flat = fillet.list_faces({ body: "Supports", filter: { type: "plane" }, limit: 5000 }).faces;
    const sides = flat.filter(f => Math.abs(f.normal[2]) < 0.05).sort((a, b) => b.area - a.area);
    if (sides.length) {
      const { center, normal, bounds } = sides[0], reach = bounds.size ?? bounds.max.map((v, i) => v - bounds.min[i]);
      const cut = { projection: "orthographic", section: { origin: center.map((c, i) => c - 0.4 * normal[i]), normal } };
      picture("section", { ...cut, target: center, size: 1.25 * Math.max(reach[2], Math.hypot(reach[0], reach[1])) + 10 });
      // A brace slopes away from the part: its teeth are below its narrow top, not above its middle.
      const away = f => Math.hypot(f.center[0] - center[0], f.center[1] - center[1]) + 100 * Math.abs(f.center[2] - bounds.max[2]);
      const top = step.supports.fins ? null : flat.filter(f => f.normal[2] > 0.95).sort((a, b) => away(a) - away(b))[0];
      const [x, y, z] = top ? top.center : [center[0], center[1], bounds.max[2]];
      picture("teeth", { ...cut, target: [x, y, top ? z - 4 : z], size: 12 });
    }
  }
}
print(JSON.stringify(out));
"""


class Failed(Exception):
    pass


def run(command, log, stdin=None, may_fail=False):
    """Runs a command, niced, and returns its standard output; all of it ends up in the part's log."""
    done = subprocess.run(["nice", *command], cwd=ROOT, input=stdin, capture_output=True, text=True, errors="replace")
    log.write(f"\n$ {' '.join(command)}\n{done.stdout}{done.stderr}")
    log.flush()
    if done.returncode and not may_fail:
        lines = (done.stderr or done.stdout).strip().splitlines()
        raise Failed(lines[-1] if lines else f"{os.path.basename(command[0])} exited with {done.returncode}")
    return done.stdout


def build():
    for product in ("fillet", "fillet-bench"):
        print(f"building {product} (release)…", flush=True)
        done = subprocess.run(["nice", "swift", "build", "-c", "release", "--product", product], cwd=ROOT,
                              capture_output=True, text=True)
        if done.returncode:
            errors = [l for l in done.stdout.splitlines() + done.stderr.splitlines() if "error" in l]
            sys.exit("\n".join(errors[:20]) or f"swift build failed for {product}")


def binary(name):
    for folder in ("release", "debug"):
        path = os.path.join(ROOT, ".build", folder, name)
        if os.path.exists(path):
            return path
    sys.exit(f"no {name} in .build; run without --no-build")


# --- One part

def make(part, side, folder, log):
    """Builds the design, exports and renders it."""
    design = os.path.join(folder, f"{side}.fillet")
    script = os.path.join(PARTS, f"{part}.js")
    if part in STARTS:
        shutil.copyfile(STARTS[part], design)
    run([binary("fillet"), "run", script, "-f" if part in STARTS else "-o", design, "--", *(["fins"] if side == "fins" else [])], log)
    size = os.path.getsize(design)
    told = json.loads(run([binary("fillet"), "run", "-", "-f", design, "--", folder, side], log, REPORT).strip().splitlines()[-1])
    row = {"fillet_bytes": size, "3mf_bytes": told["export"]["bytes"], "bodies": told["export"]["body_names"],
           "overhang_mm2": told["check"]["overhang_area_mm2"], "open_overhang_mm2": told["check"]["open_overhang_area_mm2"],
           "watertight": told["check"]["watertight"]}
    if side == "fins":
        row.update(step=told["supports"], step_status=told["status"], step_warnings=told["warnings"])
    return row


def slice_part(side, folder, problems, log):
    """Slices the 3MF; what Bambu said, and what the print costs."""
    out = os.path.join(folder, f"slice-{side}")
    text = run([os.path.join(ROOT, "scripts", "slice-check.sh"), os.path.join(folder, f"{side}.3mf"), "--out", out], log, may_fail=True)
    if failed := re.search(r"^FAIL .*?: (.*)", text, re.M):
        problems.append(f"slicing {side}: {failed.group(1)}")   # often sliced all the same, as with a mesh Bambu repairs
    with open(os.path.join(out, "result.json")) as file:
        plate = json.load(file)["sliced_plates"][0]
    said = re.findall(r"slicing warnings: *(.+)", text)
    kinds = sorted({kind for line in said for kind in re.findall(r"has (.+?)\. Please", line)}) or said
    return {"warning": ", ".join(kinds), "warning_text": said, "triangles": int(re.search(r"(\d+) facets", text).group(1)),
            "layers": int(re.search(r"(\d+) layers", text).group(1)), "slice_s": round(plate["times"]["sliced_time"] / 1000, 2),
            "minutes": round(plate["total_predication"] / 60, 1), "grams": round(sum(f["total_used_g"] for f in plate["filaments"]), 2)}


def timing(side, folder, log):
    text = run([binary("fillet-bench"), os.path.join(folder, f"{side}.fillet"), "--runs", "3", "--query-runs", "1",
                "--no-cascade", "--top", "500"], log)
    totals = [float(v) for v in re.search(r"runs \(total ms\): (.+)", text).group(1).split(",")]
    step = re.search(r"^\| \d+ \| .* \| supports \| ([\d.]+) \|", text, re.M)
    return {"recompute_ms": min(totals), **({"step_ms": float(step.group(1))} if step else {})}


def hanging(script, folder, sides, log):
    """support-check.py's worst layers of the sides that were sliced, both ways of counting."""
    files = [os.path.join(folder, f"slice-{side}", "plate_1.gcode") for side in sides]
    found = json.loads(run([sys.executable, script, *files, "--json"], log))
    found = found if isinstance(found, list) else [found]
    return {side: {"hanging": f["worst"]["2"], "hanging_without_gap": f["worst"]["1"]} for side, f in zip(sides, found)}


def measure(part, folder, options):
    shutil.rmtree(folder, ignore_errors=True)
    os.makedirs(folder)
    row = {"part": part, "problems": []}
    with open(os.path.join(folder, "log.txt"), "w") as log:
        def attempt(what, action):
            try:
                return action()
            except (Failed, OSError, ValueError, KeyError, AttributeError, IndexError) as error:
                row["problems"].append(f"{what}: {error if isinstance(error, (Failed, OSError)) else repr(error)}")
                return {}
        sliced = []
        for side in SIDES:
            row[side] = attempt(f"building {side}", lambda: make(part, side, folder, log))
            if not row[side]:
                continue
            cut = attempt(f"slicing {side}", lambda: slice_part(side, folder, row["problems"], log))
            row[side].update(cut)
            if cut:
                sliced.append(side)
            if options.timing:
                row[side].update(attempt(f"timing {side}", lambda: timing(side, folder, log)))
        if sliced and os.path.exists(options.support_check):
            for side, values in attempt("support-check", lambda: hanging(options.support_check, folder, sliced, log)).items():
                row[side].update(values)
    return row


# --- Showing it

def braces(row):
    """How many braces a part got, and what the least firm thing on the bed holds by itself and with them."""
    bracing = (row["fins"].get("step") or {}).get("bracing", [])
    worst = min(bracing, key=lambda b: b["hold"], default={})
    return sum(b.get("braces", 0) for b in bracing), worst.get("hold"), worst.get("hold_with_braces")


def number(value, digits=1):
    return "–" if value is None else f"{value:,.{digits}f}".rstrip("0").rstrip(".") if digits else f"{value:,.0f}"


def cells(row):
    plain, fins = row["plain"], row["fins"]
    step = fins.get("step") or {}

    def pair(key, digits=1, scale=1.0):
        return " → ".join(number(None if side.get(key) is None else side[key] * scale, digits) for side in (plain, fins))

    def worst(key):
        return " → ".join(number((side.get("hanging") or {}).get(key, {}).get("value")) for side in (plain, fins))

    def extra(key, digits):
        return "–" if key not in plain or key not in fins else f"{fins[key] - plain[key]:+.{digits}f}"

    count, alone, held = braces(row)

    def warning(side):
        return "–" if "warning" not in side else side["warning"].replace("floating ", "") or "none"
    return [row["part"], f"{warning(plain)} → {warning(fins)}", worst("run"), worst("span"), worst("reach"),
            number(step.get("fins"), 0), number(step.get("teeth"), 0), str(count or "–"),
            number(alone, 2) + (f" → {number(held)}" if held else ""), str(len(fins["step_warnings"])) if "step_warnings" in fins else "–",
            pair("fillet_bytes", 1, 1e-3), pair("3mf_bytes", 1, 1e-3), pair("triangles", 0), pair("recompute_ms", 0),
            number(fins.get("step_ms"), 0), pair("slice_s", 1), extra("grams", 1), extra("minutes", 0)]


HEAD = ["Part", "Bambu warns: floating …", "Run mm", "Span mm", "Reach mm", "Fins", "Teeth", "Braces", "Holds",
        "Step warnings", ".fillet kB", ".3mf kB", "Triangles", "Recompute ms", "Step ms", "Slice s", "Extra g", "Extra min"]


def report(name, rows, about):
    warned = [sum(bool(r[side].get("warning")) for r in rows) for side in SIDES]
    made = sum((r["fins"].get("step") or {}).get("fins", 0) > 0 for r in rows)
    braced = sum(braces(r)[0] > 0 for r in rows)
    lines = [f"# Supports, round {name}", "", about, "",
             f"{len(rows)} parts, {made} with fins and {braced} with braces. Bambu warns about {warned[0]} without the step and {warned[1]} with it.", "",
             "| " + " | ".join(HEAD) + " |", "| --- | --- |" + " ---: |" * (len(HEAD) - 2)]
    lines += ["| " + " | ".join(cells(r)) + " |" for r in rows]
    notes = []
    for r in rows:
        step = r["fins"].get("step") or {}
        said = [f"**{p}**" for p in r["problems"]] + r["fins"].get("step_warnings", [])
        if r["fins"].get("step_status", "ok") != "ok":
            said.append(r["fins"]["step_status"])
        if step.get("unsupported_area_mm2"):
            said.append(f"{number(step['unsupported_area_mm2'])} mm² got no fins: " + "; ".join(sorted(
                {o["left_out"] for o in step["overhangs"] if not o["fins"] and not o["prints_without_fins"]})))
        islands = (r["fins"].get("hanging") or {}).get("islands", {}).get("value")
        if islands:
            said.append(f"{islands} {'piece of a layer starts' if islands == 1 else 'pieces of layers start'} in the air")
        if not r["fins"].get("watertight", True):
            said.append("not watertight")
        if said:
            notes.append(f"- {r['part']}: " + ". ".join(s.rstrip(".") for s in said))
    return "\n".join(lines + (["", "## Notes", "", *notes] if notes else [])) + "\n"


def contact_sheet(folder, rows):
    if not shutil.which("magick"):
        print("no index.png: ImageMagick (magick) isn't installed")
        return
    command = ["nice", "magick", "montage", *(["-font", FONT] if os.path.exists(FONT) else []), "-pointsize", "17"]
    for r in rows:
        fins, plates = (r["fins"].get("step") or {}).get("fins", 0), braces(r)[0]
        view = "below" if fins or not plates else "above"
        side = "fins" if (fins or plates) and os.path.exists(os.path.join(folder, r["part"], f"fins-{view}.png")) else "plain"
        picture = os.path.join(folder, r["part"], f"{side}-{view}.png")
        if not os.path.exists(picture):
            continue
        warning = r[side].get("warning")
        label = f"{r['part']}: " + (" and ".join([f"{fins} fins"] * (fins > 0) + [f"{plates} braces"] * (plates > 0)) or "no fins")
        command += ["-label", label + (f", {warning}" if warning else ", no warning" if warning == "" else ""), picture]
    done = subprocess.run([*command, "-tile", "4x", "-geometry", "450x350+4+4", os.path.join(folder, "index.png")],
                          capture_output=True, text=True)
    if done.returncode:
        print(f"no index.png: {done.stderr.strip()}")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("part", nargs="*")
    ap.add_argument("--round", default=datetime.datetime.now().strftime("%Y-%m-%d-%H%M"), help="name of the output folder")
    ap.add_argument("--no-build", dest="build", action="store_false", help="use the commands in .build as they are")
    ap.add_argument("--no-timing", dest="timing", action="store_false", help="leave the recompute times out")
    ap.add_argument("--support-check", default=os.path.join(ROOT, "scripts", "support-check.py"), help="another copy of support-check.py")
    options = ap.parse_args()
    known = sorted(os.path.splitext(os.path.basename(p))[0] for p in glob.glob(os.path.join(PARTS, "*.js")))
    unknown = [p for p in options.part if p not in known]
    if unknown:
        ap.error(f"no part {', '.join(unknown)}; there are {', '.join(known)}")
    if not re.fullmatch(r"[\w.-]+", options.round) or options.round.strip(".") == "":
        ap.error("--round is a folder name: letters, digits, dots, dashes")
    if options.build:
        build()
    if not os.path.exists(options.support_check):
        print(f"no {os.path.relpath(options.support_check, ROOT)}: run, span and reach stay empty")

    folder = os.path.join(ROOT, "build", "fins", options.round)
    os.makedirs(folder, exist_ok=True)
    results = os.path.join(folder, "results.json")
    rows = {}
    if os.path.exists(results):
        with open(results) as file:
            rows = {r["part"]: r for r in json.load(file)["parts"]}
    commit = subprocess.run(["git", "describe", "--always", "--dirty", "--exclude", "*"], cwd=ROOT, capture_output=True, text=True).stdout.strip()
    about = (f"{datetime.datetime.now():%Y-%m-%d %H:%M}, commit {commit}, {os.path.basename(os.path.dirname(binary('fillet')))} build, "
             "A1 mini, 0.20 mm Standard, PLA Basic. The step at its defaults.")
    chosen = options.part or known
    for part in known:
        if part not in chosen:
            continue
        print(f"{part}…", flush=True)
        rows[part] = measure(part, os.path.join(folder, part), options)
        # After every part, so a round that is stopped half-way has its results so far.
        ordered = [rows[p] for p in known if p in rows]
        with open(results, "w") as file:
            json.dump({"round": options.round, "about": about, "parts": ordered}, file, indent=1, ensure_ascii=False)
        with open(os.path.join(folder, "results.md"), "w") as file:
            file.write(report(options.round, ordered, about))
        for problem in rows[part]["problems"]:
            print(f"  {problem}")
    contact_sheet(folder, ordered)
    print(report(options.round, ordered, about))
    print(f"output: {folder}")
    return 1 if any(rows[p]["problems"] for p in chosen) else 0


if __name__ == "__main__":
    sys.exit(main())
