// The parts of the real speech engine that need no speech model and no microphone.
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostDictation

@Suite("analyzer engine", .testTimeLimit)
struct AnalyzerEngineTests {
    private struct Lost: Error {}

    // A recognition that fails keeps the words that could still change. They're on the screen, so
    // a shorter text would delete them.
    @Test func aRecognitionThatFailsKeepsTheWordsSoFar() async {
        let parts = AsyncThrowingStream<(text: String, isFinal: Bool), any Error> { input in
            input.yield(("Hello ", true))
            input.yield(("wor", false))
            input.finish(throwing: Lost())
        }
        var shown: [String] = []
        let result = await readText(parts) { final, volatile in shown.append(final + volatile) }
        expectEqual(shown, ["Hello ", "Hello wor"])
        expectEqual(result.text, "Hello wor")
        #expect(result.failed)
    }

    @Test func aRecognitionThatEndsGivesItsFinalText() async {
        let parts = AsyncThrowingStream<(text: String, isFinal: Bool), any Error> { input in
            input.yield(("Hello wor", false))
            input.yield(("Hello world.", true))
            input.finish()
        }
        let result = await readText(parts) { _, _ in }
        expectEqual(result.text, "Hello world.")
        #expect(!result.failed)
    }

    // The language comes from the user's settings, not from the texts that the app has.
    @Test func theLanguageIsTheFirstOneOfTheSettings() {
        expectEqual(AnalyzerEngine.systemLanguage(["de-DE", "en-GB"]).identifier(.bcp47), "de-DE")
        expectEqual(AnalyzerEngine.systemLanguage([]), .current)
    }
}
