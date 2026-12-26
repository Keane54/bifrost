import BifrostTestSupport
import Testing

@testable import Heimdall

// What a text field does with a value the module sends while someone may be typing in it.
@Suite("Field value rule")
struct FieldValueRuleTests {
    private struct Row {
        let label: String
        let focused: Bool
        let composing: Bool
        let typedSeq: Int
        let valueSeq: Int?
        let decision: FieldValueDecision
    }

    @Test func eachCaseDecides() {
        let rows = [
            Row(
                label: "unfocused", focused: false, composing: false, typedSeq: 3, valueSeq: 1,
                decision: .apply),
            Row(
                label: "composing", focused: true, composing: true, typedSeq: 3, valueSeq: 3,
                decision: .hold),
            Row(
                label: "seq 3 vs typed 3", focused: true, composing: false, typedSeq: 3,
                valueSeq: 3, decision: .apply),
            Row(
                label: "seq 2 vs typed 3", focused: true, composing: false, typedSeq: 3,
                valueSeq: 2, decision: .drop),
            Row(
                label: "nil vs typed 0", focused: true, composing: false, typedSeq: 0,
                valueSeq: nil, decision: .apply),
            Row(
                label: "nil vs typed 1", focused: true, composing: false, typedSeq: 1,
                valueSeq: nil, decision: .drop),
        ]
        for row in rows {
            let decision = FieldValueRule.decide(
                focused: row.focused, composing: row.composing, typedSeq: row.typedSeq,
                valueSeq: row.valueSeq)
            expectEqual(decision, row.decision, "\(row.label)")
        }
    }
}
