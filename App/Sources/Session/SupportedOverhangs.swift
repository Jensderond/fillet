import FilletCore
import FilletKernel
import FilletViewport
import Foundation

/// One overhang in the open Supports step's list.
struct SupportedOverhang: Identifiable, Equatable {
    /// Its place in the step's report.
    var id: Int
    /// "Overhang at 30 mm, left".
    var name: String
    var region: SupportsReport.Region
    /// The step looks after it.
    var isOn: Bool
    /// What the step made of it: with only some of its faces picked it may be in pieces.
    var made: [SupportsReport.Region] = []
    /// Fins under it; nil while it is off, or not made yet.
    var fins: Int?
    /// Why it has none although the step looks after it.
    var problem: String?
    /// What of it hangs free although it has fins, in mm²; 0 when it is held all over.
    var hanging: Double { made.reduce(0) { $1.hangsPartly ? $0 + $1.bareArea : $0 } }
    /// It gets fins, and they hold all of it.
    var isHeld: Bool { isOn && problem == nil && hanging == 0 }
}

/// A picked face that gets no fins of this step, and why it needs none.
struct SettledPick: Identifiable, Equatable {
    var id: Int
    /// "Side at 8 mm", or as in the list of overhangs.
    var name: String
    var reason: String
    /// Leans out too little for an overhang, so it is looked at from the side.
    var isSteep: Bool
    var region: SupportsReport.Region
}

/// What the step's panel points out on the part: overhangs, or places without a fin.
struct ShownOverhangs: Equatable {
    var regions: [SupportsReport.Region] = []
    var spots: [SupportsReport.BareSpot] = []

    var isEmpty: Bool { regions.isEmpty && spots.isEmpty }
}

/// Where overhangs hang free, kept while the step's report and the bodies stay the same: the scene is
/// rebuilt far more often than that.
@MainActor
private enum OpenPatchCache {
    static var last: (report: SupportsReport, shapes: [Shape], patches: [(region: SupportsReport.Region, patch: OverhangPatch?)])?
    static var spots: (shown: [SupportsReport.BareSpot], report: SupportsReport, patches: [OverhangPatch])?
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

    /// The overhangs for the open step's list: those without fins first, then those that hang free for
    /// a part, then from the bed up.
    var supportedOverhangs: [SupportedOverhang] {
        guard let s = editingSupports, let id = editing?.feature else { return [] }
        let report = supportsReport(id), shapes = bodiesUnderSupport.map(\.shape)
        let known = foundOverhangs.flatMap { $0.shapes.elementsEqual(shapes, by: ===) ? $0.regions : nil } ?? report?.regions ?? []
        let regions = known.filter { !$0.isSettled }
        let names = overhangNames(regions)
        let picked = pickedSupportFaces(s)
        let isCurrent = !isEditedSupportsUpdating
        /// The listed overhang that one in the report is, or is a part of.
        func whole(_ piece: SupportsReport.Region) -> Int? {
            regions.indices.filter { regions[$0].body == piece.body && !Set(regions[$0].faces).isDisjoint(with: piece.faces) }
                .min { regions[$0].center.distance(to: piece.center) < regions[$1].center.distance(to: piece.center) }
        }
        let made = Dictionary(grouping: (report?.regions ?? []).filter { !$0.isSettled }) { whole($0) ?? -1 }
        // Picked ones that another step holds have a line of their own (``settledPicks``).
        let held = s.faces.isEmpty ? [] : heldRegions
        return regions.enumerated().filter { i, region in
            made[i] != nil || !held.contains { $0.body == region.body && !Set($0.faces).isDisjoint(with: region.faces) }
        }.map { i, region in
            let isOn = s.faces.isEmpty || picked[region.body].map { !$0.isDisjoint(with: region.faces) } == true
            var row = SupportedOverhang(id: i, name: names[i], region: region, isOn: isOn)
            guard isOn, isCurrent, report != nil else { return row }
            row.made = made[i] ?? []
            let fins = row.made.reduce(0) { if case .carried(let n) = $1.outcome { $0 + n } else { $0 } }
            row.fins = fins
            if fins == 0, case .leftOut(let reason)? = row.made.first?.outcome { row.problem = reason.text.sentence }
            return row
        }.sorted { a, b in
            func rank(_ row: SupportedOverhang) -> Int { row.problem != nil ? 0 : row.hanging > 0 ? 1 : 2 }
            return (rank(a), a.region.lowest, a.id) < (rank(b), b.region.lowest, b.id)
        }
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
            if sides.isEmpty { return "\(names[i]) (\((twins.firstIndex(of: i) ?? 0) + 1))" }
            return "\(names[i]), \(Set(sides) == ["middle"] ? "middle" : sides.joined(separator: " "))"
        }
    }

    /// The picked faces that need no fins of this step: too steep for it, or held by another step. In a
    /// list of what is picked they'd be missed.
    var settledPicks: [SettledPick] {
        guard let s = editingSupports, !s.faces.isEmpty, !isEditedSupportsUpdating, let report = supportsReport(editing?.feature) else { return [] }
        let held = heldRegions
        let bed = model.bodies.compactMap { $0.shape.bounds?.min.z }.min() ?? 0
        var picks = zip(held, overhangNames(held)).map { region, name in
            SettledPick(id: 0, name: name, reason: heldBy(region), isSteep: false, region: region)
        }
        for body in model.bodies.map(\.ref) {
            for face in (report.steep[body] ?? []).sorted() {
                guard let info = model.bodyBefore(body)?.shape.faceInfoIfValid(face) else { continue }
                let lowest = info.boundsMin.z
                let region = SupportsReport.Region(body: body, faces: [face], area: info.area, center: info.centroid, lowest: lowest,
                                                   outcome: .leftOut(.gradual))
                picks.append(SettledPick(id: 0, name: "Side at \(ExprField.format(((lowest - bed) * 10).rounded() / 10)) mm",
                                         reason: "Steep enough to print without fins", isSteep: true, region: region))
            }
        }
        return picks.enumerated().map { i, pick in
            var pick = pick
            pick.id = i
            return pick
        }
    }

    /// The overhangs that an earlier step holds, each once: between that step's fins they are in strips.
    private var heldRegions: [SupportsReport.Region] {
        var whole: [SupportsReport.Region] = []
        for part in supportsReport(editing?.feature)?.regions ?? [] where part.outcome == .leftOut(.held) {
            guard let i = whole.firstIndex(where: { $0.body == part.body && $0.heldBy == part.heldBy && !Set($0.faces).isDisjoint(with: part.faces) }) else {
                whole.append(part)
                continue
            }
            if part.area > whole[i].area { whole[i].center = part.center }
            whole[i].faces = Set(whole[i].faces + part.faces).sorted()
            whole[i].area += part.area
            whole[i].lowest = min(whole[i].lowest, part.lowest)
        }
        return whole.filter { $0.area > 4 }
    }

    /// "Held up by Supports 1 already".
    private func heldBy(_ region: SupportsReport.Region) -> String {
        "Held up by \(region.heldBy.flatMap { document.feature($0)?.name } ?? "another step") already"
    }

    /// On "All overhangs", the ones that an earlier step holds.
    var heldBefore: (title: String, detail: String, regions: [SupportsReport.Region])? {
        guard editingSupports?.faces.isEmpty == true else { return nil }
        let held = heldRegions
        let steps = Set(held.compactMap(\.heldBy)).compactMap { document.feature($0)?.name }.sorted()
        guard !held.isEmpty else { return nil }
        return ("\(held.count) \(held.count == 1 ? "overhang is" : "overhangs are") held already",
                "By the fins of \(steps.isEmpty ? "another step" : steps.formatted(.list(type: .and)))", held)
    }

    // MARK: Switching them

    /// Drops a picked face that needs no fins. The other picks stay as they are.
    func drop(_ pick: SettledPick) {
        guard var s = editingSupports, let infos = model.bodyBefore(pick.region.body)?.shape.faceInfos else { return }
        for i in pick.region.faces where infos.indices.contains(i) {
            if let at = position(of: FaceRef(body: pick.region.body, signature: FaceSignature(infos[i])), in: s.faces) { s.faces.remove(at: at) }
        }
        guard !s.faces.isEmpty else {
            message = Self.lastOverhang
            return
        }
        shownOverhangs = ShownOverhangs()
        updateEditing { $0.kind = .supports(s) }
    }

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
        shownOverhangs = ShownOverhangs()
        updateEditing { $0.kind = .supports(s) }
    }

    /// A tap while the step is open: on fins or an underside it switches that overhang.
    func supportsTapped(_ target: PickTarget?, hit: PickHit?) {
        guard case .face(let bodyID, let index) = target else { return }
        let body = BodyRef(bodyID), rows = supportedOverhangs
        if model.body(body)?.isSupport == true {
            guard body.feature == editing?.feature else { message = "These fins are from another step. Edit that one to change them."; return }
            guard let report = supportsReport(body.feature), let piece = report.piece(ofFace: index) else { return }
            // Dropping one would take the whole frame along, which nobody expects from a tap.
            guard !report.pieces[piece].isBrace else { message = Self.brace; return }
            // Fins that are tied together go together, with all they hold.
            let held = report.regions(heldBy: piece).map { report.regions[$0] }
            setSupported(rows.filter { $0.isOn && !Set($0.made).isDisjoint(with: held) }, false)
        } else if let row = overhang(on: body, displayedFace: index, near: hit?.point, among: rows) {
            setSupported([row], !row.isOn)
        } else if let reason = supportsRefusal(body: body, displayedFace: index) {
            message = ToastMessage(reason)
        } else {
            // One that Fillet leaves out by itself, too small or narrow to need fins. It can be asked for.
            toggleEditingFace(body: body, displayedFace: index, single: false)
        }
    }

    static let brace: ToastMessage = "That's a brace, to keep the part upright. Set Braces to Off in the panel to print without them."

    /// The overhang a face of a part belongs to; a long face can have several, then the nearest.
    func overhang(on body: BodyRef, displayedFace index: Int, near point: Vec3?, among rows: [SupportedOverhang]) -> SupportedOverhang? {
        guard let ref = model.faceRefBefore(body: body, displayedFace: index), let infos = model.bodyBefore(body)?.shape.faceInfos,
            let i = ReferenceResolver.resolve(ref.signature, in: infos)
        else { return nil }
        let own = rows.filter { $0.region.body == body && $0.region.faces.contains(i) }
        guard let point else { return own.first }
        return own.min { $0.region.center.distance(to: point) < $1.region.center.distance(to: point) }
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
    /// the part. Of one that hangs free for a part, that part is what to look at. A second time the
    /// ones with fins are outlined again.
    func show(_ shown: ShownOverhangs) {
        guard shownOverhangs != shown, let around = Bounds3(points: shown.regions.map(\.center) + shown.spots.map(\.point)) else {
            shownOverhangs = ShownOverhangs()
            return
        }
        shownOverhangs = shown
        // A side that is too steep to be an overhang shows from beside the part, not from below.
        if shown.regions.contains(where: { region in settledPicks.contains { $0.isSteep && $0.region == region } }) {
            lookUp(at: around.center, size: shown.regions.map(\.area).max()?.squareRoot() ?? 0, pitch: 0.2)
            return
        }
        if let open = shownPatches.map(\.bounds).reduce(nil, { $0?.union($1) ?? $1 }) as Bounds3? {
            lookUp(at: open.center, size: open.size.length)
        } else {
            lookUp(at: around.center, size: max(around.size.length, shown.regions.map(\.area).max()?.squareRoot() ?? 0))
        }
    }

    /// Patches over what hangs free of the overhangs shown, or over the places without a fin.
    var shownPatches: [OverhangPatch] {
        guard !shownOverhangs.isEmpty, let report = supportsReport(editing?.feature) else { return [] }
        guard shownOverhangs.spots.isEmpty else {
            if let last = OpenPatchCache.spots, last.shown == shownOverhangs.spots, last.report == report { return last.patches }
            // One that a change to the step did away with has nothing to show.
            let spots = shownOverhangs.spots.filter(report.bareSpots.contains)
            let surface = spots.isEmpty ? [] : report.regions.filter { !$0.pieces.isEmpty }.flatMap(shownSurface)
            let patches = spots.compactMap { OverhangPatch(of: surface, around: [$0.point.simd], area: OverhangPatch.markerArea, fins: nil) }
            OpenPatchCache.spots = (shownOverhangs.spots, report, patches)
            return patches
        }
        let made = supportedOverhangs.filter { shownOverhangs.regions.contains($0.region) }.flatMap(\.made).filter(\.hangsPartly)
        return made.isEmpty ? [] : openPatches(report).filter { made.contains($0.region) }.compactMap(\.patch)
    }

    /// Where the open step's overhangs hang free although they have fins.
    private func openPatches(_ report: SupportsReport) -> [(region: SupportsReport.Region, patch: OverhangPatch?)] {
        guard report.regions.contains(where: \.hangsPartly) else { return [] }
        let shapes = model.bodies.map(\.shape)
        if let last = OpenPatchCache.last, last.report == report, last.shapes.elementsEqual(shapes, by: ===) { return last.patches }
        let patches = report.openPatches(fins: editing.flatMap { model.meshes[BodyRef($0.feature)] }, surface: shownSurface)
        OpenPatchCache.last = (report, shapes, patches)
        return patches
    }

    /// The spots without a fin on overhangs that hold all the same. Not one where the overhang hangs
    /// free: its own line in the list says that.
    var spotsWithoutFin: [SupportsReport.BareSpot] {
        guard let report = supportsReport(editing?.feature) else { return [] }
        let spots = report.bareSpots.filter { $0.reason != .tooFar }
        guard !spots.isEmpty else { return [] }
        let open = openPatches(report).compactMap(\.patch)
        return spots.filter { spot in !open.contains { $0.isNear(spot.point) } }
    }

    /// An overhang of the open step's report on the body as shown.
    private func shownSurface(of region: SupportsReport.Region) -> OverhangPatch.Surface {
        guard let s = editingSupports, let mesh = model.meshes[region.body] else { return [] }
        return OverhangPatch.surface(shownFaces(of: region), of: mesh, past: supportsLean(s))
    }
}

extension String {
    /// With a capital first letter.
    var sentence: String { prefix(1).uppercased() + dropFirst() }
}
