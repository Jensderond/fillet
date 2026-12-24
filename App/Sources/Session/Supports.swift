import FilletCore
import FilletKernel
import FilletViewport
import Foundation
import simd

extension Supports {
    /// The Supports tool, menu item and timeline step: thin plates standing in a row, like the fins.
    static let toolSymbol = "square.stack.3d.down.right"
    /// The fins in the browser, filled like the other bodies' cubes.
    static let bodySymbol = "square.stack.3d.down.right.fill"
    /// Moving the step behind the one that changed the part.
    static let refitSymbol = "arrow.right.to.line"

    /// The same step with every value at its default. Whether there are braces is a choice, like which overhangs:
    /// a step from before there were any has them off, and stays as it is.
    var plain: Supports {
        var plain = Supports(bodies: bodies, faces: faces)
        plain.braces = braces
        return plain
    }
}

/// The faces of each body that lean out too far, with the shape, angle and bed they were found for.
@MainActor
private enum OverhangFaceCache {
    static var faces: [BodyRef: (shape: Shape, angle: Double, bed: Double, faces: Set<Int>)] = [:]
}

/// What the viewport marks for the open step, kept while the step, its report and the bodies stay
/// the same: the scene is rebuilt far more often than that, and finding every face again and the
/// edges around it takes a while on a part with many.
@MainActor
private enum SupportedFaceCache {
    static var last: (step: Supports, report: SupportsReport?, shapes: [Shape],
                      targets: Set<PickTarget>, outlines: [EdgeHighlight])?
}

/// How a step's fins and braces come off, kept while they stay the same: the inspector asks at every change.
@MainActor
private enum WaysOffCache {
    static var last: (shape: Shape, ways: WaysOff)?
}

/// How a step's pieces come off, each kind with a hint of its own.
struct WaysOff: Equatable {
    /// Fins tied to the ones beside them, pulled off one by one.
    var tied = false
    /// Fins that stand alone, rocked loose.
    var loose = false
    /// There are braces.
    var braced = false
    /// Their frame holds together by thin spots that snap first. Not when they stand on one side only, or
    /// where it has no room to go around the part's ends.
    var snaps = false
    /// They all stand on one side of the part.
    var oneSided = false
}

/// Snap-off supports: fins under the overhangs Fillet finds, or under picked faces, and braces.
extension DesignSession {
    /// Fins under the picked faces that lean out. With none of those picked, Fillet finds the
    /// overhangs: of the picked bodies, else of every visible one, as the agents' tool does: a
    /// hidden body is often a model of what the part holds, which isn't printed.
    func startSupports(braces: Supports.Braces = .automatic) {
        let parts = Set(model.bodies.filter { !$0.isSupport }.map(\.ref))
        guard !parts.isEmpty else { message = "Create a body first"; return }
        let faces = overhangingSelection.compactMap { model.faceRef(body: $0.0, face: $0.1) }
        let picked = selectedBodies.filter { parts.contains($0) && selection.contains(.body($0)) }
        let bodies = !picked.isEmpty ? picked : model.bodies.map(\.ref).filter { parts.contains($0) && !hiddenBodies.contains($0) }
        selection = []
        // No bodies means every body, also one made before this step later on.
        var supports = Supports(bodies: Set(bodies) == parts || !faces.isEmpty ? [] : bodies, faces: faces)
        supports.braces = braces
        beginNewFeature(Feature(name: nextName("Supports"), .supports(supports)))
    }

    /// The overhang angle a new step starts with.
    static let supportsAngle = SupportsValue.angle.defaultValue ?? 55

    /// The Supports step being edited, if the open feature is one.
    var editingSupports: Supports? {
        if case .supports(let s) = editingFeature?.kind { return s }
        return nil
    }

    /// The step's overhang angle in degrees.
    func supportsLean(_ s: Supports) -> Double {
        (try? model.parameters.evaluator.angleDegrees(s.angle)) ?? Self.supportsAngle
    }

    /// The step's warnings for the inspector, without what the panel says by itself: which overhangs
    /// have no fins, how much of the others hangs free, which spots have none, which picked faces need
    /// none, and what may tip over.
    func inspectorWarning(for feature: Feature) -> String? {
        guard case .supports(let s) = feature.kind else { return model.warning(for: feature) }
        let listed = SupportsReport.LeftOut.allCases.filter { !$0.printsWithout }.map(\.text)
            + ["still hangs free", "no room for a fin nearby", "no fin, because it couldn't", "picked faces do", "likely to tip over",
               "may tip over", "The part gets no braces", "less firmly than Fillet aims for"]
        // Not all there is to say, once it is known how the parts stand.
            + (uprightParts != nil && s.faces.isEmpty ? ["Nothing leans out more than"] : [])
        let rest = model.warnings(for: feature).filter { warning in !listed.contains { warning.contains($0) } }
        return rest.isEmpty ? nil : rest.joined(separator: "\n")
    }

    /// What a Supports step found and made; nil until its first recompute, and when it failed.
    func supportsReport(_ id: UUID?) -> SupportsReport? { id.flatMap { model.supports[$0] } }

    /// How a Supports step's pieces come off (see ``SupportsReport/waysOff(in:)``).
    func waysOff(_ step: UUID?) -> WaysOff {
        guard let step, let report = supportsReport(step), let shape = model.body(BodyRef(step))?.shape, let mesh = model.meshes[BodyRef(step)]
        else { return WaysOff() }
        if let last = WaysOffCache.last, last.shape === shape { return last.ways }
        let ways = report.waysOff(in: mesh)
        WaysOffCache.last = (shape, ways)
        return ways
    }

    /// The Supports step whose fins or braces are picked (a face or edge of them, or the whole body).
    var selectedSupportsStep: Feature? {
        selectedBodies.lazy.filter { self.model.body($0)?.isSupport == true }.compactMap { self.document.feature($0.feature) }.first
    }

    /// The newest Supports step before the rollback marker.
    var lastSupportsStep: Feature? {
        document.activeFeatures.last { if case .supports = $0.kind { !$0.suppressed } else { false } }
    }

    // MARK: Picking

    /// The selected faces that a new Supports step can put fins under.
    var overhangingSelection: [(BodyRef, Int)] {
        selectedFaces.filter { body, face in
            model.body(body)?.isSupport == false && overhangingFaces(of: body).contains(face)
        }
    }

    /// The faces the step holds up: the picked ones, else the ones of the overhangs Fillet found.
    /// Without the overhangs that print anyway, so what is blue in the viewport is what gets fins.
    func supportedFaces(_ s: Supports) -> [FaceRef] {
        guard s.faces.isEmpty, let report = supportsReport(editing?.feature) else { return s.faces }
        var refs: [FaceRef] = []
        var seen: Set<PickTarget> = []
        for region in report.regions where region.needsFins {
            guard let shape = model.bodyBefore(region.body)?.shape else { continue }
            for i in region.faces where seen.insert(.face(body: region.body.feature, index: i)).inserted {
                guard let info = shape.faceInfoIfValid(i) else { continue }
                refs.append(FaceRef(body: region.body, signature: FaceSignature(info)))
            }
        }
        return refs
    }

    /// Gives one face fins, or takes them away: for a face that is no overhang in the list. On "All
    /// overhangs" the first one starts from the ones Fillet found.
    func toggleSupportedFace(_ ref: FaceRef, in s: inout Supports) {
        var faces = supportedFaces(s)
        if let i = position(of: ref, in: faces) { faces.remove(at: i) } else { faces.append(ref) }
        if faces.isEmpty { message = Self.lastOverhang } else { s.faces = faces }
    }

    /// A step without picks holds up every overhang, so none isn't something it can do.
    static let lastOverhang: ToastMessage = "That is the last one. Delete the step to print without fins."

    /// Why a face of `body` (as shown) can't be picked for fins, or nil when it can.
    func supportsRefusal(body: BodyRef, displayedFace index: Int) -> String? {
        guard let s = editingSupports else { return nil }
        guard model.body(body)?.isSupport == false else {
            let isBrace = supportsReport(body.feature).flatMap { report in report.piece(ofFace: index).map { report.pieces[$0].isBrace } } == true
            return isBrace ? "That's a brace. \(Theme.Copy.pick) a face that needs fins." : "That's a fin. \(Theme.Copy.pick) the face it should hold up."
        }
        // One picked earlier can always be dropped, also when it no longer leans out.
        if let ref = model.faceRefBefore(body: body, displayedFace: index), position(of: ref, in: supportedFaces(s)) != nil { return nil }
        let angle = supportsLean(s)
        if overhangingFaces(of: body, past: angle).contains(index) { return nil }
        return "This face prints without support. Turn the part over and \(Theme.Copy.pick.lowercased()) an underside."
    }

    /// Where `ref` is among `faces`: the same face even when its stored signature is from before a change.
    func position(of ref: FaceRef, in faces: [FaceRef]) -> Int? {
        if let i = faces.firstIndex(of: ref) { return i }
        guard let infos = model.bodyBefore(ref.body)?.shape.faceInfos,
            let index = ReferenceResolver.resolve(ref.signature, in: infos)
        else { return nil }
        return faces.firstIndex { $0.body == ref.body && ReferenceResolver.resolve($0.signature, in: infos) == index }
    }

    /// The faces of a body, as shown, that lean out more than `angle` from vertical somewhere above
    /// the bed. Kept per shape and angle, since the inspector and every pick ask.
    func overhangingFaces(of ref: BodyRef, past angle: Double = supportsAngle) -> Set<Int> {
        guard let body = model.body(ref), let mesh = model.meshes[ref] else { return [] }
        let bed = model.bodies.compactMap { $0.shape.bounds?.min.z }.min() ?? 0
        if let hit = OverhangFaceCache.faces[ref], hit.shape === body.shape, hit.angle == angle, hit.bed == bed { return hit.faces }
        let threshold = Float(sin(min(max(angle, 0), 90) * .pi / 180)) + 1e-6
        var faces: Set<Int> = []
        for (t, face) in mesh.triangleFaces.enumerated() where face >= 0 && !faces.contains(Int(face)) {
            let a = mesh.positions[Int(mesh.indices[3 * t])], b = mesh.positions[Int(mesh.indices[3 * t + 1])],
                c = mesh.positions[Int(mesh.indices[3 * t + 2])]
            guard max(a.z, b.z, c.z) > Float(bed) + 0.01 else { continue }
            let normal = simd_cross(b - a, c - a), length = simd_length(normal)
            if length > 1e-9, -normal.z > threshold * length { faces.insert(Int(face)) }
        }
        // A relief leans every way: a flat face goes by itself, not by its stitches.
        if !body.textures.isEmpty {
            faces = faces.filter { i in body.shape.facePlane(i).map { -$0.normal.z > Double(threshold) } ?? true }
        }
        OverhangFaceCache.faces = OverhangFaceCache.faces.filter { cached in model.bodies.contains { $0.ref == cached.key } }
        OverhangFaceCache.faces[ref] = (body.shape, angle, bed, faces)
        return faces
    }

    // MARK: Viewport

    /// The faces the step holds up, on the bodies as shown, and their outlines. They face down, so
    /// mostly the part and the fins are in front of them: picked edges show through that, thin and
    /// dashed.
    func supportsHighlight(_ s: Supports) -> (targets: Set<PickTarget>, outlines: [EdgeHighlight]) {
        let report = supportsReport(editing?.feature)
        // The bodies before the step too: the report's face numbers are theirs.
        let shapes = (model.bodies + (model.bodiesBefore ?? [])).map(\.shape)
        if let last = SupportedFaceCache.last, last.step == s, last.report == report, last.shapes.elementsEqual(shapes, by: ===) {
            return (last.targets, last.outlines)
        }
        var faces: [BodyRef: Set<Int>] = [:]
        for ref in supportedFaces(s) { if let i = model.resolve(ref) { faces[ref.body, default: []].insert(i) } }
        let outlines = overhangOutlines(faces, past: supportsLean(s))
        let targets = Set(faces.flatMap { ref, own in own.map { PickTarget.face(body: ref.feature, index: $0) } })
        SupportedFaceCache.last = (s, report, shapes, targets, outlines)
        return (targets, outlines)
    }

    /// The outlines of one overhang of the step's list, on the bodies as shown. All around a picked face
    /// that is too steep to be one.
    func outlines(of region: SupportsReport.Region) -> [EdgeHighlight] {
        guard let s = editingSupports else { return [] }
        let isSteep = supportsReport(editing?.feature)?.steep[region.body].map { !$0.isDisjoint(with: region.faces) } == true
        return overhangOutlines([region.body: shownFaces(of: region)], past: isSteep ? -90 : supportsLean(s))
    }

    /// An overhang's faces as they are numbered on its body as shown.
    func shownFaces(of region: SupportsReport.Region) -> Set<Int> {
        guard let before = model.bodyBefore(region.body)?.shape, let shown = model.body(region.body)?.shape else { return [] }
        return Set(shown === before ? region.faces
            : region.faces.compactMap { ReferenceResolver.resolve(FaceSignature(before.faceInfo($0)), in: shown.faceInfos) })
    }

    /// Around faces, given per body as shown, but only where they lean out more than `angle`.
    private func overhangOutlines(_ faces: [BodyRef: Set<Int>], past angle: Double) -> [EdgeHighlight] {
        let threshold = Float(sin(angle * .pi / 180)) - 0.02
        return model.bodies.flatMap { body -> [EdgeHighlight] in
            guard let own = faces[body.ref], let mesh = model.meshes[body.ref] else { return [] }
            // Where a round face doesn't lean out it has no overhang to outline.
            var upright: Set<SIMD3<Float>> = [], leaning: Set<SIMD3<Float>> = []
            for (t, face) in mesh.triangleFaces.enumerated() where own.contains(Int(face)) {
                for i in mesh.indices[3 * t..<3 * t + 3] {
                    if mesh.normals[Int(i)].z < -threshold { leaning.insert(mesh.positions[Int(i)]) } else { upright.insert(mesh.positions[Int(i)]) }
                }
            }
            upright.subtract(leaning)
            // Not the edges between two of them: neighbours read as one overhang.
            return mesh.edges.indices.filter { body.shape.edgeFaces($0).count(where: own.contains) == 1 }.flatMap { i in
                mesh.edges[i].split(whereSeparator: upright.contains).filter { $0.count >= 2 }
                    .map { run in EdgeHighlight(points: run.map { Vec3(Double($0.x), Double($0.y), Double($0.z)) }) }
            }
        }
    }

    /// The Supports step being edited is being recomputed for a change to it or to a parameter:
    /// until that lands, the viewport shows the fins as they were.
    var isEditedSupportsUpdating: Bool {
        guard isRecomputing, let feature = editingFeature, case .supports = feature.kind else { return false }
        return modelDocument.feature(feature.id)?.kind != feature.kind || modelDocument.parameters != document.parameters
    }
}

extension SupportsReport.Region {
    /// It gets fins, or should have had them: not one that prints without.
    var needsFins: Bool {
        if case .leftOut(let reason) = outcome { !reason.printsWithout } else { true }
    }

    /// It has fins; whether they hold all of it, see ``hangsPartly``.
    var isCarried: Bool {
        if case .carried = outcome { true } else { false }
    }
}

/// What the step did, in words.
extension SupportsReport {
    /// The overhangs that need fins, whether they got them or not.
    var needingFins: Int { regions.count { !$0.isSettled } }

    /// Something that needs fins has none near enough.
    var isOpen: Bool { regions.contains { $0.hangsPartly || !$0.isSettled && !$0.isCarried } }

    /// No fins, no braces and nothing to say why.
    var findsNothing: Bool { regions.isEmpty && steep.isEmpty && braces == 0 }

    var carried: Int { regions.count(where: \.isCarried) }

    /// What pieces weigh in PLA, printed solid as fins this thin are. All fins when nil, without braces.
    func grams(of pieces: Set<Int>? = nil) -> Double {
        let those = pieces ?? Set(self.pieces.indices.filter { !self.pieces[$0].isBrace })
        return those.reduce(0) { $0 + (self.pieces.indices.contains($1) ? self.pieces[$1].volume : 0) } / 1000 * Material.pla.density
    }

    /// How the fins come off. Ones too thin to stand alone are tied to the fins beside them and are
    /// pulled off one by one; a single fin, or a cross of them, is rocked loose. A frame of braces breaks
    /// into its sides.
    /// - Parameter mesh: the fins' body.
    func waysOff(in mesh: Mesh) -> WaysOff {
        let several = pieces.indices.filter { pieces[$0].fins > 1 }, frames = pieces.count(where: \.isBrace), standing = pieces.count - frames
        // As many pieces as sides to come off on: then nothing ties them.
        let braces = bracing.compactMap(\.braces), snaps = frames < braces.reduce(0) { $0 + $1.directions.count }
        let oneSided = !braces.isEmpty && braces.allSatisfy(\.isOneSided)
        guard !several.isEmpty else { return WaysOff(loose: standing > 0, braced: frames > 0, snaps: snaps, oneSided: oneSided) }
        // Tied fins stand side by side, so most of their walls face one way, also with arms on them (0.4
        // and up on the bench parts); in a cross they face every way (0). Angles count double: a wall's
        // two sides face opposite ways.
        var facing: [Int: (sum: SIMD2<Double>, area: Double)] = [:]
        for (t, face) in mesh.triangleFaces.enumerated() {
            guard let k = several.first(where: { pieces[$0].faces.contains(Int(face)) }) else { continue }
            let p = (0..<3).map { SIMD3<Double>(mesh.positions[Int(mesh.indices[3 * t + $0])]) }
            let n = simd_cross(p[1] - p[0], p[2] - p[0]), across = SIMD2(n.x, n.y), length = simd_length(across)
            guard length > 1e-9, abs(n.z) < 0.2 * length else { continue }
            let a = across / length
            facing[k, default: (.zero, 0)].sum += SIMD2(a.x * a.x - a.y * a.y, 2 * a.x * a.y) * length
            facing[k, default: (.zero, 0)].area += length
        }
        let tied = facing.values.count { simd_length($0.sum) > $0.area / 4 }
        return WaysOff(tied: tied > 0, loose: tied < standing, braced: frames > 0, snaps: snaps, oneSided: oneSided)
    }

    /// "9 fins".
    var finCount: String { "\(fins) \(fins == 1 ? "fin" : "fins")" }

    var braceCount: String { "\(braces) \(braces == 1 ? "brace" : "braces")" }

    var braces: Int { bracing.compactMap(\.braces).reduce(0) { $0 + $1.count } }

    /// Everything it made: "9 fins and 6 braces".
    var made: String {
        braces == 0 ? finCount : fins == 0 ? braceCount : "\(finCount) and \(braceCount)"
    }

    /// What it made and for what: "9 fins carry 2 overhangs, 6 braces against tipping over".
    var spoken: String {
        let against = braces == 0 ? [] : ["\(braceCount) against tipping over"]
        return ((fins > 0 || against.isEmpty ? [headline] : []) + against).joined(separator: ", ")
    }

    /// What there is to call the step's pieces together.
    var pieceNoun: String { braces == 0 ? "fins" : fins == 0 ? "braces" : "fins and braces" }

    /// "9 fins carry 2 overhangs", and when that isn't all: "9 fins carry 2 of 3 overhangs, 1 in part".
    var headline: String {
        guard fins > 0 else { return "No fins" }
        let needing = needingFins, partly = regions.count(where: \.hangsPartly)
        return "\(finCount) \(fins == 1 ? "carries" : "carry") \(carried < needing ? "\(carried) of \(needing)" : "\(carried)") \(max(carried, needing) == 1 ? "overhang" : "overhangs")"
            + (partly == 0 ? "" : carried == 1 ? ", but not all of it" : ", \(partly) in part")
    }

    /// What to say of spots without a fin: "2 spots without a fin" and "A fin couldn't stand there".
    static func text(for spots: [BareSpot]) -> (title: String, reasons: String) {
        let reasons = [BareSpot.Reason.unsteady, .stuck, .noRoom].filter { reason in spots.contains { $0.reason == reason } }.map(\.text)
        return ("\(spots.count) \(spots.count == 1 ? "spot" : "spots") without a fin", "A fin " + reasons.joined(separator: ", or "))
    }

    /// What got no fins because it prints without, and why: "2 left out" and "They reach out too
    /// little to need fins, or are narrow enough to bridge". The ones that do need fins are in the list
    /// of overhangs, and the ones another step holds have a line of their own.
    var leftOut: (title: String, reasons: String, regions: [Region])? {
        let counts = LeftOut.allCases.filter { $0.printsWithout && $0 != .held }
            .map { reason in (reason: reason, n: regions.count { $0.outcome == .leftOut(reason) }) }.filter { $0.n > 0 }
        guard !counts.isEmpty else { return nil }
        let left = regions.filter { if case .leftOut(let reason) = $0.outcome { reason.printsWithout && reason != .held } else { false } }
        let total = counts.reduce(0) { $0 + $1.n }
        // A detailed part has around a hundred slivers, for every reason there is.
        guard total <= 20 else { return ("\(total) small ones left out", "Too short, narrow or gradual to need fins", left) }
        let reasons = counts.map { total == 1 ? $0.reason.text : $0.reason.pluralText }.joined(separator: ", or ")
        return ("\(total) left out", (total == 1 ? "It " : "They ") + reasons, left)
    }
}

extension SupportsReport.BareSpot.Reason {
    /// After "A fin": why there is none.
    var text: String {
        switch self {
        case .unsteady: "couldn't stand there"
        case .stuck: "couldn't come out from there"
        case .noRoom: "had no room at a corner"
        case .tooFar: "is too far away"
        }
    }
}

extension SupportsReport.LeftOut {
    /// ``text`` for more than one overhang: "reach out too little to need fins".
    var pluralText: String {
        let words = text.split(separator: " ", maxSplits: 1).map(String.init)
        let verb = switch words[0] {
        case "is": "are"
        case "has": "have"
        case let word where word.hasSuffix("ches"): String(word.dropLast(2))
        case let word where word.hasSuffix("s"): String(word.dropLast())
        default: words[0]
        }
        return ([verb] + words.dropFirst()).joined(separator: " ")
    }
}
