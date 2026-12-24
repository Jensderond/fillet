import FilletCore
import SwiftUI

/// How parts stand by themselves and with braces, as bars with a mark where something should just stay up:
/// more says little to someone who has never heard of a section modulus, and less would hide how close it is.
struct StandingMeter: View {
    let parts: [UprightPart]

    /// More than these are in the summary's count.
    private static let most = 3

    var body: some View {
        // With its braces off a step doesn't know how firmly its fins hold a part, only that they do.
        let onFins = parts.filter { $0.outcome == .heldByFins && $0.bare == nil }
        let all = parts.filter { part in !part.isFirm && !onFins.contains(part) }, shown = all.prefix(Self.most)
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            if shown.isEmpty {
                HStack(spacing: Theme.Space.s) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok).accessibilityHidden(true)
                    Text(!onFins.isEmpty ? "\(parts.count > 1 ? "Fins" : "Its fins") should hold it" : parts.count > 1 ? "Every part stands firmly by itself" : "Stands firmly by itself")
                        .font(Theme.body.weight(.semibold)).foregroundStyle(Theme.ink)
                }
            }
            ForEach(shown) { part in
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    if let name = part.name { Text(name).font(Theme.body.weight(.semibold)).foregroundStyle(Theme.ink) }
                    if let bare = part.bare {
                        bar("By itself", bare.hold, bare.risk)
                        bar("With its fins", part.alone.hold, part.alone.risk, firm: "Should hold")
                    } else {
                        bar("By itself", part.alone.hold, part.alone.risk)
                    }
                    if let braced = part.braced { bar("With braces", braced, braced >= Stance.possible ? .none : .possible, firm: "Should hold") }
                }
            }
            if !shown.isEmpty {
                if all.count > shown.count {
                    Text("And \(all.count - shown.count) more like that").font(Theme.body).foregroundStyle(Theme.inkSecondary)
                }
                Text("From the mark on it should just hold. Calculated for PLA without a brim, not tested in a print.")
                    .font(Theme.caption).foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Theme.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.raised))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.hairline))
        .automationFrame("standing-meter")
    }

    /// - Parameter firm: what to say of it when it isn't likely to fall. It is calculated, so nothing for certain.
    private func bar(_ title: String, _ hold: Double, _ risk: Stance.Risk, firm: String = "Should stay upright") -> some View {
        let word = switch risk {
        case .likely: "Likely to tip over"
        case .possible: "May tip over"
        case .none: firm
        }
        // The verdict also goes by the height, so a low part is firm sooner: it ends past the mark all the same.
        let share = risk == .none ? max(Self.share(hold), 0.54) : min(Self.share(hold), 0.46)
        return VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).foregroundStyle(Theme.inkSecondary)
                Spacer(minLength: Theme.Space.s)
                Text(word).fontWeight(.semibold).foregroundStyle(risk == .none ? Theme.ink : Theme.warnInk)
            }
            .font(Theme.caption)
            GeometryReader { area in
                let mark = area.size.width / 2
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.ink.opacity(0.1))
                    Capsule().fill(risk == .none ? Theme.ok : Theme.warn)
                        .frame(width: max(area.size.width * share, area.size.height))
                    Capsule().fill(Theme.ink).frame(width: 2, height: area.size.height + 6).offset(x: mark - 1)
                }
            }
            .frame(height: 8)
            .padding(.vertical, 3)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(word)")
    }

    /// How far a bar reaches: every time twice as firm is a step as long, from a tenth of enough to ten times
    /// that, so the mark is in the middle. What Fillet aims for with braces, three times enough, is three quarters.
    private static func share(_ hold: Double) -> Double { min(max(0.5 + log10(max(hold, 1e-3)) / 2, 0), 1) }
}

