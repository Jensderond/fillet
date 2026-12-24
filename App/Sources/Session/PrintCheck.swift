import FilletCore
import FilletKernel
import FilletViewport
import Foundation

/// The print check of the visible bodies: what the inspector's card says and the overhang tint shows.
struct PrintCheck: Sendable {
    /// Size, fit, volume and watertightness.
    var analysis: PrintAnalysis
    var overhangs: OverhangVerdict
    /// Which parts may fall over while they print, and which ones braces hold.
    var tipping: TipVerdict
    /// Volume of the fins and braces among the bodies, in mm³; the analysis has it with the parts'.
    var finVolume = 0.0
    /// What those are: "Fins", "Braces" or both.
    var finNoun = "Fins"
    /// Over what hangs free of the overhangs in the verdict's ``OverhangVerdict/partly``.
    var patches: [OverhangPatch] = []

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
    /// Finds where the overhangs that are held for a part hang free. A patch shows that, not the tint of
    /// the whole face.
    fileprivate mutating func markOpenParts(of model: EvaluatedModel) {
        for (step, report) in model.supports where report.regions.contains(where: overhangs.partly.contains) {
            patches += report.openPatches(fins: model.meshes[BodyRef(step)]) { region in
                model.meshes[region.body].map { OverhangPatch.surface(Set(region.faces), of: $0, past: report.angle) } ?? []
            }.compactMap { region, patch in
                guard let patch, overhangs.partly.contains(region) else { return nil }
                // A face can have another overhang, without any fins: that keeps its tint.
                let others = overhangs.bare.filter { $0.body == region.body }.flatMap(\.faces)
                overhangs.faces[region.body]?.subtract(Set(region.faces).subtracting(others))
                return patch
            }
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
        let model = model, bodies = printedBodies
        let check = bodies.isEmpty ? nil : await Task.detached(priority: .userInitiated) {
            let (analysis, verdict) = model.overhangVerdict(of: bodies, preset: subject.bed, from: subject.angle)
            let fins = bodies.filter(\.isSupport).reduce(0) { $0 + (model.meshes[$1.ref]?.enclosedVolume ?? 0) }
            var check = PrintCheck(analysis: analysis, overhangs: verdict, tipping: model.tipVerdict(of: bodies), finVolume: fins)
            var made = SupportsReport()
            for report in bodies.compactMap({ model.supports[$0.ref.feature] }) {
                made.fins += report.fins
                made.bracing += report.bracing
            }
            check.finNoun = made.pieceNoun.sentence
            check.markOpenParts(of: model)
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
        guard let check = printCheck, let worst = check.overhangs.worst else { return }
        if let open = check.patches.first(where: { $0.isNear(worst.center) })?.bounds {
            lookUp(at: open.center, size: open.size.length)
        } else {
            lookUp(at: worst.center, size: worst.area.squareRoot())
        }
    }

    /// Looks at a downward surface from below, and from the outside of the part, where it is open.
    func lookUp(at center: Vec3, size: Double, pitch: Double = -0.5) {
        guard let part = visibleBodyBounds else { return }
        var c = camera
        c.roll = 0
        c.pitch = pitch
        let out = Vec3(center.x - part.center.x, center.y - part.center.y, 0)
        // A quarter turn off straight on, so it reads as a surface instead of a strip.
        if out.length > max(size * 0.1, 1) { c.yaw = atan2(out.x, -out.y) + .pi / 7 }
        // With enough around it to see where on the part it is.
        let reach = min(max(size * 0.75, part.radius * 0.45), max(part.radius, 1))
        camera = c.framing(Bounds3(min: center - Vec3(reach, reach, reach * 0.6), max: center + Vec3(reach, reach, reach * 0.6)),
                           viewSize: viewSize, insets: viewInsets, margin: Self.bodyMargin)
    }
}
