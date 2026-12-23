import FilletAgent
import FilletCore
import Foundation
import JavaScriptCore
import Synchronization

/// Runs JavaScript that designs with Fillet's tools: `fillet.extrude({sketch: "Profile", distance: 10})`.
///
/// Every tool is a function on `fillet` taking one object, as over MCP. It returns the tool's
/// answer as a value and throws when the tool refuses, so scripts can loop, measure, and try
/// again. Calls are synchronous: there is nothing to `await`. Variables stay between runs
/// (the REPL). Scripts only reach the tools: no network, no modules, and no files but the ones
/// `export` and `render_view` write.
///
/// `@unchecked Sendable`: the context is only touched on the thread of the run in progress, and
/// ``run(_:)`` is the only way in; callers await one run before they start the next.
public final class ScriptSession: @unchecked Sendable {
    /// Why a script stopped.
    public struct Failure: Error, CustomStringConvertible, Sendable {
        public var message: String
        /// In the script, from 1.
        public var line: Int?
        /// That line's text.
        public var source: String?
        /// The input ended in the middle of something (the REPL then asks for more).
        public var isIncomplete = false

        public var description: String {
            guard let line else { return message }
            return "line \(line): \(message)" + (source.map { "\n  \(line) | \($0)" } ?? "")
        }
    }

    public enum Stream: Sendable { case output, error }

    /// Told about every tool that ran, right after it did.
    public typealias Observer = @Sendable (ToolInfo, JSONValue) -> Void

    /// A closure kept in a `Mutex` by itself is wrapped in one more closure every time it's read. After
    /// thousands of tool calls, calling or releasing the last of them overflows the stack.
    private struct Watcher: Sendable {
        var observe: Observer
    }

    /// The engine, made by the first run on the script's own thread.
    ///
    /// A script keeps the engine locked, also while it waits for a tool. The thread that made the
    /// engine needs that lock too: for JavaScriptCore's clean-up timers, and to release the values it
    /// still holds. The main thread would then wait for ever, since most tools need it to finish.
    /// A script's thread never gets to the timers; garbage is still collected as a script makes more.
    private lazy var context = makeContext()
    private let toolbox: Toolbox
    private let arguments: [String]
    private let computeLimit: Double
    private let reportsSteps: Bool
    private let write: @Sendable (Stream, String) -> Void
    private let watcher = Mutex<Watcher?>(nil)
    private var show: JSValue?
    private var runs = 0
    private let attached = Mutex<[Data]>([])

    /// Renders made without a `path` since the last call, when the toolbox attaches them.
    public func takeImages() -> [Data] {
        attached.withLock { images in
            defer { images = [] }
            return images
        }
    }

    /// Calls `observe` with what each tool answers, also inside loops, as it happens.
    public func onAnswer(_ observe: @escaping Observer) { watcher.withLock { $0 = Watcher(observe: observe) } }

    /// - Parameters:
    ///   - arguments: the script's `args`.
    ///   - computeLimit: seconds a run may compute by itself. Time spent in Fillet's tools doesn't
    ///     count, so a slow boolean is fine and an endless loop still ends.
    ///   - reportsSteps: the caller reports steps itself, through ``onAnswer(_:)``, so
    ///     ``run(_:from:)`` doesn't return a step's answer as well.
    ///   - write: gets what the script prints, a line at a time.
    public init(_ toolbox: Toolbox, arguments: [String] = [], computeLimit: Double = 30, reportsSteps: Bool = false,
                write: @escaping @Sendable (Stream, String) -> Void) {
        self.toolbox = toolbox
        self.arguments = arguments
        self.computeLimit = computeLimit
        self.reportsSteps = reportsSteps
        self.write = write
    }

    private func makeContext() -> JSContext {
        let context = JSContext(virtualMachine: JSVirtualMachine())!
        context.name = "Fillet script"
        ExecutionLimit.set(computeLimit, on: context)

        let call: @convention(block) (String, String) -> String = { [unowned self] tool, arguments in
            self.call(tool, arguments).serialized()
        }
        let out: @convention(block) (Bool, String) -> Void = { [write] isError, text in write(isError ? .error : .output, text) }
        let help: @convention(block) (String) -> String = { [toolbox] name in
            do { return try toolbox.tool(name).help } catch { return "\(error)" }
        }
        let setup = context.evaluateScript(Self.prelude, withSourceURL: URL(string: "fillet-prelude"))
        show = setup?.call(withArguments: [
            JSValue(object: call, in: context)!, JSValue(object: out, in: context)!, JSValue(object: help, in: context)!,
            toolbox.tools.map(\.name), arguments, !reportsSteps ? [] : toolbox.tools.filter { !$0.readOnly }.map(\.name),
        ])
        assert(context.exception == nil, "\(String(describing: context.exception))")
        return context
    }

    /// Runs `source` and returns its last expression as text, nil when it has no value.
    /// Throws a ``Failure``, whose lines count from `firstLine` (where the source is in its file).
    @discardableResult
    public func run(_ source: String, from firstLine: Int = 1) async throws -> String? {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<String?, any Error>) in
            // A thread of its own: tool calls block it, and scripts may recurse deeper than a pool thread's stack.
            let thread = Thread {
                // Lets go of its values before the next run, on another thread, can start.
                let result = autoreleasepool { Result { try self.evaluate(source, firstLine) } }
                c.resume(with: result)
            }
            thread.name = "Fillet script"
            thread.stackSize = 8 << 20
            thread.start()
        }
    }

    private func evaluate(_ source: String, _ firstLine: Int) throws -> String? {
        runs += 1
        let file = "fillet-script-\(runs)"
        context.exception = nil
        if let failure = syntaxFailure(source, firstLine) { throw failure }
        let value = context.evaluateScript(source, withSourceURL: URL(string: file))
        if let exception = context.exception {
            context.exception = nil
            throw failure(exception, file: file, source, firstLine)
        }
        guard let value, !value.isUndefined else { return nil }
        let text = show?.call(withArguments: [value, true])
        context.exception = nil
        return text.flatMap { $0.isUndefined ? nil : $0.toString() }
    }

    private func syntaxFailure(_ source: String, _ firstLine: Int) -> Failure? {
        let script = JSStringCreateWithUTF8CString(source)
        defer { JSStringRelease(script) }
        var exception: JSValueRef?
        guard !JSCheckScriptSyntax(context.jsGlobalContextRef, script, nil, 1, &exception),
              let exception, let error = JSValue(jsValueRef: exception, in: context) else { return nil }
        let message = error.toString() ?? "SyntaxError"
        var failure = located(message, line: error.objectForKeyedSubscript("line").map { Int($0.toInt32()) }, source, firstLine)
        failure.isIncomplete = ["Unexpected end of script", "Unexpected EOF", "comment was not closed"].contains { message.contains($0) }
        return failure
    }

    private func failure(_ exception: JSValue, file: String, _ source: String, _ firstLine: Int) -> Failure {
        let text = exception.toString() ?? "unknown error"
        guard exception.isObject else {
            guard text.contains("JavaScript execution terminated") else { return Failure(message: text) }  // `throw "text"`
            return Failure(message: "The script computed for \(computeLimit.formatted()) s without finishing (an endless loop?), so it was stopped")
        }
        // The innermost frame in the script itself: above it are Fillet's own functions.
        let stack = exception.objectForKeyedSubscript("stack")?.toString() ?? ""
        let line = stack.split(separator: "\n").lazy.compactMap { frame -> Int? in
            guard let at = frame.range(of: "\(file):") else { return nil }
            return Int(frame[at.upperBound...].prefix { $0.isNumber })
        }.first
        return located(text.hasPrefix("Error: ") ? String(text.dropFirst(7)) : text, line: line, source, firstLine)
    }

    /// `line` counts from 1 in `source`.
    private func located(_ message: String, line: Int?, _ source: String, _ firstLine: Int) -> Failure {
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        guard let line, line > 0, line <= lines.count else { return Failure(message: message) }
        return Failure(message: message, line: line + firstLine - 1, source: lines[line - 1].trimmingCharacters(in: .whitespaces))
    }

    // MARK: Tools

    /// `{"value": …}`, or `{"error": reason}` for the script to throw.
    private func call(_ tool: String, _ arguments: String) -> JSONValue {
        let toolbox = toolbox
        let result = Self.wait { () async -> Result<Toolbox.Output, any Error> in
            do {
                return .success(try await toolbox.call(tool, try JSONValue(parsing: Data(arguments.utf8))))
            } catch {
                return .failure(error)
            }
        }
        switch result {
        case .success(let output):
            attached.withLock { $0 += output.images }
            if let watcher = watcher.withLock({ $0 }), let info = try? toolbox.tool(tool) { watcher.observe(info, output.value) }
            return ["value": output.value]
        case .failure(let error):
            return ["error": .string((error as? ToolError)?.message ?? error.localizedDescription)]
        }
    }

    /// Blocks this thread (the script's own) until `work` is done.
    private static func wait<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T {
        let result = Mutex<T?>(nil)
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let value = await work()
            result.withLock { $0 = value }
            done.signal()
        }
        done.wait()
        return result.withLock { $0! }
    }

    /// Sets up `fillet`, `print`, `console`, `help` and `args`; returns the function that turns a value into text.
    private static let prelude = """
        (function (call, write, describe, names, args, reported) {
          const finite = (key, value) => {
            if (typeof value === "number" && !Number.isFinite(value)) throw new TypeError(`${key ? `"${key}"` : "a number"} is ${value}`);
            return value;
          };
          const tools = {}, steps = new WeakSet();
          for (const name of names) {
            tools[name] = (input = {}, ...more) => {
              if (typeof input !== "object" || input === null || Array.isArray(input) || more.length)
                throw new TypeError(`${name} takes one object: fillet.${name}({ … }). help("${name}") lists its arguments`);
              const answer = JSON.parse(call(name, JSON.stringify(input, finite)));
              if ("error" in answer) throw new Error(answer.error);
              if (reported.includes(name) && typeof answer.value === "object" && answer.value) steps.add(answer.value);
              return answer.value;
            };
          }
          const isReported = (value) => typeof value === "object" && value !== null &&
            (steps.has(value) || (Array.isArray(value) && value.length > 0 && value.every(isReported)));
          const show = (value, asResult) => {
            if (asResult === true && isReported(value)) return undefined;
            if (typeof value === "string") return value;
            if (value instanceof Error) return String(value);
            const text = typeof value === "function" ? undefined : JSON.stringify(value);
            return text === undefined ? String(value) : text;
          };
          const print = (...values) => write(false, values.map((v) => show(v)).join(" "));
          const warn = (...values) => write(true, values.map((v) => show(v)).join(" "));
          const define = (name, value) => Object.defineProperty(globalThis, name, { value, writable: true, configurable: true });
          define("fillet", new Proxy(Object.freeze(tools), {
            get(target, name) {
              if (name in target || typeof name === "symbol" || name === "toJSON" || name === "then") return target[name];
              throw new TypeError(describe(name));
            },
          }));
          define("print", print);
          define("console", { log: print, info: print, debug: print, warn, error: warn });
          define("help", (tool) => print(tool === undefined ? names.join("\\n") : describe(typeof tool === "function" ? tool.name : tool)));
          define("args", args);
          return show;
        })
        """
}

/// Stops scripts that never end.
///
/// JavaScriptCore has this limit but doesn't declare it in its public headers, so it's looked
/// up by name; without it, scripts simply have no limit. This module is only in the command
/// line tool, not in the apps.
private enum ExecutionLimit {
    private typealias ShouldTerminate = @convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool
    private typealias SetLimit = @convention(c) (JSContextGroupRef?, Double, ShouldTerminate?, UnsafeMutableRawPointer?) -> Void

    static func set(_ seconds: Double, on context: JSContext) {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "JSContextGroupSetExecutionTimeLimit") else { return }  // RTLD_DEFAULT
        unsafeBitCast(symbol, to: SetLimit.self)(JSContextGetGroup(context.jsGlobalContextRef), seconds, { _, _ in true }, nil)
    }
}
