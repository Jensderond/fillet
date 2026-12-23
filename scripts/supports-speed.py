#!/usr/bin/env python3
"""How long the Supports step takes, one version of the command beside another.

    scripts/supports-speed.py NAME=PATH/TO/fillet [NAME=PATH …] [--parts shelf,tall,hook,sphere,frog] [--rounds 5]

Times what someone editing a design waits for: adding the step to a part that is already there
("cold"), and changing its spacing and its tooth width ("spacing", "tooth"), each up to the finished
model with its display meshes, less what an edit that changes nothing takes. All versions get the same values, whatever their defaults. The
versions take turns, so a busy Mac slows them all alike; the table has the best and the median in
ms. "user" is the processor time of a whole run, in s, with the part's own recompute in it.

A path is a `fillet` command built for release; without NAME= it's called by its folder.
"""
import argparse
import json
import os
import resource
import statistics
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PARTS = os.path.join(ROOT, "Benchmarks", "supports")
STARTS = {"frog": os.path.join(ROOT, "Benchmarks", "frog-wizard.fillet")}

TIMER = """
fillet.get_design();
const timed = (work) => { const start = Date.now(); work(); return Date.now() - start; };
const change = (values) => timed(() => fillet.edit_feature({ feature: "Supports", changes: { kind: values } }));
const cold = timed(() => fillet.supports({ name: "Supports", spacing: 8, angle: 60, tooth_width: 1, tooth_spacing: 5 }));
const spacing = [7, 9, 7.5].map(v => change({ spacing: String(v) }));
const tooth = [1.2, 0.9, 1.1].map(v => change({ toothWidth: String(v) }));
// What the command itself adds to every edit: one that changes nothing.
const idle = Math.min(...[1, 2, 3].map(() => change({ toothWidth: "1.1" })));
const net = (all) => all.map(ms => Math.max(ms - idle, 0));
print(JSON.stringify({ cold: net([cold]), spacing: net(spacing), tooth: net(tooth) }));
"""


def run(command, part, folder):
    script = os.path.join(folder, part + ".js")
    with open(os.path.join(PARTS, part + ".js")) as f, open(script, "w") as out:
        out.write(f.read() + TIMER)
    design = os.path.join(folder, part + ".fillet")
    start = ["-o", design]
    if part in STARTS:
        with open(STARTS[part], "rb") as f, open(design, "wb") as out:
            out.write(f.read())
        start = ["-f", design]
    before = resource.getrusage(resource.RUSAGE_CHILDREN).ru_utime
    done = subprocess.run([command, "run", script, *start], capture_output=True, text=True)
    if done.returncode:
        sys.exit(f"{command} {part}: {done.stderr.strip()}")
    result = json.loads(next(l for l in done.stdout.splitlines() if l.startswith('{"cold"')))
    result["user"] = [resource.getrusage(resource.RUSAGE_CHILDREN).ru_utime - before]
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("versions", nargs="+", metavar="NAME=PATH")
    parser.add_argument("--parts", default="shelf,tall,hook,sphere,frog")
    parser.add_argument("--rounds", type=int, default=5)
    options = parser.parse_args()
    versions = []
    for v in options.versions:
        name, _, path = v.rpartition("=")
        versions.append((name or os.path.basename(os.path.dirname(os.path.abspath(path))), path))
    what = ("cold", "spacing", "tooth", "user")
    print("| Part | Version | " + " | ".join(f"{w} best / median" for w in what) + " |\n| --- | --- |" + " ---: |" * len(what))
    with tempfile.TemporaryDirectory() as folder:
        for part in options.parts.split(","):
            times = {name: {w: [] for w in what} for name, _ in versions}
            for _ in range(options.rounds):
                for name, path in versions:
                    for w, values in run(path, part, folder).items():
                        times[name][w] += values
            for name, _ in versions:
                cells = [times[name][w] for w in what]
                number = lambda v, w: f"{v:.1f}" if w == "user" else f"{v:.0f}"
                print(f"| {part} | {name} | " + " | ".join(
                    f"{number(min(c), w)} / {number(statistics.median(c), w)}" for c, w in zip(cells, what)) + " |", flush=True)


if __name__ == "__main__":
    main()
