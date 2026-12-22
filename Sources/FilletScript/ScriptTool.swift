import FilletAgent
import FilletCore
import Foundation
import Synchronization

/// The `run_script` tool: whole scripts for agents that can't run commands (Claude Desktop).
/// Agents with a shell use `fillet run` instead.
public enum ScriptTool {
    public static let name = "run_script"

    static let description = """
        Runs JavaScript that calls Fillet's other tools, so many steps, loops, maths and retries take one call: \
        `const r = fillet.primitive({kind: "box", dimensions: {width: 20, depth: 20, height: 5}, at: [0, 0, 0], name: "Base"}); print(r.step)`. \
        Every tool is fillet.<name>({…}) with the same arguments, returns its answer as a value (no await) and throws when it is refused. \
        print(…) and the last expression come back as text; fillet.render_view({…}) attaches its picture. \
        When the script fails you get the line and the reason; steps made before it stay, so continue from there or undo them.
        """

    public static let info = ToolInfo(
        name: name, title: "Run script", description: description,
        inputSchema: ["type": "object", "required": ["script"], "additionalProperties": false,
                      "properties": ["script": ["type": "string", "description": "JavaScript source"]]],
        readOnly: false)

    /// The tool for a server in this process.
    @MainActor
    public static func tool(for server: MCPServer) -> MCPTool {
        MCPTool(name: info.name, title: info.title, description: info.description, inputSchema: info.inputSchema) { [unowned server] args in
            await run(args, LocalToolCaller(server, insideToolCall: true))
        }
    }

    /// What `fillet mcp --connect` adds to the app's tools: scripts, and exports to any folder.
    public static let bridgeExtras = MCPStdioTransport.BridgeExtras(tools: [info]) { tool, args, app in
        switch tool {
        case name:
            return await run(args, app)
        case "export" where args["path"]?.string != nil:
            do {
                return .json(try await Toolbox(app).call(tool, args).value)
            } catch {
                return .error((error as? ToolError)?.message ?? error.localizedDescription)
            }
        default:
            return nil
        }
    }

    /// The most pictures one script may attach.
    static let maxImages = 4

    static func run(_ args: JSONValue, _ caller: any ToolCaller) async -> ToolResult {
        guard let script = args["script"]?.string, !script.isEmpty else { return .error("`script` is required (JavaScript source)") }
        let lines = Mutex<[String]>([])
        do {
            let session = ScriptSession(try await Toolbox(caller, renders: .attach)) { _, line in lines.withLock { $0.append(line) } }
            // A script often drops what a tool answers, and its warnings with it.
            session.onAnswer { _, answer in lines.withLock { $0 += StepLine.warnings(answer).map { "Warning: " + $0 } } }
            var failure: String?
            do {
                if let value = try await session.run(script) { lines.withLock { $0.append(value) } }
            } catch {
                failure = "Script failed at \(error)"
            }
            let printed = lines.withLock { $0 } + (failure.map { [$0] } ?? [])
            let images = session.takeImages()
            var text = printed.isEmpty ? "Done (nothing printed)" : printed.joined(separator: "\n")
            if images.count > maxImages { text += "\n(\(images.count) pictures; the last \(maxImages) are attached)" }
            return ToolResult(images.suffix(maxImages).map(ToolResult.Content.image) + [.text(text)], isError: failure != nil)
        } catch {
            return .error((error as? ToolError)?.message ?? error.localizedDescription)
        }
    }
}
