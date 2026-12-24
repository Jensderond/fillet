import Foundation

/// One number of a ``Supports`` step: its key in files, label, unit, default, limits and help.
/// The inspector, the recompute's range check and the agent tool all read this one list.
public enum SupportsValue: String, CodingKey, CaseIterable, Identifiable, Hashable, Sendable {
    // In the order the inspector shows them. Never rename one once shipped: files store it.
    case angle, spacing, thickness, gap, sideGap, toothWidth, toothSpacing, foot, direction, braceHeight, braceSpacing

    public var id: String { rawValue }
    /// Label, e.g. "Side gap".
    public var name: String { declaration.name }
    /// A length (mm) or an angle (degrees).
    public var kind: QuantityKind { declaration.kind }
    /// What a new step starts with. Nil: Fillet chooses, and the step stores no value.
    public var defaultValue: Double? { declaration.standard }
    /// Allowed values, in mm or degrees; recompute reports a value outside it.
    public var range: ClosedRange<Double> { declaration.range }
    /// One short sentence for tooltips and the agent tool's schema.
    public var help: String { declaration.help }

    /// Unit shown after the value.
    public var unit: String { kind == .angle ? "°" : "mm" }

    /// The allowed values in words: "between 2 and 40 mm".
    public var limits: String {
        "between \(Expr(range.lowerBound)) and \(Expr(range.upperBound))\(kind == .angle ? "°" : " mm")"
    }

    private typealias Declaration = (
        name: String, kind: QuantityKind, standard: Double?, range: ClosedRange<Double>, help: String
    )

    /// The numbers behind the defaults are in docs/snap-off-supports.md. The ranges are wider than
    /// what a 0.4 mm nozzle prints well, so finer and coarser nozzles fit too.
    private var declaration: Declaration {
        switch self {
        case .angle:
            ("Hold up from", .angle, 60, 10...89,
             "How far a surface may lean out before it gets fins, from vertical: a flat ceiling is 90°")
        case .spacing:
            ("Spacing", .length, 8, 2...40,
             "From fin to fin, centre to centre: the overhang's first layer bridges it, cleanly up to about 10 mm")
        case .thickness:
            ("Thickness", .length, 0.8, 0.2...5,
             "Of a fin: 0.8 mm is two lines of a 0.4 mm nozzle, which leaves out walls of 0.4 mm and thinner")
        case .gap:
            ("Gap", .length, 0.2, 0.05...1,
             "Air between a fin and the part above or below it, in whole layers: one for PLA, two for PETG")
        case .sideGap:
            ("Side gap", .length, 0.4, 0.1...3,
             "Air between a fin and the walls beside it")
        case .toothWidth:
            ("Tooth width", .length, 1, 0.2...3,
             "Of the contact points that hold a fin and the part together: wider holds better and leaves a bigger mark")
        case .toothSpacing:
            ("Tooth spacing", .length, 5, 1...40,
             "From contact point to contact point along a fin: closer holds better and leaves more marks")
        case .foot:
            ("Foot", .length, nil, 0...20,
             "Width of a fin's foot on the bed: 0 for none, left out it follows the fin's height")
        case .direction:
            ("Direction", .angle, nil, -360...360,
             "Which way the fins run, from the X axis seen from above: left out, Fillet chooses per overhang")
        case .braceHeight:
            ("Brace height", .length, nil, 10...500,
             "How high braces reach against the sides of a part: left out, a bit over half its height")
        case .braceSpacing:
            ("Brace spacing", .length, nil, 5...200,
             "From one pair of braces to the next at most: left out, \(Expr(Supports.automaticBraceSpacing)) mm")
        }
    }
}

/// Stands thin fins under overhangs: they carry the overhang while it prints and snap off by hand. A
/// part that would tip over while it prints gets braces against its sides too.
/// Fins and braces are a body of their own (see ``EvaluatedBody/isSupport``), so the bodies they stand
/// under keep their shape. How they look and where they go: docs/snap-off-supports.md.
///
/// Encodes as `{"type": "supports", "bodies": […], "faces": […], "spacing": "8", …}` with one key
/// per ``SupportsValue``. Every key may be missing and then takes its default, but a saved step
/// spells its values out: a later version with other defaults must not move the fins of a design
/// that printed well.
public struct Supports: Hashable, Sendable, Codable, FeatureReferencing {
    /// Whose overhangs get fins; empty: every body's. Unused while `faces` picks faces, which know
    /// their own body.
    public var bodies: [BodyRef]
    /// The faces to hold up, found again by signature like a texture's. Empty: Fillet finds the overhangs.
    public var faces: [FaceRef]
    public var angle: Expr
    public var spacing: Expr
    public var thickness: Expr
    public var gap: Expr
    public var sideGap: Expr
    public var toothWidth: Expr
    public var toothSpacing: Expr
    /// Nil: by the fin's height. Zero: no foot.
    public var foot: Expr?
    /// Nil: chosen per overhang.
    public var direction: Expr?
    /// Whether parts get braces. A file from before there were any has no key for it and means off: a
    /// design that printed well must not change.
    public var braces = Braces.automatic
    /// Nil: a bit over half the part's height.
    public var braceHeight: Expr?
    /// Nil: ``automaticBraceSpacing``.
    public var braceSpacing: Expr?

    /// What Fillet takes when the value isn't given: how far apart pairs of braces stand at most, in mm, and
    /// how high they reach as a share of the part's height.
    public static let automaticBraceSpacing = 35.0, automaticBraceReach = 0.57

    public enum Braces: String, Hashable, Sendable, Codable, CaseIterable {
        /// Only for a part that is likely to tip over while it prints (``Stance/Risk/likely``).
        case automatic
        /// For every part the step is about that may tip (``Stance/Risk/possible``), and for all of them when none does.
        case on
        case off
    }

    /// A step with the default values, except for the ones in `values`.
    public init(bodies: [BodyRef] = [], faces: [FaceRef] = [], _ values: [SupportsValue: Expr] = [:]) {
        self.bodies = bodies
        self.faces = faces
        angle = Self.standard(.angle)
        spacing = Self.standard(.spacing)
        thickness = Self.standard(.thickness)
        gap = Self.standard(.gap)
        sideGap = Self.standard(.sideGap)
        toothWidth = Self.standard(.toothWidth)
        toothSpacing = Self.standard(.toothSpacing)
        for (value, expr) in values { self[value] = expr }
    }

    /// The default of a value that always has one.
    private static func standard(_ value: SupportsValue) -> Expr { Expr(value.defaultValue ?? 0) }

    /// The expression of `value`, for code that goes through the list. Nil: Fillet chooses. Setting
    /// nil on a value that always has one puts its default back.
    public subscript(_ value: SupportsValue) -> Expr? {
        get {
            switch value {
            case .angle: angle
            case .spacing: spacing
            case .thickness: thickness
            case .gap: gap
            case .sideGap: sideGap
            case .toothWidth: toothWidth
            case .toothSpacing: toothSpacing
            case .foot: foot
            case .direction: direction
            case .braceHeight: braceHeight
            case .braceSpacing: braceSpacing
            }
        }
        set {
            switch value {
            case .angle: angle = newValue ?? Self.standard(value)
            case .spacing: spacing = newValue ?? Self.standard(value)
            case .thickness: thickness = newValue ?? Self.standard(value)
            case .gap: gap = newValue ?? Self.standard(value)
            case .sideGap: sideGap = newValue ?? Self.standard(value)
            case .toothWidth: toothWidth = newValue ?? Self.standard(value)
            case .toothSpacing: toothSpacing = newValue ?? Self.standard(value)
            case .foot: foot = newValue
            case .direction: direction = newValue
            case .braceHeight: braceHeight = newValue
            case .braceSpacing: braceSpacing = newValue
            }
        }
    }

    public var referencedFeatures: Set<UUID> { Set(bodies).union(faces.map(\.body)).featureIDs }

    private enum CodingKeys: String, CodingKey { case bodies, faces, braces }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            bodies: try c.decodeIfPresent([BodyRef].self, forKey: .bodies) ?? [],
            faces: try c.decodeIfPresent([FaceRef].self, forKey: .faces) ?? [])
        // A word from a later version is no reason not to open the design.
        braces = try c.decodeIfPresent(String.self, forKey: .braces).flatMap(Braces.init) ?? .off
        let values = try decoder.container(keyedBy: SupportsValue.self)
        for value in SupportsValue.allCases { self[value] = try values.decodeIfPresent(Expr.self, forKey: value) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(bodies, forKey: .bodies)
        try c.encode(faces, forKey: .faces)
        try c.encode(braces, forKey: .braces)
        var values = encoder.container(keyedBy: SupportsValue.self)
        for value in SupportsValue.allCases { try values.encodeIfPresent(self[value], forKey: value) }
    }

    /// The step's values as numbers, checked against their limits.
    public func settings(using ev: Evaluator) throws -> SupportSettings {
        func number(_ value: SupportsValue, _ expr: Expr) throws -> Double {
            let n = try ev.evaluate(expr, as: value.kind)
            guard value.range.contains(n) else { throw FeatureError("“\(value.name)” must be \(value.limits)") }
            return n
        }
        let s = SupportSettings(
            angle: try number(.angle, angle), spacing: try number(.spacing, spacing),
            thickness: try number(.thickness, thickness), gap: try number(.gap, gap),
            sideGap: try number(.sideGap, sideGap), toothWidth: try number(.toothWidth, toothWidth),
            toothSpacing: try number(.toothSpacing, toothSpacing),
            foot: try foot.map { try number(.foot, $0) },
            direction: try direction.map { try number(.direction, $0) },
            braces: braces, braceHeight: try braceHeight.map { try number(.braceHeight, $0) },
            braceSpacing: try braceSpacing.map { try number(.braceSpacing, $0) })
        // Closer than this and the fins, or the teeth, are one solid block.
        guard s.spacing > s.thickness else { throw FeatureError("Spacing must be more than the fins' thickness") }
        guard s.toothSpacing > s.toothWidth else { throw FeatureError("Tooth spacing must be more than the tooth width") }
        return s
    }
}

/// A ``Supports`` step's values after recompute, in mm and degrees.
public struct SupportSettings: Hashable, Sendable {
    public var angle: Double
    public var spacing: Double
    public var thickness: Double
    public var gap: Double
    public var sideGap: Double
    public var toothWidth: Double
    public var toothSpacing: Double
    /// Nil: by the fin's height.
    public var foot: Double?
    /// Nil: chosen per overhang.
    public var direction: Double?
    public var braces: Supports.Braces
    /// Nil: a bit over half the part's height.
    public var braceHeight: Double?
    /// Nil: ``BraceForm/spacing``.
    public var braceSpacing: Double?
}
