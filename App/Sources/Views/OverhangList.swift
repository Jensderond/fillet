import FilletCore
import SwiftUI

/// Every overhang of the part with a switch, and a tap on its line to find it on the part. The ones
/// that got no fins stay in sight, with the reason, and so do those that hang free for a part, with how
/// much. Of many others only the count shows at first.
struct OverhangList: View {
    @Bindable var session: DesignSession
    let rows: [SupportedOverhang]
    /// Picked faces that need no fins here.
    let settled: [SettledPick]
    let updating: Bool
    @State private var showsAll = false
    @Environment(\.touchTargets) private var touch

    private static let many = 5

    var body: some View {
        let isLong = rows.count > Self.many
        let shown = isLong && !showsAll ? rows.filter { $0.problem != nil || $0.hanging > 0 } : rows
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        VStack(spacing: 0) {
            header(isLong: isLong)
            ForEach(shown) { row in
                Theme.select.opacity(0.2).frame(height: 1)
                line(row)
            }
            ForEach(settled) { pick in
                Theme.select.opacity(0.2).frame(height: 1)
                line(pick)
            }
        }
        .background(Theme.selectSoft)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.select.opacity(0.35)))
        .animation(Theme.Motion.enter, value: showsAll)
        .automationFrame("overhang-list")
    }

    private func header(isLong: Bool) -> some View {
        let held = rows.count(where: \.isHeld), isAll = rows.allSatisfy(\.isOn)
        let noun = rows.count == 1 ? "overhang" : "overhangs"
        // With all of them on the summary above says how many aren't held; here it's their switches.
        let title = rows.isEmpty ? "\(settled.count) picked, \(settled.count == 1 ? "needs" : "need") no fins" : held == rows.count ? "\(held) \(noun) held up" : isAll ? "\(rows.count) \(noun)" : "\(held) of \(rows.count) \(noun) held up"
        return HStack(spacing: Theme.Space.m) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.select)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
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
        line(row.name, row.region, warns: row.problem != nil || row.hanging > 0, detail(row)) {
            Toggle(row.name, isOn: Binding(get: { row.isOn }, set: { session.setSupported([row], $0) }))
                .labelsHidden()
                .tint(Theme.switchOn)
                .accessibilityValue(row.isOn ? "Gets fins" : "No fins")
        }
    }

    /// Off isn't something it can be: it was picked, or it isn't here.
    private func line(_ pick: SettledPick) -> some View {
        line(pick.name, pick.region, warns: false, Text(pick.reason)) {
            Button("Drop") { session.drop(pick) }
                .buttonStyle(InlineButtonStyle(tint: Theme.selectInk))
                .frame(minHeight: Theme.Metrics.target(touch: touch))
                .accessibilityLabel("Drop \(pick.name)")
        }
    }

    private func line(_ name: String, _ region: SupportsReport.Region, warns: Bool, _ detail: Text, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: Theme.Space.s) {
            Button { session.show(ShownOverhangs(regions: [region])) } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(Theme.body.weight(.medium)).foregroundStyle(Theme.ink)
                        .multilineTextAlignment(.leading)
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
                        if warns {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn).accessibilityHidden(true)
                        }
                        detail.foregroundStyle(Theme.inkSecondary).multilineTextAlignment(.leading)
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
            control()
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.vertical, Theme.Space.xs)
        .background(session.shownOverhangs.regions == [region] ? Theme.select.opacity(0.12) : .clear)
        .automationFrame("overhang.\(name)")
    }

    /// "8 fins, 3.1 g", and what they don't reach: "40 mm² still hangs".
    private func detail(_ row: SupportedOverhang) -> Text {
        if let problem = row.problem { return Text(problem) }
        guard row.isOn else { return Text("Left without fins") }
        guard let fins = row.fins else { return Text(updating ? "Updating…" : "") }
        guard let report = session.supportsReport(session.editing?.feature), fins > 0 else { return Text("\(fins) fins") }
        let grams = report.grams(of: Set(row.made.flatMap(\.pieces)))
        let made = Text("\(fins) \(fins == 1 ? "fin" : "fins"), \(grams < 0.05 ? "under 0.1" : ExprField.format((grams * 10).rounded() / 10)) g")
        guard row.hanging > 0 else { return made }
        // Kept on one line, which the panel mostly has to break for it.
        let open = Text("\(OverhangVerdict.area(row.hanging)) mm² still hangs".replacing(" ", with: "\u{A0}")).foregroundStyle(Theme.warnInk)
        return Text("\(made) · \(open)")
    }
}
