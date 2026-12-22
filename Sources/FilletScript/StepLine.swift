import FilletAgent
import FilletCore
import Foundation

/// One line for what a tool did to the design, for a terminal: "✓ Jaw  join → Nubbin  +1,650 mm³  66 × 69 × 80 mm".
public enum StepLine {
    /// The line (with one more per warning), or nil for a tool that only reads or that says it better itself.
    public static func text(_ tool: ToolInfo, _ answer: JSONValue) -> String? {
        guard !tool.readOnly, answer.object != nil else { return nil }
        let warnings = warnings(answer)
        let line = [(warnings.isEmpty ? "✓ " : "! ") + title(tool, answer)] + details(answer)
        return ([line.joined(separator: "  ")] + warnings.map { "  " + $0 }).joined(separator: "\n")
    }

    /// What the tool warned about: a step that changed nothing, or one that moved a later step's edges.
    public static func warnings(_ answer: JSONValue) -> [String] {
        (answer["design"]?["warnings"]?.array ?? []).compactMap(\.string)
    }

    private static func title(_ tool: ToolInfo, _ answer: JSONValue) -> String {
        if let name = answer["step"]?["name"]?.string { return name + (answer["step"]?["replaced"]?.bool == true ? " (changed)" : "") }
        if let parameter = answer["parameter"]?.string { return "\(parameter) = \(answer["value"]?.number.map(plain) ?? "?")" }
        if let names = answer["deleted"]?.array { return "deleted " + names.compactMap(\.string).joined(separator: ", ") }
        if let name = answer["deleted"]?.string { return "deleted \(name)" }
        if let action = answer["undone"]?.string { return "undid \(action)" }
        if let action = answer["redone"]?.string { return "redid \(action)" }
        return tool.title
    }

    private static func details(_ answer: JSONValue) -> [String] {
        guard let step = answer["step"] else { return [] }
        if let regions = answer["regions"]?.array {
            let area = regions.compactMap { $0["area"]?.number }.reduce(0, +)
            return ["sketch", regions.isEmpty ? "no closed region" : "\(regions.count) region\(regions.count == 1 ? "" : "s"), \(grouped(area)) mm²"]
        }
        if let supports = answer["supports"], let fins = supports["fins"]?.int {
            guard fins > 0 else { return ["supports", "no fins"] }
            func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
            return ["supports", "\(count(fins, "fin", "fins")), \(count(supports["teeth"]?.int ?? 0, "tooth", "teeth"))",
                    "up to \(plain(supports["tallest_mm"]?.number ?? 0)) mm high"]
        }
        let bodies = answer["changed_bodies"]?.array ?? []
        let names = bodies.compactMap { $0["name"]?.string }.joined(separator: ", ")
        let kind = step["operation"]?.string ?? step["type"]?.string ?? ""
        guard !bodies.isEmpty else { return [kind] }
        if kind == "new_body" {
            return ["new body"] + bodies.compactMap { $0["volume_mm3"]?.number.map { "\(grouped($0)) mm³" } } + size(bodies)
        }
        let change = bodies.compactMap { $0["volume_change_mm3"]?.number }.reduce(0, +)
        return ["\(kind) → \(names)", change == 0 ? "±0 mm³" : "\(change > 0 ? "+" : "−")\(grouped(abs(change))) mm³"] + size(bodies)
    }

    private static func size(_ bodies: [JSONValue]) -> [String] {
        guard bodies.count == 1, let size = bodies[0]["bounds"]?["size"]?.array?.compactMap(\.number), size.count == 3 else { return [] }
        return [size.map(plain).joined(separator: " × ") + " mm"]
    }

    private static func plain(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0...2)).grouping(.never).locale(posix)) }

    /// Whole numbers with thousands separated; small amounts keep a decimal.
    private static func grouped(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(v < 100 ? 0...1 : 0...0)).locale(posix)) }

    private static let posix = Locale(identifier: "en_US")
}
