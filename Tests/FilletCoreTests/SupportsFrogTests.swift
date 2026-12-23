import FilletKernel
import Foundation
import Testing
import simd

@testable import FilletCore

/// The frog of the recompute benchmark: a dozen overlapping bodies of B-splines, too slow for a
/// debug build's every run. `FILLET_FROG=1 swift test -c release -Xswiftc -enable-testing --filter SupportsFrog`
/// prints what it found and how long that took.
@Suite("Supports on the frog", .enabled(if: ProcessInfo.processInfo.environment["FILLET_FROG"] != nil))
struct SupportsFrogTests {
    @Test func standsFinsUnderTheFrog() async throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Benchmarks/frog-wizard.fillet")
        var doc = try Document(data: Data(contentsOf: file))
        doc.rollbackIndex = nil
        let bodies = await ModelEvaluator(displayMeshes: false).evaluate(doc).bodies
        var engine = SupportEngine()
        for spacing in [6.0, 7, 6] {
            let step = Supports([.spacing: Expr(spacing)]), times = TextureStageTimes()
            let settings = try step.settings(using: .empty)
            let made = try engine.fins(under: bodies, step, picked: nil, settings, times: times)
            print("FROG spacing \(spacing):", times.stages.map { "\($0.name) \(String(format: "%.2f", $0.seconds))" }.joined(separator: ", "))
            print("FROG", made.report.fins, "fins in", made.report.pieces.count, "pieces,", made.report.teeth, "teeth,", made.report.footTeeth, "foot teeth, tallest", made.report.tallest)
            for w in made.warnings { print("FROG warning:", w) }
            let fins = try #require(made.shape)
            #expect(fins.isValid)
            #expect(fins.solidCount == made.report.pieces.count, "\(fins.solidCount) solids for \(made.report.pieces.count) pieces")
            #expect(try #require(made.report.stiffness) >= 0.15)
            guard spacing == 7 else { continue }
            for r in made.report.regions.prefix(16) { print("FROG", String(format: "%.1f mm² z %.1f", r.area, r.lowest), r.outcome, r.faces.count) }
            let check = MeshCheck.check(try fins.tessellate(linearDeflection: 0.01, angularDeflection: 0.1))
            #expect(check.passes, "\(check)")
            // Not with the kernel: its booleans of these B-splines and planes aren't to be trusted.
            let map = engine.overhangs(of: bodies, step, picked: nil, angle: settings.angle)
            let plan = SupportPlanner.plan(map, settings)
            for (r, o) in plan.overhangs.enumerated() { for b in o.bare { print("FROG bare", r, b.isEdge ? "edge" : "surface", b.point, b.area) } }
    for c in plan.collisions { print("FROG collision", c) }
            #expect(plan.collisions.isEmpty)
            var worst = Double.infinity
            for fin in plan.fins {
                for t in [-0.4, -0.2, 0, 0.2, 0.4] {
                    for k in 0..<Int((fin.to - fin.from) * 5) {
                        let s = fin.from + 0.1 + Double(k) / 5, p = fin.line.point(s) + fin.line.across * t
                        guard let (low, high) = Self.span(fin.body, s) else { continue }
                        // Room above and below the fin in the free stretch around its middle.
                        let middle = (low + high) / 2
                        let free = map.columns.freeStretches(at: p).first { ($0.floor?.z ?? -.infinity) < middle && ($0.ceiling?.z ?? .infinity) > middle }
                        #expect(free != nil, "fin at \(p), \(middle) is inside the frog")
                        guard let free else { continue }
                        worst = min(worst, (free.ceiling?.z ?? .infinity) - high, low == map.bed ? .infinity : low - (free.floor?.z ?? -.infinity))
                    }
                }
            }
            print("FROG least gap", worst)
            #expect(worst >= settings.gap - 0.02)
        }
        guard ProcessInfo.processInfo.environment["FILLET_FROG"] == "profile" else { return }
        let settings = try Supports().settings(using: .empty), map = engine.overhangs(of: bodies, Supports(), picked: nil, angle: 55)
        for _ in 0..<15 { _ = SupportPlanner.plan(map, settings) }
    }

    /// Lowest and highest point of an outline at `s`.
    private static func span(_ outline: [SIMD2<Double>], _ s: Double) -> (Double, Double)? {
        var low = Double.infinity, high = -Double.infinity
        for (a, b) in zip(outline, outline.dropFirst() + [outline[0]]) where min(a.x, b.x) <= s && max(a.x, b.x) >= s && a.x != b.x {
            let z = a.y + (b.y - a.y) * (s - a.x) / (b.x - a.x)
            low = min(low, z)
            high = max(high, z)
        }
        return low < high ? (low, high) : nil
    }
}

/// Prints the fins of the design in `FILLET_FINS` (a .fillet file with a Supports step), to look into one part.
@Test(.enabled(if: ProcessInfo.processInfo.environment["FILLET_FINS"] != nil))
func dumpSupportsPlan() async throws {
    let doc = try Document(data: Data(contentsOf: URL(fileURLWithPath: ProcessInfo.processInfo.environment["FILLET_FINS"]!)))
    let model = await ModelEvaluator(displayMeshes: false).evaluate(doc)
    let bodies = model.bodies.filter { !$0.isSupport }
    guard case .supports(let step)? = doc.features.last(where: { if case .supports = $0.kind { true } else { false } })?.kind else { return }
    var engine = SupportEngine()
    let settings = try step.settings(using: model.parameters.evaluator)
    let map = engine.overhangs(of: bodies, step, picked: nil, angle: settings.angle)
    let plan = SupportPlanner.plan(map, settings)
    // Columns to look at: FILLET_AT="49.9,-18 15,13.9".
    for at in (ProcessInfo.processInfo.environment["FILLET_AT"] ?? "").split(separator: " ") {
        let c = at.split(separator: ",").compactMap { Double($0) }
        for dy in [-0.4, 0, 0.4] {
            for dx in [-0.4, 0, 0.4] {
                let p = SIMD2(c[0] + dx, c[1] + dy)
                print("FROG at", p, map.columns.freeStretches(at: p).map { f in
                    let t = f.ceiling.map { map.columns.triangles[Int($0.triangle)] }
                    return "\(f.floor.map { ($0.z * 100).rounded() / 100 } ?? -1)…\(f.ceiling.map { ($0.z * 100).rounded() / 100 } ?? 999) up \(((t?.up ?? 0) * 100).rounded() / 100) body \(t?.body ?? -1) region \(f.ceiling.flatMap { map.region(at: p, z: $0.z) } ?? -1)"
                })
            }
        }
    }
    for (o, r) in zip(plan.overhangs, map.regions) {
        print("FROG region area \(r.area) z \(r.lowest) tilt \(r.tilt) reach \(r.reach) islands \(r.islands) corners \(r.corners.count) open \(r.open.reduce(0) { $0 + $1.length }) \(o.outcome) loose \(o.loose)")
    }
    for p in plan.pieces where p.fins.count > 1 || p.stiffness < 0.3 || p.hold < 1.5 { print("FROG piece", p.fins.map { "\(plan.fins[$0].line.offset)" }, "ties", p.ties.count, "k", p.stiffness, "hold", p.hold) }
    for w in model.stepWarnings.values.flatMap(\.self) { print("FROG warning", w) }
    for (r, o) in plan.overhangs.enumerated() { for b in o.bare { print("FROG bare", r, b.isEdge ? "edge" : "surface", b.point, b.area) } }
    for c in plan.collisions { print("FROG collision", c) }
    for f in plan.fins.sorted(by: { ($0.overhang, $0.line.offset) < ($1.overhang, $1.line.offset) }) {
        print(String(format: "FROG fin %d dir %.1f off %.2f  s %.2f…%.2f z %.2f…%.2f", f.overhang, atan2(f.line.along.y, f.line.along.x) * 180 / .pi, f.line.offset, f.from, f.to, f.bottom, f.top),
              "teeth", f.teeth.map { ($0.s * 100).rounded() / 100 }, "foot", f.footTeeth.map { ($0.s * 100).rounded() / 100 }, "feet", f.feet.map { "\(($0.from * 10).rounded() / 10)…\(($0.to * 10).rounded() / 10)×\(($0.width * 10).rounded() / 10)" })
        for r in f.ribs { print("FROG   rib", r.line.point(r.outline[0].x), "to", r.line.point(r.outline.map(\.x).max()!), "z", r.outline.map(\.y).min()!, r.outline.map(\.y).max()!, "teeth", r.teeth.count) }
    }
}
