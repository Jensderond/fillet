import FilletAgent
import FilletCore
import FilletScript
import Foundation

/// `fillet setup`: once per Mac, so that `fillet` works in a terminal and agents know about it.
enum SetupCommand {
    static let usage = """
        fillet setup — put `fillet` on your PATH and teach your agents about it

          fillet setup [--bin FOLDER] [--skills FOLDER]

          --bin FOLDER      where to link the command (default: the first of ~/.local/bin,
                            /opt/homebrew/bin and /usr/local/bin that is on your PATH and yours to write)
          --skills FOLDER   where to put the skill (default: ~/.claude/skills for Claude Code, and
                            ~/.agents/skills for Codex and others, where those are used)

        Both only point at this copy of Fillet, so an update of the app needs no new setup.
        Run it again after you move the app. To undo it, delete the link and the `fillet` skill folder.
        """

    static func run(_ words: [String]) throws {
        var options = Options(words)
        let bin = try options.value("--bin"), skills = try options.value("--skills")
        try options.refuseUnknown()
        let command = AgentSkill.commandPath
        guard !command.contains("/AppTranslocation/"), !command.hasPrefix("/Volumes/") else {
            throw CommandError("Move Fillet to your Applications folder first, then run setup from there.")
        }

        let folders = skills.map { [Toolbox.fileURL($0)] } ?? agentFolders()
        let installed = try folders.map { try installSkill(in: $0, command: command) }
        for file in installed { print("Skill:    \(file.path)") }

        if let folder = bin.map(Toolbox.fileURL) ?? binFolder() {
            print("Command:  \(try link(command, in: folder).path)")
        } else {
            print("""
                Command:  no folder on your PATH is yours to write, so it isn't linked. To link it yourself:
                          sudo ln -sf "\(command)" /usr/local/bin/fillet
                """)
        }
        print("\nStart a new agent session and ask it for a part. There is no MCP server to add.")
    }

    // MARK: Command

    private static func binFolder() -> URL? {
        let path = Set((ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init))
        return ["~/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"].map(Toolbox.fileURL)
            .first { path.contains($0.path) && FileManager.default.isWritableFile(atPath: $0.path) }
    }

    private static func link(_ command: String, in folder: URL) throws -> URL {
        let link = folder.appendingPathComponent("fillet"), files = FileManager.default
        if let target = try? files.destinationOfSymbolicLink(atPath: link.path) {
            guard (target as NSString).lastPathComponent == "fillet" else { throw CommandError("\(link.path) already links to \(target); remove it first") }
            try files.removeItem(at: link)
        } else if files.fileExists(atPath: link.path) {
            throw CommandError("\(link.path) is another program; remove it first, or give --bin")
        }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try files.createSymbolicLink(atPath: link.path, withDestinationPath: command)
        return link
    }

    // MARK: Skill

    /// The skill folders of the agents used on this Mac; Claude Code's when there are none yet.
    private static func agentFolders() -> [URL] {
        let homes = ["~/.claude", "~/.agents"].map(Toolbox.fileURL)
        let used = homes.filter { FileManager.default.fileExists(atPath: $0.path) }
        return (used.isEmpty ? [homes[0]] : used).map { $0.appendingPathComponent("skills") }
    }

    /// Says the file is ours to replace.
    private static let marker = "<!-- Written by `fillet setup` -->"

    private static func installSkill(in folder: URL, command: String) throws -> URL {
        let file = folder.appendingPathComponent("fillet/SKILL.md")
        if let old = try? String(contentsOf: file, encoding: .utf8), !old.contains(marker) {
            throw CommandError("\(file.path) is a skill of your own; rename it first, or give --skills")
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(skill(command: command).utf8).write(to: file, options: .atomic)
        return file
    }

    /// Only points at the guides in the command, so they always match the installed version.
    static func skill(command: String) -> String {
        """
        ---
        name: fillet
        description: Design 3D-printable parts with Fillet, parametric CAD run from the command line. Use when the user wants to design, model, change, check or export a physical part (a bracket, box, holder, knob, adapter, figure…), names Fillet or a .fillet file, or needs a 3MF, STL or STEP file. No MCP server needed.
        ---
        \(marker)

        # Fillet

        Fillet builds parts from scripts, headless or in the open app. Before anything else, read the guide that belongs to the installed version:

        ```sh
        fillet skills start
        ```

        If `fillet` isn't found, use its full path: `\(command)`

        The guide shows how to write a script, run it, look at the result and hand it over. Then read the guides that fit the part:

        \(AgentSkill.all.dropFirst().map { "- `fillet skills \($0.name)`: \($0.description)" }.joined(separator: "\n"))

        `fillet tools` lists every modelling tool, and `fillet tools hole` the arguments of one.

        """
    }
}
