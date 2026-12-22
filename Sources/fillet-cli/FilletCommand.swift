import FilletAgent
import FilletCore
import FilletScript
import Foundation

/// `fillet`: design 3D-printable parts from the command line, headless or in the running app.
///
/// For people and for agents that can run commands: nothing to connect or configure. Agents that
/// can't (Claude Desktop) get the same tools from `fillet mcp`.
@main
struct FilletCommand {
    static let usage = """
        fillet — design 3D-printable parts from the command line

          fillet run SCRIPT.js -o part.fillet     build a new design with a script, and save it
          fillet run SCRIPT.js -f part.fillet     change an existing design
          fillet run SCRIPT.js --live             build in the open Fillet window
          fillet run - | -e 'CODE' …              the script from standard input, or right here
          fillet call TOOL [JSON | key=value …] -f part.fillet | --live
                                                  one tool, e.g. fillet call check_print -f part.fillet
          fillet repl [part.fillet | --live]      type JavaScript, see what it does
          fillet tools [TOOL]                     the tools, or everything about one
          fillet skills [NAME]                    guides for agents, or one of them
          fillet setup                            put `fillet` on your PATH and teach your agents about it
          fillet mcp [part.fillet | --connect]    MCP server, for agents that can't run commands

        Agents: start with `fillet skills start`.
        `fillet help COMMAND` says more about run, call, repl, setup and mcp.
        """

    static func main() async {
        signal(SIGPIPE, SIG_IGN)
        // Piped, `print` would hold its lines back while errors and scripts' own output go straight out.
        setvbuf(stdout, nil, _IOLBF, 0)
        var words = Array(CommandLine.arguments.dropFirst())
        do {
            // Its old name, in agents' configurations: only the MCP server.
            if (CommandLine.arguments[0] as NSString).lastPathComponent == "fillet-mcp" {
                try await MCPCommand.run(words)
                return
            }
            guard !words.isEmpty else {
                print(usage)
                return
            }
            let command = words.removeFirst()
            if ["-h", "--help"].contains(where: words.prefix(while: { $0 != "--" }).contains), let help = help(command) {
                print(help)
                return
            }
            switch command {
            case "run": try await RunCommand.run(words)
            case "call": try await CallCommand.run(words)
            case "repl": try await REPLCommand.run(words)
            case "tools": try await tools(words)
            case "skills", "skill": try skills(words)
            case "setup": try SetupCommand.run(words)
            case "mcp": try await MCPCommand.run(words)
            case "help", "-h", "--help": print(words.first.flatMap(help) ?? usage)
            case "version", "--version": print(version)
            default: throw CommandError("There's no command “\(command)”.\n\n\(usage)", status: 2)
            }
        } catch let error as CommandError {
            log(error.message)
            exit(error.status)
        } catch {
            log((error as? ToolError)?.message ?? error.localizedDescription)
            exit(1)
        }
    }

    private static func help(_ command: String) -> String? {
        switch command {
        case "run": RunCommand.usage
        case "call": CallCommand.usage
        case "repl": REPLCommand.usage
        case "setup": SetupCommand.usage
        case "mcp": MCPCommand.usage
        case "tools", "skills", "skill": usage
        default: nil
        }
    }

    private static func tools(_ words: [String]) async throws {
        let toolbox = try await Toolbox(LocalToolCaller(await Headless.server(HeadlessWorkspace())))
        if let name = words.first {
            print(try toolbox.tool(name).help)
            return
        }
        let width = toolbox.tools.map(\.name.count).max() ?? 0
        for tool in toolbox.tools { print(tool.name.padding(toLength: width + 2, withPad: " ", startingAt: 0) + tool.summary) }
    }

    private static func skills(_ words: [String]) throws {
        guard !words.isEmpty else {
            print(AgentSkill.index + "\n\nRead one with: fillet skills NAME")
            return
        }
        print(try words.map { try AgentSkill.named($0).text }.joined(separator: "\n\n---\n\n"))
    }

    /// The app's version, when this is the command inside it.
    private static var version: String {
        let plist = URL(fileURLWithPath: AgentSkill.commandPath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
        let app = NSDictionary(contentsOf: plist)?["CFBundleShortVersionString"] as? String
        return "fillet \(app ?? "(development build)")"
    }
}

/// Stops the command: a message for standard error and an exit status (2: used wrongly).
struct CommandError: Error {
    var message: String
    var status: Int32

    init(_ message: String, status: Int32 = 1) {
        self.message = message
        self.status = status
    }
}

/// To standard error, so standard output stays what a script prints.
func log(_ text: String) {
    FileHandle.standardError.write(Data("\(text)\n".utf8))
}

func writeLine(_ stream: ScriptSession.Stream, _ text: String) {
    (stream == .output ? FileHandle.standardOutput : FileHandle.standardError).write(Data("\(text)\n".utf8))
}

/// Reads options off a command's words.
struct Options {
    private(set) var words: [String]
    /// After `--`: not options of ours.
    let rest: [String]

    init(_ words: [String]) {
        let split = words.firstIndex(of: "--")
        self.words = Array(words[..<(split ?? words.endIndex)])
        rest = split.map { Array(words[($0 + 1)...]) } ?? []
    }

    mutating func flag(_ names: String...) -> Bool {
        let before = words.count
        words.removeAll(where: names.contains)
        return words.count < before
    }

    mutating func value(_ names: String...) throws -> String? {
        guard let i = words.firstIndex(where: names.contains) else { return nil }
        guard i + 1 < words.count else { throw CommandError("\(words[i]) needs a value", status: 2) }
        defer { words.removeSubrange(i...(i + 1)) }
        return words[i + 1]
    }

    /// Every value of an option that may come more than once.
    mutating func values(_ name: String) throws -> [String] {
        var all: [String] = []
        while let next = try value(name) { all.append(next) }
        return all
    }

    /// Whatever is left that looks like an option isn't one of ours. (`-` is standard input.)
    func refuseUnknown() throws {
        if let word = words.first(where: { $0.hasPrefix("-") && $0 != "-" }) { throw CommandError("Unknown option \(word)", status: 2) }
    }
}

/// Runs `--load` files in a session: helpers for what comes after.
func load(_ files: [String], into session: ScriptSession) async throws {
    for path in files {
        let url = Toolbox.fileURL(path)
        let source: String
        do { source = try String(contentsOf: url, encoding: .utf8) } catch {
            throw CommandError("Can't read \(url.path): \(error.localizedDescription)")
        }
        do { try await session.run(source) } catch { throw CommandError(describe(error, in: url.lastPathComponent)) }
    }
}

/// "part.js, line 3: …" with the line itself.
func describe(_ error: any Error, in name: String) -> String {
    name + ((error as? ScriptSession.Failure)?.line == nil ? ": " : ", ") + "\(error)"
}

/// Where a command works: `--live` and how to reach the app.
struct LiveOptions {
    let isLive: Bool
    private let url: URL?
    private let token: String?

    init(_ options: inout Options) throws {
        let address = try options.value("--url")
        url = try address.map {
            guard let url = URL(string: $0), url.scheme != nil else { throw CommandError("--url needs an address like http://127.0.0.1:7878/mcp", status: 2) }
            return url
        }
        token = try options.value("--token") ?? ProcessInfo.processInfo.environment["FILLET_MCP_TOKEN"]
        isLive = options.flag("--live") || address != nil
    }

    func connect() async throws -> RemoteToolCaller {
        // The app shows this name while it works: "Claude is designing".
        let byClaude = ProcessInfo.processInfo.environment["CLAUDECODE"] != nil
        return try await RemoteToolCaller.connect(to: url, token: token, client: byClaude ? "claude-code" : "Fillet script")
    }
}
