import FilletCore
import Foundation

/// A tool as its callers see it: what it's for and what it takes.
public struct ToolInfo: Sendable {
    public var name: String
    public var title: String
    public var description: String
    public var inputSchema: JSONValue
    public var readOnly: Bool

    public init(name: String, title: String, description: String, inputSchema: JSONValue, readOnly: Bool) {
        self.name = name; self.title = title; self.description = description
        self.inputSchema = inputSchema; self.readOnly = readOnly
    }

    public init(_ tool: MCPTool) {
        self.init(name: tool.name, title: tool.title, description: tool.description, inputSchema: tool.inputSchema, readOnly: tool.readOnly)
    }

    /// The `tools/list` entry.
    var listing: JSONValue {
        [
            "name": .string(name), "title": .string(title), "description": .string(description),
            "inputSchema": inputSchema,
            "annotations": ["title": .string(title), "readOnlyHint": .bool(readOnly), "destructiveHint": false,
                            "openWorldHint": false],
        ]
    }

    /// From a `tools/list` entry.
    init?(listing: JSONValue) {
        guard let name = listing["name"]?.string else { return nil }
        self.init(name: name, title: listing["title"]?.string ?? name, description: listing["description"]?.string ?? "",
                  inputSchema: listing["inputSchema"] ?? [:], readOnly: listing["annotations"]?["readOnlyHint"]?.bool ?? false)
    }
}

/// Something that runs Fillet's tools: a server in this process, or the running app.
public protocol ToolCaller: Sendable {
    func tools() async throws -> [ToolInfo]
    /// Throws a ``ToolError`` when the tool can't be reached; a tool that fails returns `isError`.
    func call(_ tool: String, _ arguments: JSONValue) async throws -> ToolResult
}

/// Calls the tools of a server in this process.
public struct LocalToolCaller: ToolCaller {
    private let server: MCPServer
    private let insideToolCall: Bool

    /// - Parameter insideToolCall: the calls are made by a tool of the same server while it runs
    ///   (a script): they go ahead under its turn instead of queueing behind it, which would
    ///   never end.
    public init(_ server: MCPServer, insideToolCall: Bool = false) {
        self.server = server
        self.insideToolCall = insideToolCall
    }

    public func tools() async -> [ToolInfo] { await server.tools.map(ToolInfo.init) }

    public func call(_ tool: String, _ arguments: JSONValue) async throws -> ToolResult {
        guard let result = await server.call(tool: tool, arguments, queued: !insideToolCall) else {
            throw ToolError("Unknown tool: \(tool)")
        }
        return result
    }
}

/// Calls the tools of the running Fillet app over HTTP.
public struct RemoteToolCaller: ToolCaller {
    public let endpoint: URL
    private let token: String?

    public init(endpoint: URL, token: String?) {
        self.endpoint = endpoint
        self.token = token
    }

    /// Finds the running app (or uses `url`) and introduces this client to it: the app shows
    /// `client` as who is designing.
    public static func connect(to url: URL? = nil, token: String?, client: String) async throws -> RemoteToolCaller {
        let endpoint: URL
        if let url {
            endpoint = url
        } else {
            let (found, source) = await MCPDiscovery.discover()
            guard source != .fallback else { throw ToolError("Fillet isn't running, or agents may not connect. \(turnOn)") }
            endpoint = found
        }
        let app = RemoteToolCaller(endpoint: endpoint, token: token)
        _ = try await app.request("initialize", [
            "protocolVersion": .string(MCPServer.supportedProtocolVersions[0]), "capabilities": [:],
            "clientInfo": ["name": .string(client), "version": .string(FilletMCP.version)],
        ])
        return app
    }

    static let turnOn = "Open Fillet and turn on Design ▸ Allow Agent Connections."

    public func tools() async throws -> [ToolInfo] {
        try await request("tools/list", [:])["tools"]?.array?.compactMap(ToolInfo.init(listing:)) ?? []
    }

    public func call(_ tool: String, _ arguments: JSONValue) async throws -> ToolResult {
        ToolResult(json: try await request("tools/call", ["name": .string(tool), "arguments": arguments]))
    }

    private func request(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        let message: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": .string(method), "params": params]
        switch await MCPHTTPClient.post(MCPServer.encode(message), to: endpoint, token: token) {
        case .answer(let data):
            let answer = try JSONValue(parsing: data)
            if let error = answer["error"] { throw ToolError(error["message"]?.string ?? error.serialized()) }
            return answer["result"] ?? [:]
        case .accepted:
            return [:]
        case .http(401, _), .http(403, _):
            throw ToolError("Fillet at \(endpoint.absoluteString) refused the connection. An iPad needs the token its ✦ popover shows: --token, or $FILLET_MCP_TOKEN.")
        case .http(let status, let data):
            throw ToolError("Fillet answered HTTP \(status): \(String(decoding: data, as: UTF8.self))")
        case .unreachable(let error), .failed(let error):
            throw ToolError("Can't reach Fillet at \(endpoint.absoluteString) (\(error.localizedDescription)). \(Self.turnOn)")
        }
    }
}

/// Posts JSON-RPC messages to a Streamable HTTP server.
enum MCPHTTPClient {
    enum Outcome {
        case answer(Data)
        case accepted
        case http(Int, Data)
        /// No connection was made: the request never got there.
        case unreachable(Error)
        case failed(Error)
    }

    static func post(_ body: Data, to url: URL, token: String?) async -> Outcome {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = body
        request.timeoutInterval = 600
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 202 || (status == 200 && data.isEmpty) { return .accepted }
            return status == 200 ? .answer(data) : .http(status, data)
        } catch let error as URLError where [.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed].contains(error.code) {
            return .unreachable(error)
        } catch {
            return .failed(error)
        }
    }
}

extension ToolResult {
    /// From a `tools/call` result (the inverse of ``MCPServer/encode(_:)-(ToolResult)``).
    init(json: JSONValue) {
        let content = json["content"]?.array?.compactMap { item -> Content? in
            if let text = item["text"]?.string { return .text(text) }
            return item["data"]?.string.flatMap { Data(base64Encoded: $0) }.map(Content.image)
        }
        self.init(content ?? [], isError: json["isError"]?.bool ?? false)
    }
}
