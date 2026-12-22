import FilletAgent
import FilletCore
import Foundation

/// Fillet's tools for scripts and the command line: the same tools agents get over MCP, with
/// plain values back, mistyped arguments refused, and files (renders, exports) written on this
/// machine.
public struct Toolbox: Sendable {
    /// What a tool returned.
    public struct Output: Sendable {
        /// The tool's JSON, its text, or `{"path", "note"}` for a render.
        public var value: JSONValue
        /// Renders that weren't written to a file (see ``RenderTarget/attach``).
        public var images: [Data] = []
    }

    /// Where a render without a `path` goes.
    public enum RenderTarget: Sendable {
        /// A new file in the temporary folder.
        case temporaryFile
        /// Back to the caller as image data.
        case attach
    }

    public let tools: [ToolInfo]
    private let caller: any ToolCaller
    private let renders: RenderTarget
    /// The tools run in the app, not in this process.
    private let isRemote: Bool

    public init(_ caller: any ToolCaller, renders: RenderTarget = .temporaryFile) async throws {
        self.caller = caller
        self.renders = renders
        isRemote = caller is RemoteToolCaller
        // A script that ran scripts would wait for itself.
        tools = try await caller.tools().filter { $0.name != ScriptTool.name }.map(Self.takingPath)
    }

    public func tool(_ name: String) throws -> ToolInfo {
        if let tool = tools.first(where: { $0.name == name }) { return tool }
        let near = tools.map(\.name).filter { $0.contains(name) || name.contains($0) || Self.distance($0, name) <= 2 }
        throw ToolError("There's no tool “\(name)”. " + (near.isEmpty ? "Tools: \(tools.map(\.name).joined(separator: ", "))"
            : "Did you mean \(near.joined(separator: " or "))?"))
    }

    /// Runs a tool. Throws a ``ToolError`` with its reason when it fails.
    public func call(_ name: String, _ arguments: JSONValue) async throws -> Output {
        let tool = try tool(name)
        guard var args = arguments.object else {
            throw ToolError("\(name) takes one object with its arguments, not \(arguments.serialized())")
        }
        Self.acceptName(&args, for: tool)
        try Self.check(args, against: tool)
        switch name {
        case "render_view":
            let path = args.removeValue(forKey: "path")?.string
            return try await render(.object(args), to: path)
        case "export" where isRemote:
            // Without a path the app's own folder would be no use here either.
            let path = args.removeValue(forKey: "path")?.string
                ?? FileManager.default.temporaryDirectory.appendingPathComponent("fillet-export-\(UUID().uuidString.prefix(8)).\(args["format"]?.string ?? "3mf")").path
            return Output(value: try await exportFromApp(args, to: path))
        default:
            return Output(value: Self.value(try await run(name, .object(args))))
        }
    }

    private func run(_ name: String, _ args: JSONValue) async throws -> ToolResult {
        let result = try await caller.call(name, args)
        guard !result.isError else { throw ToolError(Self.text(result)) }
        return result
    }

    private static func text(_ result: ToolResult) -> String {
        result.content.compactMap { if case .text(let s) = $0 { s } else { nil } }.joined(separator: "\n")
    }

    /// JSON where the tool answered with JSON, else its text.
    private static func value(_ result: ToolResult) -> JSONValue {
        let text = text(result)
        return (try? JSONValue(parsing: Data(text.utf8))) ?? .string(text)
    }

    // MARK: Files

    private func render(_ args: JSONValue, to path: String?) async throws -> Output {
        let result = try await run("render_view", args)
        let images = result.content.compactMap { if case .image(let data) = $0 { data } else { nil } }
        let note = Self.text(result)
        if path == nil, case .attach = renders { return Output(value: ["note": .string(note)], images: images) }
        guard let image = images.first else { throw ToolError("render_view returned no image") }
        let url = path.map(Self.fileURL)
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("fillet-render-\(UUID().uuidString.prefix(8)).png")
        try image.write(to: url, options: .atomic)
        return Output(value: ["path": .string(url.path), "note": .string(note)])
    }

    /// The app can't write to `path` (it's sandboxed, or on an iPad), so it sends the file here.
    private func exportFromApp(_ args: [String: JSONValue], to path: String) async throws -> JSONValue {
        var args = args
        args["inline"] = true
        guard var out = Self.value(try await run("export", .object(args))).object else { throw ToolError("export returned no file") }
        let url = Self.fileURL(path)
        if let data = out.removeValue(forKey: "data")?.string.flatMap({ Data(base64Encoded: $0) }) {
            try data.write(to: url, options: .atomic)
        } else {
            // Before 0.11 the app only said where it wrote the file, in a folder macOS may keep us out of.
            let written = out["path"]?.string ?? ""
            do {
                try Data(contentsOf: URL(fileURLWithPath: written)).write(to: url, options: .atomic)
            } catch {
                throw ToolError("Fillet wrote \(written), but it can't be copied to \(url.path) (\(error.localizedDescription)). Update Fillet, or copy it in Finder.")
            }
        }
        out["path"] = .string(url.path)
        return .object(out)
    }

    public static func fileURL(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    /// `render_view` with the `path` this toolbox adds.
    private static func takingPath(_ tool: ToolInfo) -> ToolInfo {
        guard tool.name == "render_view", var schema = tool.inputSchema.object, var properties = schema["properties"]?.object else { return tool }
        properties["path"] = ["type": "string", "description": "PNG file to write (default: a temporary file); the result has its path"]
        schema["properties"] = .object(properties)
        var tool = tool
        tool.inputSchema = .object(schema)
        return tool
    }

    // MARK: Arguments

    /// Steps are made with a `name`, so tools that take an existing step as `feature` take `name` too.
    private static func acceptName(_ args: inout [String: JSONValue], for tool: ToolInfo) {
        guard let known = tool.inputSchema["properties"]?.object, known["feature"] != nil, known["name"] == nil, args["feature"] == nil,
              let name = args.removeValue(forKey: "name") else { return }
        args["feature"] = name
    }

    /// Refuses arguments the tool doesn't know: it would ignore them, and a typo would go unnoticed.
    private static func check(_ args: [String: JSONValue], against tool: ToolInfo) throws {
        guard let known = tool.inputSchema["properties"]?.object else { return }
        let unknown = args.keys.filter { known[$0] == nil }.sorted()
        guard unknown.isEmpty else {
            throw ToolError("\(tool.name) doesn't take \(unknown.map { "`\($0)`" }.joined(separator: ", ")). It takes: \(known.keys.sorted().joined(separator: ", "))")
        }
        let missing = tool.inputSchema["required"]?.array?.compactMap(\.string).filter { args[$0] == nil } ?? []
        guard missing.isEmpty else {
            throw ToolError("\(tool.name) needs \(missing.map { "`\($0)`" }.joined(separator: ", "))")
        }
    }

    /// Arguments from command-line words: one JSON object, and/or `key=value` pairs. A value is
    /// read as JSON where it is JSON (`12`, `true`, `[0, 0]`) and the argument isn't plain text.
    public func arguments(for tool: ToolInfo, words: [String]) throws -> JSONValue {
        var args: [String: JSONValue] = [:]
        for word in words {
            if word.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") {
                guard let object = (try? JSONValue(parsing: Data(word.utf8)))?.object else { throw ToolError("Not valid JSON: \(word)") }
                args.merge(object) { _, new in new }
                continue
            }
            guard let split = word.firstIndex(of: "="), split > word.startIndex else {
                throw ToolError("“\(word)” isn't an argument: give a JSON object or key=value pairs")
            }
            let key = String(word[..<split]), text = String(word[word.index(after: split)...])
            let isText = tool.inputSchema["properties"]?[key]?["type"] == "string"
            args[key] = isText ? .string(text) : (try? JSONValue(parsing: Data(text.utf8))) ?? .string(text)
        }
        return .object(args)
    }

    /// Edit distance, for "did you mean".
    static func distance(_ a: String, _ b: String) -> Int {
        var row = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, y) in b.enumerated() {
                let above = row[j + 1]
                row[j + 1] = min(above + 1, row[j] + 1, diagonal + (x == y ? 0 : 1))
                diagonal = above
            }
        }
        return row[b.count]
    }
}

extension ToolInfo {
    /// The first sentence of the description.
    public var summary: String {
        let line = description.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.range(of: ". ").map { String(line[..<$0.lowerBound]) + "." } ?? line
    }

    /// What it does and every argument it takes, for a terminal.
    public var help: String {
        let required = Set(inputSchema["required"]?.array?.compactMap(\.string) ?? [])
        let properties = inputSchema["properties"]?.object ?? [:]
        let keys = properties.keys.sorted { (required.contains($0) ? 0 : 1, $0) < (required.contains($1) ? 0 : 1, $1) }
        var lines = [name, "", description]
        if !keys.isEmpty { lines += ["", "Arguments (* required):"] }
        for key in keys {
            let p = properties[key]!
            let detail = p["description"]?.string.map { "\n      " + $0.replacingOccurrences(of: "\n", with: "\n      ") } ?? ""
            lines.append("  \(key)\(required.contains(key) ? "*" : "")  \(Self.type(p))\(detail)")
        }
        return lines.joined(separator: "\n")
    }

    private static func type(_ schema: JSONValue) -> String {
        if let values = schema["enum"]?.array { return values.compactMap(\.string).joined(separator: " | ") }
        if let one = schema["type"]?.string { return one }
        if let several = schema["type"]?.array { return several.compactMap(\.string).joined(separator: " | ") }
        if let any = schema["anyOf"]?.array { return any.map(type).joined(separator: " | ") }
        return "any"
    }
}
