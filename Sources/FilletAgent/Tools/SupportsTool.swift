import FilletCore
import Foundation

extension FilletTools {
    /// Stands snap-off fins under overhangs. Its numbers come from ``SupportsValue``: a new one shows
    /// up in the arguments without changes to this file.
    var supports: MCPTool {
        var properties: [String: JSONValue] = [
            "bodies": ["type": ["string", "array"], "items": ["type": "string"],
                       "description": "Whose overhangs: one body name or a list (default: every visible body)"],
            "faces": Self.supportsFaces,
            "braces": ["type": "string", "enum": .array(Supports.Braces.allCases.map { .string($0.rawValue) }),
                       "description": "Braces against the sides of a part that would tip over while it prints: automatic (default) makes them when it is likely to and the printer's bed moves back and forth, on for every part that may tip on any printer (for all of them when none may), off never"],
            "name": Self.name, "replace": Self.replace, "allow_failures": Self.allowLaterFailures,
        ]
        for value in SupportsValue.allCases { properties[value.argument] = Self.expr(value.argumentText) }
        return MCPTool(
            name: "supports", title: "Supports",
            description: """
                Stands thin fins under overhangs, so the part prints with the slicer's own supports off. The fins are a \
                body of their own that holds on to the part by small teeth only, and snap off by hand afterwards. Fillet \
                finds the overhangs, leaves out what prints anyway (short lips, narrow bridges) and chooses where the fins \
                stand and which way they run; `bodies` or `faces` limit it to some. Make it one of the last steps: the fins \
                fit the part as it is at that point. The result's `supports` lists each overhang with the number of fins \
                under it, or why it got none (`left_out`). A part that is likely to tip over while it prints gets braces: \
                plates against its sides in one frame on the bed, listed in `bracing`. Turning the part or a chamfer under \
                the ledge costs no plastic, so try that first (get_skill "supports").
                """,
            inputSchema: Self.object(properties)
        ) { args in
            let a = Args(args)
            let ws = try host.requireCurrent()
            let r = try await resolver(ws, args)
            let (bodies, faces) = try Self.overhangs(bodies: a["bodies"], faces: a["faces"], hidden: ws.hiddenBodies, r)
            var values: [SupportsValue: Expr] = [:]
            for value in SupportsValue.allCases { values[value] = try a.optionalExpr(value.argument) }
            var step = Supports(bodies: bodies, faces: faces, values)
            if let word = a.optionalString("braces") {
                step.braces = try Self.braces(word)
            }
            return try await add(ws, .supports(step), base: "Supports", a)
        }
    }

    private static let supportsFaces: JSONValue = [
        "description": "Only the overhangs on these faces: indices from list_faces (of the one body in `bodies`) or a filter object. Default, or \"all\": Fillet finds the overhangs",
        "anyOf": [["type": "array", "items": ["type": "integer"]], ["type": "string", "enum": ["all"]], filter],
    ]

    /// What `bodies` and `faces` make the step work on. No bodies means every body, also ones made
    /// before the step later on; no faces means Fillet finds the overhangs.
    static func overhangs(bodies: JSONValue?, faces: JSONValue?, hidden: Set<BodyRef>, _ r: Resolver) throws
        -> (bodies: [BodyRef], faces: [FaceRef])
    {
        let parts = r.parts
        let chosen = try bodies.map { try r.bodies($0, key: "bodies") }
        if let fins = chosen?.first(where: \.isSupport) { throw r.standsUnderFins(fins) }
        // A hidden body is often a model of what the part holds: it isn't printed, so it needs no fins.
        let visible = parts.filter { !hidden.contains($0.ref) }
        let on = chosen ?? (visible.isEmpty ? parts : visible)
        guard let faces, faces != "all" else {
            return (chosen == nil && on.count == parts.count ? [] : on.map(\.ref), [])
        }
        if faces.array != nil, on.count != 1 {
            throw ToolError("Face indices belong to one body: give its name in `bodies`. Bodies: \(r.bodyList)")
        }
        var refs: [FaceRef] = [], found: [BodyRef] = [], reason: (any Error)?
        for b in on {
            do {
                refs += try r.faces(of: b, faces, key: "faces").compactMap { r.model.faceRef(body: b.ref, face: $0) }
                found.append(b.ref)
            } catch {
                // Looking on every body, a filter needn't match on each.
                if chosen != nil { throw error }
                reason = error
            }
        }
        guard !refs.isEmpty else { throw reason ?? ToolError("`faces` matched no faces. Bodies: \(r.bodyList)") }
        return (found, refs)
    }

    private static func braces(_ word: String?) throws -> Supports.Braces {
        guard let braces = word.flatMap(Supports.Braces.init) else { throw ToolError("`braces` is automatic, on or off. Nothing was changed.") }
        return braces
    }

    /// A merge patch for a supports step with the tool's names (`side_gap`) turned into the file's
    /// (`sideGap`). Refuses names the step doesn't have: decoding passes over them, and the edit
    /// would seem to be made.
    static func supportsPatch(_ changes: JSONValue) throws -> JSONValue {
        guard var patch = changes.object, let kind = patch["kind"]?.object else { return changes }
        let names = Dictionary(uniqueKeysWithValues: SupportsValue.allCases.map { ($0.argument, $0.rawValue) })
        let known = Set(names.values).union(["type", "bodies", "faces", "braces"])
        var renamed: [String: JSONValue] = [:]
        for (key, value) in kind {
            let name = names[key] ?? key
            guard known.contains(name) else {
                throw ToolError("A supports step has no `\(key)`; it takes braces, \(SupportsValue.allCases.map(\.argument).joined(separator: ", ")). Nothing was changed.")
            }
            // A file takes a word it doesn't know, or none, for off. Here none is the default.
            renamed[name] = name == "braces" ? .string(try value == .null ? Supports.Braces.automatic.rawValue : braces(value.string).rawValue) : value
        }
        patch["kind"] = .object(renamed)
        return .object(patch)
    }
}

extension Resolver {
    /// The bodies of the design itself, without fins.
    var parts: [EvaluatedBody] { model.bodies.filter { !$0.isSupport } }

    func standsUnderFins(_ fins: EvaluatedBody) -> ToolError {
        ToolError("“\(bodyLabel(fins))” is a body of fins; supports stand under the parts: \(parts.map { "“\(bodyLabel($0))”" }.joined(separator: ", "))")
    }
}

extension SupportsValue {
    /// Its name as a tool argument: `side_gap` for `sideGap`.
    var argument: String {
        rawValue.reduce(into: "") { $0 += $1.isUppercase ? "_" + $1.lowercased() : String($1) }
    }

    /// "Side gap (default 0.4; between 0.1 and 3 mm). Air between a fin and the walls beside it".
    var argumentText: String {
        "\(name) (\(defaultValue.map { "default \(Expr($0)); " } ?? "")\(limits)). \(help)"
    }
}
