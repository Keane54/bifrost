import BifrostSessions
import BifrostTestSupport
import Testing

@testable import BifrostWindows

// What happens in the small Bifrost of Settings (docs/behaviour/settings.md, "The small Bifrost").
@Suite("preview sessions")
struct PreviewSessionsTests {
    private func groups(_ sessions: PreviewSessions) -> [SessionGroup: Int] {
        Dictionary(grouping: sessions.rows, by: \.group).mapValues(\.count)
    }

    // It can go on for hours without a group getting empty.
    @Test func afterEachRoundThereIsAsMuchOfEverything() {
        var sessions = PreviewSessions(now: 0)
        let (names, before) = (Set(sessions.rows.map(\.name)), groups(sessions))
        for round in 1...40 {
            for step in 1...5 {
                let last = sessions.rows
                sessions.next(now: (round * 5 + step) * 2_600)
                #expect(sessions.rows != last, "step \(step) of round \(round)")
                expectEqual(Set(sessions.rows.map(\.name)), names)
                // Its chat shows it at work.
                let open = sessions.rows.first { $0.name == PreviewSessions.open }
                expectEqual(open?.group, .working)
            }
            expectEqual(groups(sessions), before, "round \(round)")
        }
    }

    @Test func aQuestionComesInAndOneInTheMiddleIsAnswered() {
        var sessions = PreviewSessions(now: 0)
        func waiting() -> [String] {
            sessions.rows.filter { $0.group == .attention }.longestWaitFirst.map(\.name)
        }
        let before = waiting()
        sessions.next(now: 1_000)
        expectEqual(waiting().dropLast(), before[...])
        let asked = waiting()
        sessions.next(now: 2_000)
        expectEqual(waiting(), [asked[0]] + asked[2...])
    }
}
