import Foundation

/// Who sees the What's New notice, and when. Only the rules: the app says what it knows about this
/// launch, shows what comes out, and stores the ``WhatsNewRecord``.
///
/// - The notice shows by itself once, at the first launch of a version that brings something new, to
///   people who used Fillet before. It lists everything since the version they had, newest first.
/// - Someone who just installed Fillet doesn't get it: to them everything is new.
/// - "Never show again" keeps it from showing by itself, in every later version too. What comes out
///   meanwhile counts as had, so turning the notice back on doesn't bring it up either.
/// - A launch that a script or a test drives leaves everything as it was.
public enum WhatsNew {
    public enum Platform: Sendable { case iPad, mac }

    /// One launch of the app, before it has written anything itself.
    public struct Launch: Sendable {
        public var version: Version
        public var platform: Platform
        /// Something is stored here that only an earlier launch writes. Tells an upgrade from a
        /// first launch where there is no record yet: Fillet keeps one since 0.11.
        public var usedBefore: Bool
        /// The version whose release notes Software Update just showed, when it installed this one.
        public var notesRead: Version?
        /// A script, a test or a debug mode drives this launch.
        public var isDriven: Bool

        public init(version: Version, platform: Platform, usedBefore: Bool, notesRead: Version? = nil, isDriven: Bool = false) {
            self.version = version
            self.platform = platform
            self.usedBefore = usedBefore
            self.notesRead = notesRead
            self.isDriven = isDriven
        }
    }

    /// What a launch does with the news.
    public enum Notice: Equatable, Sendable {
        case nothing
        /// Shows by itself, and counts as seen from then on (``WhatsNewRecord/saw(_:)``).
        case shows([WhatsNewItem])
        /// Told in Software Update a moment ago, so it doesn't show by itself, only on request.
        case onRequest([WhatsNewItem])
    }

    /// Decides about a launch, and brings the record up to date with it.
    public static func notice(at launch: Launch, record: inout WhatsNewRecord, items: [WhatsNewItem] = WhatsNewItem.all) -> Notice {
        guard !launch.isDriven else { return .nothing }
        let isFirstLaunch = record.seen == nil && !launch.usedBefore
        let news = isFirstLaunch || record.isOff ? [] : available(in: launch.version, on: launch.platform, items: items)
            .filter { item in record.seen.map { item.version > $0 } ?? true }
        let untold = news.filter { $0.version != launch.notesRead }
        if !untold.isEmpty { return .shows(untold) }
        record.saw(launch.version)
        return news.isEmpty ? .nothing : .onRequest(news)
    }

    /// Everything the notice can show in this version, newest first: what opening it by hand shows.
    public static func available(in version: Version, on platform: Platform, items: [WhatsNewItem] = WhatsNewItem.all) -> [WhatsNewItem] {
        // By place too, as `sort` doesn't promise to keep a release's own order.
        items.enumerated().filter { $0.element.version <= version && $0.element.platforms.contains(platform) }
            .sorted { a, b in a.element.version == b.element.version ? a.offset < b.offset : a.element.version > b.element.version }
            .map(\.element)
    }
}

/// What this device remembers about the notice.
public struct WhatsNewRecord: Equatable, Sendable {
    /// The newest version whose news were seen, or weren't news here. Nil before Fillet kept a record.
    public private(set) var seen: Version?
    /// "Never show again" is on.
    public var isOff: Bool

    public init(seen: Version? = nil, isOff: Bool = false) {
        self.seen = seen
        self.isOff = isOff
    }

    /// Everything up to `version` is no news any more. An older version than before changes nothing,
    /// so going back a version and forward again doesn't repeat anything.
    public mutating func saw(_ version: Version) { seen = max(seen ?? version, version) }

    // MARK: Storage

    /// The keys in the app's defaults. A launch argument overrides them: `-whatsNewSeen 0.10.1`.
    public static let seenKey = "whatsNewSeen"
    public static let offKey = "whatsNewOff"

    public init(from defaults: UserDefaults) {
        self.init(seen: defaults.string(forKey: Self.seenKey).flatMap(Version.init), isOff: defaults.bool(forKey: Self.offKey))
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(seen?.description, forKey: Self.seenKey)
        defaults.set(isOff, forKey: Self.offKey)
    }
}
