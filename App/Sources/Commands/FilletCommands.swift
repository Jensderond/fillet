import FilletCore
import FilletViewport
import SwiftUI
import UniformTypeIdentifiers

extension FocusedValues {
    @Entry var session: DesignSession?
    @Entry var viewport: ViewportController?
    /// True while a text field has focus, so bare-letter tool shortcuts stay out of its way.
    /// (Sizes typed on the canvas while drawing withdraw them too: `DesignSession.isTypingDimension`.)
    @Entry var isEditingText: Bool?
    /// Shows the focused editor's Acknowledgements sheet (iPad; the Mac opens a window).
    @Entry var showAcknowledgements: Binding<Bool>?
}

/// Menu bar commands (Mac) and hardware-keyboard shortcuts (iPad).
struct FilletCommands: Commands {
    @FocusedValue(\.session) private var session
    @FocusedValue(\.viewport) private var viewport
    @FocusedValue(\.isEditingText) private var isEditingText
    @FocusedValue(\.showAcknowledgements) private var showAcknowledgements
    @AppStorage(VisualStyle.defaultsKey) private var visualStyle = VisualStyle.shadedWithEdges

    var body: some Commands {
        #if os(macOS)
        CommandGroup(replacing: .appInfo) {
            AboutButton()
            AcknowledgementsButton()
            CheckForUpdatesButton()
        }
        CommandGroup(after: .help) {
            if !WhatsNewCenter.shared.available.isEmpty { WhatsNewButton() }
        }
        #else
        // Fillet ▸ Acknowledgements in the iPad menu bar, over the focused editor. Off on the
        // document browser, which has no editor to show it over (its launch screen has it too).
        CommandGroup(after: .appInfo) {
            Button("Acknowledgements") { showAcknowledgements?.wrappedValue = true }
                .disabled(showAcknowledgements == nil)
        }
        #endif

        CommandGroup(before: .toolbar) {
            Button("Zoom to Fit") { viewport?.fitAll() }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(viewport == nil)
            Picker("Visual Style", selection: $visualStyle) {
                ForEach(VisualStyle.allCases, id: \.self) { Text($0.menuTitle).tag($0) }
            }
            // X for cross-section. Off again with the same keys; the plane is kept for next time.
            Button(session?.sectionIsOn == true || session?.choosingSectionPlane == true ? "Turn Off Section View" : "Section View") {
                session?.toggleSection()
            }
            .keyboardShortcut("x", modifiers: [.command, .shift])
            .disabled(session == nil)
            Button("Flip Section Side") { session?.flipSection() }
                .disabled(session?.sectionIsOn != true)
            Toggle("2D Section View", isOn: Binding(get: { session?.section2D == true }, set: { session?.setSection2D($0) }))
                .disabled(session?.sectionIsOn != true)
            Toggle("Section Only", isOn: Binding(get: { session?.sectionOnly == true }, set: { session?.setSectionOnly($0) }))
                .disabled(session?.sectionIsOn != true)
            Divider()
        }

        CommandMenu("Design") {
            // ⇧⌘S is File > Duplicate in document apps, so New Sketch is ⇧⌘K (sKetch).
            Button("New Sketch") { session?.startSketch() }
                .keyboardShortcut("k", modifiers: [.command, .shift])
            // Bare letters for the common tools, as in Fusion: E, Q, F, H, U, I, and R, C, O… in the Sketch menu.
            Button("Extrude") { session?.startIfAvailable(.extrude) { session?.startExtrude() } }
                .keyboardShortcut(bare("e"))
            Button("Revolve") { session?.startIfAvailable(.revolve) { session?.startRevolve() } }
            Divider()
            Button("Press Pull") { session?.startIfAvailable(.pressPull) { session?.startPressPull() } }
                .keyboardShortcut(bare("q"))
            Button("Fillet") { session?.startIfAvailable(.fillet) { session?.startEdgeFeature(fillet: true) } }
                .keyboardShortcut(bare("f"))
            Button("Chamfer") { session?.startIfAvailable(.chamfer) { session?.startEdgeFeature(fillet: false) } }
            Button("Shell") { session?.startIfAvailable(.shell) { session?.startShell() } }
            Button("Texture") { session?.startIfAvailable(.texture) { session?.startTexture() } }
            Button("Hole") { session?.startIfAvailable(.hole) { session?.startHole() } }
                .keyboardShortcut(bare("h"))
            Button("Combine") { session?.startIfAvailable(.combine) { session?.startCombine() } }
            Button("Move") { session?.startIfAvailable(.move) { session?.startMove() } }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Button("Mirror") { session?.startIfAvailable(.mirror) { session?.startMirror() } }
            Button("Pattern") { session?.startIfAvailable(.pattern) { session?.startPattern() } }
            Divider()
            Button("Lay Flat on Face") { session?.startIfAvailable(.layFlat) { session?.startLayFlat() } }
            Button(session?.showOverhangs == true ? "Hide Overhangs" : "Show Overhangs") { session?.showOverhangs.toggle() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            // U for under: S is Slot in a sketch.
            Button("Supports") { session?.startIfAvailable(.supports) { session?.startSupports() } }
                .keyboardShortcut(bare("u"))
            Button("Measure") { session?.startMeasure() }
                .keyboardShortcut(bare("i"))
            Divider()
            // W for window, the box's other name. Off again with W or Esc.
            Button(session?.boxSelecting == true ? "Stop Box Select" : "Box Select") { session?.toggleBoxSelect() }
                .keyboardShortcut(bare("w"))
                .disabled(session?.boxSelectUnavailableReason != nil)
            Button("Select Tangent Chain") { session?.selectTangentChain() }
                .disabled(session?.lastSelectedEdge == nil)
            Button("Select Loop") { session?.selectLoop() }
                .disabled(session?.lastSelectedEdge == nil)
            Divider()
            Button("Import STEP…") { session?.importRequested = true }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            Divider()
            Toggle("Allow Agent Connections", isOn: Bindable(AgentHub.shared).isEnabled)
            #if os(macOS)
            // The setup command also serves agents that build in files, with connections off.
            Button("Copy Agent Setup Command") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(AgentHub.shared.setupCommand ?? AgentHub.shared.claudeCodeCommand, forType: .string)
            }
            .disabled(!AgentHub.shared.isEnabled && AgentHub.shared.setupCommand == nil)
            #else
            Button("Copy Agent Setup Command") { UIPasteboard.general.string = AgentHub.shared.claudeCodeCommand }
                .disabled(!AgentHub.shared.isEnabled)
            #endif
        }

        CommandMenu("Sketch") {
            ForEach(SketchTool.allCases, id: \.self) { tool in
                // Outside sketch mode a drawing tool's key starts a sketch with that tool.
                Button(tool.title) { session?.startSketchTool(tool) }
                    .keyboardShortcut(bare(tool.shortcut))
            }
            Divider()
            Button("Toggle Construction") { session?.toggleConstructionOfSelection() }
                .keyboardShortcut(bare("x"))
            Button("Finish Sketch") { session?.finishSketch() }
                .keyboardShortcut(.return, modifiers: [.command])
            #if os(iOS)
            // `onKeyPress` needs focus the editor never has on iPad; a key command always reaches it.
            // (Mac uses onExitCommand, which follows the responder chain.)
            Divider()
            Button("Cancel") { session?.escape() }
                .keyboardShortcut(.escape, modifiers: [])
            #endif
        }
    }

    /// A single-key shortcut, withdrawn while typing so it can never take a keystroke from a field.
    private func bare(_ key: KeyEquivalent) -> KeyboardShortcut? {
        isEditingText == true || session?.isTypingDimension == true ? nil : KeyboardShortcut(key, modifiers: [])
    }
}

extension VisualStyle {
    static let defaultsKey = "visualStyle"

    /// Title Case for the menu bar (the viewport's picker uses the sentence-case `title`).
    var menuTitle: String {
        switch self {
        case .shaded: "Shaded"
        case .shadedWithEdges: "Shaded with Edges"
        case .shadedWithHiddenEdges: "Shaded with Hidden Edges"
        case .xray: "X-Ray"
        case .wireframe: "Wireframe"
        case .hiddenLine: "Hidden Line"
        }
    }
}

extension SketchTool {
    var shortcut: KeyEquivalent {
        switch self {
        case .select: "v"
        case .line: "l"
        case .rectangle: "r"
        case .centerRectangle: "t"
        case .circle: "c"
        case .arc: "a"
        case .polygon: "p"
        case .slot: "s"
        case .spline: "b"
        case .point: "."
        case .offset: "o"
        }
    }
}
