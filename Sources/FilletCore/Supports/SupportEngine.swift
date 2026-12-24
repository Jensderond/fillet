import FilletKernel
import Foundation
import simd
import Synchronization

/// Everything a ``Supports`` step does: looks at the bodies, plans the fins and braces and builds them.
///
/// Keeps what it learned about the bodies, so changing how the fins look only plans and builds
/// again: meshing and analysing a part takes far longer than that.
struct SupportEngine {
    struct Outcome {
        /// Nil when no overhang needs fins and no part braces.
        var shape: Shape?
        /// Its display mesh, which comes along while it is made.
        var mesh: Mesh
        var report: SupportsReport
        var warnings: [String]
        var plan: SupportPlan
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
    private var parts: [(shapes: [Shape], props: [StandingPart.Prop], parts: [StandingPart])] = []
    private(set) var braces = BraceEngine()
    private var builder = SupportBuilder()

    /// Enough for a few bodies and the last few states of a design: a step back, a parameter tried twice.
    private static let keptMeshes = 48, keptMaps = 4

    /// Fins under `bodies`, all of which are printed.
    /// - Parameters:
    ///   - picked: faces to hold up, per body; nil: every overhang of the bodies in `step.bodies` (all when empty).
    ///   - bedSize: of the printer, which braces have to stay on.
    ///   - bedMoves: the printer's bed goes back and forth, which shakes what stands on it.
    ///   - earlier: what the steps before it made that is still there and fits.
    ///   - textures: on the bodies as they are printed, wherever in the timeline they are put on.
    ///   - times: records how long each part of the work took.
    mutating func fins(under bodies: [EvaluatedBody], _ step: Supports, picked: [BodyRef: Set<Int>]?, _ settings: SupportSettings,
                       bedSize: SIMD2<Double>? = nil, bedMoves: Bool = true, earlier: [UUID: SupportsReport] = [:],
                       textures: [BodyRef: [BodyTexture]] = [:], times: TextureStageTimes? = nil) throws -> Outcome {
        times?.restart()
        let map = overhangs(of: bodies, step, picked: picked, angle: settings.angle, times)
        var plan = SupportPlanner.plan(map, settings, sections: sections(of: maps[maps.count - 1].key, settings))
        times?.mark("plan")
        var solids: [SupportBuilder.Solid] = []
        /// Why there are no fins. The step can still have its braces.
        var trouble: (any Error)?
        do { solids = try builder.build(plan) } catch {
            guard settings.braces != .off else { throw error }
            trouble = error
            plan.dropFins()
        }
        times?.mark("build")
        let props = Self.props(plan, solids, bed: map.bed)
        var bracing: [SupportsReport.Bracing] = []
        if settings.braces != .off {
            let printed = bodies.indices.filter { !bodies[$0].isSupport }, shapes = printed.map { bodies[$0].shape }
            /// With indices of `bodies`.
            func numbered(_ parts: [StandingPart]) -> [StandingPart] {
                parts.map { part in
                    var part = part
                    part.bodies = Set(part.bodies.map { printed[$0] })
                    return part
                }
            }
            let bare = parts(of: shapes)
            // Those of the steps before it hold too.
            let all = props + earlier.sorted { $0.key.uuidString < $1.key.uuidString }.flatMap { $0.value.pieces.compactMap(\.prop) }
            let needsFins = settings.braces == .on || bare.contains { $0.worst.risk > .none }
            let standing = needsFins && !all.isEmpty ? StandingPart.judged(parts(of: shapes, on: all), without: bare) : bare
            let made = braces.make(BraceEngine.Request(
                bodies: bodies, targets: maps[maps.count - 1].key.targets, standing: numbered(standing), bare: numbered(bare), bedMoves: bedMoves, settings: settings, isPicked: picked != nil,
                bedSize: bedSize, earlier: earlier, textures: textures, map: map, plan: plan), with: &builder)
            bracing = made.bracing
            plan.frames = made.frames.map(\.frame)
            solids += made.frames.flatMap(\.solids)
            times?.mark("braces")
        }
        if let trouble, plan.frames.isEmpty { throw trouble }
        let shape = solids.isEmpty ? nil : try Shape.compound(solids.map(\.shape))
        var report = Self.report(plan, map, bodies, solids)
        for (i, prop) in props.enumerated() { report.pieces[i].prop = prop }
        report.bracing = bracing
        report.angle = settings.angle
        Self.markHeld(&report, by: earlier)
        if let picked {
            for (body, faces) in picked {
                let steep = faces.subtracting(report.regions.filter { $0.body == body }.flatMap(\.faces))
                if !steep.isEmpty { report.steep[body] = steep }
            }
        }
        if picked == nil { report.checked = bodies.filter { !$0.isSupport && (step.bodies.isEmpty || step.bodies.contains($0.ref)) }.map(\.ref) }
        // Whoever picks a side too steep for fins may be after something to lean it on.
        var unheld = bracing.filter { [.firm, .unasked, .stillBed].contains($0.outcome) }.map(\.alone.risk).max() ?? .none
        if settings.braces == .off, !report.steep.isEmpty { unheld = parts(of: bodies.filter { !$0.isSupport }.map(\.shape)).map { $0.onBed(thatMoves: bedMoves).worst.risk }.max() ?? .none }
        if report.steep.isEmpty, !bracing.contains(where: { $0.outcome == .unasked }) { unheld = .none }
        return Outcome(shape: shape, mesh: Mesh(joining: solids.map(\.mesh)), report: report, warnings: Self.warnings(plan, map, report, settings, isPicked: picked != nil, unheld: unheld), plan: plan)
    }

    // MARK: What it knows

    /// The parts these bodies stand on the bed as, with these fins under them.
    private mutating func parts(of shapes: [Shape], on props: [StandingPart.Prop] = []) -> [StandingPart] {
        if let i = parts.firstIndex(where: { $0.props == props && $0.shapes.elementsEqual(shapes, by: ===) }) {
            parts.append(parts.remove(at: i))
        } else {
            parts.append((shapes, props, StandingPart.parts(of: meshes(of: shapes), on: props)))
            parts.removeFirst(max(parts.count - 2 * Self.keptMaps, 0))
        }
        return parts[parts.count - 1].parts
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
        let meshes = meshes(of: shapes, times)
        let columns = SolidColumns(meshes: meshes)
        times?.mark("columns")
        self.columns.append((shapes, columns))
        self.columns.removeFirst(max(self.columns.count - Self.keptMaps, 0))
        return columns
    }

    private mutating func meshes(of shapes: [Shape], _ times: TextureStageTimes? = nil) -> [Mesh] {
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
        let found = shapes.map { shape in meshes.first { $0.shape === shape }?.mesh ?? .empty }
        meshes.removeFirst(max(meshes.count - max(Self.keptMeshes, shapes.count), 0))
        return found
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

    /// What each group of fins does for the parts it touches.
    private static func props(_ plan: SupportPlan, _ solids: [SupportBuilder.Solid], bed: Double) -> [StandingPart.Prop] {
        zip(plan.pieces, solids).map { piece, solid in
            let fins = piece.fins.map { plan.fins[$0] }, height = fins.reduce(bed) { max($0, $1.top) } - bed
            return StandingPart.Prop(
                standing: Standing(footprint: piece.footprint, mass: solid.volume * Material.pla.density * 1e-6, center: SIMD3(piece.footprint.middle, height / 2), height: height),
                teeth: fins.flatMap { $0.teeth + $0.footTeeth + $0.ribs.flatMap(\.teeth) }.map(\.point))
        }
    }

    // MARK: Reporting

    /// What gets no fins because those of an earlier step are in the way needs none: they hold it.
    private static func markHeld(_ report: inout SupportsReport, by earlier: [UUID: SupportsReport]) {
        for i in report.regions.indices {
            let region = report.regions[i]
            // Also what is narrow enough to bridge now only because of those fins.
            guard case .leftOut = region.outcome else { continue }
            let step = earlier.first { _, other in
                // A face can have several overhangs: the nearest one is this.
                let same = other.regions.filter { $0.body == region.body && !Set($0.faces).isDisjoint(with: region.faces) }
                    .min { $0.center.distance(to: region.center) < $1.center.distance(to: region.center) }
                if case .carried = same?.outcome { return true } else { return false }
            }
            guard let step else { continue }
            report.regions[i].outcome = .leftOut(.held)
            report.regions[i].heldBy = step.key
        }
    }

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
        let looks = plan.pieces.map { piece in
            (fins: piece.fins.count, braces: 0, height: piece.fins.reduce(0) { max($0, plan.fins[$1].top - plan.fins[$1].bottom) })
        } + plan.frames.flatMap(\.pieces).map { (fins: 0, braces: $0.braces.count, height: $0.height) }
        report.pieces = zip(looks, solids).map { look, solid in
            let first = face
            face += solid.shape.faceCount
            return SupportsReport.Piece(faces: first..<face, fins: look.fins, braces: look.braces, volume: solid.volume, height: look.height)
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

    private static func warnings(_ plan: SupportPlan, _ map: OverhangMap, _ report: SupportsReport, _ settings: SupportSettings, isPicked: Bool, unheld: Stance.Risk) -> [String] {
        var all: [String] = []
        let angle = Expr(settings.angle)
        let steep = report.steep.reduce(0) { $0 + $1.value.count }
        if !isPicked {
            // Braces are something too, and so is why there are none on a bed that stays still.
            if report.regions.isEmpty, plan.frames.isEmpty, !report.bracing.contains(where: { $0.outcome == .stillBed }) { all.append("Nothing leans out more than \(angle)°, so there are no fins") }
        } else if report.regions.isEmpty {
            all.append("The picked faces don't lean out more than \(angle)°, so \(plan.frames.isEmpty ? "there are no fins" : "they need no fins")")
        } else if steep > 0 {
            all.append("\(steep == 1 ? "One of the picked faces doesn't" : "\(steep) of the picked faces don't") lean out more than \(angle)°, so \(steep == 1 ? "it needs" : "they need") no fins")
        }
        if unheld > .none { all.append("\(fall(unheld)): turn braces on to hold it") }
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
        all += report.bracing.compactMap(warning)
        if settings.thickness <= 0.45 { all.append("Fins this thin don't print with a 0.4 mm nozzle") }
        if settings.toothWidth <= 0.45 { all.append("Teeth this narrow don't print with a 0.4 mm nozzle") }
        return all
    }

    private static func fall(_ risk: Stance.Risk) -> String { "The part \(risk == .likely ? "is likely to" : "may") tip over while it prints" }

    /// What someone has to know about the braces of a part, or about having none.
    private static func warning(_ part: SupportsReport.Bracing) -> String? {
        switch part.outcome {
        case .firm, .heldByFins, .unasked, .stillBed, .bracedBefore: return nil
        case .impossible(let reason): return "\(part.alone.risk == .none ? "The part gets no braces" : fall(part.alone.risk)): it \(reason.text)"
        case .braced(let braces) where braces.hold < Stance.possible: return "\(fall(.possible)), even with braces: they help too little"
        // Braces touch it further up, so what is below that still has to print by itself.
        case .braced where part.alone.contact < 0.5: return "The part stands on a point or an edge too thin for its first layers to print: cut a little off its bottom, so it has a foot"
        // Where they hold as much as they should there is nothing to do about it. The app looks for these words.
        case .braced(let braces) where braces.hold < BraceForm.aim: return "The braces hold the part less firmly than Fillet aims for: turn on a brim in the slicer too"
        case .braced: return nil
        }
    }
}
