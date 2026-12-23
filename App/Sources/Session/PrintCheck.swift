import FilletCore
import FilletKernel
import FilletViewport
import Foundation
import simd

/// The print check of the visible bodies: what the inspector's card says and the overhang tint shows.
struct PrintCheck: Sendable {
    /// Size, fit, volume and watertightness.
    var analysis: PrintAnalysis
    var overhangs: OverhangVerdict
    /// Volume of the fins among the bodies, in mm³; the analysis has it with the parts'.
    var finVolume = 0.0
    /// The overhangs that hang free for a part although they have fins, each with a patch over that
    /// part. Their area is in the verdict's ``OverhangVerdict/open``.
    var partly: [(region: SupportsReport.Region, patch: OverhangPatch?)] = []

    var finGrams: Double { finVolume / 1000 * Material.pla.density }
    var partGrams: Double { analysis.grams(.pla) - finGrams }

    /// What a check is of. Another one is needed when any of it changes.
    struct Subject: Hashable {
        var revision: Int
        var hidden: Set<BodyRef>
        var angle: Double
        var bed: PrinterPreset
    }
}

extension PrintCheck {
    /// Puts the measured area of what hangs free beside its fins in the verdict. That has whole
    /// triangles for it, and on a flat underside one triangle can be half of the overhang. For the same
    /// reason a patch shows it, not the tint of its face.
    /// - Parameter angle: the check's own, as in ``EvaluatedModel/overhangVerdict(of:preset:from:needing:)``.
    fileprivate mutating func countOpenParts(of model: EvaluatedModel, _ bodies: [EvaluatedBody], in document: Document, from angle: Double) {
        let shown = Set(bodies.map(\.ref))
        // The faces of these overhangs, and of the ones without any fins, which are counted right.
        var faces: [BodyRef: Set<Int>] = [:], others: [BodyRef: Set<Int>] = [:]
        for (step, report) in model.supports where shown.contains(BodyRef(step)) && model.changeAfterFins(of: step, in: document) == nil {
            partly += report.openPatches(fins: model.meshes[BodyRef(step)]) { region in
                model.meshes[region.body].map { OverhangPatch.surface(Set(region.faces), of: $0, past: report.angle) } ?? []
            }.filter { shown.contains($0.region.body) }
            for region in report.regions where !region.isCarried { others[region.body, default: []].formUnion(region.faces) }
        }
        guard !partly.isEmpty else { return }
        for (region, _) in partly { faces[region.body, default: []].formUnion(region.faces) }
        for (body, own) in others { faces[body]?.subtract(own) }

        var whole = 0.0
        let threshold = sin((max(angle, SupportsValue.angle.defaultValue ?? 60) + 0.01) * .pi / 180)
        for t in analysis.overhangTriangles {
            guard let own = faces[bodies[t.mesh].ref], let mesh = model.meshes[bodies[t.mesh].ref], own.contains(Int(mesh.triangleFaces[t.triangle])) else { continue }
            let p = (0..<3).map { SIMD3<Double>(mesh.positions[Int(mesh.indices[3 * t.triangle + $0])]) }
            let normal = simd_cross(p[1] - p[0], p[2] - p[0]), length = simd_length(normal)
            if -normal.z > threshold * length { whole += length / 2 }
        }
        let hanging = partly.reduce(0) { $0 + $1.region.bareArea }
        overhangs.open += hanging - whole
        overhangs.unseen = overhangs.unseen - whole < 0.5 ? 0 : overhangs.unseen - whole
        for (region, patch) in partly where patch != nil {
            guard let own = faces[region.body]?.intersection(region.faces) else { continue }
            overhangs.faces[region.body]?.subtract(own)
            overhangs.openFaces[region.body]?.subtract(own)
        }
        // Where to look: at the largest thing that hangs.
        guard overhangs.unseen == 0 else { return }
        let places = overhangs.bare.map { (body: $0.body, center: $0.center, area: $0.area) }
            + partly.map { (body: $0.region.body, center: $0.patch?.bounds.center ?? $0.region.center, area: $0.region.bareArea) }
        if let worst = places.max(by: { $0.area < $1.area }) {
            overhangs.worst?.body = worst.body
            overhangs.worst?.center = worst.center
            overhangs.worst?.area = worst.area
        }
    }
}

/// The print check, worked out in the background: on a detailed part it takes a good part of a second.
extension DesignSession {
    /// What to check now, nil when nothing shows it.
    var printCheckSubject: PrintCheck.Subject? {
        let isShown = editing == nil && sketchEditor == nil && measure == nil && selection.isEmpty && pickMode != .section
        guard isShown || (showOverhangs && !model.supports.isEmpty), !model.bodies.isEmpty else { return nil }
        return PrintCheck.Subject(revision: modelRevision, hidden: hiddenBodies, angle: overhangAngle, bed: document.printerPreset)
    }

    /// Brings `printCheck` up to date. The last one stays until then, so nothing blinks.
    func updatePrintCheck() async {
        guard let subject = printCheckSubject, subject != printCheckedSubject else { return }
        let model = model, document = document, bodies = model.bodies.filter { !hiddenBodies.contains($0.ref) && model.meshes[$0.ref] != nil }
        let check = bodies.isEmpty ? nil : await Task.detached(priority: .userInitiated) {
            let (analysis, verdict) = model.overhangVerdict(of: bodies, preset: subject.bed, from: subject.angle)
            let fins = bodies.filter(\.isSupport).reduce(0) { $0 + (model.meshes[$1.ref]?.enclosedVolume ?? 0) }
            var check = PrintCheck(analysis: analysis, overhangs: verdict, finVolume: fins)
            check.countOpenParts(of: model, bodies, in: document, from: subject.angle)
            return check
        }.value
        guard !Task.isCancelled, printCheckSubject == subject else { return }
        printCheck = check
        printCheckedSubject = subject
    }

    /// The faces the overhang tint may show on, per body. Nil without a Supports step: then every
    /// overhang is one, however the angle cuts through a face.
    var tintedOverhangFaces: [BodyRef: Set<Int>]? {
        // Until the check is in, none: better a moment without than fins and what they hold in red.
        model.supports.isEmpty ? nil : printCheck?.overhangs.faces ?? [:]
    }

    /// Past this angle an overhang needs supports. Up to it, from the check's own angle on, the tint
    /// is amber: usually prints without.
    var alarmingOverhangAngle: Double { max(overhangAngle, Self.supportsAngle) }

    // MARK: Fins that don't do what they were made for

    /// A Supports step whose fins no longer fit, and the step that changed the part after it.
    var staleSupports: (step: Feature, change: Feature)? {
        for step in document.activeFeatures {
            if case .supports = step.kind, let change = model.changeAfterFins(of: step.id, in: document),
                let target = document.index(of: change.id), document.canMoveFeature(step.id, to: target)
            { return (step, change) }
        }
        return nil
    }

    /// Moves a Supports step right behind `change`, so its fins are made for the part as it is then.
    /// Part of the edit while the step is open.
    func refitSupports(_ step: UUID, after change: UUID) {
        let move = { (doc: inout Document) in
            if let target = doc.index(of: change) { try? doc.moveFeature(step, to: target) }
        }
        if editing != nil { updateEditingDocument(move) } else { perform("Refit \(document.feature(step)?.name ?? "Supports")", move) }
    }

    /// The fins that are hidden: they hold nothing up and aren't printed.
    var hiddenFins: Set<BodyRef> { hiddenBodies.intersection(model.bodies.filter(\.isSupport).map(\.ref)) }

    // MARK: Looking at an overhang

    /// Turns the overhang tint on and looks at the worst place from below: from above it is behind the part.
    func showWorstOverhang() {
        showOverhangs = true
        guard let worst = printCheck?.overhangs.worst else { return }
        lookUp(at: worst.center, size: worst.area.squareRoot())
    }

    /// Looks at a downward surface from below, and from the outside of the part, where it is open.
    func lookUp(at center: Vec3, size: Double) {
        guard let part = visibleBodyBounds else { return }
        var c = camera
        c.roll = 0
        c.pitch = -0.5
        let out = Vec3(center.x - part.center.x, center.y - part.center.y, 0)
        // A quarter turn off straight on, so it reads as a surface instead of a strip.
        if out.length > max(size * 0.1, 1) { c.yaw = atan2(out.x, -out.y) + .pi / 7 }
        // With enough around it to see where on the part it is.
        let reach = min(max(size * 0.75, part.radius * 0.45), max(part.radius, 1))
        camera = c.framing(Bounds3(min: center - Vec3(reach, reach, reach * 0.6), max: center + Vec3(reach, reach, reach * 0.6)),
                           viewSize: viewSize, insets: viewInsets, margin: Self.bodyMargin)
    }
}
