import FilletCore
import Testing

/// Typing in a value field, key by key, as the inspectors do.
@Suite struct ValueEntryTests {
    private static let evaluator = Evaluator.empty

    /// Types `keys` one after the other from an empty field and returns the design's value after each.
    private func type(_ keys: String, into entry: inout ValueEntry, from value: String, in range: ClosedRange<Double>? = 2...40) -> [String] {
        var design = value, seen: [String] = [], text = ""
        for key in keys {
            text.append(key)
            if let new = entry.type(text, as: .length, in: range, using: Self.evaluator) { design = new.source }
            seen.append(design)
        }
        return seen
    }

    @Test func aPartOfAWrongValueIsNeverKept() {
        var entry = ValueEntry(8)
        #expect(type("50", into: &entry, from: "8") == ["5", "8"])  // "5" fits 2 to 40, "50" doesn't
        #expect(entry.problem == "Use 2 to 40 mm")
        entry.finish()
        #expect(entry.text == "50")  // still there to put right, with its reason
        #expect(entry.problem != nil)
        #expect(entry.type("30", as: .length, in: 2...40, using: Self.evaluator) == Expr(30))
        #expect(entry.problem == nil)
    }

    @Test func laterTypingGoesBackToTheLastValueThatHeld() {
        var entry = ValueEntry(8)
        #expect(type("12", into: &entry, from: "8") == ["8", "12"])  // "1" is too small to count
        entry.finish()
        #expect(type("12x", into: &entry, from: "12") == ["12", "12", "12"])
        #expect(type("300", into: &entry, from: "12") == ["3", "30", "12"])
    }

    @Test func anEmptiedFieldShowsItsValueAgain() {
        var entry = ValueEntry(8)
        #expect(entry.type("", as: .length, using: Self.evaluator) == nil)
        #expect(entry.problem == nil)
        entry.finish()
        #expect(entry.text == "8")
    }

    @Test func aLetterSaysWhatTheFieldTakes() {
        var entry = ValueEntry(8)
        #expect(entry.type("8q", as: .length, using: Self.evaluator) == nil)
        #expect(entry.problem != nil)
        #expect(entry.type("wide", as: .length, using: Self.evaluator) == nil)
        #expect(entry.problem == "“wide” isn't one of the parameters. Type a number, or a parameter's name")
    }

    @Test func changesFromElsewhereShowUnlessSomethingIsBeingTyped() {
        var entry = ValueEntry(8)
        entry.follow(10, whileTyping: false)
        #expect(entry.text == "10")
        _ = entry.type("50", as: .length, in: 2...40, using: Self.evaluator)
        entry.follow(20, whileTyping: false)  // undo, say: the wrong text goes too
        #expect(entry.text == "20" && entry.problem == nil)
        _ = entry.type("2", as: .length, in: 2...40, using: Self.evaluator)
        entry.follow(12, whileTyping: true)
        #expect(entry.text == "2")
    }
}
