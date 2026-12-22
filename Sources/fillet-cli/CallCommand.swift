import FilletAgent
import FilletCore
import FilletScript
import Foundation

/// `fillet call`: one tool.
enum CallCommand {
    static let usage = """
        fillet call — run one tool on a design

          fillet call TOOL [JSON | key=value …] -f FILE | --live

          fillet call get_design -f part.fillet
          fillet call set_parameter name=width expression=45 -f part.fillet
          fillet call fillet '{"body": "Base", "edges": {"extreme": "+z"}, "radius": 2}' -f part.fillet
          fillet call render_view view=front path=front.png --live

          -f FILE       the design (created when missing); it's saved when the tool changed it
          --live        the front window of the running Fillet app; needs Design ▸ Allow Agent Connections
          --url URL, --token TOKEN
                        a Fillet at another address, such as an iPad

        The answer is JSON on standard output. `fillet tools TOOL` lists a tool's arguments.
        For more than a step or two, `fillet run` is quicker: it opens the design once.
        """

    static func run(_ words: [String]) async throws {
        var options = Options(words)
        let live = try LiveOptions(&options)
        let file = try options.value("-f", "--file")
        guard let name = options.words.first else { throw CommandError("Which tool? See fillet tools", status: 2) }
        guard (file != nil) != live.isLive else {
            throw CommandError("Where? Give -f part.fillet, or --live for the open Fillet window", status: 2)
        }
        let design = try await file.asyncMap { try await DesignFile($0) }
        let caller: any ToolCaller
        if let design {
            caller = LocalToolCaller(await Headless.server(design.workspace))
        } else {
            caller = try await live.connect()
        }
        let toolbox = try await Toolbox(caller)
        let tool = try toolbox.tool(name)
        let arguments = try toolbox.arguments(for: tool, words: Array(options.words.dropFirst()) + options.rest)
        let value = try await toolbox.call(name, arguments).value
        if let text = value.string { print(text) } else { print(value.serialized(pretty: isatty(STDOUT_FILENO) == 1)) }
        if let design, try await design.save() { log(await design.summary()) }
    }
}
