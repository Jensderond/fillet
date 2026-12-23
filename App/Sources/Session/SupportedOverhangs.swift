import FilletCore
import FilletKernel
import FilletViewport
import Foundation
import simd

/// One overhang in the open Supports step's list.
struct SupportedOverhang: Identifiable, Equatable {
    /// Its place in the step's report.
    var id: Int
    /// "Overhang at 30 mm, left".
    var name: String
    var region: SupportsReport.Region
    /// The step looks after it.
    var isOn: Bool
    /// Fins under it; nil while it is off, or not made yet.
    var fins: Int?
    /// Why it has none although the step looks after it.
    var problem: String?
}

/// Every overhang the open step could hold up, also the ones it leaves alone: with faces picked its
/// report only has those.
struct FoundOverhangs {
    var shapes: [Shape]
    var angle: Double
    var regions: [SupportsReport.Region]
}

/// Choosing which overhangs get fins, one overhang at a time: in the list, by a tap on its fins, or
/// by one on its underside.
extension DesignSession {
    /// The bodies the open step stands fins under, as it finds them.
    private var bodiesUnderSupport: [EvaluatedBody] { (model.bodiesBefore ?? model.bodies).filter { !$0.isSupport } }

    /// What `foundOverhangs` has to be found again for.
    struct OverhangSearch: Hashable {
        var step: UUID
        var revision: Int
        var picks: Bool
    }

    var overhangSearch: OverhangSearch? {
        guard let id = editing?.feature, let s = editingSupports, !isRecomputing else { return nil }
        return OverhangSearch(step: id, revision: modelRevision, picks: !s.faces.isEmpty)
    }

    /// Keeps every overhang of the part at hand. On "All overhangs" the step's own report has them.
    /// With faces picked they are looked up once, by trying the step without its picks.
    func findOverhangs() async {
        guard let search = overhangSearch, let s = editingSupports else { return }
        let shapes = bodiesUnderSupport.map(\.shape), angle = supportsLean(s)
        if s.faces.isEmpty {
            if let report = supportsReport(search.step) { foundOverhangs = FoundOverhangs(shapes: shapes, angle: angle, regions: report.regions) }
            return
        }
        if let found = foundOverhangs, found.angle == angle, found.shapes.elementsEqual(shapes, by: ===) { return }
        var trial = modelDocument
        guard let i = trial.index(of: search.step) else { return }
        // Only up to the step: what comes after it has no say in this.
        trial.moveRollbackMarker(to: i + 1)
        let parts = bodiesUnderSupport.map(\.ref)
        let printed = parts.filter { ref in !hiddenBodies.contains(ref) || s.faces.contains { $0.body == ref } }
        var all = s
        all.faces = []
        all.bodies = printed.count == parts.count ? [] : printed
        trial.features[i].kind = .supports(all)
        let model = await preview(trial, before: search.step)
        guard !Task.isCancelled, overhangSearch == search, let report = model.supports[search.step] else { return }
        foundOverhangs = FoundOverhangs(shapes: shapes, angle: angle, regions: report.regions)
    }

    /// The overhangs for the open step's list: those it couldn't give fins first, then from the bed up.
    var supportedOverhangs: [SupportedOverhang] {
        guard let s = editingSupports, let id = editing?.feature else { return [] }
        let report = supportsReport(id), shapes = bodiesUnderSupport.map(\.shape)
        let known = foundOverhangs.flatMap { $0.shapes.elementsEqual(shapes, by: ===) ? $0.regions : nil } ?? report?.regions ?? []
        let regions = known.filter { !$0.isSettled }
        let names = overhangNames(regions)
        let picked = pickedSupportFaces(s)
        let isCurrent = !isEditedSupportsUpdating
        /// The listed overhang a piece in the report is of: with only some faces picked it may be in pieces.
        func whole(_ piece: SupportsReport.Region) -> Int? {
            regions.indices.filter { regions[$0].body == piece.body && !Set(regions[$0].faces).isDisjoint(with: piece.faces) }
                .min { regions[$0].center.distance(to: piece.center) < regions[$1].center.distance(to: piece.center) }
        }
        let made = Dictionary(grouping: (report?.regions ?? []).filter { !$0.isSettled }) { whole($0) ?? -1 }
        return regions.enumerated().map { i, region in
            let isOn = s.faces.isEmpty || picked[region.body].map { !$0.isDisjoint(with: region.faces) } == true
            var row = SupportedOverhang(id: i, name: names[i], region: region, isOn: isOn)
            guard isOn, isCurrent, report != nil else { return row }
            let pieces = made[i] ?? []
            let fins = pieces.reduce(0) { if case .carried(let n) = $1.outcome { $0 + n } else { $0 } }
            row.fins = fins
            if fins == 0, case .leftOut(let reason)? = pieces.first?.outcome { row.problem = reason.text.sentence }
            return row
        }.sorted { ($0.problem == nil ? 1 : 0, $0.region.lowest, $0.id) < ($1.problem == nil ? 1 : 0, $1.region.lowest, $1.id) }
    }

    /// The picked faces as they are numbered on the bodies the step finds.
    private func pickedSupportFaces(_ s: Supports) -> [BodyRef: Set<Int>] {
        var picked: [BodyRef: Set<Int>] = [:]
        for ref in s.faces {
            if let infos = model.bodyBefore(ref.body)?.shape.faceInfos, let i = ReferenceResolver.resolve(ref.signature, in: infos) {
                picked[ref.body, default: []].insert(i)
            }
        }
        return picked
    }

    /// "Overhang at 30 mm", after its body when the design has several, and with its side when two
    /// are at the same height.
    private func overhangNames(_ regions: [SupportsReport.Region]) -> [String] {
        let several = Set(regions.map(\.body)).count > 1
        let bed = model.bodies.compactMap { $0.shape.bounds?.min.z }.min() ?? 0
        let names = regions.map { r in
            "\(several ? model.bodyBefore(r.body)?.name ?? "Overhang" : "Overhang") at \(ExprField.format(((r.lowest - bed) * 10).rounded() / 10)) mm"
        }
        return names.indices.map { i in
            let twins = names.indices.filter { names[$0] == names[i] }
            guard twins.count > 1 else { return names[i] }
            func side(_ value: (SupportsReport.Region) -> Double, _ low: String, _ high: String) -> String? {
                let all = twins.map { value(regions[$0]) }, own = value(regions[i])
                guard let least = all.min(), let most = all.max(), most - least > 1 else { return nil }
                return own < least + (most - least) / 3 ? low : own > most - (most - least) / 3 ? high : "middle"
            }
            let sides = [side({ $0.center.y }, "front", "back"), side({ $0.center.x }, "left", "right")].compactMap(\.self)
            return sides.isEmpty ? "\(names[i]) (\((twins.firstIndex(of: i) ?? 0) + 1))" : "\(names[i]), \(sides.joined(separator: " "))"
        }
    }

    // MARK: Switching them

    /// Gives overhangs fins or takes them away. From "All overhangs" the others stay as they are.
    func setSupported(_ overhangs: [SupportedOverhang], _ on: Bool) {
        guard var s = editingSupports, !overhangs.isEmpty else { return }
        var faces = supportedFaces(s)
        for o in overhangs {
            guard let infos = model.bodyBefore(o.region.body)?.shape.faceInfos else { continue }
            for i in o.region.faces where infos.indices.contains(i) {
                let ref = FaceRef(body: o.region.body, signature: FaceSignature(infos[i]))
                let at = position(of: ref, in: faces)
                if on, at == nil { faces.append(ref) } else if !on, let at { faces.remove(at: at) }
            }
        }
        guard !faces.isEmpty else {
            message = Self.lastOverhang
            return
        }
        // All of them on is "All overhangs" again, which also takes in ones the part gets later.
        let switched = Set(overhangs.map(\.id))
        let allOn = supportedOverhangs.allSatisfy { switched.contains($0.id) ? on : $0.isOn }
        s.faces = allOn ? [] : faces
        shownOverhangs = []
        updateEditing { $0.kind = .supports(s) }
    }

    /// A tap while the step is open: on fins or an underside it switches that overhang.
    func supportsTapped(_ target: PickTarget?, hit: PickHit?) {
        guard case .face(let bodyID, let index) = target else { return }
        let body = BodyRef(bodyID), rows = supportedOverhangs
        if model.body(body)?.isSupport == true {
            guard body.feature == editing?.feature else { message = "These fins are from another step. Edit that one to change them."; return }
            guard let point = hit?.point, let row = overhang(over: point, among: rows.filter(\.isOn)) else { return }
            setSupported([row], false)
        } else if let row = overhang(on: body, displayedFace: index, near: hit?.point, among: rows) {
            setSupported([row], !row.isOn)
        } else if let reason = supportsRefusal(body: body, displayedFace: index) {
            message = ToastMessage(reason)
        } else {
            // One that Fillet leaves out by itself, too small or narrow to need fins. It can be asked for.
            toggleEditingFace(body: body, displayedFace: index, single: false)
        }
    }

    /// The overhang a face of a part belongs to; a long face can have several, then the nearest.
    func overhang(on body: BodyRef, displayedFace index: Int, near point: Vec3?, among rows: [SupportedOverhang]) -> SupportedOverhang? {
        guard let ref = model.faceRefBefore(body: body, displayedFace: index), let infos = model.bodyBefore(body)?.shape.faceInfos,
            let i = ReferenceResolver.resolve(ref.signature, in: infos)
        else { return nil }
        let own = rows.filter { $0.region.body == body && $0.region.faces.contains(i) }
        guard let point else { return own.first }
        return own.min { $0.region.center.distance(to: point) < $1.region.center.distance(to: point) }
    }

    /// The overhang a fin holds: the one right above `point` on it, or else the nearest seen from above.
    func overhang(over point: Vec3, among rows: [SupportedOverhang]) -> SupportedOverhang? {
        let p = SIMD2(point.x, point.y)
        func distance(_ row: SupportedOverhang) -> Double {
            guard let shown = model.body(row.region.body)?.shape, let before = model.bodyBefore(row.region.body)?.shape,
                let mesh = model.meshes[row.region.body]
            else { return .infinity }
            let faces = shown === before ? Set(row.region.faces)
                : Set(row.region.faces.compactMap { ReferenceResolver.resolve(FaceSignature(before.faceInfo($0)), in: shown.faceInfos) })
            var nearest = Double.infinity
            for (t, face) in mesh.triangleFaces.enumerated() where faces.contains(Int(face)) {
                let corners = (0..<3).map { SIMD3<Double>(mesh.positions[Int(mesh.indices[3 * t + $0])]) }
                // A fin reaches up to what it holds, so what is below the tap isn't it.
                guard max(corners[0].z, corners[1].z, corners[2].z) > point.z - 0.5 else { continue }
                nearest = min(nearest, Self.distance(p, corners.map { SIMD2($0.x, $0.y) }))
                if nearest == 0 { return 0 }
            }
            return nearest
        }
        return rows.map { (row: $0, distance: distance($0)) }.filter { $0.distance.isFinite }
            .min { ($0.distance, $0.row.region.lowest) < ($1.distance, $1.row.region.lowest) }?.row
    }

    /// How far `p` is from a triangle in the plane; 0 inside it.
    private static func distance(_ p: SIMD2<Double>, _ c: [SIMD2<Double>]) -> Double {
        func side(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) }
        let s = [side(c[0], c[1]), side(c[1], c[2]), side(c[2], c[0])]
        if s.allSatisfy({ $0 >= 0 }) || s.allSatisfy({ $0 <= 0 }) { return 0 }
        return [(c[0], c[1]), (c[1], c[2]), (c[2], c[0])].map { a, b in
            let d = b - a, t = min(max(simd_dot(p - a, d) / max(simd_length_squared(d), 1e-12), 0), 1)
            return simd_distance(p, a + d * t)
        }.min() ?? .infinity
    }

    /// A selection box adds the overhangs in it; with ⌘ it takes them away when all have fins.
    func supportsBoxed(_ targets: [PickTarget], toggle: Bool) {
        let rows = supportedOverhangs
        var boxed: [SupportedOverhang] = []
        for case .face(let b, let i) in targets {
            if let row = overhang(on: BodyRef(b), displayedFace: i, near: nil, among: rows), !boxed.contains(row) { boxed.append(row) }
        }
        let off = boxed.filter { !$0.isOn }
        if !off.isEmpty { setSupported(off, true) } else if toggle { setSupported(boxed, false) }
    }

    // MARK: Showing one

    /// Looks at overhangs from below and outlines them alone, so a line in the panel can be found on
    /// the part. A second time the ones with fins are outlined again.
    func show(_ regions: [SupportsReport.Region]) {
        guard shownOverhangs != regions, let bounds = Bounds3(points: regions.map(\.center)) else { shownOverhangs = []; return }
        shownOverhangs = regions
        lookUp(at: bounds.center, size: max(bounds.size.length, regions.map(\.area).max()?.squareRoot() ?? 0))
    }
}

extension String {
    /// With a capital first letter.
    var sentence: String { prefix(1).uppercased() + dropFirst() }
}
