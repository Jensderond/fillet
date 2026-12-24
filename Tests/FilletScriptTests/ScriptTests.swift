import FilletAgent
import FilletCore
import Foundation
import Synchronization
import Testing

@testable import FilletScript

/// A script session on a design of its own.
@MainActor
struct Bench {
    let workspace = HeadlessWorkspace()
    let server: MCPServer
    let session: ScriptSession
    let printed = Printed()

    final class Printed: Sendable {
        private let lines = Mutex<[String]>([])
        func add(_ line: String) { lines.withLock { $0.append(line) } }
        var all: [String] { lines.withLock { $0 } }
    }

    init(arguments: [String] = [], computeLimit: Double = 30) async throws {
        server = FilletMCP.makeServer(host: HeadlessHost(workspace: workspace))
        server.add(ScriptTool.tool(for: server))
        session = ScriptSession(try await Toolbox(LocalToolCaller(server)), arguments: arguments, computeLimit: computeLimit) { [printed] _, line in
            printed.add(line)
        }
    }

    func failure(_ source: String) async -> ScriptSession.Failure? {
        do {
            _ = try await session.run(source)
            return nil
        } catch {
            return error as? ScriptSession.Failure
        }
    }
}

private let box = #"fillet.primitive({ name: "Box", kind: "box", dimensions: { width: 20, depth: 20, height: 10 }, at: [0, 0, 0] });"#

@Suite("Scripts")
@MainActor
struct ScriptTests {
    @Test func toolsAreFunctionsThatReturnValues() async throws {
        let b = try await Bench(arguments: ["30"])
        try await b.session.run("""
            const height = Number(args[0]);
            for (let i = 0; i < 3; i++)
              fillet.primitive({ name: `Post ${i}`, kind: "cylinder", dimensions: { diameter: 5, height: height + i }, at: [i * 10, 0, 0] });
            const tallest = Math.max(...fillet.get_design().bodies.map(b => b.bounds.max[2]));
            print("tallest", tallest, { ok: true });
            """)
        #expect(b.workspace.document.features.map(\.name) == ["Post 0", "Post 1", "Post 2"])
        #expect(b.printed.all == [#"tallest 32 {"ok":true}"#])
    }

    @Test func supportsWorkInAScript() async throws {
        let b = try await Bench()
        try await b.session.run("""
            fillet.primitive({ name: "Post", kind: "box", dimensions: { width: 10, depth: 30, height: 30 }, at: [0, 0, 0] });
            fillet.primitive({ name: "Bar", kind: "box", dimensions: { width: 70, depth: 30, height: 5 }, at: [0, 0, 25], operation: "join", targets: "Post" });
            const { step, supports } = fillet.supports({ name: "Fins", bodies: "Post", spacing: 6, side_gap: 0.5 });
            fillet.edit_feature({ feature: "Fins", changes: { kind: { tooth_width: 1 } } });
            print(step.type, step.status, typeof supports.fins, Array.isArray(supports.overhangs));
            print(fillet.check_print().overhang_area_mm2, fillet.export({ format: "stl", supports: false }).body_names);
            """)
        #expect(b.printed.all == ["supports ok number true", #"1800 ["Post"]"#])
        guard case .supports(let s) = b.workspace.document.features.last?.kind else { Issue.record("expected a supports step"); return }
        #expect(s == Supports(bodies: s.bodies, [.spacing: 6, .sideGap: 0.5, .toothWidth: 1]) && s.bodies.count == 1)
        // A typo is refused, not passed over.
        #expect(await b.failure(#"fillet.supports({ sidegap: 1 })"#)?.message.contains("side_gap") == true)
    }

    @Test func variablesStayBetweenRuns() async throws {
        let b = try await Bench()
        #expect(try await b.session.run("let n = 2; n * 3") == "6")
        #expect(try await b.session.run("n + 1") == "3")
        #expect(try await b.session.run("n = 5; undefined") == nil)
        #expect(try await b.session.run("({ n })") == #"{"n":5}"#)
    }

    @Test func aRefusedStepThrowsAndCanBeCaught() async throws {
        let b = try await Bench()
        try await b.session.run(box + """
            let used = null;
            for (let radius = 12; radius > 0; radius -= 3) {
              try { fillet.fillet({ name: "Round", body: "Box", edges: { extreme: "+z" }, radius }); used = radius; break; } catch (e) {}
            }
            print(used);
            """)
        let used = try #require(b.printed.all.first.flatMap(Double.init))
        #expect(used < 10)
        #expect(b.workspace.document.features.count == 2)
    }

    @Test func failuresNameTheScriptsLine() async throws {
        let b = try await Bench()
        let refused = try #require(await b.failure("""
            const size = 1;
            function part() {
              fillet.primitive({ kind: "blob", dimensions: {} });
            }

            part();
            """))
        #expect(refused.line == 3)
        #expect(refused.source?.hasPrefix("fillet.primitive") == true)
        #expect(refused.message.contains("box, cylinder"))

        #expect(await b.failure("let a = 1;\nnope()")?.line == 2)
        #expect(await b.failure("let c = 1;\nlet d = ;")?.line == 2)
        #expect(await b.failure("throw 'plain text'")?.message == "plain text")
        #expect(b.workspace.document.features.isEmpty)
    }

    @Test func mistypedToolsAndArgumentsAreRefused() async throws {
        let b = try await Bench()
        #expect(await b.failure("fillet.extrud({})")?.message.contains("Did you mean extrude") == true)
        let argument = await b.failure(#"fillet.extrude({ sketch: "A", dist: 3 })"#)
        #expect(argument?.message.contains("`dist`") == true && argument?.message.contains("distance") == true)
        #expect(await b.failure(#"fillet.extrude({ sketch: "A" })"#)?.message.contains("needs `distance`") == true)
        // An existing step goes by `name` too, as it was made.
        try await b.session.run(box + #"fillet.delete_feature({ name: "Box" })"#)
        #expect(await b.failure(#"fillet.extrude("A", 3)"#)?.message.contains("one object") == true)
        #expect(await b.failure(#"fillet.set_parameter({ name: "a", expression: 0 / 0 })"#)?.message.contains(#""expression" is NaN"#) == true)
    }

    @Test func tellsUnfinishedInputFromMistakes() async throws {
        let b = try await Bench()
        for start in ["for (const x of [1, 2]) {", "fillet.primitive({", "`text", "/* note"] {
            #expect(await b.failure(start)?.isIncomplete == true, "\(start)")
        }
        #expect(await b.failure("foo(]")?.isIncomplete == false)
    }

    @Test func endlessLoopsStopAndTheSessionGoesOn() async throws {
        let b = try await Bench(computeLimit: 0.3)
        #expect(await b.failure("try { while (true) {} } catch (e) {}")?.message.contains("endless loop") == true)
        #expect(try await b.session.run("1 + 1") == "2")
    }

    /// The observer runs as deep in the stack after many calls as at first. Each call once added a layer
    /// around it, until thousands overflowed the stack.
    @Test func manyToolCallsDoNotDeepenTheStack() async throws {
        struct QuickTool: ToolCaller {
            func tools() -> [ToolInfo] { [ToolInfo(name: "quick", title: "Quick", description: "", inputSchema: [:], readOnly: true)] }
            func call(_ tool: String, _ arguments: JSONValue) -> ToolResult { .text("done") }
        }
        let session = ScriptSession(try await Toolbox(QuickTool())) { _, _ in }
        let places = Mutex<[Int]>([])
        session.onAnswer { _, _ in
            var here = 0
            withUnsafeMutablePointer(to: &here) { place in places.withLock { $0.append(Int(bitPattern: place)) } }
        }
        try await session.run("for (let i = 0; i < 500; i++) fillet.quick()")
        let all = places.withLock { $0 }
        #expect(all.count == 500)
        // Compiling the loop on the way moves it a little; a layer a call would be some 48 KB.
        #expect(abs(try #require(all.first) - (try #require(all.last))) < 16 << 10)
    }

    @Test func rendersGoToTheGivenFile() async throws {
        let b = try await Bench()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fillet-test-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try await b.session.run(box + "\nprint(fillet.render_view({ width: 200, height: 150, path: \"\(url.path)\" }).path)")
        #expect(b.printed.all == [url.path])
        #expect(try Data(contentsOf: url).starts(with: [0x89, 0x50, 0x4E, 0x47]))
    }

    @Test func readsArgumentsFromTheCommandLine() async throws {
        let b = try await Bench()
        let toolbox = try await Toolbox(LocalToolCaller(b.server))
        let extrude = try toolbox.tool("extrude")
        // A name stays text even when it looks like a number.
        #expect(try toolbox.arguments(for: extrude, words: ["sketch=12", "distance=12", "symmetric=true", "taper=a/2", "regions=[[0, 0]]"])
            == ["sketch": "12", "distance": 12, "symmetric": true, "taper": "a/2", "regions": [[0, 0]]])
        #expect(try toolbox.arguments(for: extrude, words: [#"{"sketch": "A"}"#, "distance=3"]) == ["sketch": "A", "distance": 3])
        #expect(throws: ToolError.self) { try toolbox.arguments(for: extrude, words: ["sketch"]) }
        #expect(throws: ToolError.self) { try toolbox.arguments(for: extrude, words: ["{nope"]) }
    }
}

@Suite("Scripts and the thread they come from")
struct ScriptThreadTests {
    /// Stands in for the main thread: one with a run loop, but of this test's own. Nothing else stops when it gets stuck.
    private final class LoopThread: @unchecked Sendable {
        private let loop: CFRunLoop

        init() async {
            loop = await withCheckedContinuation { (c: CheckedContinuation<CFRunLoop, Never>) in
                Thread.detachNewThread {
                    RunLoop.current.add(NSMachPort(), forMode: .default)  // without anything to wait for, the loop would end
                    c.resume(returning: CFRunLoopGetCurrent())
                    CFRunLoopRun()
                }
            }
        }

        func perform(_ work: @escaping @Sendable () -> Void) {
            CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue, work)
            CFRunLoopWakeUp(loop)
        }

        func stop() { CFRunLoopStop(loop) }
    }

    /// Takes a second, then answers whether `thread` still responds.
    private struct SlowTool: ToolCaller {
        let thread: LoopThread
        let started = DispatchSemaphore(value: 0)

        func tools() -> [ToolInfo] {
            [ToolInfo(name: "wait", title: "Wait", description: "", inputSchema: ["type": "object", "properties": [:]], readOnly: true)]
        }

        func call(_ tool: String, _ arguments: JSONValue) async throws -> ToolResult {
            started.signal()
            try await Task.sleep(for: .seconds(1))
            let responds = Mutex(false)
            thread.perform { responds.withLock { $0 = true } }
            // It gives up in the end, and lets the script and a thread that waits for it go on.
            for _ in 0..<1000 where !responds.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
            return .json(["thread_responds": .bool(responds.withLock { $0 })])
        }
    }

    /// The garbage sets JavaScriptCore's clean-up timers, which go off while the tool works and wait for the
    /// script. On the thread that made the session, often the main one, they'd keep tools from finishing.
    @Test func cleaningUpLeavesThatThreadFree() async throws {
        let thread = await LoopThread()
        defer { thread.stop() }
        let toolbox = try await Toolbox(SlowTool(thread: thread))
        let session = await withCheckedContinuation { c in
            thread.perform { c.resume(returning: ScriptSession(toolbox) { _, _ in }) }
        }
        let responds = try await session.run("""
            let garbage = [];
            for (let i = 0; i < 200000; i++) garbage.push({ i, text: "x" + i });
            garbage = null;
            fillet.wait().thread_responds
            """)
        #expect(responds == "true")
    }

    /// Whatever making the session leaves on that thread is released while the tool works.
    @Test func lettingGoLeavesThatThreadFree() async throws {
        let thread = await LoopThread()
        defer { thread.stop() }
        let tool = SlowTool(thread: thread)
        let toolbox = try await Toolbox(tool)
        let responds = try await withCheckedThrowingContinuation { c in
            thread.perform {
                autoreleasepool {
                    let session = ScriptSession(toolbox) { _, _ in }
                    Task.detached {
                        do { c.resume(returning: try await session.run("fillet.wait().thread_responds")) } catch { c.resume(throwing: error) }
                    }
                    tool.started.wait()
                }
            }
        }
        #expect(responds == "true")
    }
}

@Suite("Reporting steps in the REPL")
@MainActor
struct StepLineTests {
    /// Runs `source` as the REPL does; returns its lines and results in the order they came.
    private func lines(_ source: String) async throws -> [String] {
        let server = FilletMCP.makeServer(host: HeadlessHost(workspace: HeadlessWorkspace()))
        let out = Bench.Printed()
        let session = ScriptSession(try await Toolbox(LocalToolCaller(server)), reportsSteps: true) { _, line in out.add(line) }
        session.onAnswer { tool, answer in if let line = StepLine.text(tool, answer) { out.add(line) } }
        if let value = try await session.run(source) { out.add(value) }
        return out.all
    }

    @Test func eachStepIsOneLineAlsoInALoop() async throws {
        let text = try await lines(box + """
            for (const x of [-5, 5])
              fillet.primitive({ name: `Peg ${x}`, kind: "box", dimensions: { width: 2, depth: 2, height: 4 }, at: [x, 0, 9], operation: "join", targets: "Box" });
            fillet.create_sketch({ name: "Dot", shapes: [{ type: "circle", center: [0, 0], diameter: 4 }] });
            fillet.set_parameter({ name: "gap", expression: 0.25 });
            fillet.delete_feature({ name: "Dot" })
            """)
        #expect(text == [
            "✓ Box  new body  4,000 mm³  20 × 20 × 10 mm",
            "✓ Peg -5  join → Box  +12 mm³  20 × 20 × 13 mm",
            "✓ Peg 5  join → Box  +12 mm³  20 × 20 × 13 mm",
            "✓ Dot  sketch  1 region, 12.6 mm²",
            "✓ gap = 0.25",
            "✓ deleted Dot",
        ])
    }

    /// Fins say more by their number than by their volume.
    @Test func supportsReportTheirFins() async throws {
        let tool = ToolInfo(name: "supports", title: "Supports", description: "", inputSchema: [:], readOnly: false)
        func line(_ fins: Double, _ teeth: Double, warnings: JSONValue = []) -> String? {
            StepLine.text(tool, ["step": ["name": "Fins", "type": "supports"], "design": ["warnings": warnings],
                                 "supports": ["fins": .number(fins), "teeth": .number(teeth), "tallest_mm": 24.8]])
        }
        #expect(line(14, 62) == "✓ Fins  supports  14 fins, 62 teeth  up to 24.8 mm high")
        #expect(line(1, 1) == "✓ Fins  supports  1 fin, 1 tooth  up to 24.8 mm high")
        #expect(line(0, 0, warnings: ["No overhangs"]) == "! Fins  supports  no fins\n  No overhangs")
        let text = try await lines(box + #"fillet.supports({ name: "Fins" })"#)
        #expect(text.count == 2 && text[1].hasPrefix("! Fins  supports  no fins\n"))
    }

    @Test func aStepThatDidNothingStandsOut() async throws {
        let text = try await lines(box + #"fillet.primitive({ name: "Miss", kind: "box", dimensions: { width: 2, depth: 2, height: 2 }, at: [50, 0, 0], operation: "cut", targets: "Box" })"#)
        #expect(text.last?.hasPrefix("! Miss  cut → Box  ±0 mm³") == true)
        #expect(text.last?.contains("\n  “Miss” changed nothing") == true)
    }

    @Test func answersAreShownOnlyWhenAskedFor() async throws {
        // A step's answer isn't repeated as the result, also not a list of them.
        #expect(try await lines("[1, 2].map(i => fillet.primitive({ kind: 'box', dimensions: { width: i, depth: 1, height: 1 }, at: [i * 5, 0, 0] }))").count == 2)
        let printed = try await lines("print(" + box.dropLast() + ")")
        #expect(printed.count == 2 && printed[1].hasPrefix("{\"changed_bodies\""))
        // What reads the design still is a result.
        #expect(try await lines(box + "fillet.get_design().steps.length").last == "1")
        #expect(try await lines(box + "fillet.get_design()").last?.hasPrefix("{\"bed_size\"") == true)
    }

    @Test func linesCountFromWhereTheSourceStarts() async throws {
        let b = try await Bench()
        for (source, line) in [("nope()", 12), ("1;\nnope()", 13), ("let a = ;", 12)] {
            do {
                try await b.session.run(source, from: 12)
                Issue.record("\(source) didn't fail")
            } catch {
                #expect((error as? ScriptSession.Failure)?.line == line, "\(source)")
            }
        }
    }
}

@Suite("Scripts over MCP")
@MainActor
struct ScriptToolTests {
    private func call(_ b: Bench, _ script: String) async throws -> (text: String, images: Int, isError: Bool) {
        let body: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                               "params": ["name": "run_script", "arguments": ["script": .string(script)]]]
        let answer = try JSONValue(parsing: try #require(await b.server.handle(Data(body.serialized().utf8))))
        let content = answer["result"]?["content"]?.array ?? []
        return (content.compactMap { $0["text"]?.string }.joined(), content.count { $0["type"] == "image" }, answer["result"]?["isError"]?.bool ?? false)
    }

    @Test func runsUnderItsOwnTurnAndAttachesRenders() async throws {
        let b = try await Bench()
        let r = try await call(b, box + "\nfillet.render_view({ width: 120, height: 90 });\nprint('made');\nfillet.get_design().steps.length")
        #expect(!r.isError)
        #expect(r.images == 1)
        #expect(r.text == "made\n1")
    }

    @Test func aFailureKeepsWhatWasPrintedAndMade() async throws {
        let b = try await Bench()
        let r = try await call(b, box + "\nprint('first');\nfillet.shell({ body: 'Nope', thickness: 1 });")
        #expect(r.isError)
        #expect(r.text.hasPrefix("first\nScript failed at line 3"))
        #expect(b.workspace.document.features.count == 1)
    }

    @Test func scriptsCannotStartScripts() async throws {
        let b = try await Bench()
        let r = try await call(b, "fillet.run_script({ script: '1' })")
        #expect(r.isError && r.text.contains("no tool"))
    }
}

/// The running app, stood in for by a server on a port of this test's.
@Suite("Scripts in the running app", .serialized)
@MainActor
struct RemoteScriptTests {
    private func withApp(_ body: (HeadlessWorkspace, RemoteToolCaller, MCPServer) async throws -> Void) async throws {
        let workspace = HeadlessWorkspace()
        let server = FilletMCP.makeServer(host: HeadlessHost(workspace: workspace))
        let transport = MCPHTTPTransport(server: server, port: 48731, fallbackPorts: Array(48732...48760))
        transport.start()
        defer { transport.stop() }
        var port: UInt16?
        for _ in 0..<200 where port == nil {
            if case .listening(let p) = transport.state { port = p } else { try await Task.sleep(for: .milliseconds(10)) }
        }
        let app = try await RemoteToolCaller.connect(to: MCPDiscovery.endpoint(port: try #require(port)), token: nil, client: "Fillet script")
        try await body(workspace, app, server)
    }

    @Test func scriptsRunInTheAppAndExportsLandHere() async throws {
        try await withApp { workspace, app, server in
            #expect(server.clientName == "Fillet script")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("fillet-test-\(UUID().uuidString).stl")
            defer { try? FileManager.default.removeItem(at: url) }
            let session = ScriptSession(try await Toolbox(app)) { _, _ in }
            let path = try await session.run(box + "\nfillet.export({ format: 'stl', path: '\(url.path)' }).path")
            #expect(path == url.path)
            #expect(try Data(contentsOf: url).count > 84)
            #expect(workspace.document.features.map(\.name) == ["Box"])
        }
    }

    @Test func theBridgeAnswersScriptsItself() async throws {
        try await withApp { workspace, app, _ in
            let handle = ScriptTool.bridgeExtras.handle
            let r = try #require(await handle("run_script", ["script": .string(box)], app))
            #expect(!r.isError)
            #expect(workspace.document.features.count == 1)
            #expect(await handle("get_design", [:], app) == nil)
            #expect(await handle("export", ["format": "stl"], app) == nil)
        }
    }

    @Test func sayHowToTurnTheAppOnWhenItIsNotThere() async throws {
        await #expect { _ = try await RemoteToolCaller.connect(to: URL(string: "http://127.0.0.1:9/mcp"), token: nil, client: "x") } throws: {
            ($0 as? ToolError)?.message.contains("Allow Agent Connections") == true
        }
    }
}

@Suite("Skills")
@MainActor
struct SkillTests {
    /// The ```js blocks of every skill.
    nonisolated static let examples: [(skill: String, code: String)] = AgentSkill.all.flatMap { skill in
        skill.text.components(separatedBy: "```js\n").dropFirst().map { (skill.name, $0.components(separatedBy: "\n```")[0]) }
    }

    @Test func everySkillSaysWhatItIsFor() {
        #expect(AgentSkill.all.map(\.name) == ["start", "modeling", "organic-shapes", "fits-and-fasteners", "printing", "supports", "fixing-failures"])
        for skill in AgentSkill.all {
            #expect(!skill.description.isEmpty)
            #expect(skill.text.hasPrefix("# "))
            #expect(!skill.text.contains("{{"))
        }
        #expect(Self.examples.count >= 9)
    }

    /// Each example works in an empty design, as written.
    @Test(arguments: examples.indices) func everyExampleWorks(_ i: Int) async throws {
        let (skill, code) = Self.examples[i]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fillet-skill-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let b = try await Bench()
        let inFolder = code.replacingOccurrences(of: "path: \"", with: "path: \"\(folder.path)/")
        if let failure = await b.failure(inFolder) { Issue.record("\(skill): \(failure)\n\(code)") }
        let model = await b.workspace.evaluated()
        #expect(!model.bodies.isEmpty)
        // Fins are one body of many solids.
        for body in model.bodies { #expect(body.shape.isValid && (body.isSupport || body.shape.solidCount == 1), "\(skill)") }
    }

    /// Tools named in the text exist, so the guides don't outlive a renamed tool.
    @Test func toolsNamedInSkillsExist() async throws {
        let b = try await Bench()
        let tools = try await Toolbox(LocalToolCaller(b.server)).tools
        let names = Set(tools.map(\.name) + ["save_design", "open_design"])
        // The guides also name some arguments, and keys of answers.
        let words = names.union(tools.first { $0.name == "supports" }?.inputSchema["properties"]?.object?.keys.map { $0 } ?? [])
            .union(["remove_faces", "to_face", "tangent_chain", "created_by", "chain_of", "loop_of_face", "fits_on_bed", "overhang_area_mm2",
                    "open_overhang_area_mm2", "lowest_z", "pla_grams", "tallest_mm", "unsupported_area_mm2", "left_out", "carried_by",
                    "foot_mm", "tied_groups", "bare_spots", "needs_supports", "gentle_overhang_area_mm2", "fins_no_longer_fit", "fins_left_out",
                    "may_tip_over", "no_braces", "held_by_fins", "typed_height_mm", "reach_mm", "other_side"])
        for skill in AgentSkill.all {
            for match in skill.text.matches(of: /fillet\.([a-z_]+)\(/) { #expect(names.contains(String(match.1)), "\(skill.name): \(match.1)") }
            for match in skill.text.matches(of: /`([a-z]+(?:_[a-z0-9]+)+)`/) {
                #expect(words.contains(String(match.1)), "\(skill.name): \(match.1)")
            }
        }
    }

    @Test func agentsReadSkillsOverMCP() async throws {
        let b = try await Bench()
        let toolbox = try await Toolbox(LocalToolCaller(b.server))
        #expect(try await toolbox.call("get_skill", [:]).value.string?.contains("printing:") == true)
        #expect(try await toolbox.call("get_skill", ["name": "printing"]).value.string?.contains("# Parts that print well") == true)
        await #expect(throws: ToolError.self) { try await toolbox.call("get_skill", ["name": "nope"]) }
        // Claude Code cuts a server's instructions off after 2 KB: what points to the guides has to come before that.
        let instructions = b.server.instructions
        let pointer = try #require(instructions.range(of: "get_skill"))
        #expect(instructions[..<pointer.lowerBound].utf8.count < 1500)
    }
}
