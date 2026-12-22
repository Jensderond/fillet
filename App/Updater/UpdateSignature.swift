import Foundation
import Security

/// Who an update has to be signed by. The checksum only shows that the download is what the
/// release page lists; whoever can publish a release there could list anything. The signature
/// is what they can't make: only Fillet's own Developer ID passes.
enum UpdateSignature {
    /// In the service's Info.plist (`project.yml`), where `scripts/release.sh` reads it too, to
    /// check that installed copies will take the release it made.
    static let requirementKey = "FilletUpdateRequirement"

    /// Throws ``UntrustedUpdate`` unless `app` is whole, inside and out, and signed as the
    /// requirement says. Without a requirement nothing passes.
    static func check(_ app: URL, requirement text: String? = Bundle.main.object(forInfoDictionaryKey: requirementKey) as? String) throws {
        var requirement: SecRequirement?
        guard let text, SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
            throw UntrustedUpdate(reason: "this copy of Fillet doesn't say who may sign updates")
        }
        var code: SecStaticCode?
        var status = SecStaticCodeCreateWithPath(app as CFURL, [], &code)
        if status == errSecSuccess, let code {
            // What `codesign --verify --deep --strict` checks.
            let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
            status = SecStaticCodeCheckValidity(code, flags, requirement)
        }
        guard status == errSecSuccess else {
            throw UntrustedUpdate(reason: SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")
        }
    }
}

/// The update isn't Fillet's own, or was changed after it was signed.
struct UntrustedUpdate: LocalizedError {
    /// For the log; people get the plain sentence.
    let reason: String
    var errorDescription: String? { "This update isn't signed by the makers of Fillet, so it wasn't installed. Your copy of Fillet is unchanged." }
}
