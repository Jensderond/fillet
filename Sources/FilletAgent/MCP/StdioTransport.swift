import FilletCore
import Foundation

/// Serves an ``MCPServer`` over stdio: one JSON-RPC message per line on stdin, responses one
/// per line on stdout. Logs belong on stderr.
@MainActor
public enum MCPStdioTransport {
    /// Reads stdin until it closes.
    public static func run(_ server: MCPServer) async {
        for await line in stdinLines() {
            guard !line.allSatisfy(\.isWhitespace) else { continue }
            if let response = await server.handle(Data(line.utf8)) {
                write(response)
            }
        }
    }

    /// What the bridge adds to the app's tools: tools of its own, and calls it answers itself
    /// (it isn't sandboxed, so it can write files where the app can't).
    public struct BridgeExtras: Sendable {
        /// Listed after the app's tools.
        public var tools: [ToolInfo]
        /// Runs a call here, or returns nil to pass it on to the app.
        public var handle: @Sendable (_ tool: String, _ arguments: JSONValue, _ app: RemoteToolCaller) async -> ToolResult?

        public init(tools: [ToolInfo], handle: @escaping @Sendable (String, JSONValue, RemoteToolCaller) async -> ToolResult?) {
            self.tools = tools
            self.handle = handle
        }
    }

    /// Forwards stdio to a remote MCP server over HTTP (a bridge for stdio-only clients).
    public static func bridge(to url: URL, token: String?, extras: BridgeExtras? = nil) async {
        await bridge(token: token, extras: extras) { _ in url }
    }

    /// Forwards stdio to the Fillet app over HTTP, asking `find` for its endpoint at the first
    /// request and again (`again` true) whenever it can't be reached: the app may have started
    /// since, or be listening on another port.
    public static func bridge(token: String?, extras: BridgeExtras? = nil,
                              find: @escaping @Sendable (_ again: Bool) async -> URL) async {
        var url: URL?
        for await line in stdinLines() {
            guard !line.allSatisfy(\.isWhitespace) else { continue }
            let body = Data(line.utf8)
            let message = extras == nil ? nil : try? JSONValue(parsing: body)
            var target: URL
            if let url { target = url } else { target = await find(false) }
            if let extras, let message, message["method"] == "tools/call", let id = message["id"],
               let tool = message["params"]?["name"]?.string,
               let result = await extras.handle(tool, message["params"]?["arguments"] ?? [:], RemoteToolCaller(endpoint: target, token: token)) {
                url = result.isError ? nil : target  // look again next time: the app may have moved
                write(MCPServer.encode(["jsonrpc": "2.0", "id": id, "result": MCPServer.encode(result)]))
                continue
            }
            var outcome = await MCPHTTPClient.post(body, to: target, token: token)
            if case .unreachable = outcome {
                // Nothing reached the server, so sending again is safe.
                target = await find(true)
                outcome = await MCPHTTPClient.post(body, to: target, token: token)
            }
            url = target
            switch outcome {
            case .answer(let data):
                write(message?["method"] == "tools/list" ? adding(extras?.tools ?? [], to: data) : data)
            case .accepted: break
            case .http(let status, let data):
                replyWithError(to: line, "Fillet answered HTTP \(status): \(String(decoding: data, as: UTF8.self))")
            case .unreachable(let error), .failed(let error):
                replyWithError(to: line, "Can't reach Fillet at \(target.absoluteString) (\(error.localizedDescription)). "
                    + RemoteToolCaller.turnOn)
            }
        }
    }

    /// A `tools/list` answer with the bridge's own tools added (unless the app has them itself).
    static func adding(_ tools: [ToolInfo], to answer: Data) -> Data {
        guard var message = (try? JSONValue(parsing: answer))?.object, var result = message["result"]?.object,
              let listed = result["tools"]?.array else { return answer }
        let names = Set(listed.compactMap { $0["name"]?.string })
        result["tools"] = .array(listed + tools.filter { !names.contains($0.name) }.map(\.listing))
        message["result"] = .object(result)
        return MCPServer.encode(.object(message))
    }

    /// Answers a request the bridge couldn't forward (notifications need no answer).
    private static func replyWithError(to line: String, _ message: String) {
        guard let id = (try? JSONValue(parsing: Data(line.utf8)))?["id"] else { return }
        write(MCPServer.encode(MCPServer.errorResponse(id: id, code: -32000, message: message)))
    }

    private static func write(_ data: Data) {
        var line = data
        line.append(0x0A)
        FileHandle.standardOutput.write(line)
    }

    /// Lines from stdin, read on a background thread.
    private static func stdinLines() -> AsyncStream<String> {
        AsyncStream { continuation in
            let thread = Thread {
                while let line = readLine(strippingNewline: true) {
                    continuation.yield(line)
                }
                continuation.finish()
            }
            thread.start()
        }
    }
}
