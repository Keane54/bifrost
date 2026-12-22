import BifrostTestSupport
import Testing

// The signal the tests wait on (Waiting.swift).

@Suite("Test signal", .testTimeLimit)
struct TestSignalTests {
    // Every wait hears the one send, however many wait at once. The waits run in tasks of their
    // own, so one that never ended would fail the test rather than hang it.
    @Test func everyWaitHearsTheSend() async {
        let (signal, heard) = (TestSignal(), Recorder<Bool>())
        for _ in 0..<3 {
            Task.immediate { heard.record(await signal.value(within: testWaitLimit)) }
        }
        #expect(heard.values.isEmpty)
        signal.send()
        #expect(await waitUntil { heard.values == [true, true, true] })
        #expect(await signal.value(within: .zero))
    }
}
