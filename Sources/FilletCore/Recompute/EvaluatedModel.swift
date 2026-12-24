import FilletKernel
import Foundation

/// A solid body after recompute.
public struct EvaluatedBody: Identifiable, Sendable {
    public var ref: BodyRef
    /// Display name ("Body 1", or the imported file name).
    public var name: String
    public var shape: Shape
    /// The last feature that changed this body.
    public var lastFeature: UUID
    /// Surface textures on its faces, in timeline order. They change its meshes (display and
    /// export), not its shape. Use ``printMesh()`` for anything that gets printed.
    public var textures: [BodyTexture] = []
    /// The fins of a ``Supports`` step: printed with the design but not part of it. Steps that work
    /// on "every body it touches" pass it by, and an export can leave it out.
    public var isSupport = false

    public var id: BodyRef { ref }
}

extension Array where Element == EvaluatedBody {
    /// The bodies to export: all of them, or only the design without its fins.
    public func toExport(includingSupports: Bool) -> [EvaluatedBody] {
        includingSupports ? self : filter { !$0.isSupport }
    }
}

/// A sketch after recompute: its resolved plane, curves and closed regions.
public struct EvaluatedSketch: Sendable {
    public var feature: UUID
    /// The sketch definition this was evaluated from.
    public var source: Sketch
    public var plane: Plane
    /// Display polylines per sketch shape, in sketch coordinates (construction shapes included).
    public var curves: [UUID: [[SIMD2<Double>]]]
    /// Closed regions formed by the non-construction shapes (nil when there are none).
    public var regions: SketchRegions?
    /// Per-region translucent fill triangles in sketch coordinates.
    public var regionFills: [[SIMD2<Double>]]
    /// Shapes that failed to evaluate, with a message.
    public var shapeErrors: [UUID: String]
}

/// How a face or edge reference was found again on recompute.
public struct ResolvedReference: Hashable, Sendable {
    /// Index of the face/edge on the body the step worked on.
    public var index: Int
    /// The resolver's score: 0 = exactly as picked (see ``ReferenceResolver``).
    public var score: Double
    /// Another face/edge matched almost as well.
    public var isAmbiguous: Bool
    /// Distance from where it was picked to the found one (centroid or edge midpoint), mm.
    public var offset: Double

    public init(_ match: ReferenceMatch, offset: Double) {
        index = match.index
        score = match.score
        isAmbiguous = match.isAmbiguous
        self.offset = offset
    }
}

/// Outcome of one feature during recompute.
public enum FeatureStatus: Hashable, Sendable {
    case ok
    /// The feature failed and was skipped; later features still ran.
    case failed(String)
    /// Rolled back or suppressed.
    case inactive
}

/// The result of evaluating a document: bodies, sketches and per-feature status.
public struct EvaluatedModel: Sendable {
    /// Bodies in creation order.
    public var bodies: [EvaluatedBody] = []
    public var sketches: [UUID: EvaluatedSketch] = [:]
    public var status: [UUID: FeatureStatus] = [:]
    public var parameters: ParameterTable
    /// Display tessellation per body (empty mesh when tessellation failed).
    public var meshes: [BodyRef: Mesh] = [:]
    /// Bodies as they were just before the feature passed as `before:` to
    /// `ModelEvaluator.evaluate` (the geometry a feature being edited picks from).
    public var bodiesBefore: [EvaluatedBody]?
    /// While a fillet or chamfer is edited: display meshes of the bodies it changed, as they were
    /// before it (the ones its picked edges belong to). Empty otherwise.
    public var meshesBefore: [BodyRef: Mesh] = [:]
    /// Per fillet or chamfer: the edges of the body before it that its references resolved to,
    /// i.e. exactly the edges the kernel was asked to round or bevel. Recorded before the kernel
    /// runs, so a step that failed has them too; references that no longer resolve are absent.
    public var resolvedEdges: [UUID: [EdgeInfo]] = [:]
    /// Per fillet, chamfer, shell, hole, press pull, texture, supports, lay-flat or sketch on a face:
    /// how each of its face/edge references was found again, in order (nil = not found).
    public var references: [UUID: [ResolvedReference?]] = [:]
    /// What each ``Supports`` step found and made; absent for one that failed.
    public var supports: [UUID: SupportsReport] = [:]
    /// The printer's bed goes back and forth, which shakes what stands on it (``PrinterPreset/bedMoves``).
    public var bedMoves = true
    /// The bodies each ``Supports`` step looked at, as it found them.
    var checkedBodies: [UUID: [EvaluatedBody]] = [:]
    /// What a step that worked wants checked, one sentence each. ``warnings(for:)`` has these and
    /// the ones about its references.
    public var stepWarnings: [UUID: [String]] = [:]

    /// The pre-feature version of a body (falls back to the current one).
    public func bodyBefore(_ ref: BodyRef) -> EvaluatedBody? {
        bodiesBefore?.first { $0.ref == ref } ?? body(ref)
    }

    /// Maps an edge picked on the displayed (post-feature) body back to a
    /// persistent reference on the pre-feature body.
    public func edgeRefBefore(body ref: BodyRef, displayedEdge index: Int) -> EdgeRef? {
        guard let shown = body(ref)?.shape.edgeInfoIfValid(index), let before = bodyBefore(ref)?.shape else { return nil }
        guard let i = ReferenceResolver.resolve(EdgeSignature(shown), in: before.edgeInfos) else { return nil }
        return EdgeRef(body: ref, signature: EdgeSignature(before.edgeInfo(i)))
    }

    /// Maps a face picked on the displayed body back to the pre-feature body.
    public func faceRefBefore(body ref: BodyRef, displayedFace index: Int) -> FaceRef? {
        guard let shown = body(ref)?.shape.faceInfoIfValid(index), let before = bodyBefore(ref)?.shape else { return nil }
        guard let i = ReferenceResolver.resolve(FaceSignature(shown), in: before.faceInfos) else { return nil }
        return FaceRef(body: ref, signature: FaceSignature(before.faceInfo(i)))
    }

    public init(parameters: ParameterTable) { self.parameters = parameters }

    public func body(_ ref: BodyRef) -> EvaluatedBody? { bodies.first { $0.ref == ref } }

    public func error(for feature: UUID) -> String? {
        if case .failed(let message) = status[feature] { return message }
        return nil
    }

    /// Positions (in the step's own list) of the face/edge references another face/edge matched
    /// almost as well, so a change may have moved the step onto the wrong one.
    public func ambiguousReferences(for feature: UUID) -> [Int] {
        (references[feature] ?? []).indices.filter { references[feature]?[$0]?.isAmbiguous == true }
    }

    /// A warning for a step that still works but whose face or edge was found again only
    /// ambiguously, e.g. "Edge 3 matched ambiguously after a change — check it". Nil when the step
    /// failed (its error says more) or all its references are clear.
    public func referenceWarning(for feature: Feature) -> String? {
        guard status[feature.id] == .ok else { return nil }
        let ambiguous = ambiguousReferences(for: feature.id)
        guard !ambiguous.isEmpty else { return nil }
        let edges = switch feature.kind {
        case .fillet, .chamfer: true
        default: false
        }
        if references[feature.id]?.count == 1 {
            return "Its \(edges ? "edge" : "face") matched ambiguously after a change — check it"
        }
        // Numbered as picked, like the step's own list.
        let numbers = ambiguous.map { String($0 + 1) }
        let one = numbers.count == 1
        let list = one ? numbers[0] : numbers.dropLast().joined(separator: ", ") + " and " + numbers[numbers.count - 1]
        return "\(edges ? "Edge" : "Face")\(one ? "" : "s") \(list) matched ambiguously after a change — check \(one ? "it" : "them")"
    }

    /// Everything to check about a step that still works: its unclear references first, then what the
    /// step itself found. Empty when it failed (its error says more).
    public func warnings(for feature: Feature) -> [String] {
        guard status[feature.id] == .ok else { return [] }
        return [referenceWarning(for: feature)].compactMap(\.self) + (stepWarnings[feature.id] ?? [])
    }

    /// ``warnings(for:)`` as one text with a line each, shown in amber on the step; nil without any.
    public func warning(for feature: Feature) -> String? {
        let all = warnings(for: feature)
        return all.isEmpty ? nil : all.joined(separator: "\n")
    }

    /// Persistent reference to a face picked in the viewport.
    public func faceRef(body: BodyRef, face index: Int) -> FaceRef? {
        guard let shape = bodies.first(where: { $0.ref == body })?.shape, let info = shape.faceInfoIfValid(index) else { return nil }
        return FaceRef(body: body, signature: FaceSignature(info))
    }

    /// Persistent reference to an edge picked in the viewport.
    public func edgeRef(body: BodyRef, edge index: Int) -> EdgeRef? {
        guard let shape = bodies.first(where: { $0.ref == body })?.shape, let info = shape.edgeInfoIfValid(index) else { return nil }
        return EdgeRef(body: body, signature: EdgeSignature(info))
    }

    /// Current index of a referenced face, if it can still be found.
    public func resolve(_ ref: FaceRef) -> Int? {
        guard let shape = body(ref.body)?.shape else { return nil }
        return ReferenceResolver.resolve(ref.signature, in: shape.faceInfos)
    }

    /// Current index of a referenced edge, if it can still be found.
    public func resolve(_ ref: EdgeRef) -> Int? {
        guard let shape = body(ref.body)?.shape else { return nil }
        return ReferenceResolver.resolve(ref.signature, in: shape.edgeInfos)
    }

    /// Plane of a referenced planar face, if it can be found and is planar.
    public func plane(of ref: FaceRef) -> Plane? {
        guard let shape = body(ref.body)?.shape, let i = resolve(ref) else { return nil }
        return shape.facePlane(i)
    }
}
