import FilletAgent
import FilletCore
import FilletScript
import Foundation

/// `fillet run`: a script, start to finish.
enum RunCommand {
    static let usage = """
        fillet run — design with a JavaScript file

          fillet run SCRIPT.js [-o FILE | -f FILE | --live] [--load HELPERS.js] [-- ARGS…]

          SCRIPT.js     the script; `-` reads it from standard input
          -e CODE       run CODE instead of a file, and print its last value
          -o FILE       start from an empty design and write FILE (replacing it) when the script finishes
          -f FILE       change the design in FILE (created when missing), saving it when the script finishes
          --live        design in the front window of the running Fillet app; needs Design ▸ Allow Agent Connections
          --load FILE   run FILE first, for functions the script uses (may be given more than once)
          --url URL, --token TOKEN
                        a Fillet at another address, such as an iPad (its ✦ popover shows both)
          -- ARGS…      the script's `args`

        In the script, every tool is a function: fillet.extrude({ sketch: "Profile", distance: 10 }).
        It returns the tool's answer and throws when the step is refused. print(…) writes to standard
        output. Warnings, such as a cut that misses, go to standard error. When the script fails, its line and the reason are printed and FILE stays as it was.

        `fillet skills start` has an example; `fillet tools` lists the tools.
        """

    static func run(_ words: [String]) async throws {
        var options = Options(words)
        let live = try LiveOptions(&options)
        let output = try options.value("-o", "--output"), file = try options.value("-f", "--file")
        let code = try options.value("-e", "--eval"), helpers = try options.values("--load")
        try options.refuseUnknown()
        guard [output != nil, file != nil, live.isLive].count(where: { $0 }) <= 1 else {
            throw CommandError("Give one of -o, -f and --live", status: 2)
        }
        guard options.words.count == (code == nil ? 1 : 0) else {
            throw CommandError(options.words.isEmpty ? "Which script? See fillet help run" : "One script at a time; words for the script go after --", status: 2)
        }
        let (source, name) = try script(options.words.first, code)

        let design = try await (output ?? file).asyncMap { try await DesignFile($0, new: output != nil) }
        let caller: any ToolCaller
        let scratch = design == nil && !live.isLive ? await HeadlessWorkspace() : nil
        if live.isLive {
            caller = try await live.connect()
        } else {
            caller = LocalToolCaller(await Headless.server(design?.workspace ?? scratch!))
        }

        let session = ScriptSession(try await Toolbox(caller), arguments: options.rest, write: writeLine)
        // A script often drops what a tool answers, and its warnings with it.
        session.onAnswer { _, answer in for warning in StepLine.warnings(answer) { log("Warning: \(warning)") } }
        try await load(helpers, into: session)
        do {
            let value = try await session.run(source)
            if code != nil, let value { print(value) }
        } catch {
            let kept = live.isLive ? "The steps made before it are in the design; undo takes them back."
                : design == nil ? nil : "Nothing was saved."
            throw CommandError(describe(error, in: name) + (kept.map { "\n\($0)" } ?? ""))
        }
        if let design {
            if try await design.save() { log(await design.summary()) }
        } else if let scratch, await !scratch.document.features.isEmpty {
            log("The design itself wasn't saved: give -o part.fillet to keep it.")
        }
    }

    private static func script(_ path: String?, _ code: String?) throws -> (source: String, name: String) {
        if let code { return (code, "-e") }
        if path == "-" { return (String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self), "standard input") }
        let url = Toolbox.fileURL(path!)
        do {
            return (try String(contentsOf: url, encoding: .utf8), url.lastPathComponent)
        } catch {
            throw CommandError("Can't read \(url.path): \(error.localizedDescription)")
        }
    }
}

extension Optional where Wrapped: Sendable {
    func asyncMap<T>(_ transform: (Wrapped) async throws -> T) async rethrows -> T? {
        if let self { return try await transform(self) }
        return nil
    }
}
