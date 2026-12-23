import FilletCore
import SwiftUI

/// Inspector of a Supports step, in the order a user thinks: what it did, for which overhangs, how
/// the fins look, how they snap off and how they stand. The fields come from ``SupportsValue``,
/// with its names, limits and help.
struct SupportsInspector: View {
    @Bindable var session: DesignSession
    let supports: Supports

    /// The section of the value changed last, which says "Updating supports…" too once the
    /// summary has scrolled out of view.
    @State private var changed: SupportsSection?
    @State private var showsSummary = true

    private var ev: Evaluator { session.model.parameters.evaluator }

    private func set(_ s: Supports) { session.updateEditing { $0.kind = .supports(s) } }

    var body: some View {
        let s = supports
        let updating = session.isEditedSupportsUpdating
        let report = session.supportsReport(session.editing?.feature)
        // Behind the header's warning about it, as it is the way out.
        if let (step, change) = session.staleSupports, step.id == session.editing?.feature {
            Button { session.refitSupports(step.id, after: change.id) } label: {
                Label("Refit after \(change.name)", systemImage: Supports.refitSymbol).frame(maxWidth: .infinity)
            }
            .buttonStyle(SecondaryButtonStyle())
        }
        // A step that failed or found nothing says so in the header; there is nothing to sum up then.
        if updating || report?.regions.isEmpty == false {
            SupportsSummary(report: report, updating: updating)
                .onScrollVisibilityChange(threshold: 0.3) { showsSummary = $0 }
        }
        overhangs(s)
        ForEach(SupportsSection.allCases, id: \.self) { section in
            VStack(alignment: .leading, spacing: 2) {
                Text(section.title).font(Theme.sectionTitle).foregroundStyle(Theme.ink)
                Text(section.help).font(Theme.caption).foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, Theme.Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topTrailing) {
                UpdatingBadge(what: "supports", shown: updating && !showsSummary && changed == section)
                    .padding(.top, Theme.Space.s)
            }
            if section == .snappingOff { FinDrawing() }
            ForEach(section.values) { value in
                if value.defaultValue == nil { automatic(value, s, report, in: section) } else { field(value, s, in: section) }
            }
        }
        if s != Supports(bodies: s.bodies, faces: s.faces) {
            Button { set(Supports(bodies: s.bodies, faces: s.faces)) } label: {
                Label("Reset to defaults", systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(SecondaryButtonStyle())
        }
        Hint("The fins print with the part, so slice it with the slicer's own supports off.", symbol: "printer")
        Hint("After printing, rock each fin sideways until its teeth let go.", symbol: "arrow.left.and.right")
    }

    // MARK: Overhangs

    @ViewBuilder private func overhangs(_ s: Supports) -> some View {
        Labeled("Hold up") {
            ThemeSegmented("Hold up", selection: !s.faces.isEmpty, options: [(false, "All overhangs"), (true, "Picked")]) { picked in
                var x = s
                x.faces = picked ? session.supportedFaces(s) : []
                if picked, x.faces.isEmpty { session.message = "\(Theme.Copy.pick) the faces that need fins, from below." }
                set(x)
            }
        }
        if s.faces.isEmpty {
            let report = session.supportsReport(session.editing?.feature)
            // The ones that got fins, as in the summary: what is wrong with others is in the header.
            let held = report?.carried ?? 0
            // Started on some of the bodies: say so, with a way to take the rest along.
            let names = s.bodies.compactMap { session.model.body($0)?.name }
            SelectionCount(count: held, noun: "overhang", plural: "overhangs",
                           hint: names.isEmpty ? "\(Theme.Copy.pick) faces to add or drop them." : "On \(names.formatted(.list(type: .and))) only.",
                           title: report == nil && session.isEditedSupportsUpdating ? "Every overhang"
                               : "\(held == 0 ? "No" : "\(held)") \(held == 1 ? "overhang" : "overhangs") held up",
                           clearTitle: "All bodies",
                           clear: names.isEmpty ? nil : { var x = s; x.bodies = []; set(x) })
        } else {
            SelectionCount(count: s.faces.count, noun: "face", plural: "faces", hint: "\(Theme.Copy.pick) faces to add or drop them.") {
                var x = s; x.faces = []; set(x)
            }
        }
    }

    // MARK: Values

    /// A value Fillet chooses until one is typed, with what it chose.
    @ViewBuilder private func automatic(_ value: SupportsValue, _ s: Supports, _ report: SupportsReport?, in section: SupportsSection) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Labeled(value.name) {
                ThemeSegmented(value.name, selection: s[value] != nil,
                               options: [(false, "Automatic"), (true, value.kind == .angle ? "Angle" : "Width")]) { typed in
                    changed = section
                    var x = s
                    // Typing starts from what Fillet chose, so nothing jumps.
                    x[value] = typed ? Expr(value.chosen(in: report)?.start ?? value.typedStart) : nil
                    set(x)
                }
            }
            if s[value] == nil {
                Text(value.automaticText(in: report))
                    .font(Theme.caption.monospacedDigit()).foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                field(value, s, in: section, label: value.kind == .angle ? "Angle" : "Width")
            }
        }
        .help(value.helpWithRange)
    }

    /// Typed key by key, so it waits for a pause like a texture's values: every "2" on the way to
    /// "20" would build a forest of fins nobody wants.
    private func field(_ value: SupportsValue, _ s: Supports, in section: SupportsSection, label: String? = nil) -> some View {
        ExprField(label: label ?? value.name, value: s[value] ?? Expr(value.typedStart), kind: value.kind, labelWidth: 112,
                  evaluator: ev, range: value.range, onCommit: { session.recomputeIfSettling() }) { e in
            changed = section
            session.updateEditing(whileTyping: true) { feature in
                guard case .supports(var x) = feature.kind else { return }
                x[value] = e
                feature.kind = .supports(x)
            }
        }
        .help(value.helpWithRange)
    }
}

/// The inspector's groups of values, most used first.
private enum SupportsSection: CaseIterable {
    case fins, snappingOff, standing

    var title: String {
        switch self {
        case .fins: "Fins"
        case .snappingOff: "Snapping off"
        case .standing: "Standing"
        }
    }

    /// What the group's words mean, for someone who sees them for the first time.
    var help: String {
        switch self {
        case .fins: "Closer together leaves a smoother underside and takes longer to print."
        case .snappingOff: "Small teeth hold each fin to the part. Fewer or narrower ones let go more easily."
        case .standing: "The foot grips the bed, the side gap keeps fins off the walls beside them."
        }
    }

    var values: [SupportsValue] {
        SupportsValue.allCases.filter { $0.place.section == self }.sorted { $0.place.order < $1.place.order }
    }
}

private extension SupportsValue {
    /// Where the inspector shows it. A switch, so a value added to the model can't be forgotten here.
    var place: (section: SupportsSection, order: Int) {
        switch self {
        case .spacing: (.fins, 0)
        case .thickness: (.fins, 1)
        case .direction: (.fins, 2)
        case .toothWidth: (.snappingOff, 0)
        case .toothSpacing: (.snappingOff, 1)
        case .gap: (.snappingOff, 2)
        case .foot: (.standing, 0)
        case .sideGap: (.standing, 1)
        case .angle: (.standing, 2)
        }
    }

    /// What Fillet chose while the value is automatic, and what it goes by: "90°, across the lines
    /// the slicer lays".
    func automaticText(in report: SupportsReport?) -> String {
        let basis = switch self {
        case .direction: "across the lines the slicer lays"
        case .foot: "wider under taller fins"
        default: ""
        }
        return chosen(in: report).map { "\($0.text), \(basis)" } ?? basis.prefix(1).uppercased() + basis.dropFirst()
    }

    /// What Fillet chose while the value is automatic, in words and as the value to start typing from.
    func chosen(in report: SupportsReport?) -> (text: String, start: Double)? {
        guard let report, report.fins > 0 else { return nil }
        func number(_ v: Double) -> String { "\(Expr((v * 10).rounded() / 10))" }
        switch self {
        case .direction:
            guard let first = report.directions.first else { return nil }
            let angles = report.directions.map { "\(number($0))°" }
            // Many: under a round overhang the fins stand in a star.
            return (angles.count > 3 ? "Several directions" : angles.formatted(.list(type: .and)), angles.count == 1 ? first : 0)
        case .foot:
            guard let widths = report.footWidths else { return nil }
            let from = number(widths.lowerBound), to = number(widths.upperBound)
            return (from == to ? "\(to) mm" : "\(from) to \(to) mm", (widths.upperBound * 10).rounded() / 10)
        default: return nil
        }
    }

    /// The first value when one is typed instead of automatic and nothing was chosen.
    var typedStart: Double { self == .foot ? 4 : defaultValue ?? 0 }

    /// The help line with the values the field takes, like a texture's.
    @MainActor var helpWithRange: String {
        "\(help) (\(ExprField.format(range.lowerBound)) to \(ExprField.format(range.upperBound))\(kind == .angle ? "°" : " mm"))"
    }
}

/// What the step did, in words: the fins it made, and what it left out and why. Laid out like the
/// print check, which has the same kind of answers. What still needs a look is in the header, where
/// every step has its warnings.
private struct SupportsSummary: View {
    /// Nil until the first recompute.
    let report: SupportsReport?
    let updating: Bool

    var body: some View {
        let r = report ?? SupportsReport()
        VStack(spacing: 0) {
            CheckRow(state: updating ? .busy : r.fins > 0 ? .ok : .info,
                     title: report == nil ? "Looking for overhangs" : r.headline,
                     detail: updating ? "Updating supports…" : detail(r))
            if let left = r.leftOut {
                Theme.hairline.frame(height: 1)
                CheckRow(state: .info, title: left.title, detail: left.reasons)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.raised))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.hairline))
        .accessibilityElement(children: .combine)
        .automationFrame("supports-summary")
    }

    private func detail(_ r: SupportsReport) -> String {
        r.fins > 0 ? "\(r.teeth + r.footTeeth) teeth, tallest fin \(ExprField.format((r.tallest * 10).rounded() / 10)) mm"
            : r.needingFins == 0 ? "It prints without them" : "Nothing holds the overhangs up"
    }
}
