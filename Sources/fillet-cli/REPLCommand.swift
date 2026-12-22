import FilletAgent
import FilletCore
import FilletScript
import Foundation

/// `fillet repl`: JavaScript a line at a time.
enum REPLCommand {
    static let usage = """
        fillet repl — type JavaScript and see what it does to the design

          fillet repl [FILE | --live] [--load HELPERS.js]

          FILE          the design (created when missing), saved after every step
          --live        the front window of the running Fillet app; needs Design ▸ Allow Agent Connections
          --load FILE   run FILE first, for functions of your own (may be given more than once)
          --keep-going  with piped input: go on after an error
          --url URL, --token TOKEN
                        a Fillet at another address, such as an iPad

        Each step prints one line: what it did and how much material that added or took.
        print(…) around a step shows its full answer. Variables stay between lines, and an
        unfinished line continues on the next. help() lists the tools and help("hole") one of
        them; .exit or Control-D ends it.

        Piped in, the input stops at the first error, with the line it is on, and exits with 1.
        The steps before it are kept.
        """

    static func run(_ words: [String]) async throws {
        var options = Options(words)
        let live = try LiveOptions(&options)
        let helpers = try options.values("--load"), keepsGoing = options.flag("--keep-going")
        let file = try options.value("-f", "--file") ?? options.words.first
        try options.refuseUnknown()
        guard file == nil || !live.isLive else { throw CommandError("Give a file or --live, not both", status: 2) }

        let workspace: HeadlessWorkspace?
        let caller: any ToolCaller
        if live.isLive {
            workspace = nil
            caller = try await live.connect()
        } else {
            let design: HeadlessWorkspace
            do {
                if let file {
                    design = try await HeadlessWorkspace(fileURL: Toolbox.fileURL(file))
                } else {
                    design = await HeadlessWorkspace()
                }
            } catch {
                throw CommandError("Can't open \(file ?? ""): \(error)")
            }
            workspace = design
            caller = LocalToolCaller(await Headless.server(design))
        }
        let session = ScriptSession(try await Toolbox(caller), reportsSteps: true, write: writeLine)
        session.onAnswer { tool, answer in if let line = StepLine.text(tool, answer) { writeLine(.output, line) } }
        try await load(helpers, into: session)
        let isInteractive = isatty(STDIN_FILENO) == 1
        if isInteractive {
            print("Fillet \(live.isLive ? "(live in the app)" : file.map { "(\($0))" } ?? "(in memory)"). help() lists the tools; .exit ends.")
        }

        let input = LineInput(isInteractive: isInteractive)
        // Where `pending` starts, so an error names the line of the whole input.
        var pending = "", start = 1, number = 0, failed = false
        while let line = input.next(prompt: pending.isEmpty ? "fillet> " : "      … ") {
            number += 1
            let word = line.trimmingCharacters(in: .whitespaces)
            if pending.isEmpty {
                if [".exit", "exit", "quit", ".quit"].contains(word) { break }
                if word.isEmpty { continue }
                if word == ".help" || word == "help" { print(usage); continue }
                start = isInteractive ? 1 : number
            }
            pending += pending.isEmpty ? line : "\n" + line
            var problem: String?
            do {
                if let value = try await session.run(pending, from: start) { writeLine(.output, value) }
            } catch let failure as ScriptSession.Failure where failure.isIncomplete && !(isInteractive && word.isEmpty) {
                continue  // more to come; an empty line gives up on it
            } catch {
                // One line you just typed needs no line number.
                let isObvious = isInteractive && !pending.contains("\n")
                problem = isObvious ? (error as? ScriptSession.Failure)?.message ?? "\(error)" : "\(error)"
            }
            pending = ""
            if let unsaved = await workspace?.saveError { problem = (problem.map { $0 + "\n" } ?? "") + "Not saved: \(unsaved)" }
            guard let problem else { continue }
            log(problem)
            failed = true
            // Whatever comes next was written for a design with this step in it.
            if !isInteractive, !keepsGoing {
                let kept = live.isLive ? " The steps before it are in the design." : file.map { " The steps before it are in \($0)." } ?? ""
                throw CommandError("Stopped: nothing after line \(number) was run.\(kept)")
            }
        }
        if !pending.isEmpty { throw CommandError("The input ended in the middle of what starts on line \(start):\n\(pending)") }
        // Piped in, a mistake shouldn't look like success.
        if failed, !isInteractive { exit(1) }
    }
}

/// Lines from standard input; at a terminal with history and editing, from the system's libedit.
private struct LineInput {
    private typealias ReadLine = @convention(c) (UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
    private typealias AddHistory = @convention(c) (UnsafePointer<CChar>) -> Int32

    private let editor: (read: ReadLine, remember: AddHistory)?

    init(isInteractive: Bool) {
        // Its headers aren't a module Swift can import.
        guard isInteractive, let library = dlopen("/usr/lib/libedit.3.dylib", RTLD_LAZY),
              let read = dlsym(library, "readline"), let remember = dlsym(library, "add_history") else {
            editor = nil
            return
        }
        editor = (unsafeBitCast(read, to: ReadLine.self), unsafeBitCast(remember, to: AddHistory.self))
    }

    func next(prompt: String) -> String? {
        guard let editor else { return readLine() }
        guard let line = editor.read(prompt) else {
            print()
            return nil
        }
        defer { free(line) }
        let text = String(cString: line)
        if !text.allSatisfy(\.isWhitespace) { _ = editor.remember(line) }
        return text
    }
}
