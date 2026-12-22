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
        // A failed step says why in the header; there is nothing to sum up then.
        if session.editing.map({ session.model.error(for: $0.feature) == nil }) ?? true {
            SupportsSummary(report: session.supportsReport(session.editing?.feature), picked: !s.faces.isEmpty,
                            angle: angle(s), updating: updating)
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
            ForEach(section.values) { value in
                if value.defaultValue == nil { automatic(value, s, in: section) } else { field(value, s, in: section) }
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

    private func angle(_ s: Supports) -> Double { (try? ev.angleDegrees(s.angle)) ?? DesignSession.supportsAngle }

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
            let found = report?.needingFins ?? 0
            // Started on some of the bodies: say so, with a way to take the rest along.
            let names = s.bodies.compactMap { session.model.body($0)?.name }
            SelectionCount(count: found, noun: "overhang", plural: "overhangs",
                           hint: names.isEmpty ? "\(Theme.Copy.pick) faces to add or drop them." : "On \(names.formatted(.list(type: .and))) only.",
                           title: report == nil && session.isEditedSupportsUpdating ? "Every overhang"
                               : "\(found == 0 ? "No" : "\(found)") \(found == 1 ? "overhang" : "overhangs") found",
                           clearTitle: "All bodies",
                           clear: names.isEmpty ? nil : { var x = s; x.bodies = []; set(x) })
        } else {
            SelectionCount(count: s.faces.count, noun: "face", plural: "faces", hint: "\(Theme.Copy.pick) faces to add or drop them.") {
                var x = s; x.faces = []; set(x)
            }
        }
    }

    // MARK: Values

    /// A value Fillet chooses until one is typed.
    @ViewBuilder private func automatic(_ value: SupportsValue, _ s: Supports, in section: SupportsSection) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Labeled(value.name) {
                ThemeSegmented(value.name, selection: s[value] != nil,
                               options: [(false, "Automatic"), (true, value.kind == .angle ? "Angle" : "Width")]) { typed in
                    changed = section
                    var x = s
                    x[value] = typed ? Expr(value.typedStart) : nil
                    set(x)
                }
            }
            if s[value] == nil {
                Text(value.automaticHelp).font(Theme.caption).foregroundStyle(Theme.inkSecondary)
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

    /// What Fillet goes by while the value is automatic.
    var automaticHelp: String {
        switch self {
        case .direction: "Across the lines the slicer lays, chosen per overhang."
        case .foot: "Wider under taller fins."
        default: ""
        }
    }

    /// The first value when one is typed instead of automatic.
    var typedStart: Double { self == .foot ? 4 : defaultValue ?? 0 }

    /// The help line with the values the field takes, like a texture's.
    @MainActor var helpWithRange: String {
        "\(help) (\(ExprField.format(range.lowerBound)) to \(ExprField.format(range.upperBound))\(kind == .angle ? "°" : " mm"))"
    }
}

/// What the step did, in words: the fins it made, what it left out and why, and what is still
/// bare. Laid out like the print check, which has the same kind of answers.
private struct SupportsSummary: View {
    /// Nil until the first recompute.
    let report: SupportsReport?
    /// Faces are picked, so only what lies on them counts.
    let picked: Bool
    let angle: Double
    let updating: Bool

    var body: some View {
        let r = report ?? SupportsReport()
        let without = r.leftOut(printsWithout: true), bare = r.leftOut(printsWithout: false)
        VStack(spacing: 0) {
            CheckRow(state: updating ? .busy : r.fins > 0 ? .ok : bare == nil ? .info : .warn,
                     title: report == nil ? "Looking for overhangs" : r.headline,
                     detail: updating ? "Updating supports…" : detail(r))
            if report != nil {
                if let without {
                    Theme.hairline.frame(height: 1)
                    CheckRow(state: .info, title: "\(without.count) left out", detail: without.reasons)
                }
                if let bare {
                    Theme.hairline.frame(height: 1)
                    CheckRow(state: .warn, title: "\(bare.count) without fins", detail: bare.reasons)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.raised))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.hairline))
        .accessibilityElement(children: .combine)
        .automationFrame("supports-summary")
    }

    private func detail(_ r: SupportsReport) -> String {
        if r.fins > 0 { return "\(r.teeth + r.footTeeth) teeth, tallest fin \(ExprField.format((r.tallest * 10).rounded() / 10)) mm" }
        if !r.regions.isEmpty { return r.needingFins == 0 ? "It prints without them" : "Nothing holds the overhangs up" }
        return picked ? "The picked faces don't lean out past \(ExprField.format(angle))°"
            : "Nothing leans out past \(ExprField.format(angle))°, so it prints without them"
    }
}
