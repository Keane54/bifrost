// The error line and the info icon of Selected Item (docs/behaviour/actions.md, "The Selected Item
// panel"): the texts in order, and which of the two shows them.
import BifrostTestSupport
import Testing

@testable import BifrostSessions

private func texts(
    error: String? = nil, notice: String? = nil, sendFailure: String? = nil
) -> StatusTexts {
    .of(error: error, notice: notice, sendFailure: sendFailure)
}

@Suite("the status texts")
struct StatusTextsTests {
    @Test func noTextGivesNoLineAndNoIcon() {
        expectEqual(texts(), StatusTexts(lines: [], kind: nil))
        expectEqual(
            texts(error: "", notice: "", sendFailure: ""), StatusTexts(lines: [], kind: nil))
    }

    @Test func onlyANoticeIsNoError() {
        expectEqual(texts(notice: "Done."), StatusTexts(lines: ["Done."], kind: .info))
        expectEqual(texts(error: "Bad.").kind, .error)
        expectEqual(
            texts(sendFailure: "No send."), StatusTexts(lines: ["No send."], kind: .error))
    }

    @Test func theLinesAreTheErrorThenTheNoticeThenTheFailedSend() {
        let all = texts(error: "E", notice: "N", sendFailure: "S")
        expectEqual(all, StatusTexts(lines: ["E", "N", "S"], kind: .error))
        expectEqual(all.text, "E\nN\nS")
    }
}
