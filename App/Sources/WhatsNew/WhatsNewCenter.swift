import FilletCore
import FilletViewport
import Foundation
import Observation

/// The What's New notice in this launch: who gets it is up to ``WhatsNew``, what's in it is
/// `WhatsNewItem.all`. This gathers what the rules need to know, and stores what was seen.
///
/// It never shows over a design with something in it. The iPad shows it on the launch screen, after
/// the splash; the Mac in a window of its own, next to the empty design a launch starts with. A Mac
/// launch that opens an existing design has a *What's New* button in the window's toolbar instead,
/// until the notice was seen. *Help ▸ What's New* (Mac) and *More* on the launch screen (iPad) always
/// have it.
///
/// Debug builds act as another version with `-whatsNewAsVersion 0.11.0`, and as someone who last
/// had a certain one with `-whatsNewSeen 0.10.1` (see the README).
@MainActor @Observable
final class WhatsNewCenter {
    static let shared = WhatsNewCenter()

    /// Everything there is to show in this version; empty before the first one with an entry.
    let available: [WhatsNewItem]
    /// News that wait for a moment to show by themselves.
    private(set) var news: [WhatsNewItem] = []
    /// News to offer in the toolbar rather than to bring up (Mac).
    private(set) var offered: [WhatsNewItem] = []
    /// What the Mac's window shows.
    private(set) var shown: [WhatsNewItem]

    private let version: Version
    private var record: WhatsNewRecord

    /// "Never show again". Stored as soon as it changes, so it counts however the notice is closed.
    var neverShows: Bool {
        get { record.isOff }
        set {
            record.isOff = newValue
            record.save(to: .standard)
        }
    }

    /// Call before anything else in the app writes a setting: it looks for ones from earlier launches.
    private init() {
        #if DEBUG
        let pretended = UserDefaults.standard.string(forKey: "whatsNewAsVersion").flatMap(Version.init)
        #else
        let pretended: Version? = nil
        #endif
        let bundled = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(Version.init)
        let version = pretended ?? bundled ?? Version("0")!
        // Every way to drive Fillet from outside has a FILLET_ variable: the automation, the demo, the
        // UI tests and scripts/docs-shot.sh, an agent's own copy. A notice would be in their way.
        let isDriven = pretended == nil && ProcessInfo.processInfo.environment.keys.contains { $0.hasPrefix("FILLET_") }
        #if os(iOS)
        let platform = WhatsNew.Platform.iPad
        let notesRead: Version? = nil
        #else
        let platform = WhatsNew.Platform.mac
        let notesRead = Updater.showedNotes(of: version) ? version : nil
        #endif
        var record = WhatsNewRecord(from: .standard)
        let launch = WhatsNew.Launch(version: version, platform: platform, usedBefore: Self.usedBefore,
                                     notesRead: notesRead, isDriven: isDriven)
        let notice = WhatsNew.notice(at: launch, record: &record)
        self.version = version
        self.record = record
        available = WhatsNew.available(in: version, on: platform)
        shown = available
        switch notice {
        case .nothing: break
        case .shows(let items): news = items
        case .onRequest(let items): offered = items
        }
        if !isDriven { record.save(to: .standard) }
    }

    /// Whether an earlier launch left something here. Every iPad launch since 0.2 makes the token for
    /// agents. A Mac launch since 0.4 checks for updates and stores when; with those checks off, that
    /// choice is stored. The rest is only there once someone changed it. Not used: files in Documents
    /// (they can be put there first) and the recent documents (asking for them this early would make
    /// the document controller before SwiftUI makes its own).
    ///
    /// Anyone it misses, like a Mac that was never online, just doesn't get the first notice.
    private static var usedBefore: Bool {
        let keys = [AgentHub.tokenKey, AgentHub.enabledKey, AgentHub.portKey, VisualStyle.defaultsKey, "fingerDraws",
                    "updatesLastChecked", "updatesCheckAutomatically", "updatesSkippedVersion"]
        // What's stored only: a launch argument like `-fingerDraws YES` says nothing about earlier use.
        guard let stored = Bundle.main.bundleIdentifier.flatMap(UserDefaults.standard.persistentDomain) else { return false }
        return keys.contains { stored[$0] != nil }
    }

    /// The notice is on screen: it won't show by itself again.
    func saw() {
        news = []
        offered = []
        record.saw(version)
        record.save(to: .standard)
    }

    /// An example design in the app (`App/Resources/Examples`).
    static func example(_ name: String) -> URL? { Bundle.main.url(forResource: name, withExtension: "fillet") }

    #if os(iOS)
    /// The news to show now that the launch screen is there and nothing plays over it.
    var newsForLaunchScreen: [WhatsNewItem] { AgentHub.shared.workspaces.isEmpty ? news : [] }
    #else
    @ObservationIgnored private var hasDecided = false

    /// Asked by every editor that opens; true for the launch's first, when the notice should come up
    /// next to it. A design with something in it, or an agent at work, sends it to the toolbar.
    func opensAtLaunch() async -> Bool {
        guard !news.isEmpty, !hasDecided else { return false }
        hasDecided = true
        // By then the windows of the last time are back, and so is a file that Fillet was opened with.
        try? await Task.sleep(for: .seconds(1))
        let isQuiet = AgentHub.shared.lastActivity == nil && AgentHub.shared.workspaces.allSatisfy { $0.document.features.isEmpty }
        guard isQuiet, !Task.isCancelled else {
            offered = news
            return false
        }
        shown = news
        return true
    }

    /// What the window shows when it's opened by hand: all of it, or what the toolbar offers.
    func prepareToOpen(_ items: [WhatsNewItem]) { shown = items }
    #endif
}
