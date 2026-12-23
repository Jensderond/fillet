#if os(macOS)
import FilletCore
import Foundation

/// A Mac release on GitHub with a disk image to install from.
struct Release: Equatable, Sendable {
    let version: Version
    /// Markdown, from the release page.
    let notes: String
    let published: Date?
    /// The release page.
    let page: URL
    let diskImage: URL
    let size: Int64
    /// Hex SHA-256 of the disk image, which GitHub computes on upload.
    let sha256: String?

    /// Fillet's GitHub project, shown in the About panel and Software Update.
    static let project = URL(string: "https://github.com/Jensderond/fillet")!

    /// Where the app looks for releases. Every release so far is a prerelease, which
    /// `/releases/latest` leaves out, so this lists them and picks the newest.
    static let feed = URL(string: "https://api.github.com/repos/Jensderond/fillet/releases?per_page=10")!

    /// The newest release with a disk image, or nil when there is none.
    static func newest() async throws -> Release? {
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else {
            throw UpdateError("GitHub didn't list the releases (\((response as? HTTPURLResponse)?.statusCode ?? 0)). Try again later.")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([GitHubRelease].self, from: data)
            .compactMap(Release.init)
            .max { $0.version < $1.version }
    }

    private init?(_ release: GitHubRelease) {
        guard !release.draft, let version = Version(release.tagName),
              let image = release.assets.first(where: { $0.name.hasSuffix(".dmg") }) else { return nil }
        self.version = version
        notes = release.body ?? ""
        published = release.publishedAt
        page = release.htmlUrl
        diskImage = image.browserDownloadUrl
        size = image.size
        sha256 = image.digest.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }
    }
}

private struct GitHubRelease: Decodable {
    let tagName: String
    let body: String?
    let draft: Bool
    let htmlUrl: URL
    let publishedAt: Date?
    let assets: [Asset]

    struct Asset: Decodable {
        let name: String
        let browserDownloadUrl: URL
        let size: Int64
        /// "sha256:…"
        let digest: String?
    }
}

struct UpdateError: LocalizedError {
    let errorDescription: String?
    /// The update isn't Fillet's own, so it mustn't be installed by hand either.
    let isUntrusted: Bool

    init(_ message: String, isUntrusted: Bool = false) {
        errorDescription = message
        self.isUntrusted = isUntrusted
    }
}
#endif
