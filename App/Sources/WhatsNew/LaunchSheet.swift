#if os(iOS)
import FilletCore
import SwiftUI
import UIKit

/// What the iPad's launch screen shows over itself.
enum LaunchSheet: Identifiable {
    case acknowledgements
    case whatsNew([WhatsNewItem])

    var id: String {
        switch self {
        case .acknowledgements: "acknowledgements"
        case .whatsNew: "whats-new"
        }
    }
}

extension View {
    /// Shows the launch screen's sheets, and What's New by itself when there's news.
    func launchSheet(_ sheet: Binding<LaunchSheet?>) -> some View { modifier(LaunchSheetPresenter(sheet: sheet)) }
}

private struct LaunchSheetPresenter: ViewModifier {
    @Binding var sheet: LaunchSheet?
    /// Opens once the sheet is gone: the browser can't open a design under it.
    @State private var example: String?

    func body(content: Content) -> some View {
        content
            .sheet(item: $sheet, onDismiss: openExample) { sheet in
                switch sheet {
                case .acknowledgements:
                    AcknowledgementsSheet()
                case .whatsNew(let items):
                    WhatsNewView(items: items, neverShows: Bindable(WhatsNewCenter.shared).neverShows,
                                 openExample: { example = $0 }) { self.sheet = nil }
                        .onAppear { WhatsNewCenter.shared.saw() }
                }
            }
            // Leaving Fillet (for the guide, or to pick a design in Files) puts What's New away: a
            // design can't open under a sheet.
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                if case .whatsNew = sheet { sheet = nil }
            }
            .task {
                // Someone who taps the splash away is on their way to something: next time, then.
                guard await SplashPresenter.hasPlayed(), !Task.isCancelled, sheet == nil else { return }
                let news = WhatsNewCenter.shared.newsForLaunchScreen
                if !news.isEmpty { sheet = .whatsNew(news) }
            }
    }

    private func openExample() {
        guard let name = example else { return }
        example = nil
        guard let file = WhatsNewCenter.example(name), let copy = try? Self.copyToDocuments(file) else { return }
        Self.open(copy)
    }

    /// A copy in On My iPad ▸ Fillet, where new designs go, next to earlier ones.
    private static func copyToDocuments(_ file: URL) throws -> URL {
        let name = file.deletingPathExtension().lastPathComponent
        var copy = URL.documentsDirectory.appending(path: file.lastPathComponent)
        var number = 2
        while FileManager.default.fileExists(atPath: copy.path) {
            copy = .documentsDirectory.appending(path: "\(name) \(number).fillet")
            number += 1
        }
        try FileManager.default.copyItem(at: file, to: copy)
        return copy
    }

    /// Opens a file as a tap on it in the browser does. SwiftUI has no way to: `NewDocumentButton`
    /// does nothing outside the launch scene's own actions, and `openDocument` is the Mac's.
    private static func open(_ file: URL) {
        let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows }.joined()
        func browser(in controller: UIViewController) -> UIDocumentBrowserViewController? {
            if let browser = controller as? UIDocumentBrowserViewController { return browser }
            return (controller.children + [controller.presentedViewController].compactMap { $0 }).lazy.compactMap(browser).first
        }
        let browser = windows.lazy.compactMap { $0.rootViewController.flatMap(browser) }.first
        if let browser { browser.delegate?.documentBrowser?(browser, didPickDocumentsAt: [file]) }
    }
}
#endif
