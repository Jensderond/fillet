import FilletCore
import FilletKernel
import SwiftUI

/// Measurements of the current selection, or a design summary when nothing is selected.
struct SelectionInspector: View {
    @Bindable var session: DesignSession
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            if session.selection.isEmpty {
                summary
            } else {
                InspectorHeader(
                    symbol: "cursorarrow.rays", title: session.selection.count == 1 ? name(of: session.selection[0]) : "\(session.selection.count) selected",
                    subtitle: session.selection.count == 1 ? "Pick one more to measure between them" : nil, tint: Theme.select)
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    ForEach(Array(session.selection.prefix(4).enumerated()), id: \.offset) { _, item in
                        describe(item)
                    }
                    if session.selection.count > 4 {
                        Text("and \(session.selection.count - 4) more").font(Theme.caption).foregroundStyle(Theme.inkSecondary)
                            .padding(.leading, 28 + Theme.Space.m)
                    }
                }
                if session.selection.count == 2 { distance }
                if session.lastSelectedEdge != nil { growEdges }
                actions
                Hint("\(Theme.Copy.addHint) \(Theme.Copy.doublePick) an edge for its loop.", symbol: "hand.tap")
            }
        }
    }

    @ViewBuilder private var summary: some View {
        // Nothing is active here, so the chip is ink, not orange.
        InspectorHeader(symbol: "printer", title: "Print check", subtitle: session.document.printerPreset.name, tint: Theme.inkSecondary)
        if session.model.bodies.isEmpty {
            if session.document.features.isEmpty {
                Button { session.startSketch(on: .xy) } label: {
                    Label("Start a sketch on the bed", systemImage: "pencil.and.outline").frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle())
            }
            Hint("Start with Sketch in the toolbar, draw a profile on the bed, then Extrude it.", symbol: "pencil.and.outline")
        } else {
            VStack(spacing: 0) {
                if let check = session.printCheck {
                    let a = check.analysis
                    CheckRow(state: a.fitsOnBed ? .ok : .bad, title: "Fits the bed",
                             detail: a.fitsOnBed ? (a.fitsOnlyRotated ? "Rotate 90° in the slicer" : "\(fmt(a.size.x)) × \(fmt(a.size.y)) × \(fmt(a.size.z)) mm")
                                                 : "\(fmt(a.size.x)) × \(fmt(a.size.y)) × \(fmt(a.size.z)) mm is too big")
                    Theme.hairline.frame(height: 1)
                    overhangs(check.overhangs)
                    Theme.hairline.frame(height: 1)
                    CheckRow(state: a.isWatertight ? .ok : .bad, title: a.isWatertight ? "Watertight" : "Not watertight",
                             detail: a.watertightIssue ?? "Safe to slice")
                } else {
                    CheckRow(state: .busy, title: "Checking the print…", detail: "")
                }
                let failed = session.failedFeatures
                if let first = failed.first {
                    Theme.hairline.frame(height: 1)
                    CheckRow(state: .bad, title: failed.count == 1 ? "1 step failed" : "\(failed.count) steps failed",
                             detail: "\(first.feature.name): \(first.reason)",
                             action: ("Show", { session.run(.showFeature(first.feature.id)) }))
                }
            }
            .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.raised))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.hairline))

            if let check = session.printCheck {
                supportsAction(check.overhangs)
                PanelSection("Material") {
                    Grid(alignment: .leading, horizontalSpacing: Theme.Space.l, verticalSpacing: Theme.Space.s) {
                        row("Volume", "\(fmt(check.analysis.volume / 1000)) cm³")
                        if check.finVolume > 0 {
                            row("Part, solid", "\(fmt(check.partGrams)) g PLA")
                            row("Fins", "\(fmt(check.finGrams)) g PLA")
                        } else {
                            row("PLA, solid", "\(fmt(check.partGrams)) g")
                        }
                        row("Bodies", "\(session.model.bodies.count { !$0.isSupport })")
                    }
                }
            }
        }
    }

    /// A whole number, "1,893": the check is about how much, not how exactly.
    private func area(_ mm2: Double) -> String {
        max(mm2, 1).formatted(.number.precision(.fractionLength(0)).locale(Locale(identifier: "en_US")))
    }

    private var look: (String, () -> Void) {
        session.showOverhangs ? ("Hide", { session.showOverhangs = false }) : ("Show", { session.showWorstOverhang() })
    }

    /// The check's line about overhangs: whether something has to be done, and only then a warning.
    @ViewBuilder private func overhangs(_ v: OverhangVerdict) -> some View {
        if let (step, change) = session.staleSupports {
            CheckRow(state: .warn, title: "\(step.name) no longer fits", detail: "\(change.name) came after it")
        } else if v.needsSupports {
            // The step's own count when it knows them, so the numbers here and there are the same.
            let known = v.unseen == 0
            CheckRow(state: .warn, title: known ? "\(v.bare.count) \(v.bare.count == 1 ? "overhang" : "overhangs") without fins" : "Overhangs",
                     detail: "\(area(v.open)) mm² \(known ? "in the air" : "need supports")", action: look)
        } else if v.carried > 0 {
            CheckRow(state: .ok, title: "Overhangs", detail: "Carried by Supports")
        } else if v.gentle > 0 {
            CheckRow(state: .ok, title: "Gentle overhangs",
                     detail: "\(fmt(session.overhangAngle))° to \(fmt(session.alarmingOverhangAngle))°: usually print without supports", action: look)
        } else {
            CheckRow(state: .ok, title: "No overhangs", detail: "Prints without supports")
        }
    }

    /// What to do about it. Where an overhang turns up is where fins are wanted.
    @ViewBuilder private func supportsAction(_ v: OverhangVerdict) -> some View {
        let stale = session.staleSupports, hidden = session.hiddenFins
        if stale != nil || v.needsSupports {
            PanelSection("Next") {
                if let (step, change) = stale {
                    ActionRow(symbol: Supports.refitSymbol, title: "Refit after \(change.name)") { session.refitSupports(step.id, after: change.id) }
                } else if !hidden.isEmpty {
                    ActionRow(symbol: "eye", title: "Show supports") { session.hiddenBodies.subtract(hidden) }
                } else if let step = session.lastSupportsStep {
                    ActionRow(symbol: Supports.toolSymbol, title: "Edit \(step.name)") { session.beginEdit(step.id) }
                } else {
                    ActionRow(symbol: Supports.toolSymbol, title: "Add supports") { session.startSupports() }
                }
            }
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).font(Theme.body).foregroundStyle(Theme.inkSecondary)
            Text(v).font(Theme.value).foregroundStyle(Theme.ink)
        }
    }

    /// One picked item names the inspector ("Flat face", "Body 1") instead of a generic "Selection".
    private func name(of s: Selection) -> String {
        switch s {
        case .face(let b, let i): session.model.body(b)?.shape.faceInfoIfValid(i).map { "\($0.surface.title) face" } ?? "Face"
        case .edge(let b, let i): session.model.body(b)?.shape.edgeInfoIfValid(i).map { "\($0.curve.title) edge" } ?? "Edge"
        case .body(let b): session.model.body(b)?.name ?? "Body"
        default: "Selection"
        }
    }

    @ViewBuilder private func describe(_ s: Selection) -> some View {
        switch s {
        case .face(let b, let i):
            if let shape = session.model.body(b)?.shape, let info = shape.faceInfoIfValid(i) {
                MeasureRow(symbol: "square.fill", title: "\(info.surface.title) face", detail: "Area \(fmt(info.area)) mm²")
            }
        case .edge(let b, let i):
            if let shape = session.model.body(b)?.shape, let info = shape.edgeInfoIfValid(i) {
                MeasureRow(symbol: "line.diagonal", title: "\(info.curve.title) edge",
                           detail: info.curve == .circle ? "Ø \(fmt(info.radius * 2)) mm, length \(fmt(info.length)) mm"
                                                         : "Length \(fmt(info.length)) mm")
            }
        case .body(let b):
            if let body = session.model.body(b) {
                MeasureRow(symbol: body.isSupport ? Supports.toolSymbol : "cube", title: body.name, detail: body.shape.bounds.map { b in
                    let d = b.max - b.min
                    return "\(fmt(d.x)) × \(fmt(d.y)) × \(fmt(d.z)) mm"
                } ?? "")
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder private var distance: some View {
        if let d = session.selectionDistance {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: "ruler").foregroundStyle(Theme.select)
                Text("Distance").font(Theme.body).foregroundStyle(Theme.inkSecondary)
                Spacer()
                Text("\(fmt(d)) mm").font(Theme.title.monospacedDigit()).foregroundStyle(Theme.ink)
            }
            .padding(Theme.Space.m)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.selectSoft))
        }
    }

    /// Grow the last picked edge into its tangent chain or its loop: the same as a fillet's chain and
    /// a double tap, as buttons (for VoiceOver, and for anyone who hasn't found the double tap).
    private var growEdges: some View {
        PanelSection("Select more") {
            // Side by side; stacked at accessibility sizes, so neither label wraps word by word.
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: Theme.Space.s))
                : AnyLayout(HStackLayout(spacing: Theme.Space.s))
            layout {
                Button { session.selectTangentChain() } label: {
                    Label("Tangent chain", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .frame(maxWidth: .infinity)
                }
                .help("Add the edges joined smoothly to the last picked edge")
                .automationFrame("select-chain")
                Button { session.selectLoop() } label: {
                    Label("Loop", systemImage: "square.dashed").frame(maxWidth: .infinity)
                }
                .help("Add the loop around the face of the last picked edge (or \(Theme.Copy.doublePick.lowercased()) it)")
                .automationFrame("select-loop")
            }
            .buttonStyle(SecondaryButtonStyle())
            .labelStyle(.titleAndIcon)
            // One line each: "Tangent chain" mustn't break in two (stacked at accessibility sizes instead).
            .lineLimit(1)
            .minimumScaleFactor(0.85)
        }
    }

    @ViewBuilder private var actions: some View {
        PanelSection("Next") {
            VStack(spacing: Theme.Space.s) {
                if let step = session.selectedSupportsStep {
                    // Fins change through their step, which makes them anew: a fillet or a hole in
                    // one wouldn't last.
                    ActionRow(symbol: Supports.toolSymbol, title: "Edit \(step.name)") { session.beginEdit(step.id) }
                } else {
                    partActions
                }
            }
            Button("Clear selection") { session.selection = [] }
                .buttonStyle(InlineButtonStyle(tint: Theme.inkSecondary))
                .padding(.top, Theme.Space.xs)
        }
    }

    /// What can be done with the picked edges and faces of a part.
    @ViewBuilder private var partActions: some View {
        if !session.selectedEdges.isEmpty {
            ActionRow(symbol: "rectangle.roundedtop", title: "Fillet edges") { session.startEdgeFeature(fillet: true) }
            ActionRow(symbol: "skew", title: "Chamfer edges") { session.startEdgeFeature(fillet: false) }
        }
        if let (b, f) = session.selectedFaces.first, session.model.body(b)?.shape.facePlane(f) != nil {
            ActionRow(symbol: "pencil.and.outline", title: "Sketch on this face") { session.startSketch() }
            ActionRow(symbol: "smallcircle.filled.circle", title: "Drill holes in this face") { session.startHole() }
            ActionRow(symbol: "arrow.down.to.line", title: "Lay flat on the bed") { session.startLayFlat() }
        }
        if !session.overhangingSelection.isEmpty {
            ActionRow(symbol: Supports.toolSymbol, title: "Add supports") { session.startSupports() }
        }
        if !session.selectedFaces.isEmpty {
            ActionRow(symbol: "arrow.up.and.down.square", title: "Press Pull these faces") { session.startPressPullFaces() }
            ActionRow(symbol: "cube.transparent", title: "Shell, removing these faces") { session.startShell() }
        }
    }

    private func fmt(_ v: Double) -> String { ExprField.format((v * 100).rounded() / 100) }
}

extension DesignSession {
    /// Minimum distance between two selected faces/edges/bodies.
    var selectionDistance: Double? {
        guard selection.count == 2 else { return nil }
        func shape(_ s: Selection) -> Shape? {
            switch s {
            case .face(let b, let i): try? model.body(b)?.shape.face(i)
            case .edge(let b, let i): try? model.body(b)?.shape.edge(i)
            case .body(let b): model.body(b)?.shape
            default: nil
            }
        }
        guard let a = shape(selection[0]), let b = shape(selection[1]) else { return nil }
        return a.distance(to: b)?.distance
    }
}

extension SurfaceType {
    var title: String {
        switch self {
        case .plane: "Flat"
        case .cylinder: "Cylindrical"
        case .cone: "Conical"
        case .sphere: "Spherical"
        case .torus: "Toroidal"
        case .bspline: "Freeform"
        case .other: "Curved"
        }
    }
}

extension CurveType {
    var title: String {
        switch self {
        case .line: "Straight"
        case .circle: "Circular"
        case .ellipse: "Elliptical"
        case .bspline: "Curved"
        case .other: "Curved"
        }
    }
}

/// One check in the print summary, or one thing a step found.
struct CheckRow: View {
    enum State {
        case ok, warn, bad
        /// Good to know, nothing to check.
        case info
        /// Being worked out again: a spinner, with the last answer still readable.
        case busy
    }
    let state: State
    let title: String
    let detail: String
    var action: (String, () -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At accessibility sizes the action goes under the text, which keeps the full width
        // instead of wrapping word by word beside it.
        let stacked = typeSize.isAccessibilitySize
        HStack(alignment: stacked ? .firstTextBaseline : .center, spacing: Theme.Space.m) {
            Group {
                if state == .busy {
                    // Spans the glyph's width, so the text doesn't move when it takes over.
                    Image(systemName: "checkmark.circle.fill").hidden().overlay { ProgressView().controlSize(.mini) }
                } else {
                    Image(systemName: symbol).foregroundStyle(tint)
                }
            }
            .font(.system(size: 15))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Theme.body.weight(.semibold)).foregroundStyle(state == .busy ? Theme.inkSecondary : Theme.ink)
                if !detail.isEmpty { Text(detail).font(Theme.caption.monospacedDigit()).foregroundStyle(Theme.inkSecondary) }
                if stacked, let action {
                    Button(action.0, action: action.1).buttonStyle(InlineButtonStyle()).padding(.top, Theme.Space.xs)
                }
            }
            Spacer(minLength: 0)
            if !stacked, let action {
                Button(action.0, action: action.1).buttonStyle(InlineButtonStyle())
            }
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.vertical, Theme.Space.m)
    }

    private var symbol: String {
        switch state {
        case .ok, .busy: "checkmark.circle.fill"
        case .warn: "exclamationmark.triangle.fill"
        case .bad: "xmark.octagon.fill"
        case .info: "info.circle.fill"
        }
    }

    private var tint: Color {
        switch state {
        case .ok: Theme.ok
        case .warn: Theme.warn
        case .bad: Theme.danger
        case .info, .busy: Theme.inkTertiary
        }
    }
}

/// A measured item in the selection list.
private struct MeasureRow: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            IconChip(symbol: symbol, tint: Theme.select, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Theme.body.weight(.semibold)).foregroundStyle(Theme.ink)
                Text(detail).font(Theme.caption.monospacedDigit()).foregroundStyle(Theme.inkSecondary)
            }
            Spacer(minLength: 0)
        }
    }
}

/// A suggested next step for the selection.
private struct ActionRow: View {
    let symbol: String
    let title: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.touchTargets) private var touch

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink).frame(width: 20)
                Text(title).font(Theme.body.weight(.medium)).foregroundStyle(Theme.ink)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.inkTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Theme.Space.m)
            .frame(minHeight: max(38, Theme.Metrics.target(touch: touch)))
            .background(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                .fill(hovering ? Theme.raised : Theme.raised.opacity(0.6)))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                .strokeBorder(hovering ? Theme.hairlineStrong : Theme.hairline))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.Motion.hover, value: hovering)
        .hoverHighlight(ownsPointerHover: true)
    }
}
