import FilletCore
import FilletKernel
import Foundation

/// Applies a change the safe way: evaluate it first, refuse it when it breaks something,
/// then commit it as one undoable step.
@MainActor
enum Change {
    /// - Parameters:
    ///   - newFeature: a step being added; it must evaluate cleanly.
    ///   - effectOf: the step to report the effect of (default: `newFeature`).
    ///   - allowFailures: commit even when other steps start failing.
    ///
    /// Checking takes time, and in the app the user can edit meanwhile; the change is then
    /// rebuilt on their edit instead of overwriting it.
    static func apply(
        _ ws: any DesignWorkspace, action: String, newFeature: UUID? = nil, effectOf step: UUID? = nil, allowFailures: Bool = false,
        _ mutate: (inout Document) throws -> Void
    ) async throws -> (model: EvaluatedModel, warnings: [String], effect: StepEffect?) {
        for _ in 0..<5 {
            let base = ws.document
            let before = await ws.evaluated()
            guard base == ws.document else { continue }
            var doc = base
            try mutate(&doc)
            guard doc != base else { return (before, [], nil) }
            let candidate = await ws.preview(doc)
            let effect = await effect(of: step ?? newFeature, ws, before: before, base: base, candidate, doc)
            guard base == ws.document else { continue }
            try check(candidate, before: before, doc: doc, newFeature: newFeature, allowFailures: allowFailures)
            let warnings = [effect?.nothingChanged].compactMap(\.self)
                + found(candidate, before: before, doc: doc, step: step ?? newFeature) + drift(candidate, before: before, doc: doc, newFeature: newFeature)
            // No suspension between the check above and the commit's write, so nothing slips in between.
            return (await ws.commit(doc, action: action), warnings, effect)
        }
        throw ToolError("The design kept changing while this step was checked (is the user editing?). Try again.")
    }

    /// What a step does to the bodies it finds: those just before it, which for the last step are
    /// the design's. (Around an earlier step they're evaluated here; the kernel's work is cached.)
    private static func effect(
        of id: UUID?, _ ws: any DesignWorkspace, before: EvaluatedModel, base: Document, _ candidate: EvaluatedModel, _ doc: Document
    ) async -> StepEffect? {
        guard let id, candidate.status[id] == .ok, let f = doc.feature(id) else { return nil }
        if case .sketch = f.kind { return nil }
        let active = doc.activeFeatures
        guard let i = active.firstIndex(where: { $0.id == id }) else { return nil }
        let isNew = base.feature(id) == nil, isLast = i == active.count - 1
        let bodiesBefore = isNew && isLast ? before.bodies : await ws.preview(doc, before: id).bodiesBefore ?? []
        let bodiesAfter = isLast ? candidate.bodies : await ws.preview(doc, before: active[i + 1].id).bodiesBefore ?? []
        return StepEffect(step: f, before: bodiesBefore, after: bodiesAfter, document: doc)
    }

    private static func check(
        _ candidate: EvaluatedModel, before: EvaluatedModel, doc: Document, newFeature: UUID?, allowFailures: Bool
    ) throws {
        if let id = newFeature, case .failed(let reason) = candidate.status[id] {
            let name = doc.feature(id)?.name ?? "The step"
            throw ToolError("\(name) failed: \(reason). Nothing was changed.")
        }
        if let id = newFeature, let problem = brokenBody(candidate, before: before, step: id, doc: doc) {
            throw ToolError("\(doc.feature(id)?.name ?? "The step") failed: \(problem). Nothing was changed.")
        }
        let broken = doc.features.compactMap { f -> String? in
            guard f.id != newFeature, case .failed(let reason) = candidate.status[f.id] else { return nil }
            if case .failed = before.status[f.id] { return nil }
            return "\(f.name): \(reason)"
        }
        if !broken.isEmpty, !allowFailures {
            throw ToolError("Refused: this change makes \(broken.count == 1 ? "a step" : "\(broken.count) steps") fail — "
                + broken.joined(separator: "; ") + ". Nothing was changed. Pass allow_failures: true to apply it anyway.")
        }
    }

    /// A body the step left broken (no solid, or not a valid one) although it was fine before:
    /// the kernel sometimes returns such a result without failing.
    private static func brokenBody(_ candidate: EvaluatedModel, before: EvaluatedModel, step: UUID, doc: Document) -> String? {
        for b in candidate.bodies where b.lastFeature == step {
            let noSolid = b.shape.solidCount == 0
            guard noSolid || !b.shape.isValid else { continue }
            // Only blame the step for what it broke.
            if let old = before.body(b.ref), old.shape.solidCount == 0 || !old.shape.isValid { continue }
            let name = doc.feature(b.ref.feature)?.name ?? b.name
            return noSolid ? "it would leave “\(name)” without a closed solid" : "it would leave “\(name)” an invalid solid"
        }
        return nil
    }

    /// What steps that work want checked (see ``EvaluatedModel/stepWarnings``): all of it for `step`,
    /// the one being made or edited, and for others only what wasn't there before the change.
    private static func found(_ candidate: EvaluatedModel, before: EvaluatedModel, doc: Document, step: UUID?) -> [String] {
        doc.features.flatMap { f -> [String] in
            guard candidate.status[f.id] == .ok else { return [] }
            let known = f.id == step ? [] : before.stepWarnings[f.id, default: []]
            let new = candidate.stepWarnings[f.id, default: []].filter { !known.contains($0) }.map { "“\(f.name)”: \($0)" }
            guard f.id == step, let idle = Report.withoutFins(f, candidate) else { return new }
            return new + [idle]
        }
    }

    /// Steps that still work but whose face/edge references now land somewhere else, or only
    /// vaguely: a found face/edge much further from where it was picked than before the change,
    /// a match that has become ambiguous, or two references that now find the same edge.
    static func drift(_ candidate: EvaluatedModel, before: EvaluatedModel, doc: Document, newFeature: UUID?) -> [String] {
        doc.features.compactMap { f -> String? in
            guard f.id != newFeature, candidate.status[f.id] == .ok, before.status[f.id] == .ok,
                  let now = candidate.references[f.id], let was = before.references[f.id], now.count == was.count
            else { return nil }
            var moved: [Double] = [], ambiguous = 0
            for (n, w) in zip(now, was) {
                guard let n, let w else { continue }
                if n.score > w.score + driftScore { moved.append(n.offset) }
                if n.isAmbiguous, !w.isAmbiguous { ambiguous += 1 }
            }
            let distinct = { (refs: [ResolvedReference?]) in Set(refs.compactMap { $0?.index }).count }
            let merged = distinct(was) - distinct(now)
            var problems: [String] = []
            let noun = ["shell", "layFlat", "hole", "pressPull", "texture", "supports", "sketch"].contains(f.kind.typeName) ? "face" : "edge"
            if !moved.isEmpty {
                let far = String(format: "%.1f", moved.max() ?? 0)
                problems.append(now.count == 1 ? "its \(noun) is now found \(far) mm from where it was picked"
                    : "\(moved.count) of its \(now.count) \(noun)s \(moved.count == 1 ? "is" : "are") now found up to \(far) mm from where \(moved.count == 1 ? "it was" : "they were") picked")
            }
            if ambiguous > 0 { problems.append("\(ambiguous) \(noun)\(ambiguous == 1 ? " has" : "s have") two equally good matches") }
            if merged > 0 { problems.append("\(merged + 1) of its \(noun)s now find the same \(noun)") }
            guard !problems.isEmpty else { return nil }
            return "“\(f.name)” may now work on different \(noun)s: " + problems.joined(separator: "; ")
                + ". Check it with render_view; to pick them again, edit_feature it with `\(noun)s` (a filter, e.g. {\"created_by\": …})."
        }
    }

    /// How much worse a reference's match score may get before it counts as landing elsewhere
    /// (a quarter of the model's size away costs 1).
    static let driftScore = 0.3

    /// A name for one of the steps a tool makes at once: `requested` (made unique) or "Base N".
    static func uniqueName(_ requested: String?, base: String, in doc: Document) -> String {
        let names = Set(doc.features.map { $0.name.lowercased() })
        if let requested = requested?.trimmingCharacters(in: .whitespaces), !requested.isEmpty {
            if !names.contains(requested.lowercased()) { return requested }
            var n = 2
            while names.contains("\(requested) \(n)".lowercased()) { n += 1 }
            return "\(requested) \(n)"
        }
        var n = 1
        while names.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }
}

/// JSON the tools send back.
@MainActor
enum Report {
    static func design(_ ws: any DesignWorkspace, _ model: EvaluatedModel, detail: Bool) -> JSONValue {
        let doc = ws.document
        let r = Resolver(document: doc, model: model)
        let params: [JSONValue] = doc.parameters.map { p in
            var o: [String: JSONValue] = ["name": .string(p.name), "expression": .string(p.expression.source)]
            if let v = model.parameters.values[p.name] { o["value"] = .rounded(v.value, 4) }
            if let e = model.parameters.errors[p.id] { o["error"] = .string(e.message) }
            if !p.comment.isEmpty { o["comment"] = .string(p.comment) }
            return .object(o)
        }
        let steps: [JSONValue] = doc.features.enumerated().map { i, f in
            var o: [String: JSONValue] = [
                "index": .number(Double(i)), "name": .string(f.name), "type": .string(f.kind.typeName),
                "status": Describe.status(model.status[f.id]), "summary": .string(Describe.summary(f, r)),
            ]
            if f.suppressed { o["suppressed"] = true }
            if let report = model.supports[f.id] { o["supports"] = supports(report, r, listing: false) }
            let warnings = model.warnings(for: f)
            if !warnings.isEmpty { o["warnings"] = .array(warnings.map { .string($0) }) }
            return .object(o)
        }
        var out: [String: JSONValue] = [
            "design": .string(ws.title), "printer": .string(doc.printerPreset.name),
            "bed_size": .vec(doc.printerPreset.bedSize, 0), "parameters": .array(params), "steps": .array(steps),
            "bodies": .array(model.bodies.map { Describe.body($0, r, detail: detail) }),
        ]
        if let i = doc.rollbackIndex { out["rollback_marker"] = .string("only the first \(i) steps are active") }
        if let nudge = untitledNudge(ws) { out["name_this_design"] = .string(nudge) }
        return .object(out)
    }

    /// Body names and failures after a change, kept short (get_design has the details), and
    /// warnings about steps the change may have thrown off.
    static func brief(_ ws: any DesignWorkspace, _ model: EvaluatedModel, warnings: [String] = []) -> JSONValue {
        let r = Resolver(document: ws.document, model: model)
        var out: [String: JSONValue] = [
            "steps": .number(Double(ws.document.features.count)),
            "bodies": .array(model.bodies.map { .string(r.bodyLabel($0)) }),
        ]
        let failed = ws.document.features.compactMap { f -> JSONValue? in
            guard case .failed(let reason) = model.status[f.id] else { return nil }
            return .string("\(f.name): \(reason)")
        }
        if !failed.isEmpty { out["failed_steps"] = .array(failed) }
        if !warnings.isEmpty { out["warnings"] = .array(warnings.map { .string($0) }) }
        if let nudge = untitledNudge(ws) { out["name_this_design"] = .string(nudge) }
        return .object(out)
    }

    /// Until the design has a name: ask for one, so the user doesn't find their part as “Untitled 19”.
    static func untitledNudge(_ ws: any DesignWorkspace) -> String? {
        guard ws.isUntitled else { return nil }
        return "This design is still called “\(ws.title)”. Call rename_design with a short name for what you're making (e.g. \"iPad stand\")."
    }

    /// What a modeling tool returns: the step it made, the bodies it made or changed, and the body names now.
    /// `effect` adds how much material the step added to or took from each body.
    static func added(_ ws: any DesignWorkspace, _ model: EvaluatedModel, warnings: [String] = [], feature id: UUID,
                      effect: StepEffect? = nil, replaced: Bool = false, extra: [String: JSONValue] = [:]) -> ToolResult {
        let r = Resolver(document: ws.document, model: model)
        var out = extra
        if let f = ws.document.feature(id) {
            var step: [String: JSONValue] = ["name": .string(f.name), "type": .string(f.kind.typeName), "status": Describe.status(model.status[id])]
            if let o = f.kind.operation { step["operation"] = .string(o == .newBody ? "new_body" : o.rawValue) }
            if replaced { step["replaced"] = true }
            out["step"] = .object(step)
            let changed = model.bodies.filter { $0.lastFeature == id }
            if !changed.isEmpty {
                out["changed_bodies"] = .array(changed.map { b in
                    var o = Describe.body(b, r, detail: true).object ?? [:]
                    if let v = effect?.volumes[b.ref] { o["volume_change_mm3"] = .rounded(v, 1) }
                    return .object(o)
                })
            }
        }
        if let report = model.supports[id] { out["supports"] = supports(report, r) }
        out["design"] = brief(ws, model, warnings: warnings)
        return .json(.object(out))
    }

    static func feature(_ f: Feature, _ r: Resolver) throws -> JSONValue {
        var out: [String: JSONValue] = [
            "feature": try JSONValue(encoding: f), "status": Describe.status(r.model.status[f.id]),
            "summary": .string(Describe.summary(f, r)),
        ]
        if case .sketch(let s) = f.kind {
            out["shapes"] = .array(s.shapes.enumerated().map { i, shape in
                ["index": .number(Double(i)), "id": .string(shape.id.uuidString), "type": .string(shape.kind.typeName),
                 "construction": .bool(shape.construction)]
            })
            if let e = r.model.sketches[f.id] {
                out["plane"] = Describe.plane(e.plane)
                out["regions"] = Describe.regions(e)
                if !e.shapeErrors.isEmpty {
                    out["shape_errors"] = .object(Dictionary(uniqueKeysWithValues: e.shapeErrors.map { ($0.key.uuidString, .string($0.value)) }))
                }
            }
        }
        if let report = r.model.supports[f.id] { out["supports"] = supports(report, r) }
        let warnings = r.model.warnings(for: f)
        if !warnings.isEmpty { out["warnings"] = .array(warnings.map { .string($0) }) }
        if let b = r.model.body(BodyRef(f.id)) { out["body"] = Describe.body(b, r, detail: true) }
        return .object(out)
    }
}
