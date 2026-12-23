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

/// Snap-off supports: fins under the overhangs Fillet finds, or under picked faces.
extension DesignSession {
    /// Fins under the picked faces that lean out. With none of those picked, Fillet finds the
    /// overhangs: of the picked bodies, else of every visible one, as the agents' tool does: a
    /// hidden body is often a model of what the part holds, which isn't printed. `angle` is what
    /// counts as an overhang, the step's default when nil.
    func startSupports(angle: Double? = nil) {
        let parts = Set(model.bodies.filter { !$0.isSupport }.map(\.ref))
        guard !parts.isEmpty else { message = "Create a body first"; return }
        let faces = overhangingSelection.compactMap { model.faceRef(body: $0.0, face: $0.1) }
        let picked = selectedBodies.filter { parts.contains($0) && selection.contains(.body($0)) }
        let bodies = !picked.isEmpty ? picked : model.bodies.map(\.ref).filter { parts.contains($0) && !hiddenBodies.contains($0) }
        selection = []
        beginNewFeature(Feature(name: nextName("Supports"), .supports(Supports(
            // No bodies means every body, also one made before this step later on.
            bodies: Set(bodies) == parts || !faces.isEmpty ? [] : bodies, faces: faces, angle.map { [.angle: Expr($0)] } ?? [:]))))
    }

    /// Fins for what the print check found. The check may count gentler slopes than the step does
    /// (45° unless changed); when those are all there is, the step takes the check's angle, so it
    /// never answers "no overhangs" to the one that was just pointed out.
    func startSupportsFromCheck() {
        selection = []
        let steep = model.bodies.contains { body in
            !body.isSupport && !hiddenBodies.contains(body.ref) && !overhangingFaces(of: body.ref).isEmpty
        }
        startSupports(angle: steep ? nil : min(overhangAngle, Self.supportsAngle))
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

    /// What a Supports step found and made; nil until its first recompute, and when it failed.
    func supportsReport(_ id: UUID?) -> SupportsReport? { id.flatMap { model.supports[$0] } }

    /// The Supports step whose fins are picked (a face or edge of them, or the whole body).
    var selectedSupportsStep: Feature? {
        selectedBodies.lazy.filter { self.model.body($0)?.isSupport == true }.compactMap { self.document.feature($0.feature) }.first
    }

    /// The newest Supports step before the rollback marker.
    var lastSupportsStep: Feature? {
        document.activeFeatures.last { if case .supports = $0.kind { !$0.suppressed } else { false } }
    }

    /// The last step that changed a part after the open Supports step made fins for it, when that is
    /// so and the step can move behind it: the fins fit the part as it was (the step warns).
    var stepSupportsShouldFollow: Feature? {
        guard let id = editing?.feature, let own = document.index(of: id), let report = model.supports[id] else { return nil }
        let fins = model.body(BodyRef(id))
        let changes = report.regions.compactMap { region -> Int? in
            guard case .carried = region.outcome, let last = model.body(region.body)?.lastFeature, last != fins?.lastFeature else { return nil }
            return document.index(of: last)
        }
        guard let target = changes.max(), target > own, document.canMoveFeature(id, to: target) else { return nil }
        return document.features[target]
    }

    /// Moves the open Supports step right behind `step`, as part of its edit.
    func moveSupports(behind step: UUID) {
        guard let id = editing?.feature else { return }
        updateEditingDocument { doc in
            if let target = doc.index(of: step) { try? doc.moveFeature(id, to: target) }
        }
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

    /// A tap on a face while the step is open: gives it fins, or takes them away. On "All
    /// overhangs" the first tap starts from the ones Fillet found.
    func toggleSupportedFace(_ ref: FaceRef, in s: inout Supports) {
        var faces = supportedFaces(s)
        if let i = position(of: ref, in: faces) {
            faces.remove(at: i)
            // No picks means all of them, so the last one can't go this way.
            if faces.isEmpty { message = "With no faces picked, every overhang gets fins." }
        } else {
            faces.append(ref)
        }
        s.faces = faces
    }

    /// Why a face of `body` (as shown) can't be picked for fins, or nil when it can.
    func supportsRefusal(body: BodyRef, displayedFace index: Int) -> String? {
        guard let s = editingSupports else { return nil }
        guard model.body(body)?.isSupport == false else { return "That's a fin. \(Theme.Copy.pick) the face it should hold up." }
        // One picked earlier can always be dropped, also when it no longer leans out.
        if let ref = model.faceRefBefore(body: body, displayedFace: index), position(of: ref, in: supportedFaces(s)) != nil { return nil }
        let angle = supportsLean(s)
        if overhangingFaces(of: body, past: angle).contains(index) { return nil }
        return "That face doesn't lean out past \(ExprField.format(angle))°. \(Theme.Copy.pick) one from below."
    }

    /// Where `ref` is among `faces`: the same face even when its stored signature is from before a change.
    private func position(of ref: FaceRef, in faces: [FaceRef]) -> Int? {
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
        let threshold = Float(sin(supportsLean(s) * .pi / 180)) - 0.02
        let outlines = model.bodies.flatMap { body -> [EdgeHighlight] in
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
        let targets = Set(faces.flatMap { ref, own in own.map { PickTarget.face(body: ref.feature, index: $0) } })
        SupportedFaceCache.last = (s, report, shapes, targets, outlines)
        return (targets, outlines)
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
}

/// What the step did, in words.
extension SupportsReport {
    /// The overhangs that need fins, whether they got them or not.
    var needingFins: Int { regions.count(where: \.needsFins) }

    var carried: Int { regions.count { if case .carried = $0.outcome { true } else { false } } }

    /// "9 fins".
    var finCount: String { "\(fins) \(fins == 1 ? "fin" : "fins")" }

    /// "9 fins carry 2 overhangs".
    var headline: String {
        fins == 0 ? "No fins" : "\(finCount) \(fins == 1 ? "carries" : "carry") \(carried) \(carried == 1 ? "overhang" : "overhangs")"
    }

    /// What got no fins because it prints without, and why: "2 left out" and "They reach out too
    /// little to need fins, or are narrow enough to bridge". The ones that do need fins are in the step's
    /// warnings.
    var leftOut: (title: String, reasons: String)? {
        let counts = LeftOut.allCases.filter(\.printsWithout)
            .map { reason in (reason: reason, n: regions.count { $0.outcome == .leftOut(reason) }) }.filter { $0.n > 0 }
        guard !counts.isEmpty else { return nil }
        let total = counts.reduce(0) { $0 + $1.n }
        let reasons = counts.map { total == 1 ? $0.reason.text : $0.reason.pluralText }.joined(separator: ", or ")
        // A detailed part has more than a hundred slivers: how many says nothing then.
        return (total > 20 ? "Many small ones left out" : "\(total) left out", (total == 1 ? "It " : "They ") + reasons)
    }
}

extension SupportsReport.LeftOut {
    /// ``text`` for more than one overhang.
    var pluralText: String {
        switch self {
        case .lip: "reach out too little to need fins"
        case .bridge: "are narrow enough to bridge"
        case .tooLow: "are too close to what is below them"
        case .noRoom: "leave no room for a fin"
        case .gradual: "grow out in steps small enough to print"
        case .unsteady: "only have room for a fin too thin to stand"
        case .enclosed: "are in a hollow that fins can't come out of"
        }
    }
}
