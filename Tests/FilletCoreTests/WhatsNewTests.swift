import Foundation
import Testing

@testable import FilletCore

@Suite("Who sees What's New, and when")
struct WhatsNewTests {
    private static func item(_ id: String, _ version: String, _ platforms: Set<WhatsNew.Platform> = [.iPad, .mac]) -> WhatsNewItem {
        WhatsNewItem(id: id, version: Version(version)!, platforms: platforms, title: id, text: "", picture: "",
                     pictureDescription: "", action: .copySetupCommand, guide: "")
    }

    /// Two releases with something new, one with only fixes between them, and one still to come.
    private static let items = [
        item("supports", "0.11.0"), item("command", "0.11.0", [.mac]),
        item("lattices", "0.13.0"),
        item("later", "0.14.0"),
    ]

    /// A device: launches keep its record, as the app does.
    private struct Device {
        var platform = WhatsNew.Platform.iPad
        var record = WhatsNewRecord()
        /// Whether an earlier launch wrote something (the app does at its first launch).
        var usedBefore = true

        /// Launches a version; whatever shows by itself is seen.
        mutating func launch(_ version: String, notesRead: String? = nil, isDriven: Bool = false) -> [String] {
            guard case .shows(let items) = notice(version, notesRead: notesRead, isDriven: isDriven) else { return [] }
            record.saw(Version(version)!)
            return items.map(\.id)
        }

        mutating func notice(_ version: String, notesRead: String? = nil, isDriven: Bool = false) -> WhatsNew.Notice {
            let launch = WhatsNew.Launch(version: Version(version)!, platform: platform, usedBefore: usedBefore,
                                         notesRead: notesRead.flatMap(Version.init), isDriven: isDriven)
            defer { if !isDriven { usedBefore = true } }
            return WhatsNew.notice(at: launch, record: &record, items: WhatsNewTests.items)
        }
    }

    @Test func aFreshInstallSeesNothingUntilTheNextRelease() {
        var device = Device(usedBefore: false)
        #expect(device.launch("0.11.0") == [])
        #expect(device.record.seen == Version("0.11.0"))
        #expect(device.launch("0.11.0") == [], "the second launch isn't an upgrade either")
        #expect(device.launch("0.13.0") == ["lattices"])
    }

    @Test func theFirstUpgradeFromAVersionWithoutARecordShowsOnce() {
        var device = Device()
        #expect(device.launch("0.11.0") == ["supports"])
        #expect(device.launch("0.11.0") == [])
        #expect(device.launch("0.12.0") == [], "nothing new in 0.12")
        #expect(device.record.seen == Version("0.12.0"))
    }

    @Test func whoeverSkippedVersionsSeesWhatTheyMissedNewestFirst() {
        var device = Device(platform: .mac)
        #expect(device.launch("0.13.1") == ["lattices", "supports", "command"])
        var other = Device(record: WhatsNewRecord(seen: Version("0.11.0")))
        #expect(other.launch("0.14.0") == ["later", "lattices"])
    }

    @Test func aVersionBeforeAnythingNewShowsNothing() {
        var device = Device()
        #expect(device.launch("0.10.1") == [])
        #expect(device.record.seen == Version("0.10.1"))
        #expect(device.launch("0.11.0") == ["supports"])
    }

    @Test func goingBackAVersionAndForwardAgainRepeatsNothing() {
        var device = Device(record: WhatsNewRecord(seen: Version("0.13.0")))
        #expect(device.launch("0.11.0") == [])
        #expect(device.record.seen == Version("0.13.0"))
        #expect(device.launch("0.13.0") == [])
        #expect(device.launch("0.14.0") == ["later"])
    }

    /// The app closed or a design opened before the notice could show: it waits.
    @Test func whatNeverCameOnScreenShowsNextTime() {
        var device = Device()
        #expect(device.notice("0.11.0") == .shows([Self.items[0]]))
        #expect(device.record.seen == nil)
        #expect(device.launch("0.11.0") == ["supports"])
    }

    @Test func whatIsOnlyForTheMacStaysOffTheIPad() {
        var iPad = Device(), mac = Device(platform: .mac)
        #expect(iPad.launch("0.11.0") == ["supports"])
        #expect(mac.launch("0.11.0") == ["supports", "command"])
        #expect(WhatsNew.available(in: Version("0.11.0")!, on: .iPad, items: Self.items).map(\.id) == ["supports"])
        // A release with something new for the Mac alone is no news on the iPad.
        var macOnly = WhatsNewRecord(seen: Version("0.10.1"))
        let launch = WhatsNew.Launch(version: Version("0.11.0")!, platform: .iPad, usedBefore: true)
        #expect(WhatsNew.notice(at: launch, record: &macOnly, items: [Self.items[1]]) == .nothing)
        #expect(macOnly.seen == Version("0.11.0"))
    }

    @Test func aDrivenLaunchShowsNothingAndLeavesTheRecordAlone() {
        for seen in [nil, Version("0.10.1")] {
            var device = Device(record: WhatsNewRecord(seen: seen))
            #expect(device.launch("0.11.0", isDriven: true) == [])
            #expect(device.record.seen == seen)
            #expect(device.launch("0.11.0") == ["supports"])
        }
    }

    // MARK: Software Update

    @Test func whatSoftwareUpdateJustToldOnlyShowsOnRequest() {
        var device = Device(platform: .mac)
        #expect(device.notice("0.11.0", notesRead: "0.11.0") == .onRequest(Array(Self.items[0...1])))
        #expect(device.record.seen == Version("0.11.0"))
        #expect(device.notice("0.11.0", notesRead: "0.11.0") == .nothing)
    }

    /// Software Update shows the notes of the newest release only.
    @Test func whatWasSkippedStillShowsAfterSoftwareUpdate() {
        var device = Device(platform: .mac)
        #expect(device.launch("0.13.0", notesRead: "0.13.0") == ["supports", "command"])
        #expect(device.launch("0.13.0", notesRead: "0.13.0") == [])
        var stale = Device(platform: .mac)
        #expect(stale.launch("0.13.0", notesRead: "0.11.0") == ["lattices"])
    }

    // MARK: Never show again

    @Test func closedWithoutTheCheckboxTheNextNewsShows() {
        var device = Device()
        #expect(device.launch("0.11.0") == ["supports"])
        #expect(!device.record.isOff)
        #expect(device.launch("0.13.0") == ["lattices"])
    }

    @Test func closedWithTheCheckboxNoLaterVersionShows() {
        var device = Device()
        #expect(device.launch("0.11.0") == ["supports"])
        device.record.isOff = true
        #expect(device.launch("0.13.0") == [])
        #expect(device.launch("0.14.0") == [])
        #expect(WhatsNew.available(in: Version("0.14.0")!, on: .iPad, items: Self.items).map(\.id) == ["later", "lattices", "supports"],
                "it's all still there to open by hand")
    }

    @Test func turnedBackOnItWaitsForTheNextNews() {
        var device = Device(record: WhatsNewRecord(seen: Version("0.11.0"), isOff: true))
        #expect(device.launch("0.13.0") == [])
        device.record.isOff = false
        #expect(device.launch("0.13.0") == [], "what came out meanwhile doesn't pop up")
        #expect(device.launch("0.14.0") == ["later"])
    }

    // MARK: Storage

    /// The app saves when the notice comes on screen and when the checkbox changes, so however it is
    /// closed (a button, Escape, a swipe, the app quitting), there's nothing left to save.
    @Test func theCheckboxCountsHoweverTheNoticeIsClosed() throws {
        let name = "WhatsNewTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(WhatsNewRecord(from: defaults) == WhatsNewRecord())

        var record = WhatsNewRecord(from: defaults)
        record.saw(Version("0.11.0")!)
        record.save(to: defaults)
        #expect(WhatsNewRecord(from: defaults) == WhatsNewRecord(seen: Version("0.11.0")))
        record.isOff = true
        record.save(to: defaults)

        var next = Device(record: WhatsNewRecord(from: defaults))
        #expect(next.launch("0.13.0") == [])
        next.record.save(to: defaults)
        #expect(WhatsNewRecord(from: defaults) == WhatsNewRecord(seen: Version("0.13.0"), isOff: true))
    }

    // MARK: Versions

    @Test func versionsCompareByNumber() throws {
        let sorted = ["0.9", "0.9.1", "0.10", "0.10.1", "0.11.0", "1.0"].compactMap(Version.init)
        #expect(sorted.count == 6)
        #expect(sorted == sorted.shuffled().sorted())
        #expect(Version("0.9")! < Version("0.10")! && Version("0.10")! < Version("0.11.0")!)
        #expect(Version("0.11") == Version("0.11.0"))
        #expect(Version("v0.11.0-beta") == Version("0.11.0"))
        #expect(Version("0.eleven") == nil && Version("") == nil)
    }
}

/// The real list: an entry that names something that isn't there would show an empty picture, a dead
/// button or a missing page.
@Suite("What's New items")
struct WhatsNewItemTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../..").standardized

    private static func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appending(path: path).path)
    }

    /// The headings of a page of the guide, as the site links to them.
    private static func sections(of guide: String) throws -> [String] {
        try String(contentsOf: root.appending(path: "site/src/content/guides/\(guide).mdx"), encoding: .utf8)
            .split(separator: "\n").filter { $0.hasPrefix("## ") || $0.hasPrefix("### ") }
            .map { line in line.drop { $0 == "#" || $0 == " " }.lowercased().filter { $0.isLetter || $0.isNumber || " -".contains($0) }.replacing(" ", with: "-") }
    }

    @Test(arguments: WhatsNewItem.all)
    func isComplete(_ item: WhatsNewItem) throws {
        #expect(!item.title.isEmpty && !item.text.isEmpty && !item.pictureDescription.isEmpty && !item.platforms.isEmpty)
        #expect(Self.exists("App/Resources/Assets.xcassets/WhatsNew/\(item.picture).imageset/Contents.json"))
        #expect(Self.exists("site/src/content/guides/\(item.guide).mdx"))
        if let section = item.section { #expect(try Self.sections(of: item.guide).contains(section), "\(section)") }
        if case .openExample(let name) = item.action {
            #expect(Self.exists("App/Resources/Examples/\(name).fillet"))
        }
        if item.platforms.contains(.iPad) { #expect(item.action != .copySetupCommand, "the iPad has no Terminal") }
    }

    @Test func idsAreUnique() {
        #expect(Set(WhatsNewItem.all.map(\.id)).count == WhatsNewItem.all.count)
    }

    /// The example opens in this version, with nothing failed and its fins standing.
    @Test func theSupportsExampleStandsOnItsFins() async throws {
        let file = Self.root.appending(path: "App/Resources/Examples/Wall hook with fins.fillet")
        let model = await ModelEvaluator().evaluate(try Document(data: Data(contentsOf: file)))
        #expect(model.status.values.allSatisfy { if case .failed = $0 { false } else { true } })
        #expect(model.bodies.contains { $0.isSupport })
    }

    /// Without its braces the gate would fall over, and the print check says that they hold it.
    @Test func theBracesExampleStaysUpright() async throws {
        let file = Self.root.appending(path: "App/Resources/Examples/Castle gate with braces.fillet")
        let model = await ModelEvaluator().evaluate(try Document(data: Data(contentsOf: file)))
        #expect(model.status.values.allSatisfy { if case .failed = $0 { false } else { true } })
        let verdict = model.tipVerdict(of: model.bodies)
        #expect(verdict.open.isEmpty && verdict.held.first?.stance.risk == .likely)
    }
}
