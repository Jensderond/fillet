import FilletCore
import SwiftUI

/// Inspector of a Supports step, in the order a user thinks: what it did, for which overhangs, whether
/// the part stays upright, how the fins look, how they snap off and how they stand. One that is there for its
/// braces starts with those. The fields come from ``SupportsValue``, with its names, limits and help.
struct SupportsInspector: View {
    @Bindable var session: DesignSession
    let supports: Supports

    /// The section of the value changed last, which says "Updating supports…" too once the
    /// summary has scrolled out of view.
    @State private var changed: SupportsSection?
    @State private var showsSummary = true
    @State private var lastUpright: [UprightPart]?
    /// Whether the braces come before the overhangs, from the moment that is known: nothing changes places while
    /// someone works on the step.
    @State private var startsWithBraces: Bool?
    /// The fins' values, in a step that has none.
    @State private var showsFinValues = false

    private var ev: Evaluator { session.model.parameters.evaluator }
    private var printer: PrinterPreset { session.document.printerPreset }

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
        let upright = session.uprightParts, lines = upright?.lines ?? []
        // Made for something that a change took away, or for a part that never needed it.
        if !updating, s.faces.isEmpty, report?.findsNothing == true, upright?.allSatisfy(\.isFirm) == true {
            CheckRow(state: .info, title: "Nothing to do here", detail: "No overhang needs fins and nothing is likely to tip over. You don't need this step")
                .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.raised))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.hairline))
        }
        // A step that failed says so in the header; there is nothing to sum up then.
        if updating || report.map({ !$0.regions.isEmpty || !$0.steep.isEmpty }) == true || !lines.isEmpty {
            SupportsSummary(report: report, updating: updating, isAll: session.supportedOverhangs.allSatisfy(\.isOn), upright: lines,
                            fix: session.apply, held: session.heldBefore,
                            bare: session.spotsWithoutFin, shown: session.shownOverhangs, show: session.show)
                .onScrollVisibilityChange(threshold: 0.3) { showsSummary = $0 }
        }
        if session.openedForBraces != nil || startsWithBraces ?? session.isOnlyBracing {
            keepUpright(s, report, upright, updating: updating)
            overhangs(s, updating: updating, title: "Overhangs")
        } else {
            overhangs(s, updating: updating)
            keepUpright(s, report, upright, updating: updating)
        }
        if session.isOnlyBracing, !showsFinValues {
            // They do nothing for braces.
            Button { withAnimation(Theme.Motion.enter) { showsFinValues = true } } label: {
                Label("Values for fins", systemImage: "chevron.down").frame(maxWidth: .infinity)
            }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityHint("This step has no fins")
        } else {
            finValues(s, report, updating: updating)
        }
        if s != s.plain {
            Button { set(s.plain) } label: {
                Label("Reset to defaults", systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(SecondaryButtonStyle())
        }
        Hint("The \(report?.pieceNoun ?? "fins") print with the part, so slice it with the slicer's own supports off.", symbol: "printer")
        ForEach(session.waysOff(session.editing?.feature).finHints, id: \.text) { Hint($0.text, symbol: $0.symbol) }
    }

    // MARK: Fins

    /// How the fins look, snap off and stand.
    private func finValues(_ s: Supports, _ report: SupportsReport?, updating: Bool) -> some View {
        ForEach(SupportsSection.allCases, id: \.self) { section in
            // With braces in the same step it has to say which of the two these are for.
            sectionTitle((report?.braces ?? 0) > 0 ? section.titleBesideBraces : section.title, section.help)
                .overlay(alignment: .topTrailing) {
                    UpdatingBadge(what: "supports", shown: updating && !showsSummary && changed == section)
                        .padding(.top, Theme.Space.s)
                }
            if section == .snappingOff { FinDrawing() }
            ForEach(section.values) { value in
                if value.defaultValue == nil {
                    automatic(value, s, report, in: section)
                } else {
                    noted(value, s, in: section)
                }
            }
        }
    }

    private func sectionTitle(_ title: String, _ help: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(Theme.sectionTitle).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
            if let help { note(help) }
        }
        .padding(.top, Theme.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Theme.caption).foregroundStyle(Theme.inkSecondary).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Overhangs

    private func overhangs(_ s: Supports, updating: Bool, title: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            if let title { sectionTitle(title, nil) }
            Labeled("Hold up") {
                ThemeSegmented("Hold up", selection: !s.faces.isEmpty, options: [(false, "All overhangs"), (true, "Picked")]) { picked in
                    var x = s
                    x.faces = picked ? session.supportedFaces(s) : []
                    if picked, x.faces.isEmpty { session.message = "\(Theme.Copy.pick) an underside that needs fins. Turn the part over to see it." }
                    set(x)
                }
            }
            Text(s.faces.isEmpty ? "Overhangs the part gets later are held up too." : "Only the ones switched on, whatever the part gets later.")
                .font(Theme.caption).foregroundStyle(Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            let rows = session.supportedOverhangs
            let settled = session.settledPicks
            if !rows.isEmpty || !settled.isEmpty { OverhangList(session: session, rows: rows, settled: settled, updating: updating) }
            // Started on some of the bodies: say so, with a way to take the rest along.
            let names = s.faces.isEmpty ? s.bodies.compactMap { session.model.body($0)?.name } : []
            if !names.isEmpty {
                HStack(spacing: Theme.Space.m) {
                    Hint("Looks at \(names.formatted(.list(type: .and))) only.", symbol: "cube")
                    Spacer(minLength: 0)
                    Button("All bodies") { var x = s; x.bodies = []; set(x) }.buttonStyle(InlineButtonStyle())
                }
            }
            noted(.angle, s, in: nil)
        }
        .task(id: session.overhangSearch) { await session.findOverhangs() }
        .task(id: session.standingSubject) { await session.findStanding() }
        .onChange(of: updating || session.uprightParts == nil, initial: true) { _, isWaiting in
            if !isWaiting, startsWithBraces == nil { startsWithBraces = session.openedForBraces != nil || session.isOnlyBracing }
        }
    }

    // MARK: Upright

    /// Whether the part gets braces, and how it stands with and without.
    @ViewBuilder private func keepUpright(_ s: Supports, _ report: SupportsReport?, _ parts: [UprightPart]?, updating: Bool) -> some View {
        sectionTitle("Keep upright", "Braces lean against the sides of a part that could fall over while it prints.")
            .overlay(alignment: .topTrailing) {
                UpdatingBadge(what: "supports", shown: updating && !showsSummary && changed == nil).padding(.top, Theme.Space.s)
            }
        Labeled("Braces") {
            ThemeSegmented("Braces", selection: s.braces, options: [(.automatic, "Automatic"), (.on, "On"), (.off, "Off")]) { braces in
                changed = nil
                session.setBraces(braces)
            }
        }
        if s.braces == .automatic, !s.faces.isEmpty || !printer.bedMoves {
            // Picking says what to hold up, and nothing else is made then.
            HStack(spacing: Theme.Space.m) {
                note(printer.bedMoves ? "With picked overhangs only On makes braces." : bracesNote(s))
                Spacer(minLength: 0)
                if (parts ?? lastUpright)?.contains(where: { !$0.isFirm }) != false {
                    Button("Turn on") { session.setBraces(.on) }.buttonStyle(InlineButtonStyle()).accessibilityLabel("Turn braces on")
                }
            }
        } else {
            note(bracesNote(s))
        }
        // The last one stays while braces are switched on or off, so nothing jumps.
        if let shown = parts ?? lastUpright {
            StandingMeter(parts: shown)
                .opacity(parts == nil || updating ? 0.5 : 1)
                .animation(Theme.Motion.hover, value: updating)
                .onChange(of: parts, initial: true) { if let parts { lastUpright = parts } }
        }
        let off = session.waysOff(session.editing?.feature)
        if off.braced { Labeled("Taking off") { BracesOff(ways: off) } }
        if s.braces != .off, (report?.braces ?? 0) > 0 || s.braceHeight != nil || s.braceSpacing != nil {
            automatic(.braceHeight, s, report, in: nil, note: typedHeightNote(report, parts))
            automatic(.braceSpacing, s, report, in: nil)
        }
    }

    private func bracesNote(_ s: Supports) -> String {
        switch s.braces {
        case .automatic:
            switch (printer.bedMoves, printer.braceReason) {
            case (true, let reason?): "Made when the part is likely to tip over, as \(reason)."
            case (true, nil): "Made when the part is likely to tip over, also after a change."
            case (false, let reason): "None by themselves\(reason.map { ": \($0)" } ?? "")."
            }
        case .on: "Made for every part that may tip over, or for all when none may."
        case .off: "None are made."
        }
    }

    /// What came of a typed height: braces go no higher than there is something to lean on, and low ones may not
    /// hold. The meter says that too, but the keyboard covers it.
    private func typedHeightNote(_ report: SupportsReport?, _ parts: [UprightPart]?) -> String? {
        guard let braces = report?.bracing.compactMap(\.braces), let typed = braces.compactMap(\.typedHeight).max(), let made = braces.map(\.height).max() else { return nil }
        let short = made < typed - 0.5 ? "They reach \(Expr((made * 10).rounded() / 10)) mm, the most this part has room for." : nil
        let tooLow = parts?.filter { $0.isLow && !$0.isHeld } ?? []
        let low = tooLow.isEmpty ? nil : tooLow.contains { ($0.braced ?? 0) < Stance.possible } ? "Too low: the part may still tip over." : "Higher ones hold it better."
        let said = [short, low].compactMap(\.self)
        return said.isEmpty ? nil : said.joined(separator: " ")
    }

    // MARK: Values

    /// A value Fillet chooses until one is typed, with what it chose.
    @ViewBuilder private func automatic(_ value: SupportsValue, _ s: Supports, _ report: SupportsReport?, in section: SupportsSection?, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Labeled(value.name) {
                ThemeSegmented(value.name, selection: s[value] != nil,
                               options: [(false, "Automatic"), (true, value.measure)]) { typed in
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
                field(value, s, in: section, label: value.measure, note: note)
            }
        }
        .help(value.helpWithRange)
    }

    /// A field, with what to set it to when its name doesn't say.
    @ViewBuilder private func noted(_ value: SupportsValue, _ s: Supports, in section: SupportsSection?) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            field(value, s, in: section)
            if let note = value.note {
                Text(note).font(Theme.caption).foregroundStyle(Theme.inkSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Typed key by key, so it waits for a pause like a texture's values: every "2" on the way to
    /// "20" would build a forest of fins nobody wants.
    private func field(_ value: SupportsValue, _ s: Supports, in section: SupportsSection?, label: String? = nil, note: String? = nil) -> some View {
        ExprField(label: label ?? value.name, spoken: value.name, value: s[value] ?? Expr(value.typedStart), kind: value.kind, labelWidth: 112,
                  evaluator: ev, range: value.range, note: note, onCommit: { session.recomputeIfSettling() }) { e in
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

    var titleBesideBraces: String {
        switch self {
        case .fins: "Fins"
        case .snappingOff: "Fins: snapping off"
        case .standing: "Fins: standing"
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
    var place: (section: SupportsSection?, order: Int) {
        switch self {
        case .spacing: (.fins, 0)
        case .thickness: (.fins, 1)
        case .direction: (.fins, 2)
        case .toothWidth: (.snappingOff, 0)
        case .toothSpacing: (.snappingOff, 1)
        case .gap: (.snappingOff, 2)
        case .foot: (.standing, 0)
        case .sideGap: (.standing, 1)
        case .angle: (nil, 0)  // with the overhangs it finds
        case .braceHeight: (nil, 1)  // with the part's own section
        case .braceSpacing: (nil, 2)
        }
    }

    /// What is typed when it isn't automatic.
    var measure: String {
        switch self {
        case .direction: "Angle"
        case .braceHeight: "Height"
        case .braceSpacing: "Distance"
        default: "Width"
        }
    }

    /// What Fillet chose while the value is automatic, and what it goes by: "90°, across the lines
    /// the slicer lays".
    func automaticText(in report: SupportsReport?) -> String {
        let basis = switch self {
        case .direction: "across the slicer's bridging lines"
        case .foot: "wider under taller fins"
        case .braceHeight: "mostly a bit over half the part's height"
        case .braceSpacing: "from one pair to the next"
        default: ""
        }
        return chosen(in: report).map { "\($0.text), \(basis)" } ?? basis.sentence
    }

    /// What Fillet chose while the value is automatic, in words and as the value to start typing from.
    func chosen(in report: SupportsReport?) -> (text: String, start: Double)? {
        func number(_ v: Double) -> String { "\(Expr((v * 10).rounded() / 10))" }
        switch self {
        case .braceHeight:
            let heights = report?.bracing.compactMap(\.braces?.height) ?? []
            guard let low = heights.min().map(number), let most = heights.max() else { return nil }
            let high = number(most)
            return (low == high ? "\(high) mm" : "\(low) to \(high) mm", (most * 10).rounded() / 10)
        case .braceSpacing: return ("At most \(number(Supports.automaticBraceSpacing)) mm", Supports.automaticBraceSpacing)
        default: break
        }
        guard let report, report.fins > 0 else { return nil }
        switch self {
        case .direction:
            guard let first = report.directions.first else { return nil }
            func way(_ degrees: Double) -> String {
                switch degrees {
                case 0..<1, 179...: " (left to right)"
                case 89..<91: " (front to back)"
                default: ""
                }
            }
            let angles = report.directions.map { "\(number($0))°\(way($0))" }
            // Many: under a round overhang the fins stand in a star.
            return (angles.count > 3 ? "Several directions" : angles.formatted(.list(type: .and)), angles.count == 1 ? first : 0)
        case .foot:
            guard let widths = report.footWidths else { return nil }
            let from = number(widths.lowerBound), to = number(widths.upperBound)
            return (from == to ? "\(to) mm" : "\(from) to \(to) mm", (widths.upperBound * 10).rounded() / 10)
        default: return nil
        }
    }

    /// What to set it to, where the name alone doesn't say.
    var note: String? {
        switch self {
        case .gap: "One layer: 0.2 mm on most profiles. Two layers for PETG, which sticks harder."
        case .angle: "From upright: a flat ceiling is at 90°. Less than 60° mostly prints without."
        default: nil
        }
    }

    /// The first value when one is typed instead of automatic and nothing was chosen.
    var typedStart: Double {
        switch self {
        case .foot: 4
        case .braceHeight: 40
        default: defaultValue ?? 0
        }
    }

    /// The help line with the values the field takes, like a texture's.
    @MainActor var helpWithRange: String {
        "\(help) (\(ExprField.format(range.lowerBound)) to \(ExprField.format(range.upperBound))\(kind == .angle ? "°" : " mm"))"
    }
}

/// What the step did, in words: how the part stays upright, the fins it made, the spots without one, and
/// what it left out and why. Laid out like the print check, which has the same kind of answers. Which overhangs still hang,
/// and how much of them, is in the list below it.
private struct SupportsSummary: View {
    /// Nil until the first recompute.
    let report: SupportsReport?
    let updating: Bool
    /// No overhang is switched off.
    let isAll: Bool
    /// What may tip over and what braces hold, and how to switch them on.
    let upright: [UprightLine]
    let fix: (UprightLine.Fix) -> Void
    /// The overhangs that an earlier step holds.
    let held: (title: String, detail: String, regions: [SupportsReport.Region])?
    /// The spots without a fin that no line in the list is about.
    let bare: [SupportsReport.BareSpot]
    /// What is pointed out on the part now, and how to point something out.
    let shown: ShownOverhangs
    let show: (ShownOverhangs) -> Void

    var body: some View {
        let r = report ?? SupportsReport()
        // A step that only braces has nothing to say about fins, unless something was left without.
        let showsFins = upright.isEmpty || r.fins > 0 || r.needingFins > 0 || r.findsNothing
        let isFirst = report == nil || updating && r.fins == 0
        VStack(spacing: 0) {
            // First: a part that falls over is lost, one that sags isn't.
            ForEach(Array(upright.enumerated()), id: \.offset) { i, line in
                if i > 0 { Theme.hairline.frame(height: 1) }
                let isBusy = updating && line.state == .ok
                CheckRow(state: isBusy ? .busy : line.state, title: line.title, detail: isBusy ? "Updating supports…" : line.detail,
                         action: line.fix.map { help in (help.title, { fix(help) }) })
            }
            if showsFins {
                if !upright.isEmpty { Theme.hairline.frame(height: 1) }
                CheckRow(state: updating ? .busy : r.isOpen ? .warn : r.fins > 0 && isAll ? .ok : .info,
                         title: isFirst ? "Working out the supports…" : r.headline,
                         detail: isFirst ? "" : updating ? "Updating supports…" : detail(r))
            }
            if let held { row(.ok, held.title, held.detail, ShownOverhangs(regions: held.regions)) }
            if !bare.isEmpty {
                let text = SupportsReport.text(for: bare)
                row(.warn, text.title, text.reasons, ShownOverhangs(spots: bare))
            }
            if let left = r.leftOut {
                row(.info, left.title, left.reasons, ShownOverhangs(regions: left.regions))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.raised))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.hairline))
        .automationFrame("supports-summary")
    }

    @ViewBuilder private func row(_ state: CheckRow.State, _ title: String, _ detail: String, _ places: ShownOverhangs) -> some View {
        Theme.hairline.frame(height: 1)
        CheckRow(state: state, title: title, detail: detail, action: (shown == places ? "Hide" : "Show", { show(places) }))
    }

    private func detail(_ r: SupportsReport) -> String {
        func number(_ v: Double) -> String { ExprField.format((v * 10).rounded() / 10) }
        guard r.fins > 0 else {
            return r.findsNothing ? "Nothing leans out more than \(number(r.angle))°" : r.needingFins == 0 ? "It prints without them" : "Nothing holds the overhangs up"
        }
        return "Adds \(number(r.grams())) g. \(r.teeth + r.footTeeth) teeth, tallest \(Int(r.tallest.rounded())) mm"
    }
}
