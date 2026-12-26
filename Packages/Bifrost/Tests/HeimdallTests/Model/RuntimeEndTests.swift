import BifrostFoundation
import BifrostTestSupport
import Testing

@testable import Heimdall

@Suite("Runtime end")
struct RuntimeEndTests {
    // A crash, the memory cap and a hang each say in the log how the module ended, as the notice
    // only says that it did. Memory is in whole MB, rounded down.
    @Test func crashMemoryAndHangEachHaveALine() {
        let cases: [(RuntimeEnd, String)] = [
            (.crashed(.exited(1)), "Stopped unexpectedly with exit code 1."),
            (.crashed(.signalled(11)), "Stopped unexpectedly with signal 11."),
            (.overMemory(300_000_000), "Stopped because it used 286 MB of memory."),
            (.hung, "Stopped because the module was not responding."),
        ]
        for (end, line) in cases { expectEqual(end.logLine, line, "\(end)") }
    }
}
