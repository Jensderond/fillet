import SwiftUI

/// The value fields of a panel, as far as they need the panel's help: the one being typed in is
/// kept in view above the on-screen keyboard, and Done waits for one with something wrong in it.
@MainActor @Observable
final class PanelFields {
    /// The field being typed in, and what is wrong in it: its message needs room too.
    private(set) var focused: UUID?
    private(set) var focusedProblem: String?
    /// What is said under it otherwise.
    private(set) var focusedNote: String?
    /// The field Done found something wrong in. It takes the focus.
    private(set) var wanted: UUID?
    @ObservationIgnored private var problems: [(id: UUID, text: String)] = []

    func focus(_ id: UUID, _ isFocused: Bool, note: String? = nil) {
        if isFocused {
            focused = id
            focusedNote = note
            focusedProblem = problems.first { $0.id == id }?.text
        } else if focused == id {
            focused = nil
            focusedProblem = nil
            focusedNote = nil
        }
        wanted = nil
    }

    /// What is wrong in a field, nil when it's right again (or gone).
    func report(_ id: UUID, _ problem: String?) {
        problems.removeAll { $0.id == id }
        if let problem { problems.append((id, problem)) }
        if focused == id { focusedProblem = problem }
    }

    /// What is said under a field changed.
    func note(_ id: UUID, _ note: String?) {
        if focused == id { focusedNote = note }
    }

    /// Whether every field holds a value. If not, the first wrong one takes the focus and VoiceOver
    /// says what is wrong in it.
    func areRight() -> Bool {
        guard let first = problems.first else { return true }
        wanted = first.id
        AccessibilityNotification.Announcement(first.text).post()
        return false
    }
}

extension EnvironmentValues {
    /// Set by a panel that looks after its fields (`InspectorView`).
    @Entry var panelFields: PanelFields?
}

/// Scrolls so that the value field being typed in shows with its message, also when the on-screen
/// keyboard takes half of the panel. The system does that for the text itself only, which leaves it
/// under the panel's faded edge and its message out of sight.
struct KeepsFieldInView: ViewModifier {
    let fields: PanelFields
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                .task(id: Target(field: fields.focused, problem: fields.focusedProblem ?? fields.focusedNote, height: height)) {
                    guard let field = fields.focused else { return }
                    // Once the keyboard and the message have settled, and after the system's own scroll.
                    try? await Task.sleep(for: .milliseconds(120))
                    guard !Task.isCancelled else { return }
                    withAnimation(Theme.Motion.enter) { proxy.scrollTo(field) }
                }
        }
    }

    private struct Target: Equatable {
        var field: UUID?
        var problem: String?
        var height: CGFloat
    }
}
