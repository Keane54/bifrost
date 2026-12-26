// The tests of the notice line. The cases of Speech Recognition (speech-asked, speech-denied)
// have no Swift twin: macOS 26 needs no Speech Recognition permission. The view of the line has
// its tests in the chat window tests (DictationTests, docs/behaviour/dictation.md).
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostDictation

private let micDenied = "Bifrost can't use the microphone. Allow it in System Settings."

private func view(phase: DictationPhase = .off, notice: DictationNotice? = nil) -> DictationView {
    DictationView(phase: phase, notice: notice)
}

private func errorView(_ code: DictationErrorCode) -> DictationView {
    view(notice: .error(code))
}

private func line(_ text: String, settings: Bool = false) -> NoticeLine {
    NoticeLine(text: text, opensSettings: settings)
}

@Suite("notice line")
struct NoticeLineTests {
    @Test(
        "each error gives its friendly text",
        arguments: [
            (DictationErrorCode.micDenied, micDenied, true),
            (
                .micAsked,
                "macOS is asking if Bifrost can use the microphone. Answer it, then hold the key "
                    + "again.", false
            ),
            (
                .noModel,
                "Bifrost can't get an on-device speech model right now. Hold the key to try again "
                    + "later.", false
            ),
            (.failed, "Dictation stopped. Hold the key to try again.", false),
            (.unavailable, "Dictation isn't available in this build of Bifrost.", false),
        ])
    func errorText(code: DictationErrorCode, text: String, settings: Bool) {
        expectEqual(DictationNoticeText.line(errorView(code)), line(text, settings: settings))
    }

    @Test("the message of the helper never shows")
    func noHelperMessage() {
        for code: DictationErrorCode in [.micDenied, .noModel, .failed] {
            expectEqual(
                DictationNoticeText.line(errorView(code))?.text.contains("connection"), false)
        }
    }

    @Test("the other notices give their texts")
    func otherNotices() {
        expectEqual(
            DictationNoticeText.line(view(notice: .vimMode)),
            line("Dictation doesn't work with Claude's vim mode yet."))
        expectEqual(
            DictationNoticeText.line(view(notice: .refused(.noTerminal))),
            line(
                "This chat window isn't connected to its session, so dictation can't start."))
        expectEqual(
            DictationNoticeText.line(view(notice: .language("en-US"))),
            line("Your language has no on-device speech model, so Bifrost uses English."))
        expectEqual(
            DictationNoticeText.line(view(notice: .modelReady)),
            line("The speech model is ready. Hold the key to dictate."))
    }

    @Test("the model download shows whole percent")
    func downloadPercent() {
        let at = { (progress: Double) in
            DictationNoticeText.line(view(phase: .downloading(progress: progress)))
        }
        expectEqual(at(0), line("Getting the speech model ready… 0%"))
        expectEqual(at(0.426)?.text, "Getting the speech model ready… 42%")
        expectEqual(at(0.999)?.text, "Getting the speech model ready… 99%")
        expectEqual(at(1)?.text, "Getting the speech model ready… 100%")
    }

    @Test
    func downloadInPlace() {
        let older = errorView(.failed).notice
        expectEqual(
            DictationNoticeText.line(view(phase: .downloading(progress: 0.5), notice: older))?.text,
            "Getting the speech model ready… 50%")
        #expect(DictationNoticeText.line(view()) == nil)
        #expect(DictationNoticeText.line(view(phase: .listening)) == nil)
        #expect(DictationNoticeText.line(view(phase: .downloaded)) == nil)
    }
}

@Suite("DictationNoticeLine")
struct NoticeButtonTests {
    // The button itself is a test of the notice view. This test keeps the text of the
    // button and the line that asks for it.
    @Test("a denied permission offers Open System Settings")
    func openSettings() {
        expectEqual(DictationNoticeText.openSettings, "Open System Settings")
        expectEqual(DictationNoticeText.line(errorView(.micDenied))?.opensSettings, true)
    }
}

// New tests.
struct DictationNoticeTests {
    // Only the "no" of the user to the microphone has the System Settings button.
    @Test func onlyADeniedMicrophoneOpensSystemSettings() {
        for code in DictationErrorCode.allCases {
            let line = DictationNoticeText.line(errorView(code))
            expectEqual(line?.opensSettings, (code == .micDenied))
        }
        expectEqual(
            DictationErrorCode.allCases.map(\.rawValue).sorted(),
            [
                "failed", "mic-asked", "mic-denied", "no-helper", "no-model",
            ])
    }

    // A progress out of the range gives 0 % or 100 %. A value that is not a number gives 0 %.
    @Test func theDownloadPercentStaysInTheRange() {
        expectEqual(DictationNoticeText.download(-0.5), "Getting the speech model ready… 0%")
        expectEqual(DictationNoticeText.download(1.5), "Getting the speech model ready… 100%")
        expectEqual(DictationNoticeText.download(.nan), "Getting the speech model ready… 0%")
        expectEqual(DictationNoticeText.download(0.57), "Getting the speech model ready… 57%")
        expectEqual(DictationNoticeText.download(0.99999), "Getting the speech model ready… 99%")
    }

    @Test func theTextOfNoNoticeIsNil() {
        #expect(DictationNoticeText.text(nil) == nil)
        expectEqual(DictationNoticeText.text(.error(.failed)), DictationNoticeText.error(.failed))
    }
}
