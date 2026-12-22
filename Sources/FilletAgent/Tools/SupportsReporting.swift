import FilletCore
import Foundation

/// What a Supports step found and made, for agents.
extension Report {
    /// The most overhangs listed; raised lettering alone can have hundreds.
    private static let maxOverhangs = 20
    /// The most face indices listed per overhang.
    private static let maxFaces = 12

    /// The step's numbers, and with `listing` every overhang: first those that still need something,
    /// then the ones fins carry, then what prints without, the largest first.
    static func supports(_ report: SupportsReport, _ r: Resolver, listing: Bool = true) -> JSONValue {
        func area(_ regions: [SupportsReport.Region]) -> Double { regions.reduce(0) { $0 + $1.area } }
        let carried = report.regions.filter { $0.need == .carried }
        var out: [String: JSONValue] = [
            "fins": .number(Double(report.fins)), "teeth": .number(Double(report.teeth)),
            "tallest_mm": .rounded(report.tallest, 1), "carried_area_mm2": .rounded(area(carried), 1),
            "unsupported_area_mm2": .rounded(area(report.unsupported), 1),
        ]
        if report.footTeeth > 0 { out["foot_teeth"] = .number(Double(report.footTeeth)) }
        guard listing else { return .object(out) }
        let regions = report.regions.sorted { ($0.need.rawValue, $1.area) < ($1.need.rawValue, $0.area) }
        out["overhangs"] = .array(regions.prefix(maxOverhangs).map { overhang($0, r) })
        if regions.count > maxOverhangs { out["overhangs_note"] = .string("\(maxOverhangs) of \(regions.count): the ones without support first") }
        return .object(out)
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
            if let advice = reason.advice { o["try"] = .string(advice) }
        }
        return .object(o)
    }

    /// Why a Supports step made no fins, unless it says so itself.
    static func withoutFins(_ step: Feature, _ model: EvaluatedModel) -> String? {
        guard case .supports(let s) = step.kind, let report = model.supports[step.id], report.fins == 0,
              model.stepWarnings[step.id, default: []].isEmpty else { return nil }
        let reason: String
        if report.regions.isEmpty {
            reason = "\(s.faces.isEmpty ? "no surface" : "nothing on its faces") leans out more than its angle (\(s.angle)\(Double(s.angle.source) == nil ? "" : "°") from vertical)"
        } else if report.unsupported.isEmpty {
            reason = "the overhangs it found print without them"
        } else {
            reason = "the overhangs it found leave no room for one (see `supports`)"
        }
        return "“\(step.name)” made no fins: \(reason)."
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

private extension SupportsReport.LeftOut {
    /// What to do about it; nil when it needs nothing.
    var advice: String? {
        switch self {
        case .lip, .bridge: nil
        case .tooLow: "fill the space below it, or make that 1 mm or more"
        case .noRoom: "a smaller side_gap, or another way up"
        }
    }
}

extension Resolver {
    /// A body's name also when a later step used it up.
    func name(of ref: BodyRef) -> String { document.feature(ref.feature)?.name ?? model.body(ref)?.name ?? "?" }
}
