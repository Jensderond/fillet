import FilletCore
import SwiftUI

/// Every overhang of the part with a switch, and a tap on its line to find it on the part. The ones
/// that got no fins stay in sight, with the reason; of many others only the count shows at first.
struct OverhangList: View {
    @Bindable var session: DesignSession
    let rows: [SupportedOverhang]
    let updating: Bool
    @State private var showsAll = false
    @Environment(\.touchTargets) private var touch

    private static let many = 5

    var body: some View {
        let isLong = rows.count > Self.many
        let shown = isLong && !showsAll ? rows.filter { $0.problem != nil } : rows
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        VStack(spacing: 0) {
            header(isLong: isLong)
            ForEach(shown) { row in
                Theme.select.opacity(0.2).frame(height: 1)
                line(row)
            }
        }
        .background(Theme.selectSoft)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.select.opacity(0.35)))
        .animation(Theme.Motion.enter, value: showsAll)
        .automationFrame("overhang-list")
    }

    private func header(isLong: Bool) -> some View {
        let held = rows.count { $0.isOn && $0.problem == nil }
        let noun = rows.count == 1 ? "overhang" : "overhangs"
        return HStack(spacing: Theme.Space.m) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.select)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(held == rows.count ? "\(held) \(noun) held up" : "\(held) of \(rows.count) \(noun) held up")
                    .font(Theme.body.weight(.semibold)).foregroundStyle(Theme.ink)
                    .contentTransition(.numericText())
                Text("\(Theme.Copy.pick) an underside, or its fins, to add or drop it.")
                    .font(Theme.caption).foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if isLong {
                Button(showsAll ? "Less" : "Show all") { showsAll.toggle() }
                    .buttonStyle(InlineButtonStyle(tint: Theme.selectInk))
                    .frame(minHeight: Theme.Metrics.target(touch: touch))
            }
        }
        .padding(Theme.Space.m)
    }

    private func line(_ row: SupportedOverhang) -> some View {
        HStack(spacing: Theme.Space.s) {
            Button { session.show([row.region]) } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.name).font(Theme.body.weight(.medium)).foregroundStyle(Theme.ink)
                        .multilineTextAlignment(.leading)
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
                        if row.problem != nil {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn).accessibilityHidden(true)
                        }
                        Text(detail(row)).foregroundStyle(Theme.inkSecondary).multilineTextAlignment(.leading)
                    }
                    .font(Theme.caption)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: Theme.Metrics.target(touch: touch), alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .help("Show it on the part")
            .accessibilityHint("Shows it on the part")
            Toggle(row.name, isOn: Binding(get: { row.isOn }, set: { session.setSupported([row], $0) }))
                .labelsHidden()
                .tint(Theme.switchOn)
                .accessibilityValue(row.isOn ? "Gets fins" : "No fins")
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.vertical, Theme.Space.xs)
        .background(session.shownOverhangs == [row.region] ? Theme.select.opacity(0.12) : .clear)
        .automationFrame("overhang.\(row.name)")
    }

    private func detail(_ row: SupportedOverhang) -> String {
        if let problem = row.problem { return problem }
        guard row.isOn else { return "Left without fins" }
        guard let fins = row.fins else { return updating ? "Updating…" : "" }
        guard let report = session.supportsReport(session.editing?.feature), fins > 0 else { return "\(fins) fins" }
        let grams = report.grams(of: Set(row.made.flatMap(\.pieces)))
        return "\(fins) \(fins == 1 ? "fin" : "fins"), \(ExprField.format((grams * 10).rounded() / 10)) g"
    }
}
