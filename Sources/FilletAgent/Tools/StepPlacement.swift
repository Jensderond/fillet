import FilletCore
import FilletKernel
import Foundation

/// Where a tool puts the step it makes: a new one at the end, or in the place of the step that
/// has its name already (`replace: true`).
@MainActor
struct StepPlacement {
    var feature: Feature
    /// The step takes the place of an existing one and keeps its identity, so later steps,
    /// colours and the body's name stay with it.
    var replaces: Bool
    private var allowFailures: Bool

    /// - Parameter base: names a step that was given no name: "Extrude 3".
    init(_ a: Args, base: String, _ kind: FeatureKind, in doc: Document) throws {
        allowFailures = false
        guard var old = try Self.replaced(a, in: doc) else {
            feature = Feature(name: a.optionalString("name").map { $0.trimmingCharacters(in: .whitespaces) } ?? Change.uniqueName(nil, base: base, in: doc), kind)
            replaces = false
            return
        }
        guard old.kind.typeName == kind.typeName else {
            throw ToolError("“\(old.name)” is a \(old.kind.typeName) step, and a step of another kind (\(kind.typeName)) can't take its place. Use another name, or delete it first.")
        }
        old.kind = kind
        old.suppressed = false
        let index = doc.index(of: old.id) ?? 0
        if let later = old.referencedFeatures.compactMap({ doc.index(of: $0) }).filter({ $0 >= index }).min() {
            throw ToolError("“\(old.name)” can't use “\(doc.features[later].name)”, which comes \(later == index ? "from the step itself" : "after it"). Use another name for a step at the end.")
        }
        feature = old
        replaces = true
        allowFailures = a.bool("allow_failures", default: false)
    }

    /// The step that has the name `a` gives, when `replace` says to change it. Without `replace`
    /// a name that's taken is refused: a step quietly called “Hat 2” leaves the next steps
    /// working on the old “Hat”.
    static func replaced(_ a: Args, in doc: Document) throws -> Feature? {
        guard let name = a.optionalString("name")?.trimmingCharacters(in: .whitespaces), let old = step(named: name, in: doc) else { return nil }
        guard a.bool("replace", default: false) else { throw taken(old, in: doc) }
        return old
    }

    static func step(named name: String, in doc: Document) -> Feature? {
        doc.features.first { $0.name.lowercased() == name.lowercased() }
    }

    static func taken(_ old: Feature, in doc: Document) -> ToolError {
        let users = doc.dependents(of: old.id).compactMap { doc.feature($0)?.name }
        let usedBy = users.isEmpty ? "" : ", used by " + users.prefix(3).map { "“\($0)”" }.joined(separator: ", ") + (users.count > 3 ? " and \(users.count - 3) more" : "")
        return ToolError("“\(old.name)” already exists (a \(old.kind.typeName) step\(usedBy)). Nothing was changed. Pass replace: true to change that step in place, or use another name.")
    }

    /// Adds or replaces the step as one undoable change. `also` makes changes that belong to it.
    func apply(_ ws: any DesignWorkspace, also: (inout Document) throws -> Void = { _ in }) async throws
        -> (model: EvaluatedModel, warnings: [String], effect: StepEffect?)
    {
        try await Change.apply(ws, action: "\(replaces ? "Edit" : "New") \(feature.name)", newFeature: allowFailures ? nil : feature.id,
                               effectOf: feature.id, allowFailures: allowFailures) { doc in
            try also(&doc)
            if replaces { try doc.updateFeature(feature) } else { doc.addFeature(feature) }
        }
    }
}

/// What a step did to the bodies that were there before it.
struct StepEffect {
    /// Added (or, negative, removed) volume in mm³ of each body it changed; none for bodies it made.
    var volumes: [BodyRef: Double] = [:]
    /// Why the step might as well not be there, when nothing came of it.
    var nothingChanged: String?

    init(step f: Feature, before: [EvaluatedBody], after: [EvaluatedBody], document doc: Document) {
        let old = Dictionary(before.map { ($0.ref, $0) }, uniquingKeysWith: { a, _ in a })
        var same: [EvaluatedBody] = [], isIdle = true
        for b in after where b.lastFeature == f.id {
            guard let was = old[b.ref] else {
                isIdle = false  // a body of its own
                continue
            }
            let volume = b.shape.volume, delta = volume - was.shape.volume
            volumes[b.ref] = delta
            let area = b.shape.surfaceArea
            if abs(delta) <= 1e-3 + 1e-7 * abs(volume), abs(area - was.shape.surfaceArea) <= 1e-3 + 1e-7 * area { same.append(b) } else { isIdle = false }
        }
        guard isIdle, !same.isEmpty, let reason = Self.idleReason(f.kind) else { return }
        let names = same.map { "“\(doc.feature($0.ref.feature)?.name ?? $0.name)”" }.joined(separator: ", ")
        nothingChanged = "“\(f.name)” changed nothing: \(names) \(same.count == 1 ? "is" : "are") exactly as before. \(reason)"
    }

    /// Only for steps that are there to add or remove material: a move or a mirror may well leave
    /// volume and area as they were.
    private static func idleReason(_ kind: FeatureKind) -> String? {
        func boolean(_ o: FilletCore.Operation) -> String? {
            switch o {
            case .newBody: nil
            case .join: "What it adds lies inside the body already."
            case .cut: "What it cuts away doesn't reach the body."
            case .intersect: "The body lies entirely inside it."
            }
        }
        if let operation = kind.operation { return boolean(operation) }
        return switch kind {
        case .hole: "The holes don't reach the body."
        case .pattern: "The copies land where there is nothing to change."
        case .fillet, .chamfer, .shell, .pressPull: "Check its edges or faces, and its size."
        default: nil
        }
    }
}

extension FeatureKind {
    /// How the step's result combines with the bodies there are, for steps that have a choice.
    var operation: FilletCore.Operation? {
        switch self {
        case .extrude(let e): e.operation
        case .revolve(let r): r.operation
        case .primitive(let p): p.operation
        case .loft(let l): l.operation
        case .combine(let c): c.operation
        default: nil
        }
    }
}

extension FilletTools {
    static let replace = boolean("Change the step that has this name in place (default false: a taken name is refused)")
    static let allowLaterFailures = boolean("With replace: also when later steps then fail")

    /// The resolver for a tool that makes a step: for one that replaces a step, on the bodies just
    /// before it. Refuses a taken name before any geometry is looked up.
    func resolver(_ ws: any DesignWorkspace, _ args: JSONValue) async throws -> Resolver {
        try await Resolver.load(ws, args, before: StepPlacement.replaced(Args(args), in: ws.document))
    }

    /// Steps that used every region of a sketch, set to use every region it has now: "all" keeps
    /// meaning all when the sketch is replaced.
    func followingRegions(of sketch: Feature, _ ws: any DesignWorkspace, was: EvaluatedSketch?) async throws -> [Feature] {
        var doc = ws.document
        try doc.updateFeature(sketch)
        guard let count = was?.regions?.count, let now = await ws.preview(doc).sketches[sketch.id], let regions = now.regions, regions.count > 0 else { return [] }
        let all = (0..<regions.count).map { RegionRef(regions.interiorPoint($0)) }
        return doc.features.compactMap { f in
            var f = f
            switch f.kind {
            case .extrude(var e) where e.sketch == sketch.id && e.regions.count == count:
                e.regions = all
                f.kind = .extrude(e)
            case .revolve(var r) where r.sketch == sketch.id && r.regions.count == count:
                r.regions = all
                f.kind = .revolve(r)
            default: return nil
            }
            return f
        }
    }
}

extension Args {
    /// The existing step a tool works on: `feature`, or `name`, as the tools that make steps call it.
    func step() throws -> String {
        if let s = optionalString("feature") ?? optionalString("name") { return s }
        throw ToolError("`feature` is required (a step's name or id)")
    }
}
