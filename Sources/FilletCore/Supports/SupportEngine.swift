import FilletKernel
import Foundation
import simd
import Synchronization

/// Everything a ``Supports`` step does: looks at the bodies, plans the fins and builds them.
///
/// Keeps what it learned about the bodies, so changing how the fins look only plans and builds
/// again: meshing and analysing a part takes far longer than that.
struct SupportEngine {
    struct Outcome {
        /// Nil when no overhang needs fins.
        var shape: Shape?
        /// Its display mesh, which comes along while it is made.
        var mesh: Mesh
        var report: SupportsReport
        var warnings: [String]
    }

    private struct MapKey: Hashable {
        var shapes: [ObjectIdentifier]
        var targets: [Bool]
        var faces: [Set<Int>]?
        var angle: Double
    }

    // The shapes are kept with what was made of them, so their identifiers stay theirs.
    private var meshes: [(shape: Shape, mesh: Mesh)] = []
    private var columns: [(shapes: [Shape], columns: SolidColumns)] = []
    private var maps: [(key: MapKey, map: OverhangMap)] = []
    private var sections: (key: MapKey, cache: SectionCache)?
    private var builder = SupportBuilder()

    /// Enough for a few bodies and the last few states of a design: a step back, a parameter tried twice.
    private static let keptMeshes = 48, keptMaps = 4

    /// Fins under `bodies`, all of which are printed.
    /// - Parameters:
    ///   - picked: faces to hold up, per body; nil: every overhang of the bodies in `step.bodies` (all when empty).
    ///   - times: records how long each part of the work took.
    mutating func fins(under bodies: [EvaluatedBody], _ step: Supports, picked: [BodyRef: Set<Int>]?, _ settings: SupportSettings,
                       times: TextureStageTimes? = nil) throws -> Outcome {
        times?.restart()
        let map = overhangs(of: bodies, step, picked: picked, angle: settings.angle, times)
        let plan = SupportPlanner.plan(map, settings, sections: sections(of: maps[maps.count - 1].key, settings))
        times?.mark("plan")
        let solids = try builder.build(plan)
        let shape = solids.isEmpty ? nil : try Shape.compound(solids.map(\.shape))
        times?.mark("build")
        var report = Self.report(plan, map, bodies, solids)
        report.angle = settings.angle
        if picked == nil { report.checked = bodies.filter { !$0.isSupport && (step.bodies.isEmpty || step.bodies.contains($0.ref)) }.map(\.ref) }
        return Outcome(shape: shape, mesh: Mesh(joining: solids.map(\.mesh)), report: report, warnings: Self.warnings(plan, map, report, settings, isPicked: picked != nil))
    }

    mutating func overhangs(of bodies: [EvaluatedBody], _ step: Supports, picked: [BodyRef: Set<Int>]?, angle: Double,
                            _ times: TextureStageTimes? = nil) -> OverhangMap {
        let shapes = bodies.map(\.shape)
        let key = MapKey(
            shapes: shapes.map(ObjectIdentifier.init),
            targets: bodies.map { b in !b.isSupport && (picked.map { $0[b.ref] != nil } ?? (step.bodies.isEmpty || step.bodies.contains(b.ref))) },
            faces: picked.map { picked in bodies.map { picked[$0.ref] ?? [] } }, angle: angle)
        if let i = maps.firstIndex(where: { $0.key == key }) {
            maps.append(maps.remove(at: i))
            return maps[maps.count - 1].map
        }
        let found = columns(of: shapes, times)
        let map = OverhangMap(columns: found, targets: key.targets, faces: key.faces, angle: angle)
        times?.mark("overhangs")
        maps.append((key, map))
        maps.removeFirst(max(maps.count - Self.keptMaps, 0))
        return map
    }

    private mutating func columns(of shapes: [Shape], _ times: TextureStageTimes?) -> SolidColumns {
        if let i = columns.firstIndex(where: { $0.shapes.elementsEqual(shapes, by: ===) }) {
            columns.append(columns.remove(at: i))
            return columns[columns.count - 1].columns
        }
        // Nearly as fine as what is exported, so the fins fit the mesh that is printed: it is off by a
        // tenth of a layer at most, and has half the triangles to look at.
        let deflection = (linear: 0.015, angular: 0.15)
        let missing = shapes.filter { shape in !meshes.contains { $0.shape === shape } }
        let made = Mutex<[Int: Mesh]>([:])
        DispatchQueue.concurrentPerform(iterations: missing.count) { i in
            let mesh = (try? missing[i].tessellate(linearDeflection: deflection.linear, angularDeflection: deflection.angular)) ?? .empty
            made.withLock { $0[i] = mesh }
        }
        for (i, mesh) in made.withLock({ $0 }) { meshes.append((missing[i], mesh)) }
        times?.mark("mesh")
        let columns = SolidColumns(meshes: shapes.map { shape in meshes.first { $0.shape === shape }?.mesh ?? .empty })
        meshes.removeFirst(max(meshes.count - max(Self.keptMeshes, shapes.count), 0))
        times?.mark("columns")
        self.columns.append((shapes, columns))
        self.columns.removeFirst(max(self.columns.count - Self.keptMaps, 0))
        return columns
    }

    /// The sections the last plan looked at, when they are of the same map and this thick.
    private mutating func sections(of key: MapKey, _ settings: SupportSettings) -> SectionCache {
        if let sections, sections.key == key, sections.cache.fits(settings) {
            sections.cache.trim()
            return sections.cache
        }
        let cache = SectionCache(for: settings)
        sections = (key, cache)
        return cache
    }

    // MARK: Reporting

    private static func report(_ plan: SupportPlan, _ map: OverhangMap, _ bodies: [EvaluatedBody], _ solids: [SupportBuilder.Solid]) -> SupportsReport {
        var regions: [SupportsReport.Region] = []
        for o in plan.overhangs {
            for part in map.regions[o.region].parts where part.area > 0 {
                let middle = part.moment / part.area
                regions.append(SupportsReport.Region(
                    body: bodies[part.body].ref, faces: part.faces.sorted(), area: part.area, center: Vec3(middle), lowest: part.lowest,
                    outcome: o.outcome))
                // Its share of what hangs free, when it runs over several bodies.
                regions[regions.count - 1].bareArea = min(o.bare.reduce(0) { $0 + $1.area } * part.area / max(map.regions[o.region].area, 1e-9), part.area)
                regions[regions.count - 1].pieces = plan.pieces.indices.filter { p in plan.pieces[p].fins.contains { plan.fins[$0].overhang == o.region } }
            }
        }
        regions.sort { $0.area > $1.area }
        var report = SupportsReport(
            fins: plan.fins.count, teeth: plan.fins.reduce(0) { $0 + $1.teeth.count + $1.ribs.reduce(0) { $0 + $1.teeth.count } }, footTeeth: plan.fins.reduce(0) { $0 + $1.footTeeth.count },
            tallest: plan.fins.reduce(0) { max($0, $1.top - $1.bottom) }, regions: regions)
        report.directions = Set(plan.fins.map { fin in
            let degrees = atan2(fin.line.along.y, fin.line.along.x) * 180 / .pi
            return ((degrees * 10).rounded() / 10 + 360).truncatingRemainder(dividingBy: 180)
        }).sorted()
        for o in plan.overhangs {
            guard case .carried = o.outcome else { continue }
            report.bareSpots += o.fallen.map { SupportsReport.BareSpot(point: Vec3($0.point), reason: $0.isEnclosed ? .stuck : .unsteady) }
                + o.loose.map { SupportsReport.BareSpot(point: Vec3($0), reason: .noRoom) }
                + o.bare.map { SupportsReport.BareSpot(point: Vec3($0.point), reason: .tooFar) }
        }
        var face = 0
        report.pieces = zip(plan.pieces, solids).map { piece, solid in
            let first = face
            face += solid.shape.faceCount
            return SupportsReport.Piece(faces: first..<face, fins: piece.fins.count, volume: solid.volume,
                                        height: piece.fins.reduce(0) { max($0, plan.fins[$1].top - plan.fins[$1].bottom) })
        }
        report.stiffness = plan.pieces.map(\.stiffness).min()
        report.hold = plan.pieces.map(\.hold).min()
        let widths = plan.fins.flatMap(\.feet).filter { !$0.isToe }.map(\.width)
        if let narrowest = widths.min(), let widest = widths.max() { report.footWidths = narrowest...widest }
        return report
    }

    /// From here on fins under round shapes are more work and plastic than a slicer's tree (the frog:
    /// 30 g and 2 hours against 23 g and 1.5).
    private static let manyFins = 30

    private static func warnings(_ plan: SupportPlan, _ map: OverhangMap, _ report: SupportsReport, _ settings: SupportSettings, isPicked: Bool) -> [String] {
        var all: [String] = []
        let angle = Expr(settings.angle)
        if report.regions.isEmpty {
            all.append(isPicked ? "The picked faces don't lean out more than \(angle)°, so there are no fins"
                : "Nothing leans out more than \(angle)°, so there are no fins")
        }
        for reason in SupportsReport.LeftOut.allCases where !reason.printsWithout {
            // Slivers print whatever is under them.
            let left = report.regions.filter {
                $0.outcome == .leftOut(reason) && $0.area > 4
            }
            guard !left.isEmpty else { continue }
            let heights = left.prefix(3).map { "\(Expr(($0.lowest * 10).rounded() / 10))" }
            all.append(left.count == 1 ? "The overhang at a height of \(heights[0]) mm \(reason.text)"
                : "\(left.count) overhangs have no fins, at heights of \(heights.joined(separator: ", "))\(left.count > 3 ? " mm and more" : " mm"): each \(reason.text)")
        }
        let shaky = plan.overhangs.flatMap(\.shaky).sorted().map { "\(Expr(($0 * 10).rounded() / 10))" }
        if !shaky.isEmpty {
            all.append(shaky.count == 1 ? "The fin under the overhang at \(shaky[0]) mm stands on little: check that spot"
                : "The fins under the overhangs at \(shaky.joined(separator: ", ")) mm stand on little: check those spots")
        }
        let free = report.regions.reduce(0) { $0 + $1.bareArea }
        if free >= 1, let worst = plan.overhangs.flatMap(\.bare).max(by: { $0.area < $1.area }) {
            func number(_ x: Double) -> String { "\(Expr((x * 10).rounded() / 10))" }
            all.append("About \(Int(free.rounded(.up))) mm² of the overhangs still hangs free, too far from a fin: most of it near x \(number(worst.point.x)), y \(number(worst.point.y)), at a height of \(number(worst.point.z)) mm")
        }
        let loose = report.bareSpots.count { $0.reason == .noRoom }
        if loose > 0 {
            all.append("\(loose == 1 ? "A corner" : "\(loose) corners") of an overhang \(loose == 1 ? "has" : "have") no room for a fin nearby: the slicer may warn about it")
        }
        let fallen = report.bareSpots.count { $0.reason == .unsteady }, stuck = report.bareSpots.count { $0.reason == .stuck }
        if fallen > 0 {
            all.append("\(fallen == 1 ? "One spot has" : "\(fallen) spots have") no fin, because it couldn't stand there: look at the overhangs from below")
        }
        if stuck > 0 {
            all.append("\(stuck == 1 ? "One spot has" : "\(stuck) spots have") no fin, because it couldn't come out again: look at the overhangs from below")
        }
        // A figure: a fence of fins under round shapes, which a tree branches out under.
        let carried = plan.overhangs.filter { if case .carried = $0.outcome { true } else { false } }.map { map.regions[$0.region] }
        let round = carried.filter { $0.tilt >= OverhangMap.level }.reduce(0) { $0 + $1.area }
        if report.fins >= manyFins, round > carried.reduce(0, { $0 + $1.area }) / 2 {
            all.append("It takes \(report.fins) fins, about \(Int((report.volume * Material.pla.density / 1000).rounded())) g, to hold up a shape this round: the slicer's own tree supports probably suit it better")
        }
        if settings.thickness <= 0.45 { all.append("Fins this thin don't print with a 0.4 mm nozzle") }
        if settings.toothWidth <= 0.45 { all.append("Teeth this narrow don't print with a 0.4 mm nozzle") }
        return all
    }
}
