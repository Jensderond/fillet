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
        let plan = SupportPlanner.plan(map, settings)
        times?.mark("plan")
        let shape = try SupportBuilder.build(plan)
        times?.mark("build")
        var report = Self.report(plan, map, bodies)
        report.angle = settings.angle
        if picked == nil { report.checked = bodies.filter { !$0.isSupport && (step.bodies.isEmpty || step.bodies.contains($0.ref)) }.map(\.ref) }
        return Outcome(shape: shape, report: report, warnings: Self.warnings(plan, map, report, bodies, settings, isPicked: picked != nil))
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
        // As fine as what is exported, so the fins fit the mesh that is printed.
        let deflection = TextureEngine.exportDeflection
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

    // MARK: Reporting

    private static func report(_ plan: SupportPlan, _ map: OverhangMap, _ bodies: [EvaluatedBody]) -> SupportsReport {
        var regions: [SupportsReport.Region] = []
        for o in plan.overhangs {
            for part in map.regions[o.region].parts where part.area > 0 {
                let middle = part.moment / part.area
                regions.append(SupportsReport.Region(
                    body: bodies[part.body].ref, faces: part.faces.sorted(), area: part.area, center: Vec3(middle), lowest: part.lowest,
                    outcome: o.outcome))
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
        report.pieces = plan.pieces.count
        report.stiffness = plan.pieces.map(\.stiffness).min()
        let widths = plan.fins.flatMap(\.feet).filter { !$0.isToe }.map { $0.halfWidth * 2 }
        if let narrowest = widths.min(), let widest = widths.max() { report.footWidths = narrowest...widest }
        return report
    }

    private static func warnings(_ plan: SupportPlan, _ map: OverhangMap, _ report: SupportsReport, _ bodies: [EvaluatedBody],
                                 _ settings: SupportSettings, isPicked: Bool) -> [String] {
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
            guard let first = left.first else { continue }
            let height = Expr((first.lowest * 10).rounded() / 10)
            all.append(left.count == 1 ? "The overhang at a height of \(height) mm \(reason.text)"
                : "\(left.count) overhangs have no fins: the one at a height of \(height) mm \(reason.text)")
        }
        let loose = plan.overhangs.reduce(0) { $0 + $1.loose.count }
        if loose > 0 {
            all.append("\(loose == 1 ? "A corner" : "\(loose) corners") of an overhang \(loose == 1 ? "has" : "have") no room for a fin nearby: the slicer may warn about it")
        }
        let fallen = plan.overhangs.reduce(0) { if case .carried = $1.outcome { $0 + $1.fallen } else { $0 } }
        if fallen > 0 {
            all.append("\(fallen == 1 ? "One spot has" : "\(fallen) spots have") no fin, because it couldn't stand there: look at the overhangs from below")
        }
        if settings.thickness <= 0.45 { all.append("Fins this thin don't print with a 0.4 mm nozzle") }
        if settings.toothWidth <= 0.45 { all.append("Teeth this narrow don't print with a 0.4 mm nozzle") }
        let isTextured = bodies.contains { b in
            guard !b.textures.isEmpty else { return false }
            let covered = b.textures.reduce(into: Set<Int>()) { $0.formUnion(TextureEngine.faces(of: $1, on: b.shape)) }
            return report.regions.contains { r in
                if case .carried = r.outcome { r.body == b.ref && !covered.isDisjoint(with: r.faces) } else { false }
            }
        }
        if isTextured { all.append("A face these fins hold up has a texture, which may reach the fins: leave that face out of it") }
        return all
    }
}
