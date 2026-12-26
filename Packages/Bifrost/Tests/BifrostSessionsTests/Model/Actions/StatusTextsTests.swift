// The texts of the status icon of the Selected Item panel (docs/behaviour/actions.md, "The
// Selected Item panel"): the lines in order, and the kind of the icon.
import BifrostTestSupport
import Testing

@testable import BifrostSessions

private func texts(
    error: String? = nil, notice: String? = nil, sendLine: String? = nil, sendFailed: Bool = false
) -> StatusTexts {
    StatusTexts.of(error: error, notice: notice, sendLine: sendLine, sendFailed: sendFailed)
}

@Suite("the status texts")
struct StatusTextsTests {
    @Test func noTextGivesNoLineAndNoIcon() {
        expectEqual(texts(), StatusTexts(lines: [], kind: nil))
    }

    @Test func aNoticeGivesTheInfoIcon() {
        expectEqual(texts(notice: "Done."), StatusTexts(lines: ["Done."], kind: .info))
    }

    @Test func aSendLineThatIsNotAFailureGivesTheInfoIcon() {
        expectEqual(texts(sendLine: "Sending..."), StatusTexts(lines: ["Sending..."], kind: .info))
    }

    @Test func anErrorOfTheActionsGivesTheErrorIcon() {
        expectEqual(texts(error: "Bad.").kind, .error)
    }

    @Test func aFailedSendGivesTheErrorIcon() {
        expectEqual(
            texts(sendLine: "No send.", sendFailed: true),
            StatusTexts(lines: ["No send."], kind: .error))
        // A failure with no line is not an error.
        expectEqual(texts(notice: "N", sendFailed: true).kind, .info)
    }

    @Test func theLinesAreTheErrorThenTheNoticeThenTheSendLine() {
        let all = texts(error: "E", notice: "N", sendLine: "S")
        expectEqual(all, StatusTexts(lines: ["E", "N", "S"], kind: .error))
        expectEqual(all.text, "E\nN\nS")
    }

    @Test func anEmptyTextIsNoLine() {
        expectEqual(texts(error: "", notice: "", sendLine: ""), StatusTexts(lines: [], kind: nil))
        #expect(texts(error: "", sendLine: "", sendFailed: true).kind == nil)
    }
}
