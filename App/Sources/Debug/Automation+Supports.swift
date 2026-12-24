#if DEBUG
import FilletCore
import FilletKernel
import FilletViewport
import Foundation

extension DebugAutomation {
    /// Supports, driven like the UI, on a T: a stem with a shelf sticking out on both sides, and a
    /// narrow ledge that prints without help. The print check finds the shelf and offers fins; a
    /// tap drops one side, then puts it back; a typed spacing, commit, export, undo and redo. Then a
    /// rack of which fins can't reach all.
    static func supportsScenario(_ session: DesignSession) async {
        session.perform("T") { doc in
            _ = doc.addFeature(box("Stem", z: 0, [12, 40, 30], .newBody))
            _ = doc.addFeature(box("Shelf", z: 30, [72, 40, 6], .join))
            _ = doc.addFeature(box("Ledge", x: 6.75, z: 20, [1.5, 40, 4], .join))
        }
        await settle(session)
        session.frameBodies()
        await settle(session)
        guard let part = session.model.bodies.first, session.model.bodies.count == 1 else {
            check(false, "a T to hold up (\(session.model.bodies.count) bodies, \(session.failedFeatures.map(\.reason)))"); return
        }
        // The shelf's right half: from below, the stem hides the left one.
        let right = Vec3(20, 0, 30)
        let ray = Ray(origin: .zero, direction: .unitZ)
        func supports() -> Supports? { session.editingSupports }
        func report() -> SupportsReport? { session.supportsReport(session.document.features.last?.id) }
        func fins() -> EvaluatedBody? { session.model.bodies.first(where: \.isSupport) }
        func tap(at p: Vec3) -> PickHit? {
            let hit = pick(session, at: p)
            session.viewportDidTap(target: hit?.target, hit: hit, ray: ray, location: .zero, modifiers: [])
            return hit
        }
        /// From below, where the overhangs are.
        func lookUp() {
            var c = session.camera
            c.pitch = -0.6
            session.camera = c
        }

        check(session.unavailableReason(.supports) == nil, "Supports is available with a body")
        await session.updatePrintCheck()
        check(session.printCheck?.overhangs.needsSupports == true, "the print check finds the overhangs")
        await snap(session, "12a-supports-print-check")

        // A picked underside starts the step on just that face.
        lookUp()
        await settle(session)
        _ = tap(at: right)
        await settle(session)
        check(session.overhangingSelection.count == 1, "the shelf's underside is an overhang to add supports to")
        await snap(session, "12b-supports-face-picked")
        session.startSupports()
        await settle(session)
        check(supports()?.faces.count == 1, "Supports with that face picked holds up that face")
        session.cancelEdit()
        await settle(session)

        // From the print check: every overhang.
        session.startSupports()
        await settle(session)
        check(session.pickMode == .faces && supports()?.faces.isEmpty == true, "from the print check, Fillet finds the overhangs")
        check(session.model.error(for: session.editing?.feature ?? UUID()) == nil, "the step works")
        check(report()?.needingFins == 2 && (report()?.fins ?? 0) > 0, "it holds up both sides of the shelf: \(report()?.headline ?? "no report")")
        check(fins() != nil && session.newestBody == part.ref, "the fins are a body of their own, which other tools don't start on")
        check(session.makeScene().selection.count == 2, "both undersides are highlighted")
        check(session.viewportSummary.contains(report()?.headline ?? "?"), "VoiceOver summary: \(session.viewportSummary)")
        await snap(session, "12c-supports-below")
        session.camera = session.camera.viewing(.iso)
        await settle(session)
        await snap(session, "12d-supports-all")

        // Taps: one that can't be picked, then a fin, which drops what it holds, then the bare underside.
        _ = tap(at: Vec3(0, 0, 36))
        check(session.message?.text.contains("prints without support") == true && supports()?.faces.isEmpty == true,
              "the top can't be picked: \(session.message?.text ?? "no message")")
        session.message = nil
        let all = report()?.fins ?? 0, rows = session.supportedOverhangs
        check(rows.map(\.name) == ["Overhang at 30 mm, left", "Overhang at 30 mm, right"] || rows.map(\.name) == ["Overhang at 30 mm, right", "Overhang at 30 mm, left"],
              "the list names both: \(rows.map(\.name))")
        check(rows.allSatisfy { $0.isOn && ($0.fins ?? 0) > 0 } && rows.reduce(0) { $0 + ($1.fins ?? 0) } == all, "with their fins")
        let mesh = fins().flatMap { session.model.meshes[$0.ref] } ?? .empty
        let onFin = stride(from: 0, to: mesh.indices.count, by: 3).lazy.map { t in
            (0..<3).reduce(Vec3.zero) { sum, k in sum + Vec3(mesh.positions[Int(mesh.indices[t + k])]) } / 3
        }.first { p in p.x > 8 && p.z > 5 && pick(session, at: p).map { $0.target.bodyID == fins()?.ref.feature && $0.point.x > 8 } == true }
        if let onFin { _ = tap(at: onFin) }
        await settle(session)
        check(onFin != nil && supports()?.faces.count == 1 && (report()?.fins ?? all) < all, "a tap on a fin drops its side: \(report()?.headline ?? "no report")")
        check(session.supportedOverhangs.map(\.isOn).sorted { $0 && !$1 } == [true, false], "the list still has the dropped one, switched off")
        lookUp()
        await settle(session)
        await snap(session, "12e-supports-one-dropped")
        _ = tap(at: right)
        await settle(session)
        check(supports()?.faces.isEmpty == true && report()?.fins == all, "a tap on its underside puts it back, and all of them on is All overhangs")
        if let last = session.supportedOverhangs.first(where: { $0.name.hasSuffix("left") }) {
            session.setSupported([last], false)
            await settle(session)
            session.setSupported(session.supportedOverhangs.filter(\.isOn), false)
            check(supports()?.faces.count == 1 && session.message?.text == DesignSession.lastOverhang.text, "the last one can't be switched off")
            session.message = nil
            session.setSupported(session.supportedOverhangs.filter { !$0.isOn }, true)
            await settle(session)
            check(report()?.fins == all, "and the list puts the other back")
        }

        // A typed value waits for a pause and says so meanwhile.
        session.updateEditing(whileTyping: true) { f in
            if case .supports(var s) = f.kind { s.spacing = 5; f.kind = .supports(s) }
        }
        check(session.isEditedSupportsUpdating, "a typed spacing counts as updating at once")
        session.camera = session.camera.viewing(.iso)
        await snapUpdating(session, "12f-supports-updating")
        await settle(session)
        check((report()?.fins ?? 0) > all && !session.isEditedSupportsUpdating, "5 mm apart takes more fins: \(report()?.headline ?? "no report")")
        await snap(session, "12g-supports-spacing")

        // Back to all of them: the ledge the picks left out is looked at again, and needs nothing.
        session.updateEditing { f in
            if case .supports(var s) = f.kind { s.faces = []; f.kind = .supports(s) }
        }
        await settle(session)
        check(report()?.leftOut?.title == "1 left out", "the ledge prints without: \(report()?.leftOut?.reasons ?? "not looked at")")
        if let left = report()?.leftOut { session.show(ShownOverhangs(regions: left.regions)) }
        check(!session.shownOverhangs.isEmpty && !session.edgeHighlights().isEmpty && session.camera.pitch < 0, "and can be found on the part, from below")
        session.shownOverhangs = ShownOverhangs()

        session.commitEdit()
        await settle(session)
        check(session.document.features.last?.name == "Supports 1" && session.failedFeatures.isEmpty, "Supports 1 committed, nothing failed")
        checkUndoState(session, expectUndo: true, "Undo available after Supports 1")
        await session.updatePrintCheck()
        let verdict = session.printCheck?.overhangs
        check(verdict?.open == 0 && (verdict?.carried ?? 0) > 2000,
              "the print check leaves nothing in the air (\(verdict?.open ?? -1) mm² open, \(verdict?.carried ?? -1) carried)")
        check((session.printCheck?.finGrams ?? 0) > 1, "and weighs the fins: \(session.printCheck?.finGrams ?? 0) g")
        session.showOverhangs = true
        check(session.makeScene().bodies.allSatisfy { $0.overhangFaces?.isEmpty == true }, "no overhang tint on what fins hold, or on the fins")
        session.showOverhangs = false
        await snap(session, "12h-supports-done")

        // The fins, picked, lead back to their step.
        if let fins = fins() { session.selection = [.body(fins.ref)] }
        check(session.selectedSupportsStep?.name == "Supports 1", "picked fins offer to edit their step")
        await snap(session, "12i-supports-fins-picked")
        session.selection = []

        // Exports take the fins along unless told not to; hiding them leaves them out as well.
        check(session.includesSupports && session.exportBodies.count == 2, "exports include the supports")
        session.includesSupports = false
        check(session.exportBodies.map(\.ref) == [part.ref], "without supports, an export has just the part")
        session.includesSupports = true
        if let fins = fins() { session.hiddenBodies.insert(fins.ref) }
        check(!session.includesSupports, "hidden fins stay out of an export, and the switch says so")
        await session.updatePrintCheck()
        check(session.printCheck?.overhangs.needsSupports == true && !session.hiddenFins.isEmpty, "hidden, they hold nothing up")
        if let step = session.document.features.last { session.beginEdit(step.id) }
        check(session.makeScene().bodies.allSatisfy(\.visible), "but editing them shows them")
        session.cancelEdit()
        await settle(session)
        session.includesSupports = true
        check(session.hiddenBodies.isEmpty && session.exportBodies.count == 2, "switching them on shows them again")

        if let undoManager = session.undoManager {
            undoManager.undo()
            await settle(session)
            check(fins() == nil && session.lastSupportsStep == nil, "undo takes the fins away")
            undoManager.redo()
            await settle(session)
            check(fins() != nil, "redo brings them back")
        } else {
            log("no undo manager in this host; undo checks skipped")
        }

        // A later step changes the part under them: the step says so and can move behind it.
        session.perform("Notch") { doc in _ = doc.addFeature(box("Notch", x: 30, z: 25, [12, 12, 20], .cut)) }
        await settle(session)
        guard let step = session.document.features.first(where: { $0.name == "Supports 1" }) else { check(false, "the step is there"); return }
        check(session.model.warning(for: step)?.contains("Notch") == true, "fins for the old shape: \(session.model.warning(for: step) ?? "no warning")")
        session.beginEdit(step.id)
        await settle(session)
        check(session.staleSupports?.change.name == "Notch", "the inspector offers to refit it after the notch")
        await snap(session, "12j-supports-stale")
        if let (stale, notch) = session.staleSupports { session.refitSupports(stale.id, after: notch.id) }
        await settle(session)
        check(session.document.features.last?.id == step.id && session.model.warning(for: step) == nil,
              "behind it the fins fit again: \(report()?.headline ?? "no report")")
        session.commitEdit()
        await settle(session)
        await partlyHeldScenario(session)
        await hiddenPartScenario(session)
    }

    /// A block under a shelf. Hidden it isn't printed, so the fins go through its place; shown again they stand
    /// clear of it, and never in between. Hiding the fins themselves changes nothing.
    private static func hiddenPartScenario(_ session: DesignSession) async {
        session.perform("Block under a shelf") { doc in
            doc.features = [box("Rack", y: 12, z: 0, [80, 4, 36], .newBody), box("Shelf", y: 0, z: 30, [80, 20, 6], .join), box("Block", x: 0, y: -2, z: 0, [30, 12, 20], .newBody)]
            _ = doc.addFeature(Feature(name: "Supports 1", .supports(Supports())))
        }
        await settle(session)
        guard let step = session.lastSupportsStep, let block = session.document.features.first(where: { $0.name == "Block" }).map({ BodyRef($0.id) }), session.model.body(block) != nil else {
            check(false, "a block under a shelf (\(session.failedFeatures.map(\.reason)))"); return
        }
        func fins() -> Shape? { session.model.body(BodyRef(step.id))?.shape }
        /// How much of the fins is inside the block, in mm³. Ones over it stand on its top.
        func inside() -> Double { fins().flatMap { own in session.model.body(block).flatMap { try? own.common(with: $0.shape).volume } } ?? 0 }
        let beside = fins()
        check(beside != nil && inside() < 0.1, "fins stand beside the block and on it, not in it")
        session.hiddenBodies.insert(block)
        await settle(session)
        let through = fins()
        check(through !== beside && inside() > 100, "hidden, it doesn't stand in their way any more: \(Int(inside())) mm³ of them where it was")
        check(session.exportBodies.contains { $0.ref == block } == false, "and isn't exported either")
        // Undo of another step leaves it hidden, with the fins for that.
        if let undoManager = session.undoManager {
            session.perform("Rename") { doc in if let i = doc.index(of: step.id) { doc.features[i].name = "Fins" } }
            await settle(session)
            undoManager.undo()
            await settle(session)
            check(session.hiddenBodies.contains(block) && inside() > 100, "undoing another step leaves it hidden, with the same fins")
        } else {
            log("no undo manager in this host; undo checks skipped")
        }
        session.hiddenBodies.remove(block)
        check(session.isRecomputePending, "showing it makes the fins again")
        await settle(session)
        check(inside() < 0.1 && session.exportBodies.contains { $0.ref == block }, "shown again none of them is in it, also in an export")
        let revision = session.modelRevision
        session.hiddenBodies.insert(BodyRef(step.id))
        check(!session.isRecomputePending, "hiding the fins themselves costs nothing")
        session.hiddenBodies.remove(BodyRef(step.id))
        await settle(session)
        check(session.modelRevision == revision, "nor does showing them")
    }

    private static func box(_ name: String, x: Double = 0, y: Double = 0, z: Double, _ size: [Expr], _ operation: Operation) -> Feature {
        Feature(name: name, .primitive(Primitive(kind: .box, plane: .standard(.xy, offset: Expr(z)), position: Point2Expr(Expr(x), Expr(y)),
                                                 dimensions: size, operation: operation)))
    }

    /// A shelf with a block close under its left half: with a wide gap no fin fits in between, so half
    /// of one overhang hangs free. The panel, the view and the print check all say so, once.
    private static func partlyHeldScenario(_ session: DesignSession) async {
        session.perform("Rack") { doc in
            _ = doc.addFeature(box("Rack", y: 70, z: 0, [100, 4, 36], .newBody))
            _ = doc.addFeature(box("Rack shelf", y: 58.5, z: 30, [100, 19, 6], .join))
            _ = doc.addFeature(box("Block", x: -25, y: 58.5, z: 0, [50, 19, Expr(28.7)], .join))
        }
        await settle(session)
        guard let rack = session.model.bodies.last(where: { !$0.isSupport }), session.model.bodies.count(where: { !$0.isSupport }) == 2 else {
            check(false, "a rack beside the T (\(session.failedFeatures.map(\.reason)))"); return
        }
        session.selection = [.body(rack.ref)]
        session.startSupports()
        session.updateEditing { f in
            if case .supports(var s) = f.kind { s.gap = 0.4; f.kind = .supports(s) }
        }
        await settle(session)
        guard let step = session.editingFeature, let report = session.supportsReport(step.id), let row = session.supportedOverhangs.first else {
            check(false, "fins under the rack"); return
        }
        check(session.supportedOverhangs.count == 1 && (row.fins ?? 0) > 0 && row.hanging > 300 && !row.isHeld,
              "a part of the shelf still hangs: \(row.hanging) mm² beside \(row.fins ?? 0) fins")
        check(report.isOpen && report.headline.hasSuffix("but not all of it"), "the summary says so: \(report.headline)")
        check(session.model.warning(for: step)?.contains("hangs free") == true && session.inspectorWarning(for: step) == nil,
              "the header doesn't repeat it: \(session.inspectorWarning(for: step) ?? "no warning")")
        session.show(ShownOverhangs(regions: [row.region]))
        await settle(session)
        let patch = session.shownPatches.first
        check(session.shownPatches.count == 1 && (patch?.bounds.max.x ?? 99) < 4 && abs((patch?.bounds.center.z ?? 0) - 30) < 0.1,
              "its line points out the left half: \(patch.map { "\($0.bounds)" } ?? "nothing")")
        check(session.camera.pitch < 0 && session.makeScene().previews.count == 1, "from below")
        await snap(session, "12k-supports-partly-held")

        session.commitEdit()
        await settle(session)
        await session.updatePrintCheck()
        let verdict = session.printCheck?.overhangs
        check(abs((verdict?.open ?? 0) - row.hanging) < 1 && verdict?.unseen == 0 && verdict?.partly.count == 1 && session.printCheck?.patches.count == 1,
              "the print check counts just that as open: \(verdict?.open ?? -1) mm²")
        session.showWorstOverhang()
        await settle(session)
        check(session.makeScene().previews.count == 1 && session.makeScene().bodies.allSatisfy { $0.overhangFaces?.isEmpty == true },
              "and shows that part, not the whole shelf")
        await snap(session, "12l-supports-partly-held-print-check")
        session.showOverhangs = false

        // With the usual gap there is room.
        session.beginEdit(step.id)
        session.updateEditing { f in
            if case .supports(var s) = f.kind { s.gap = 0.2; f.kind = .supports(s) }
        }
        await settle(session)
        check(session.supportedOverhangs.allSatisfy(\.isHeld) && session.supportsReport(step.id)?.isOpen == false,
              "a narrower gap holds all of it: \(session.supportsReport(step.id)?.headline ?? "no report")")
        session.commitEdit()
        await settle(session)
    }

    /// A snapshot while the step is still being recomputed.
    private static func snapUpdating(_ session: DesignSession, _ name: String) async {
        try? await Task.sleep(for: .milliseconds(350))
        await snap(session, name)
    }
}
#endif
