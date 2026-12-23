// The arguments Explain and the module jobs share. What a job gets of them, byte for byte, is in
// JobArgsTests.
import BifrostSessions
import Testing

@Suite("Sealed runs")
struct SealedRunTests {
    @Test func theEventsRunDiffersOnlyInWhatItPrints() throws {
        var events = SealedRun.arguments(.events, model: .opus)
        let at = try #require(events.firstIndex(of: "stream-json"))
        #expect(events[at - 1] == "--output-format" && events[at + 1] == "--verbose")
        events.replaceSubrange(at...(at + 1), with: ["json"])
        #expect(events == SealedRun.arguments(.result, model: .opus))
    }
}
