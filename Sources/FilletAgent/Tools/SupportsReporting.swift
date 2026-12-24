import FilletCore
import Foundation

/// What a Supports step found and made, for agents.
extension Report {
    /// The most overhangs listed; raised lettering alone can have hundreds.
    private static let maxOverhangs = 20
    /// Overhangs up to this many mm² are counted together: they print whatever is under them, and a
    /// figure has over a hundred, where two round bodies meet.
    private static let speck = 4.0
    /// The most face indices listed per overhang.
    private static let maxFaces = 12
    /// The most bare spots listed.
    private static let maxSpots = 8

    /// The step's numbers, and with `listing` every overhang: first those that still need something,
    /// then the ones fins carry, then what prints without, the largest first.
    static func supports(_ report: SupportsReport, _ r: Resolver, listing: Bool = true) -> JSONValue {
        func area(_ regions: [SupportsReport.Region]) -> Double { regions.reduce(0) { $0 + $1.area } }
        let carried = report.regions.filter { $0.need == .carried }
        var out: [String: JSONValue] = [
            "fins": .number(Double(report.fins)), "teeth": .number(Double(report.teeth)),
            "tallest_mm": .rounded(report.tallest, 1), "carried_area_mm2": .rounded(area(carried), 1),
            "unsupported_area_mm2": .rounded(report.openArea, 1),
        ]
        guard listing else { return .object(out) }
        if !report.bracing.isEmpty { out["bracing"] = .array(report.bracing.map { bracing($0, r) }) }
        if report.footTeeth > 0 { out["foot_teeth"] = .number(Double(report.footTeeth)) }
        // What someone breaks off afterwards, and what it costs.
        if !report.pieces.isEmpty {
            out["pieces"] = .number(Double(report.pieces.count))
            out["pla_grams"] = .rounded(report.volume / 1000 * Material.pla.density, 1)
            let tied = report.pieces.map(\.fins).filter { $0 > 1 }.sorted(by: >)
            if !tied.isEmpty { out["tied_groups"] = .array(tied.map { .number(Double($0)) }) }
        }
        if report.tipsOver, let hold = report.hold {
            out["hold"] = .rounded(hold, 2)
            out["hold_note"] = "below 1 a knock can tip the weakest fin over: make `foot` wider, or leave it out"
        }
        if report.sways, let stiffness = report.stiffness {
            out["stiffness"] = .rounded(stiffness, 3)
            out["stiffness_note"] = "in N/mm; too little to stay still under the nozzle: make the fins thicker"
        }
        // What `direction` and `foot` would change.
        if !report.directions.isEmpty {
            out["directions"] = report.directions.count > 4 ? .string("\(report.directions.count) directions, a star")
                : .array(report.directions.map { .rounded($0, 1) })
        }
        if let feet = report.footWidths {
            out["foot_mm"] = feet.upperBound - feet.lowerBound < 0.05 ? .rounded(feet.lowerBound, 1)
                : [.rounded(feet.lowerBound, 1), .rounded(feet.upperBound, 1)]
        }
        let regions = report.regions.filter { $0.area > speck }.sorted { ($0.need.rawValue, $1.area) < ($1.need.rawValue, $0.area) }
        out["overhangs"] = .array(regions.prefix(maxOverhangs).map { overhang($0, r) })
        var more: [String] = []
        if regions.count > maxOverhangs { more.append("\(maxOverhangs) of \(regions.count), the ones without support first") }
        let specks = report.regions.filter { $0.area <= speck }
        if !specks.isEmpty { more.append("not listed: \(specks.count) of at most \(Int(speck)) mm², \(Expr((area(specks) * 10).rounded() / 10)) mm² together") }
        if !more.isEmpty { out["overhangs_note"] = .string(more.joined(separator: "; ")) }
        if !report.bareSpots.isEmpty {
            out["bare_spots"] = .array(report.bareSpots.prefix(maxSpots).map { ["at": .vec($0.point, 1), "why": .string($0.reason.text)] })
            if report.bareSpots.count > maxSpots { out["bare_spots_note"] = .string("\(maxSpots) of \(report.bareSpots.count)") }
        }
        return .object(out)
    }

    /// How firmly a part stands, and its braces.
    private static func bracing(_ part: SupportsReport.Bracing, _ r: Resolver) -> JSONValue {
        var o: [String: JSONValue] = [
            "bodies": .array(part.bodies.map { .string(r.name(of: $0)) }), "hold": .rounded(part.alone.hold, 2), "worst_at_height": .rounded(part.alone.height, 1),
        ]
        if let height = part.alone.looseUntil { o["loose_until_height"] = .rounded(height, 1) }
        if part.alone.isLeg { o["is_one_leg"] = true }
        if let bare = part.withoutFins { o["hold_without_fins"] = .rounded(bare.hold, 2) }
        switch part.outcome {
        case .firm: o["braces"] = 0
        case .heldByFins:
            o["braces"] = 0
            o["no_braces"] = "its fins hold it"
        case .unasked:
            o["braces"] = 0
            o["no_braces"] = "the step only holds up the picked faces: set `braces` to on"
        case .stillBed:
            o["braces"] = 0
            o["no_braces"] = .string("\(r.document.printerPreset.braceReason ?? "braces are often not needed"): set `braces` to on to have them")
        case .bracedBefore(let step): o["braced_by"] = .string(r.document.feature(step)?.name ?? "an earlier step")
        case .impossible(let reason):
            o["braces"] = 0
            o["no_braces"] = .string("it " + reason.text)
        case .braced(let b):
            o["braces"] = .number(Double(b.count))
            o["hold_with_braces"] = .rounded(b.hold, 1)
            o["reach_mm"] = .rounded(b.height, 1)
            if let typed = b.typedHeight, typed > b.height + 1 { o["typed_height_mm"] = .rounded(typed, 1) }
            if let reason = b.oneSidedBy { o["other_side"] = .string("it " + reason.text) }
            o["foot_mm"] = .rounded(b.foot, 1)
            o["teeth"] = .number(Double(b.teeth))
            o["bed_contact_mm2"] = .rounded(b.contact, 0)
            o["pla_grams"] = .rounded(b.grams(), 1)
            o["sides_come_off_towards"] = .array(b.directions.map { .rounded($0, 1) })
        }
        return .object(o)
    }

    private static func overhang(_ region: SupportsReport.Region, _ r: Resolver) -> JSONValue {
        var o: [String: JSONValue] = [
            "body": .string(r.name(of: region.body)), "faces": .array(region.faces.prefix(maxFaces).map { .number(Double($0)) }),
            "area_mm2": .rounded(region.area, 1), "center": .vec(region.center, 1), "height": .rounded(region.lowest, 2),
        ]
        if region.faces.count > maxFaces { o["face_count"] = .number(Double(region.faces.count)) }
        switch region.outcome {
        case .carried(let fins):
            o["fins"] = .number(Double(fins))
        case .leftOut(let reason):
            o["fins"] = 0
            o["left_out"] = .string(reason.text)
            o["prints_without_fins"] = .bool(reason.printsWithout)
            // A round underside that starts on the bed is close to it at first.
            let bed = r.parts.compactMap { $0.shape.bounds?.min.z }.min() ?? 0
            if let advice = reason == .tooLow && region.lowest < bed + 0.3 ? "a flat or a 45° chamfer where it leaves the bed" : reason.advice {
                o["try"] = .string(advice)
            }
        }
        return .object(o)
    }

    /// Why a Supports step made nothing, unless its own warnings say so.
    static func withoutFins(_ step: Feature, _ model: EvaluatedModel) -> String? {
        guard let report = model.supports[step.id], report.fins == 0, !report.pieces.contains(where: \.isBrace), model.stepWarnings[step.id, default: []].isEmpty else { return nil }
        return "“\(step.name)” made no fins: the overhangs it found " + (report.unsupported.isEmpty ? "print without them." : "have no room for one (see `supports`).")
    }
}

extension SupportsReport.Region {
    /// In the order an agent wants to read them.
    enum Need: Int { case unsupported, carried, nothing }

    var need: Need {
        switch outcome {
        case .carried: .carried
        case .leftOut(let reason): reason.printsWithout ? .nothing : .unsupported
        }
    }
}

private extension SupportsReport.BareSpot.Reason {
    var text: String {
        switch self {
        case .unsteady: "a fin couldn't stand here while it prints"
        case .stuck: "a fin couldn't come out from here"
        case .noRoom: "no room for a fin near this corner"
        case .tooFar: "hangs free around here: too far from a fin for its first layer"
        }
    }
}

private extension SupportsReport.LeftOut {
    /// What to do about it; nil when it needs nothing.
    var advice: String? {
        switch self {
        case .lip, .bridge, .gradual, .held: nil
        case .tooLow: "fill the space below it, or make that 1 mm or more"
        case .noRoom: "a smaller side_gap, or another way up"
        case .unsteady: "another way up, or a wider overhang to stand fins under"
        case .enclosed: "an opening, or another way up"
        case .failed: "another `spacing`, `thickness` or `direction`"
        }
    }
}

extension Resolver {
    /// A body's name also when a later step used it up.
    func name(of ref: BodyRef) -> String { document.feature(ref.feature)?.name ?? model.body(ref)?.name ?? "?" }
}
