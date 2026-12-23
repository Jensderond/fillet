import FilletCore
import SwiftUI

struct FilletApp: App {
    #if os(iOS)
    /// The launch screen's actions show their sheets from its overlay: the scene draws its actions
    /// itself, so a sheet on a button would never be presented.
    @State private var launchSheet: LaunchSheet?
    #endif

    init() {
        _ = WhatsNewCenter.shared  // first: it looks for settings that earlier launches stored
        _ = AgentHub.shared  // listens for agents from launch when allowed
        #if DEBUG && os(macOS)
        DebugAutomation.launch()
        #endif
        #if os(iOS)
        SplashPresenter.playOnFirstScene()
        #else
        Updater.shared.start()
        #endif
    }

    /// What New Design starts with: an empty design. In debug builds `FILLET_NEW_DESIGN=<file.fillet>`
    /// (in the app's Documents) starts it with that file's design, for UI tests: the iOS 27
    /// simulator's document browser doesn't list files put there from outside.
    private static func newDocument() -> FilletDocument {
        #if DEBUG
        if let name = ProcessInfo.processInfo.environment["FILLET_NEW_DESIGN"] {
            do {
                return FilletDocument(model: try Document(data: Data(contentsOf: .documentsDirectory.appending(path: name))))
            } catch {
                fatalError("FILLET_NEW_DESIGN: can't open \(name) in Documents: \(error)")
            }
        }
        #endif
        return FilletDocument()
    }

    var body: some Scene {
        DocumentGroup(newDocument: Self.newDocument()) { file in
            EditorView(document: file.$document, fileURL: file.fileURL)
        }
        .commands { FilletCommands() }

        #if os(macOS)
        Window("Software Update", id: UpdateWindow.id) {
            UpdateWindow().windowMinimizeBehavior(.disabled)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Window("What’s New in Fillet", id: WhatsNewWindow.id) { WhatsNewWindow() }
            .windowResizability(.contentSize)
            .defaultLaunchBehavior(.suppressed)
            .restorationBehavior(.disabled)
            .commandsRemoved()

        Window("Acknowledgements", id: AcknowledgementsView.windowID) {
            AcknowledgementsView().frame(minWidth: 560, minHeight: 400)
        }
        .defaultSize(width: 680, height: 760)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commandsRemoved()
        #endif

        #if os(iOS)
        DocumentGroupLaunchScene("Fillet") {
            NewDocumentButton("New Design")
            if !WhatsNewCenter.shared.available.isEmpty {
                Button("What’s New") { launchSheet = .whatsNew(WhatsNewCenter.shared.available) }
            }
            Button("Acknowledgements") { launchSheet = .acknowledgements }
        } background: {
            Theme.paper.ignoresSafeArea()
        } backgroundAccessoryView: { geometry in
            DocumentLaunchSheet(layer: .paper, geometry: geometry)
        } overlayAccessoryView: { geometry in
            DocumentLaunchSheet(layer: .block, geometry: geometry)
                .launchSheet($launchSheet)
        }
        #endif
    }
}

#if DEBUG && os(iOS)
/// Debug iPad builds can launch straight into an editor for the automation (no document browser).
@main
enum FilletLauncher {
    @MainActor static func main() {
        if DebugAutomation.isEnabled || DemoDirector.isEnabled || DebugAutomation.opensBlankEditor {
            _ = AgentHub.shared  // FilletApp's init starts it otherwise
            AutomationApp.main()
        } else {
            FilletApp.main()
        }
    }
}
#else
@main
extension FilletApp {}
#endif
