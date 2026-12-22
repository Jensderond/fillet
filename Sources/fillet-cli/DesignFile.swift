import FilletAgent
import FilletCore
import FilletScript
import Foundation

/// A `.fillet` file one command works on: read at the start, written once at the end.
@MainActor
struct DesignFile {
    let url: URL
    let workspace: HeadlessWorkspace
    private let original: Document?
    /// Held until the command ends: agents run commands side by side, and the last to write
    /// would undo the others' changes.
    private let lock: FileLock

    /// - Parameter new: start empty and replace the file, instead of changing it.
    init(_ path: String, new: Bool = false) throws {
        url = Toolbox.fileURL(path)
        guard ["fillet", ""].contains(url.pathExtension.lowercased()) else {
            throw CommandError("\(url.lastPathComponent) isn't a .fillet file. To write a 3MF, STL or STEP file, export it: fillet.export({ format: \"3mf\", path: … })", status: 2)
        }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path, isDirectory: &isFolder), isFolder.boolValue else {
            throw CommandError("There's no folder \(url.deletingLastPathComponent().path)")
        }
        lock = FileLock(for: url)
        do {
            original = !new && FileManager.default.fileExists(atPath: url.path) ? try Document(data: Data(contentsOf: url)) : nil
        } catch {
            throw CommandError("Can't open \(url.path): \(error)")
        }
        // No file for the workspace: it would save after every step, also those before a failure.
        workspace = HeadlessWorkspace(document: original ?? Document(name: url.deletingPathExtension().lastPathComponent))
    }

    /// Writes the design when it changed. Returns whether it did.
    @discardableResult
    func save() throws -> Bool {
        guard workspace.document != original else { return false }
        try workspace.document.encoded().write(to: url, options: .atomic)
        return true
    }

    /// "Saved part.fillet (4 steps, 1 body)".
    func summary() async -> String {
        let bodies = await workspace.evaluated().bodies.count, steps = workspace.document.features.count
        return "Saved \(url.path) (\(steps) step\(steps == 1 ? "" : "s"), \(bodies) \(bodies == 1 ? "body" : "bodies"))"
    }
}

/// An advisory lock for a file that is replaced when it's written: on a file of its own, since a
/// lock on the design would stay with the old copy. Released when the process ends, too.
final class FileLock: Sendable {
    private let descriptor: Int32

    init(for url: URL) {
        let path = url.resolvingSymlinksInPath().path
        // FNV-1a: `hashValue` differs in every process.
        let hash = path.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
        let lock = FileManager.default.temporaryDirectory.appendingPathComponent("fillet-\(String(hash, radix: 16)).lock").path
        descriptor = open(lock, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0, flock(descriptor, LOCK_EX | LOCK_NB) != 0 else { return }
        log("Waiting for another fillet command to finish with \(url.lastPathComponent)…")
        flock(descriptor, LOCK_EX)
    }

    deinit { if descriptor >= 0 { close(descriptor) } }
}
