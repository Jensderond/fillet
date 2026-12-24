import FilletCore
import Foundation

/// The last time someone chose another printer: braces can go or come because of it.
struct PrinterSwitch {
    /// The design before and right after.
    var before: Document, after: Document
    /// The Supports steps that had braces by themselves then.
    var braced: Set<UUID>
    /// The model has caught up, and what there is to say about it is said.
    var isSettled = false
    /// What was said about it, and the steps it names as they were then. Nil once that no longer fits.
    var said: (message: ToastMessage, steps: [Feature])?

    /// Whether what was said is still so in `document`: the same printer, and nothing changed in those steps.
    func fits(_ document: Document) -> Bool {
        guard document.printer == after.printer else { return false }
        let active = document.activeFeatures
        return said?.steps.allSatisfy(active.contains) == true
    }
}

/// Choosing a printer. Automatic braces are for a bed that moves back and forth, so another printer can take them
/// away or bring them, and that doesn't go without a word.
extension DesignSession {
    func choosePrinter(_ id: PrinterPreset.ID) {
        guard id != document.printer else { return }
        let before = document, braced = Set(automaticallyBraced.filter(\.value).keys)
        perform("Change Printer") { $0.printer = id }
        printerSwitch = PrinterSwitch(before: before, after: document, braced: braced)
    }

    /// The Supports steps with automatic braces, and whether they have any.
    private var automaticallyBraced: [UUID: Bool] {
        document.activeFeatures.reduce(into: [:]) { steps, feature in
            guard case .supports(let s) = feature.kind, s.braces == .automatic else { return }
            steps[feature.id] = (supportsReport(feature.id)?.braces ?? 0) > 0
        }
    }

    /// Once the model is made for the other printer: which steps lost their braces to it or got some, with a way
    /// to keep them. Not when only the bed's size differs, as then that isn't the reason.
    func announcePrinterSwitch() {
        guard let change = printerSwitch, !change.isSettled, modelDocument.printer == change.after.printer,
              document.printer == change.after.printer else { return }
        printerSwitch?.isSettled = true
        let printer = modelDocument.printerPreset
        guard printer.bedMoves != change.before.printerPreset.bedMoves else { return }
        let now = automaticallyBraced
        let changed = document.activeFeatures.filter { step in now[step.id].map { $0 == printer.bedMoves && $0 != change.braced.contains(step.id) } == true }
        guard !changed.isEmpty else { return }
        let names = changed.map(\.name).formatted(.list(type: .and)), one = changed.count == 1
        let bed = printer.id == PrinterPreset.customID ? "this printer's bed" : "the bed of the \(printer.shortName)"
        let word = printer.bedMoves ? ToastMessage("\(names) now \(one ? "adds" : "add") braces: \(bed) moves back and forth")
            : ToastMessage("\(names) no longer \(one ? "adds" : "add") braces: \(bed) stays still", action: .keepBraces(changed.map(\.id)))
        message = word
        printerSwitch?.said = (word, changed)
    }

    /// Takes that word away as soon as it is no longer so: after an undo, another printer, or a change to a step
    /// it names.
    func withdrawPrinterMessage() {
        guard let change = printerSwitch, let said = change.said, !change.fits(document) else { return }
        printerSwitch?.said = nil
        if message == said.message { message = nil }
    }

    /// Braces in these steps on every printer. Right after the switch that took them away it is one step to undo
    /// with that. Nothing when it no longer fits: the button can be tapped while the message goes away.
    func keepBraces(_ steps: [UUID]) {
        guard let change = printerSwitch, change.fits(document) else { return }
        message = nil
        func turnOn(_ doc: inout Document) {
            for id in steps {
                guard let i = doc.index(of: id), case .supports(var s) = doc.features[i].kind else { continue }
                s.braces = .on
                doc.features[i].kind = .supports(s)
            }
        }
        if editing != nil { return updateEditingDocument(turnOn) }
        guard change.after == document, let undoManager, undoManager.canUndo else { return perform("Keep Braces", turnOn) }
        undoManager.undo()
        // Something else was undone: then it comes back, and this is a step of its own.
        guard document == change.before else {
            undoManager.redo()
            return perform("Keep Braces", turnOn)
        }
        perform("Change Printer") { doc in
            doc.printer = change.after.printer
            turnOn(&doc)
        }
    }
}

private extension PrinterPreset {
    /// "A1 mini": everybody knows the make of their own printer.
    var shortName: String { name.hasPrefix("Bambu Lab ") ? String(name.dropFirst(10)) : name }
}
