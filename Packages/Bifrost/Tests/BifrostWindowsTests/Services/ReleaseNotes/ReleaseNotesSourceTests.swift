// The source of the release notes (docs/behaviour/updates.md, "Release notes"). Safety: the
// fetcher is a fake that gives bytes, so no test reaches the network. The clock is a manual
// clock.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostWindows

// Gives the bytes that the test sets, and counts the requests. A gate holds an answer until the
// test lets it go.
private final class FakeFetcher: ReleasesFetcher {
    private let state = Mutex<(answer: Data?, count: Int)>((nil, 0))
    let gate: TestGate?

    init(answer: Data?, gate: TestGate? = nil) {
        state.withLock { $0.answer = answer }
        self.gate = gate
    }

    var requests: Int { state.withLock { $0.count } }
    func setAnswer(_ data: Data?) { state.withLock { $0.answer = data } }

    func fetch() async -> Data? {
        state.withLock { $0.count += 1 }
        await gate?.pass()
        return state.withLock { $0.answer }
    }
}

private func command(_ runner: FakeRunner) -> GHCommand {
    GHCommand(path: "gh", environment: [:], folder: URL(filePath: "/tmp"), runner: runner)
}

private let twoReleases = releasesAnswer(
    releaseJSON(tag: "v1.1.0", body: "New things."), releaseJSON(tag: "v1.0.0"))

@MainActor
@Suite("release notes source", .testTimeLimit)
struct ReleaseNotesSourceTests {
    private func source(
        _ fetcher: FakeFetcher, _ clock: ManualClock = ManualClock()
    ) -> ReleaseNotesSource {
        ReleaseNotesSource(fetcher: fetcher, releasesPage: releasesPage, clock: clock)
    }

    @Test func theLimitsAreTenMinutesTenSecondsAndTwoMegabytes() {
        expectEqual(ReleaseNotesSource.cache, .seconds(600))
        expectEqual(ReleaseNotesSource.timeout, .seconds(10))
        expectEqual(ReleaseNotesSource.maxBytes, 2_000_000)
    }

    // gh is asked only when the request with no login gives no list, and then once.
    @Test func ghIsAskedOnlyWhenTheFirstReadGivesNoList() async {
        let answer = String(decoding: twoReleases, as: UTF8.self)
        let gh = FakeRunner { _ in ExecResult(.exited(0), stdout: answer) }
        for first in [nil, Data("<html>".utf8)] {
            let source = source(FakeFetcher(answer: first))
            source.readThroughGH { command(gh) }
            await expectEqual(source.list()?.count, 2)
        }
        expectEqual(gh.commands.count, 2)
        let source = source(FakeFetcher(answer: releasesAnswer(releaseJSON(tag: "v3.0.0"))))
        source.readThroughGH { command(gh) }
        await expectEqual(source.list()?.map(\.version.description), ["3.0.0"])
        expectEqual(gh.commands.count, 2)
    }

    // What gh gives goes through the same parser, which drops a page of another address.
    @Test func anAnswerOfGHGetsTheSameChecks() async {
        let other = "https://example.invalid/releases/tag/v9.0.0"
        let answer = String(
            decoding: releasesAnswer(releaseJSON(tag: "v9.0.0", page: other)), as: UTF8.self)
        let source = source(FakeFetcher(answer: nil))
        source.readThroughGH { command(FakeRunner { _ in ExecResult(.exited(0), stdout: answer) }) }
        await expectEqual(source.list(), [])
        let another = self.source(FakeFetcher(answer: nil))
        another.readThroughGH {
            command(FakeRunner { _ in ExecResult(.exited(0), stdout: #"{"message":"x"}"#) })
        }
        #expect(await another.list() == nil)
    }

    @Test func aGoodAnswerGivesTheReleases() async {
        let fetcher = FakeFetcher(answer: twoReleases)
        let releases = await source(fetcher).list()
        expectEqual(releases?.map(\.version.description), ["1.1.0", "1.0.0"])
        expectEqual(releases?.first?.summary, "New things.")
    }

    // A failed load is not cached, so a call that does not join the running load would make a
    // second request. One request for two calls proves that they share the load.
    @Test func twoOpensShareOneLoad() async {
        let gate = TestGate()
        defer { gate.openAll() }
        let fetcher = FakeFetcher(answer: nil, gate: gate)
        let source = source(fetcher)
        let first = Task { await source.list() }
        await gate.waitUntilHolding()
        // The second call starts while the first load waits at the gate.
        let second = Task { await source.list() }
        for _ in 0..<20 { await Task.yield() }
        gate.open()
        #expect(await first.value == nil)
        #expect(await second.value == nil)
        expectEqual(fetcher.requests, 1)
    }

    @Test func theCacheLastsTenMinutes() async {
        let clock = ManualClock()
        let fetcher = FakeFetcher(answer: twoReleases)
        let source = source(fetcher, clock)
        _ = await source.list()
        clock.advance(by: .seconds(599))
        _ = await source.list()
        expectEqual(fetcher.requests, 1)
        clock.advance(by: .seconds(1))
        _ = await source.list()
        expectEqual(fetcher.requests, 2)
    }

    @Test func aFailedLoadIsNotKeptInTheCache() async {
        let fetcher = FakeFetcher(answer: nil)
        let source = source(fetcher)
        #expect(await source.list() == nil)
        fetcher.setAnswer(twoReleases)
        await expectEqual(source.list()?.count, 2)
        expectEqual(fetcher.requests, 2)
    }

    @Test func onlyAKnownReleasePageOpens() async {
        let clock = ManualClock()
        let fetcher = FakeFetcher(answer: twoReleases)
        let source = source(fetcher, clock)
        // The Releases page opens at any time. A release page needs an answer first.
        expectEqual(source.page(of: nil), releasesPage)
        #expect(source.page(of: version("1.1.0")) == nil)
        _ = await source.list()
        expectEqual(source.page(of: version("1.1.0"))?.absoluteString, releasePage("v1.1.0"))
        expectEqual(source.page(of: version("1.0.0"))?.absoluteString, releasePage("v1.0.0"))
        #expect(source.page(of: version("9.9.9")) == nil)
        // The page of the last good answer stays after the cache time and after a failed load.
        clock.advance(by: .seconds(601))
        fetcher.setAnswer(nil)
        #expect(await source.list() == nil)
        expectEqual(source.page(of: version("1.1.0"))?.absoluteString, releasePage("v1.1.0"))
    }

    @Test func aReleaseOfAnotherAddressNeverOpens() async {
        let other = "https://example.invalid/releases/tag/v9.0.0"
        let data = releasesAnswer(
            releaseJSON(tag: "v1.0.0"), releaseJSON(tag: "v9.0.0", page: other))
        let source = source(FakeFetcher(answer: data))
        let releases = await source.list()
        expectEqual(releases?.map(\.version.description), ["1.0.0"])
        #expect(source.page(of: version("9.0.0")) == nil)
    }

    @Test func anAnswerThatIsNotAListCouldNotLoad() async {
        #expect(await source(FakeFetcher(answer: Data(#"{"message":"x"}"#.utf8))).list() == nil)
        #expect(await source(FakeFetcher(answer: Data("<html>".utf8))).list() == nil)
        #expect(await source(FakeFetcher(answer: nil)).list() == nil)
    }

    @Test func anAnswerOverTwoMegabytesCouldNotLoad() async {
        let big = Data(repeating: UInt8(ascii: " "), count: ReleaseNotesSource.maxBytes + 1)
        #expect(await source(FakeFetcher(answer: big)).list() == nil)
        // The same size with the bytes of a list stays under the limit, so it loads.
        let atLimit = twoReleases + Data(repeating: UInt8(ascii: " "), count: 1000)
        await expectEqual(source(FakeFetcher(answer: atLimit)).list()?.count, 2)
    }
}
