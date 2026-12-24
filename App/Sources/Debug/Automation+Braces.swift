#if DEBUG
import FilletCore
import FilletKernel
import FilletViewport
import Foundation

extension DebugAutomation {
    /// Braces, driven like the UI: a cube nobody has to hear about, then an arch whose legs stand loose
    /// until they meet. The print check shows how it falls and has the way out, in the Supports step that is
    /// there or in a new one. Then switching braces off and on, typing a height, tapping a brace, undo,
    /// redo, reopening, a part without room for braces and the way out of that, another printer, and picked
    /// faces that need no fins.
    static func bracesScenario(_ session: DesignSession) async {
        func upright() -> [UprightPart] { session.uprightParts ?? [] }
        func braces() -> Int { session.lastSupportsStep.flatMap { session.supportsReport($0.id)?.braces } ?? 0 }
        func isAutomatic() -> Bool { session.editingSupports?.braces == .automatic }
        func line() -> UprightLine? {
            session.printCheck?.tipping.line(name: { _ in nil }, step: { session.document.feature($0)?.name }, remedy: session.remedy)
        }
        func looked() async {
            await settle(session)
            await session.findStanding()
            await session.updatePrintCheck()
        }

        // A cube: not a word.
        session.perform("Cube") { doc in _ = doc.addFeature(block("Cube", x: 0, y: -50, z: 0, [20, 20, 20], .newBody)) }
        await looked()
        session.frameBodies()
        check(session.printCheck != nil && line() == nil, "a cube: nothing about falling over")
        session.startSupports()
        await looked()
        check(isAutomatic() && upright().map(\.isFirm) == [true] && upright().lines.isEmpty && braces() == 0, "nor in its Supports step, which has no braces")
        check(session.inspectorWarning(for: session.editingFeature!) == nil && !session.isOnlyBracing, "it says that there is nothing to do, not as a warning")
        await snap(session, "13a-braces-cube")
        session.cancelEdit()
        await settle(session)

        await finsHoldScenario(session)

        // An arch.
        session.perform("Arch") { doc in
            _ = doc.addFeature(block("Leg", x: -35, z: 0, [10, 10, 70], .newBody))
            _ = doc.addFeature(block("Other leg", x: 35, z: 0, [10, 10, 70], .newBody))
            _ = doc.addFeature(block("Top", x: 0, z: 60, [80, 10, 10], .join))
        }
        await looked()
        session.frameBodies()
        guard let arch = session.document.features.first(where: { $0.name == "Leg" }).map({ BodyRef($0.id) }), session.model.body(arch) != nil,
              let part = session.printCheck?.tipping.open.first
        else { check(false, "an arch that may fall over (\(session.failedFeatures.map(\.reason)))"); return }
        check(session.printCheck?.tipping.open.count == 1 && part.bodies == [arch] && part.stance.risk == .likely, "of the two only the arch is likely to")
        check(line()?.state == .warn && line()?.detail == "One leg stands loose up to 60 mm, without a brim", "and it says why: \(line()?.detail ?? "nothing")")
        await snap(session, "13b-braces-print-check")

        // Show: a ghost of the leg, leaning, seen from beside it.
        session.showFall()
        await settle(session)
        let ghost = session.makeScene().previews.first?.mesh.positions ?? []
        let high = ghost.map(\.z).max() ?? 0, wide = (ghost.map(\.x).max() ?? 0) - (ghost.map(\.x).min() ?? 0)
        check(!ghost.isEmpty && high > 50 && high < 62 && wide < 30, "Show has one leg falling, not all of it (\(high) mm high, \(wide) wide)")
        await snap(session, "13c-braces-fall")
        session.shownFall = nil
        check(session.makeScene().previews.isEmpty, "and Hide takes it away")

        // A step from before there were braces.
        session.perform("Old supports") { doc in
            var old = Supports()
            old.braces = .off
            _ = doc.addFeature(Feature(name: "Supports 1", .supports(old)))
        }
        await looked()
        guard let step = session.lastSupportsStep else { check(false, "a Supports step"); return }
        check(session.model.error(for: step.id) == nil && line()?.state == .warn && session.remedy(for: part) == .switchOn(step: step.id),
              "with fins alone the check still warns, and points at that step")
        session.beginEdit(step.id)
        await looked()
        check(session.editingSupports?.braces == .off && upright().map(\.outcome) == [.off], "opened, its braces are off")
        check(upright().lines.first?.fix == .braces(.automatic) && upright().lines.first?.title == "Likely to tip over while it prints", "and the panel says so, with a button")
        check(session.inspectorWarning(for: step) == nil, "once: \(session.inspectorWarning(for: step) ?? "no warning")")
        check(session.editingSupports.map { $0 == $0.plain } == true, "nobody changed it, so there is nothing to reset")
        check(session.openedForBraces == nil && session.isOnlyBracing == ((session.supportsReport(step.id)?.needingFins ?? 0) == 0), "it is about overhangs first when it has some")
        await snap(session, "13d-braces-old-step")
        session.cancelEdit()
        await looked()

        // The button in the print check: the step opens with braces in it.
        session.brace(part)
        await looked()
        check(session.editing?.feature == step.id && isAutomatic() && braces() >= 4, "Add braces opens it with \(braces()) braces")
        check(session.openedForBraces?.step == step.id && session.openedForBraces?.isFramed == true, "it opens at its braces, with all of them in view")
        let made = upright().lines.first
        check(made?.detail.hasPrefix("Without them it would likely tip over. ") == true, "it says what for")
        check(made?.state == .ok && made?.title == "Fillet added \(braces()) braces", "the panel: \(made?.title ?? "nothing"). \(made?.detail ?? "")")
        check((upright().first { !$0.isFirm }?.braced ?? 0) > 3, "and it holds more than enough with them")
        let off = session.waysOff(step.id)
        check(off.snaps && !off.oneSided && off.steps.map(\.mark) == [.first, .second, .not] && off.steps[0].text.hasPrefix("Braces first. Break the frame") == off.tied,
              "how they come off, and how not: \(off.steps.map(\.text).joined(separator: " "))")
        check(session.viewportSummary.contains("\(braces()) braces against tipping over"), "VoiceOver summary: \(session.viewportSummary)")
        await snap(session, "13e-braces-step")

        // A tap on a brace explains itself and changes nothing.
        let mesh = session.model.meshes[BodyRef(step.id)] ?? .empty, report = session.supportsReport(step.id)
        let onBrace = stride(from: 0, to: mesh.indices.count, by: 3).lazy.filter { t in
            report?.piece(ofFace: Int(mesh.triangleFaces[t / 3])).map { report?.pieces[$0].isBrace == true } == true
        }.map { t in (0..<3).reduce(Vec3.zero) { sum, k in sum + Vec3(mesh.positions[Int(mesh.indices[t + k])]) } / 3 }.first { p in
            p.z > 3 && pick(session, at: p)?.target.bodyID == step.id
        }
        let before = session.document
        if let onBrace {
            let hit = pick(session, at: onBrace)
            session.viewportDidTap(target: hit?.target, hit: hit, ray: Ray(origin: .zero, direction: .unitZ), location: .zero, modifiers: [])
        }
        check(onBrace != nil && session.message?.text == DesignSession.brace.text && session.document == before, "a tap on a brace says what it is")
        session.message = nil

        // A typed height, and back.
        func type(_ height: Expr?) {
            session.updateEditing { f in if case .supports(var s) = f.kind { s.braceHeight = height; f.kind = .supports(s) } }
        }
        let automatic = report?.bracing.compactMap(\.braces?.height).max() ?? 0
        type(50)
        await looked()
        let typed = session.supportsReport(step.id)?.bracing.compactMap(\.braces?.height).max() ?? 0
        check(abs(typed - 50) < 1.5 && typed > automatic + 5, "typed 50 mm high they reach \(typed), by themselves \(automatic)")
        type(500)
        await looked()
        let most = session.supportsReport(step.id)?.bracing.compactMap(\.braces).first
        check(most?.typedHeight == 500 && (most?.height ?? 500) <= 70, "typed 500 they reach \(most?.height ?? 0), and the step knows that isn't what was typed")
        type(nil)
        session.setBraces(.off)
        await looked()
        check(braces() == 0 && upright().lines.first?.fix == .braces(.automatic), "Off takes them away and warns again")
        session.setBraces(.on)
        await looked()
        check(braces() >= 4 && upright().count { if case .braced = $0.outcome { true } else { false } } == 1, "On braces the arch and leaves the cube alone: \(upright().lines.map(\.title))")
        session.setBraces(.automatic)
        await looked()
        let count = braces()
        session.commitEdit()
        await looked()
        check(count >= 4 && line()?.state == .ok && line()?.title == "Should stay upright" && line()?.detail == "Braced by Supports 1", "Done: the print check is calm (\(line()?.title ?? "nothing"), \(line()?.detail ?? ""))")
        check(session.printCheck?.finNoun.contains("races") == true, "and weighs \(session.printCheck?.finNoun ?? "nothing")")
        check(session.openedForBraces == nil, "and the step opens as usual next time")
        let later = session.printCheck.map { session.bracesOff($0.tipping) } ?? WaysOff()
        check(later.steps.map(\.mark) == [.first, .second, .not], "Taking off is there too, for later")
        check(session.withoutSupportsNote == "Without its braces the part may tip over" && session.supportsNoun.contains("braces"), "an export without them says so: \(session.supportsNoun)")
        await snap(session, "13f-braces-done")

        if let undoManager = session.undoManager {
            undoManager.undo()
            await looked()
            check(braces() == 0 && line()?.state == .warn, "undo takes the braces away, all at once")
            undoManager.redo()
            await looked()
            check(braces() == count && line()?.state == .ok, "redo brings them back")
        } else {
            log("no undo manager in this host; undo checks skipped")
        }

        // Saved and opened again.
        if let data = try? session.document.encoded(), let again = try? Document(data: data) {
            let model = await ModelEvaluator().evaluate(again)
            check(again == session.document && model.supports[step.id]?.braces == count, "reopened it has the same \(count) braces")
        } else { check(false, "the design saves and opens") }

        // Hidden braces hold nothing.
        session.hiddenBodies.insert(BodyRef(step.id))
        await looked()
        check(line()?.state == .warn && session.remedy(for: part) == .show(step: step.id), "hidden, they hold nothing: Show supports")
        session.hiddenBodies.remove(BodyRef(step.id))

        // A later step changes the arch.
        session.perform("Notch") { doc in _ = doc.addFeature(block("Notch", x: -35, z: 40, [4, 20, 5], .cut)) }
        await looked()
        check(session.staleSupports?.change.name == "Notch" && line()?.state == .warn, "after a later step they no longer fit")
        if let (stale, notch) = session.staleSupports { session.refitSupports(stale.id, after: notch.id) }
        await looked()
        check(session.staleSupports == nil && line()?.state == .ok, "refitted they do again")

        await printerScenario(session, step.id)
        await braceLimits(session)
    }

    /// Automatic braces are for a bed that moves back and forth. On a printer whose bed stays still they go, with a
    /// word and a way to keep them; undo brings back the printer and the braces together.
    private static func printerScenario(_ session: DesignSession, _ step: UUID) async {
        func braces() -> Int { session.supportsReport(step)?.braces ?? 0 }
        func setting() -> Supports.Braces? { if case .supports(let s)? = session.document.feature(step)?.kind { s.braces } else { nil } }
        func looked() async {
            await settle(session)
            await session.updatePrintCheck()
        }
        func line() -> UprightLine? {
            session.printCheck?.tipping.line(name: { _ in nil }, step: { session.document.feature($0)?.name }, remedy: session.remedy)
        }
        let made = braces(), before = session.document
        check(made > 0 && session.document.printerPreset.bedMoves && setting() == .automatic, "on the \(session.document.printerPreset.name) the arch has \(made) braces by themselves")
        session.message = nil
        session.choosePrinter(PrinterPreset.bambuP1S.id)
        await looked()
        check(braces() == 0 && session.message?.text == "Supports 1 no longer adds braces: the bed of the P1S stays still", "a printer whose bed stays still: \(session.message?.text ?? "nothing said")")
        check(session.message?.action == .keepBraces([step]), "with a way to keep them")
        check(line()?.state == .info && line()?.title == "May tip over while it prints", "the print check stays calm: \(line()?.title ?? "nothing")")
        check(session.printCheck?.tipping.open.first.map(session.remedy) == .switchOn(step: step), "and offers them")
        await snap(session, "13j-braces-still-bed")

        // The step says why.
        session.message = nil
        session.beginEdit(step)
        await looked()
        let parts = session.uprightParts ?? []
        check(parts.lines.first?.state == .info && parts.lines.first?.fix == .braces(.on) && session.inspectorWarning(for: session.editingFeature!) == nil, "the open step too, without a warning: \(parts.lines.first?.title ?? "nothing")")
        await snap(session, "13k-braces-still-bed-step")
        session.cancelEdit()
        await looked()

        if let undoManager = session.undoManager {
            undoManager.undo()
            await looked()
            check(session.document == before && braces() == made && session.message == nil, "undo brings back the printer with its braces, and says nothing")

            // Kept: one step to undo with the switch.
            session.choosePrinter(PrinterPreset.bambuP1S.id)
            await looked()
            if let keep = session.message?.action { session.run(keep) }
            await looked()
            check(session.document.printer == PrinterPreset.bambuP1S.id && setting() == .on && braces() == made && session.message == nil, "kept, the P1S has the same \(braces()) braces, and none around the cube")
            check(line()?.state == .ok, "and the print check is calm")
            undoManager.undo()
            await looked()
            check(session.document == before && braces() == made, "one undo takes back both")
        } else {
            log("no undo manager in this host; undo checks skipped")
            session.perform("Back") { $0 = before }
            await looked()
        }

        await staleMessageScenario(session, step)

        // While the step is open: the same, and part of that edit.
        session.beginEdit(step)
        await looked()
        session.choosePrinter(PrinterPreset.bambuP1S.id)
        await looked()
        check(session.message?.action == .keepBraces([step]) && session.editing?.feature == step && braces() == 0, "with the step open another printer takes them away too, and says so")
        if let keep = session.message?.action { session.run(keep) }
        await looked()
        check(braces() == made && session.editingSupports?.braces == .on && session.editing?.feature == step, "Keep braces turns them on in the open step")
        await snap(session, "13l-braces-kept-in-step")
        session.commitEdit()
        await looked()
        if let undoManager = session.undoManager {
            while undoManager.canUndo, session.document != before { undoManager.undo() }
            await looked()
            check(session.document == before && braces() == made, "undo takes all of it back")
        } else {
            session.perform("Back") { $0 = before }
            await looked()
        }

        // A printer of one's own: nothing is known of its bed, so nothing is said about it.
        session.perform("Own printer") { doc in
            doc.printer = PrinterPreset.customID
            doc.customBedSize = SIMD3(200, 200, 200)
        }
        session.beginEdit(step)
        await looked()
        check(braces() == made && session.document.printerPreset.braceReason == nil, "a custom printer counts as one with a moving bed, without claiming that")
        await snap(session, "13m-braces-custom-printer")
        session.cancelEdit()
        await looked()
        session.choosePrinter(PrinterPreset.bambuP1S.id)
        await looked()
        check(session.message?.text.hasSuffix("the bed of the P1S stays still") == true, "from there to a still bed they go as well")
        session.perform("Back") { $0 = before }
        await looked()

        // The other way round, for a design that starts on a still bed.
        session.perform("Printer") { $0.printer = PrinterPreset.bambuX1C.id }
        await looked()
        session.message = nil
        session.choosePrinter(PrinterPreset.bambuA1Mini.id)
        await looked()
        check(braces() == made && session.message?.text == "Supports 1 now adds braces: the bed of the A1 mini moves back and forth", "and back: \(session.message?.text ?? "nothing said")")
        // Between two beds that both move there is nothing to say.
        session.message = nil
        session.choosePrinter(PrinterPreset.bambuA1.id)
        await looked()
        check(session.message == nil && braces() > 0, "nothing about it between two printers with a moving bed")
        session.choosePrinter(PrinterPreset.bambuA1Mini.id)
        await looked()
        session.message = nil
    }

    /// The word about another printer goes as soon as it is no longer so, and its button does nothing then.
    private static func staleMessageScenario(_ session: DesignSession, _ step: UUID) async {
        let before = session.document
        /// Chooses the P1S and returns the button of what is said about it.
        func switched() async -> ToastMessage.Action? {
            session.choosePrinter(PrinterPreset.bambuP1S.id)
            await settle(session)
            return session.message?.action
        }
        /// Taps `keep` although its message is gone.
        func tapLate(_ keep: ToastMessage.Action?, _ when: String) async {
            let document = session.document, canRedo = session.canRedo
            check(keep == .keepBraces([step]) && session.message == nil, "\(when) the message about the printer is gone at once")
            if let keep { session.run(keep) }
            await settle(session)
            check(session.document == document && session.canRedo == canRedo && session.message == nil, "\(when) a late tap on Keep braces changes nothing")
        }

        if let undoManager = session.undoManager {
            let keep = await switched()
            undoManager.undo()
            await tapLate(keep, "after undo")
            check(session.document == before && undoManager.canRedo, "and what was undone can still be redone")
        } else {
            log("no undo manager in this host; the message after undo isn't checked")
        }

        var keep = await switched()
        session.choosePrinter(PrinterPreset.bambuX1C.id)
        await tapLate(keep, "after yet another printer")
        session.perform("Back") { $0 = before }
        await settle(session)

        keep = await switched()
        session.perform("Block") { doc in _ = doc.addFeature(block("Elsewhere", x: 60, y: 60, z: 0, [10, 10, 10], .newBody)) }
        check(keep != nil && session.message?.action == keep, "a change elsewhere leaves the message")
        session.perform("Spacing") { doc in
            guard let i = doc.index(of: step), case .supports(var s) = doc.features[i].kind else { return }
            s.spacing = 7
            doc.features[i].kind = .supports(s)
        }
        await tapLate(keep, "after a change to the step")
        session.perform("Back") { $0 = before }
        await settle(session)
        session.message = nil
    }

    /// A plate that would tip, with a wide arm: the fins under it hold the plate too, so nobody hears about
    /// braces until those fins are hidden.
    private static func finsHoldScenario(_ session: DesignSession) async {
        let before = session.document
        session.perform("Rack") { doc in
            _ = doc.addFeature(block("Plate", x: 0, y: 2, z: 0, [84, 4, 80], .newBody))
            _ = doc.addFeature(block("Arm", x: 0, y: -14.5, z: 15, [84, 31, 6], .join))
        }
        await settle(session)
        await session.updatePrintCheck()
        func line() -> UprightLine? {
            session.printCheck?.tipping.line(name: { _ in nil }, step: { session.document.feature($0)?.name }, remedy: session.remedy)
        }
        check(line()?.state == .warn, "a plate with an arm would tip")
        session.startSupports()
        await settle(session)
        let lines = session.uprightParts?.lines ?? []
        check(lines.map(\.title) == ["Its fins should hold it upright"] && lines.first?.state == .ok && lines.first?.fix == nil, "its fins hold it, which the step says calmly: \(lines.map(\.title))")
        check(session.supportsReport(session.editing?.feature)?.braces == 0, "without braces")
        let part = session.uprightParts?.first { !$0.isFirm }
        check(part?.bare?.risk == .likely && part?.alone.risk == Stance.Risk.none, "by itself it holds \(part?.bare?.hold ?? 0), with its fins \(part?.alone.hold ?? 0)")
        await snap(session, "13i-braces-fins-hold")
        // Off it says so as well.
        session.setBraces(.off)
        await settle(session)
        await session.findStanding()
        check(session.uprightParts?.contains { $0.outcome == .heldByFins } == true && session.uprightParts?.lines.first?.fix == nil, "also with braces off")
        session.setBraces(.automatic)
        await settle(session)
        session.commitEdit()
        await settle(session)
        await session.updatePrintCheck()
        check(line()?.state == .ok && line()?.title == "Should stay upright" && line()?.detail == "Held by the fins of Supports 1", "and so does the print check: \(line()?.title ?? "nothing"), \(line()?.detail ?? "")")
        if let step = session.lastSupportsStep {
            session.hiddenBodies.insert(BodyRef(step.id))
            await settle(session)
            await session.updatePrintCheck()
            check(line()?.state == .warn, "hidden, they hold nothing")
            session.hiddenBodies.remove(BodyRef(step.id))
        }
        session.perform("Without the rack") { $0 = before }
        await settle(session)
        await session.updatePrintCheck()
    }

    /// A plate with walls around it has no room for braces; and a second step on a picked side that needs no fins.
    private static func braceLimits(_ session: DesignSession) async {
        session.perform("Plate") { doc in
            _ = doc.addFeature(block("Plate", x: 0, y: 65, z: 0, [60, 3, 80], .newBody))
            // All round it: around walls with open ends a frame would go too.
            _ = doc.addFeature(block("Walls", x: 0, y: 65, z: 0, [78, 26, 60], .newBody))
            _ = doc.addFeature(block("Between", x: 0, y: 65, z: -1, [66, 9, 62], .cut, of: doc.features.last))
        }
        await settle(session)
        guard let plate = session.document.features.first(where: { $0.name == "Plate" }).map({ BodyRef($0.id) }), session.model.body(plate) != nil else {
            check(false, "a plate within walls (\(session.failedFeatures.map(\.reason)))"); return
        }
        session.selection = [.body(plate)]
        session.startSupports()
        await settle(session)
        let lines = session.uprightParts?.lines ?? []
        let wayOut = "Move the parts further apart, or turn on a brim in your slicer"
        check(lines.first?.state == .warn && lines.first?.detail.hasPrefix("It has something beside it") == true && lines.first?.detail.hasSuffix(wayOut) == true && lines.first?.fix == nil,
              "a plate within walls can't be braced, and it says why: \(lines.first?.detail ?? "nothing")")
        await snap(session, "13g-braces-no-room")
        session.commitEdit()
        await settle(session)
        await session.updatePrintCheck()
        let open = session.printCheck?.tipping.open.first
        check(open?.bodies == [plate] && open.map { if case .stuck(_, .noRoom) = session.remedy(for: $0) { true } else { false } } == true,
              "the print check doesn't offer braces for it")
        await getAway(session, plate)

        await tightScenario(session)

        // Picked: a side of the arch.
        guard let arch = session.document.features.first(where: { $0.name == "Leg" }).map({ BodyRef($0.id) }), let shape = session.model.body(arch)?.shape,
              let side = shape.faceInfos.firstIndex(where: { $0.surface == .plane && $0.normal.y < -0.9 }), let ref = session.model.faceRef(body: arch, face: side)
        else { check(false, "a side to pick"); return }
        var step = Supports(faces: [ref])
        step.braces = .off
        session.perform("Side") { doc in _ = doc.addFeature(Feature(name: "Side", .supports(step))) }
        await settle(session)
        if let added = session.document.features.last { session.beginEdit(added.id) }
        await settle(session)
        await session.findStanding()
        let picks = session.settledPicks
        check(picks.count == 1 && picks.first?.isSteep == true, "a picked side is in the list: \(picks.map { "\($0.name): \($0.reason)" })")
        check(session.uprightParts?.map(\.outcome) == [.bracedBy("Supports 1")], "and the other step's braces are known: \(session.uprightParts?.lines.map(\.detail) ?? [])")
        if let pick = picks.first {
            session.show(ShownOverhangs(regions: [pick.region]))
            check(session.camera.pitch > 0 && !session.edgeHighlights().isEmpty, "it shows from beside the part, outlined")
            session.drop(pick)
            check(session.editingSupports?.faces.count == 1 && session.message?.text == DesignSession.lastOverhang.text, "the last pick can't be dropped")
            session.message = nil
        }
        await snap(session, "13h-braces-picked-side")
        session.cancelEdit()
        await settle(session)
    }

    /// A post with braces so low that they hold it, but less than Fillet aims for: it says so, with a way back.
    private static func tightScenario(_ session: DesignSession) async {
        let before = session.document
        session.perform("Post") { doc in doc.features = [block("Post", x: 0, z: 0, [10, 10, 120], .newBody)] }
        await settle(session)
        var supports = Supports()
        (supports.braces, supports.braceHeight) = (.automatic, 10)
        session.beginNewFeature(Feature(name: "Supports 1", .supports(supports)))
        await settle(session)
        func first() -> UprightLine? { session.uprightParts?.lines.first }
        check(first()?.state == .warn && first()?.title == "Fillet added 4 braces" && first()?.detail.hasPrefix("Higher ones hold it better") == true && first()?.fix == .automaticHeight,
              "typed 10 mm high they hold less than they should: \(first()?.detail ?? "nothing")")
        check(session.inspectorWarning(for: session.editingFeature!) == nil, "said once")
        session.apply(.automaticHeight)
        await settle(session)
        check(session.editingSupports?.braceHeight == nil && first()?.state == .ok, "Make higher leaves the height to Fillet, and then they do")
        session.updateEditing { f in if case .supports(var s) = f.kind { s.braceHeight = 10; f.kind = .supports(s) } }
        await settle(session)
        await snap(session, "13n-braces-hold-less")
        session.commitEdit()
        await settle(session)
        await session.updatePrintCheck()
        let line = session.printCheck?.tipping.line(name: { _ in nil }, step: { session.document.feature($0)?.name }, remedy: session.remedy)
        check(line?.state == .info && line?.detail == "Braced by Supports 1. Turn on a brim in your slicer too", "the print check points at a brim: \(line?.detail ?? "nothing")")
        // A row of tall, slim letters: nobody typed anything, and it is still less than it should be.
        session.perform("Letters") { doc in doc.features = (0..<8).map { block("Letter \($0 + 1)", x: Double($0) * 11 - 38.5, z: 0, [5, 3, 100], .newBody) } }
        await settle(session)
        session.startSupports()
        await settle(session)
        check(first()?.state == .warn && first()?.fix == nil && first()?.detail.contains("They hold less firmly than Fillet aims for, so turn on a brim in your slicer too") == true,
              "nothing to make higher then, but a brim helps: \(first()?.title ?? "nothing"). \(first()?.detail ?? "")")
        await snap(session, "13o-braces-hold-less-letters")
        session.cancelEdit()
        await settle(session)
        session.perform("Without the post") { $0 = before }
        await settle(session)
        await session.updatePrintCheck()
    }

    /// Out from its walls: what the print check offers, and then the step that is there braces it. Undone
    /// after that.
    private static func getAway(_ session: DesignSession, _ plate: BodyRef) async {
        let before = session.document
        // Room for its braces, on a larger bed.
        session.perform("Printer") { $0.printer = PrinterPreset.bambuA1.id }
        await settle(session)
        await session.updatePrintCheck()
        func part() -> TipVerdict.Part? { session.printCheck?.tipping.open.first { $0.bodies == [plate] } }
        guard let way = part().flatMap(session.wayOut) else { check(false, "a way out for a plate within walls"); return }
        way.start()
        guard case .move(var move)? = session.editingFeature?.kind else { check(false, "\(way.title) starts a move"); return }
        check(way.title == "Move \(session.model.body(plate)?.name ?? "")" && move.bodies == [plate], "the way out is \(way.title)")
        move.translation = Vec3Expr(0, -160, 0)
        session.updateEditing { $0.kind = .move(move) }
        await settle(session)
        session.commitEdit()
        await settle(session)
        await session.updatePrintCheck()
        guard let moved = part(), case .refit(let step, let change) = session.remedy(for: moved) else {
            check(false, "moved, the step has to look again (\(part().map { "\(session.remedy(for: $0))" } ?? "nothing tips"))"); return
        }
        let said = session.printCheck?.tipping.line(name: { _ in "The plate" }, step: { session.document.feature($0)?.name }, remedy: session.remedy)?.detail
        check(said?.hasPrefix("Supports") == true && said?.contains("was made before Move") == true, "the print check says why: \(said ?? "nothing")")
        session.refitSupports(step, after: change)
        await settle(session)
        await session.updatePrintCheck()
        check(part() == nil && session.supportsReport(step)?.bracing.contains { $0.bodies == [plate] && $0.braces != nil } == true, "refitted after the move it is braced")
        session.perform("Back within the walls") { $0 = before }
        await settle(session)
        await session.updatePrintCheck()
    }

    private static func block(_ name: String, x: Double, y: Double = 0, z: Double, _ size: [Expr], _ operation: Operation, of target: Feature? = nil) -> Feature {
        Feature(name: name, .primitive(Primitive(kind: .box, plane: .standard(.xy, offset: Expr(z)), position: Point2Expr(Expr(x), Expr(y)),
                                                 dimensions: size, operation: operation, targets: target.map { [BodyRef($0.id)] } ?? [])))
    }
}
#endif
