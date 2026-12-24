import FilletCore
import SwiftUI

/// A text field for a dimension expression (`12`, `width / 2 + 3`, `1 in`, `30 deg`).
/// Valid input is pushed live. Anything else shows the reason and puts the value from before the
/// typing back, so a part of what was typed is never what stays (see `ValueEntry`).
struct ExprField: View {
    let label: String
    /// What VoiceOver calls it, when the label only says enough beside the control above it.
    var spoken: String?
    let value: Expr
    var kind: QuantityKind = .length
    /// Width of the label column; nil lets a short label ("=") hug its text.
    var labelWidth: CGFloat? = 64
    let evaluator: Evaluator
    /// Values the field accepts (in its unit). With a range, a value outside it shows the bounds
    /// right under the field instead of being applied (and failing the step).
    var range: ClosedRange<Double>? = nil
    /// What came of the value, under the field: where the keyboard leaves it in view.
    var note: String? = nil
    /// Return pressed or the field left: the typing is done (after any last `onChange`).
    var onCommit: (() -> Void)? = nil
    let onChange: (Expr) -> Void

    @State private var entry: ValueEntry
    @State private var id = UUID()
    @State private var hovering = false
    @FocusState private var focused: Bool
    @Environment(\.touchTargets) private var touch
    @Environment(\.panelFields) private var panel
    @Environment(\.dynamicTypeSize) private var typeSize

    init(label: String, spoken: String? = nil, value: Expr, kind: QuantityKind = .length, labelWidth: CGFloat? = 64, evaluator: Evaluator,
         range: ClosedRange<Double>? = nil, note: String? = nil, onCommit: (() -> Void)? = nil, onChange: @escaping (Expr) -> Void) {
        self.label = label; self.spoken = spoken; self.value = value; self.kind = kind; self.labelWidth = labelWidth; self.evaluator = evaluator
        self.range = range; self.note = note; self.onCommit = onCommit; self.onChange = onChange
        _entry = State(initialValue: ValueEntry(value))
    }

    private var error: String? { entry.problem }

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            // At accessibility sizes a name of two words has its own line, instead of being cut off.
            let stacked = typeSize.isAccessibilitySize && label.count > 9
            let row = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.xs))
                : AnyLayout(HStackLayout(spacing: Theme.Space.m))
            row {
                Text(label)
                    .font(Theme.body)
                    .foregroundStyle(Theme.inkSecondary)
                    .frame(minWidth: labelWidth, alignment: .leading)
                    .lineLimit(1)
                field
            }
            // The whole row focuses the field, label and the edge of the gaps around it included,
            // so a tap near the field doesn't fall through to a neighbouring control (see `VerticalBleed`).
            .contentShape(VerticalBleed(Theme.Space.xs))
            .onTapGesture { focused = true }
            if let error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.dangerInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            } else if !value.isLiteral, let v = try? evaluator.evaluate(value, as: kind) {
                Text("= \(Self.format(v)) \(unit)")
                    .font(Theme.caption.monospacedDigit())
                    .foregroundStyle(Theme.inkSecondary)
            }
            if error == nil, let note {
                Text(note).font(Theme.caption).foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .animation(Theme.Motion.hover, value: error)
        .automationFrame("field.\(label)")
        // What the panel scrolls to: with room below for the message and the panel's faded edge.
        .background(alignment: .top) { Color.clear.id(id).padding(.top, -Theme.Space.m).padding(.bottom, -Theme.Space.xl - Theme.Space.s) }
        .onChange(of: value) { _, new in entry.follow(new, whileTyping: focused) }
        .onChange(of: error) { _, problem in panel?.report(id, problem) }
        .onChange(of: note) { _, note in panel?.note(id, note) }
        .onChange(of: focused) { _, isFocused in
            if !isFocused { finish() }
            panel?.focus(id, isFocused, note: note)
        }
        .onChange(of: panel?.wanted) { _, wanted in if wanted == id { focused = true } }
        .onDisappear { panel?.report(id, nil) }
    }

    private var field: some View {
        HStack(spacing: Theme.Space.s) {
            TextField(label, text: Binding(get: { entry.text }, set: { type($0) }))
                .textFieldStyle(.plain)
                .font(Theme.value)
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.numbersAndPunctuation)
                #endif
                .focused($focused)
                .focusedValue(\.isEditingText, focused ? true : nil)
                .accessibilityLabel(unitName.isEmpty ? spoken ?? label : "\(spoken ?? label), \(unitName)")
                .onSubmit(finish)
            if !unit.isEmpty {
                Text(unit)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.inkSecondary)
            }
        }
        .padding(.horizontal, Theme.Space.m)
        .frame(minHeight: touch ? 44 : 32)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).fill(Theme.raised))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                .strokeBorder(borderColor, lineWidth: focused || error != nil ? 1.5 : 1))
        .shadow(color: focused ? Theme.filletMark.opacity(0.25) : .clear, radius: 4)
        .hoverHighlight(ownsPointerHover: true)
        .onHover { hovering = $0 }
        .animation(Theme.Motion.hover, value: focused)
    }

    private var borderColor: Color {
        if error != nil { return Theme.danger }
        if focused { return Theme.filletMark }
        return hovering ? Theme.inkTertiary : Theme.fieldBorder
    }

    private var unit: String {
        switch kind {
        case .length: "mm"
        case .angle: "°"
        case .scalar: ""
        }
    }

    private var unitName: String {
        switch kind {
        case .length: "millimetres"
        case .angle: "degrees"
        case .scalar: ""
        }
    }

    private func type(_ text: String) {
        guard text != entry.text else { return }
        if let new = entry.type(text, as: kind, in: range, using: evaluator) { onChange(new) }
    }

    private func finish() {
        entry.finish()
        onCommit?()
    }

    static func format(_ v: Double) -> String {
        let r = (v * 1000).rounded() / 1000
        return r == r.rounded() ? String(Int(r)) : String(format: "%g", r)
    }
}

/// X and Y expression fields for a 2D point.
struct PointField: View {
    let label: String
    let value: Point2Expr
    let evaluator: Evaluator
    /// The point picked in the viewport: its label gets the selected dot's colour.
    var marked = false
    let onChange: (Point2Expr) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(spacing: Theme.Space.xs) {
                if marked { Image(systemName: "circle.fill").imageScale(.small).foregroundStyle(Theme.select) }
                Text(label).font(Theme.caption.weight(.semibold)).foregroundStyle(marked ? Theme.selectInk : Theme.inkSecondary)
            }
            ExprField(label: "X", value: value.x, evaluator: evaluator) { onChange(Point2Expr($0, value.y)) }
            ExprField(label: "Y", value: value.y, evaluator: evaluator) { onChange(Point2Expr(value.x, $0)) }
        }
    }
}
