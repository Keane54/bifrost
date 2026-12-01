// What a text field does with a value the module sends.
package enum FieldValueDecision: Sendable, Equatable {
    case apply, hold, drop
}

// A field owns its text while it's focused, so a round trip through the module can't lose or
// reorder key presses. A value goes in at once when the field isn't focused, waits while an input
// method is composing, and otherwise goes in only when the module had seen the last edit typed
// (valueSeq at least typedSeq, where a missing valueSeq counts as 0). An older value is dropped.
package enum FieldValueRule {
    package static func decide(focused: Bool, composing: Bool, typedSeq: Int, valueSeq: Int?)
        -> FieldValueDecision
    {
        guard focused else { return .apply }
        if composing { return .hold }
        return (valueSeq ?? 0) >= typedSeq ? .apply : .drop
    }
}
