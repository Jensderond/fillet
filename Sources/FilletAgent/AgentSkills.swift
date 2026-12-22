import FilletCore
import Foundation

/// Short guides an agent reads when it needs them, instead of all of it up front: how to script
/// Fillet, model organic shapes, fit screws, fix a refused fillet… They are the Markdown files in
/// `Skills`, printed by `fillet skills <name>` and returned by the `get_skill` tool.
public struct AgentSkill: Sendable, Identifiable {
    public var name: String
    public var description: String
    /// Markdown, without the front matter.
    public var text: String

    public var id: String { name }

    /// In reading order; the first is where to start.
    public static let all: [AgentSkill] = [
        PackageResources.start_md, PackageResources.modeling_md, PackageResources.organic_shapes_md,
        PackageResources.fits_and_fasteners_md, PackageResources.printing_md, PackageResources.supports_md,
        PackageResources.fixing_failures_md,
    ].map { AgentSkill(file: String(decoding: $0, as: UTF8.self)) }

    public static func named(_ name: String) throws -> AgentSkill {
        guard let skill = all.first(where: { $0.name == name.lowercased() }) else {
            throw ToolError("There's no skill “\(name)”. Skills: \(all.map(\.name).joined(separator: ", "))")
        }
        return skill
    }

    /// One line per skill: "printing: Shape parts so they print well…".
    public static var index: String { all.map { "\($0.name): \($0.description)" }.joined(separator: "\n") }

    /// `---` front matter with `name` and `description`, then the text.
    init(file: String) {
        let parts = file.components(separatedBy: "---\n")
        var fields: [String: String] = [:]
        for line in parts.count > 2 ? parts[1].split(separator: "\n") : [] {
            guard let colon = line.firstIndex(of: ":") else { continue }
            fields[String(line[..<colon])] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        name = fields["name"] ?? ""
        description = fields["description"] ?? ""
        text = parts.dropFirst(2).joined(separator: "---\n")
            .replacingOccurrences(of: "{{fillet}}", with: Self.commandPath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Where the `fillet` command is: this process, or the one inside the app.
    public static var commandPath: String {
        let bundled = "Contents/Helpers/fillet"
        if let running = Bundle.main.executableURL?.resolvingSymlinksInPath(), running.lastPathComponent == "fillet" { return running.path }
        let inApp = Bundle.main.bundleURL.appendingPathComponent(bundled)
        return FileManager.default.isExecutableFile(atPath: inApp.path) ? inApp.path : "/Applications/Fillet.app/\(bundled)"
    }
}

extension FilletTools {
    var getSkill: MCPTool {
        MCPTool(
            name: "get_skill", title: "Read guide",
            description: "Short guides to designing well in Fillet, with examples that work. Read the one that fits before you start on "
                + "something new, or when a step keeps being refused. Without `name`: the list.\n" + AgentSkill.index,
            inputSchema: Self.object(["name": Self.string("Which guide", enum: AgentSkill.all.map(\.name))]),
            readOnly: true
        ) { args in
            guard let name = Args(args).optionalString("name") else { return .text(AgentSkill.index) }
            return .text(try AgentSkill.named(name).text)
        }
    }
}
