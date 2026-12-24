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
        guard let change = printerSwitch, !change.isSettled, modelDocument.printer == change.after.printer else { return }
        printerSwitch?.isSettled = true
        let printer = modelDocument.printerPreset
        guard printer.bedMoves != change.before.printerPreset.bedMoves else { return }
        let now = automaticallyBraced
        let changed = document.activeFeatures.map(\.id).filter { id in now[id].map { $0 == printer.bedMoves && $0 != change.braced.contains(id) } == true }
        guard !changed.isEmpty else { return }
        let names = changed.compactMap { document.feature($0)?.name }.formatted(.list(type: .and)), one = changed.count == 1
        let bed = printer.id == PrinterPreset.customID ? "this printer's bed" : "the bed of the \(printer.shortName)"
        message = printer.bedMoves ? ToastMessage("\(names) now \(one ? "adds" : "add") braces: \(bed) moves back and forth")
            : ToastMessage("\(names) no longer \(one ? "adds" : "add") braces: \(bed) stays still", action: .keepBraces(changed))
    }

    /// Braces in these steps on every printer. Right after the switch that took them away it is one step to undo
    /// with that.
    func keepBraces(_ steps: [UUID]) {
        message = nil
        func turnOn(_ doc: inout Document) {
            for id in steps {
                guard let i = doc.index(of: id), case .supports(var s) = doc.features[i].kind else { continue }
                s.braces = .on
                doc.features[i].kind = .supports(s)
            }
        }
        if editing != nil { return updateEditingDocument(turnOn) }
        guard let change = printerSwitch, change.after == document, let undoManager, undoManager.canUndo else { return perform("Keep Braces", turnOn) }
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
