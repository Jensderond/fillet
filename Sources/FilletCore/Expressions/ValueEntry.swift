import Foundation

/// A value being typed in a field: what the field shows, what the design gets, and what is wrong
/// with the text when it can't be a value.
///
/// The design follows the typing, so the "5" on the way to "50" is its value for a moment. When the
/// text turns into something the field doesn't take, the design goes back to the value from before
/// the typing: it never keeps a part of what was typed. The text stays, with the reason, until it is
/// put right.
public struct ValueEntry: Hashable, Sendable {
    public private(set) var text: String
    /// Why the text isn't a value the field takes; nil when it is one, or when the field is empty.
    public private(set) var problem: String?
    /// The value from before the typing.
    private var settled: Expr
    /// The value the design has from this field.
    private var given: Expr

    public init(_ value: Expr) {
        text = value.source
        settled = value
        given = value
    }

    /// The text changed. Returns what the design's value becomes, nil when that stays as it is.
    public mutating func type(_ text: String, as kind: QuantityKind, in range: ClosedRange<Double>? = nil, using evaluator: Evaluator) -> Expr? {
        self.text = text
        let typed = Expr(stringLiteral: text.trimmingCharacters(in: .whitespaces))
        problem = typed.source.isEmpty ? nil : Self.problem(with: typed, as: kind, in: range, using: evaluator)
        let value = problem == nil && !typed.source.isEmpty ? typed : settled
        guard value != given else { return nil }
        given = value
        return value
    }

    /// The typing is done: Return, or another field. A value that holds is the one later typing goes
    /// back to; a field left empty shows its value again; a wrong one keeps its text and reason.
    public mutating func finish() {
        if text.allSatisfy(\.isWhitespace) { text = given.source }
        if problem == nil { settled = given }
    }

    /// The design's value changed. Shown unless it is what was just typed, or something is being
    /// typed right now.
    public mutating func follow(_ value: Expr, whileTyping: Bool) {
        guard value != given else { return }
        given = value
        settled = value
        guard !whileTyping else { return }
        text = value.source
        problem = nil
    }

    private static func problem(with typed: Expr, as kind: QuantityKind, in range: ClosedRange<Double>?, using evaluator: Evaluator) -> String? {
        do {
            let value = try evaluator.evaluate(typed, as: kind)
            guard let range, !range.contains(value) else { return nil }
            func number(_ v: Double) -> String { Expr(v).source }
            let unit = switch kind { case .length: " mm"; case .angle: "°"; case .scalar: "" }
            return "Use \(number(range.lowerBound)) to \(number(range.upperBound))\(unit)"
        } catch {
            // Met by typing a letter by accident as well as by a name with a typo.
            guard error.message.hasPrefix("Unknown parameter") else { return error.message }
            let name = error.message.split(separator: "'").dropFirst().first.map { "“\($0)” isn't one of the parameters. " } ?? ""
            return "\(name)Type a number, or a parameter's name"
        }
    }
}
