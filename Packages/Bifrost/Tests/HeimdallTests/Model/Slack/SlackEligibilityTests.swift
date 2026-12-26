import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import Heimdall

// Which conversations a module may read: a channel whose id starts with C, and that Slack says is
// public. Every conversation here is made up.

// The flags Slack gives a public channel, with some changed, or left out where the change is nil.
private func flags(_ changes: [String: Any?] = [:]) -> [String: Any] {
    var all: [String: Any] = [
        "is_channel": true, "is_group": false, "is_im": false, "is_mpim": false,
        "is_private": false,
    ]
    for (flag, value) in changes { all[flag] = value }
    return all
}

private func object(_ id: String, _ flags: [String: Any]) -> [String: Any] {
    flags.merging(["id": id, "name": "team-chat"]) { $1 }
}

private func body(_ reply: SlackReply) throws -> Data {
    guard case .body(let data) = reply else { throw SlackProblem.badAnswer }
    return data
}

@Suite("Slack eligibility", .testTimeLimit)
struct SlackEligibilityTests {
    // The picker's list and a lookup take the same conversations: only a C id that Slack says is
    // neither private nor a group message, with nothing else that says otherwise. A flag that's
    // missing, null or not a boolean is no proof.
    @Test func onlyAChannelProvenPublicIsTaken() throws {
        let (c, d, g) = ("C0EXAMPLE01", "D0EXAMPLE01", "G0EXAMPLE01")
        let isPrivate: [String: Any?] = ["is_private": true]
        let isGroup: [String: Any?] = ["is_mpim": true, "is_private": true]
        let isDirect: [String: Any] = ["is_im": true, "user": "U0EXAMPLE2"]
        let rows: [(name: String, id: String, flags: [String: Any], taken: Bool)] = [
            ("public", c, flags(), true),
            ("shared through Slack Connect", c, flags(["is_ext_shared": true]), true),
            ("only the two flags", c, ["is_private": false, "is_mpim": false], true),
            ("private", c, flags(isPrivate), false),
            ("an old private one", g, flags(["is_group": true, "is_private": true]), false),
            ("a group message", c, flags(isGroup), false),
            ("an old group message", g, flags(isGroup), false),
            ("a direct message", d, isDirect, false),
            ("a direct message with a C id", c, isDirect, false),
            ("a direct message with no flags", d, [:], false),
            ("a direct message with a public one's flags", d, flags(), false),
            ("a G id with a public one's flags", g, flags(), false),
            ("no flags", c, [:], false),
            ("no is_private", c, flags(["is_private": nil]), false),
            ("no is_mpim", c, flags(["is_mpim": nil]), false),
            ("not private and not a channel", c, flags(["is_channel": false]), false),
            ("not private and a direct message", c, flags(["is_im": true]), false),
            ("not private and a group message", c, flags(["is_mpim": true]), false),
            ("a null is_private", c, flags(["is_private": NSNull()]), false),
            ("is_private as text", c, flags(["is_private": "false"]), false),
        ]
        for row in rows {
            let object = object(row.id, row.flags)
            let expected = row.taken ? SlackChannel(id: row.id, name: "team-chat") : nil
            let listed = try SlackReads.channels(body(SlackFixtures.list([object]))).get()
            expectEqual(listed.channels, [expected].compactMap(\.self), "\(row.name)")
            let found = try SlackReads.channel(body(SlackFixtures.info(object))).get().channel
            expectEqual(found, expected, "\(row.name)")
        }
    }

    // C is the only letter a module may read, of every one the wire takes. Letting another in is a
    // decision about what modules can read, so it has to change this test too.
    @Test func onlyACIdMayBeRead() {
        let longest = String(repeating: "A", count: 30)
        for letter in "ABCDEFGHIJKLMNOPQRSTUVWXYZ" {
            for id in ["\(letter)0EXAMPLE01", "\(letter)\(longest)"] {
                expectEqual(SlackEligibility.mayRead(id), (letter == "C"), "\(id)")
            }
        }
        for id in ["C0EX", "c0example01", "C\(longest)A", "C0EXAMPLE01 ", "C0123ABC\u{212A}", ""] {
            #expect(!SlackEligibility.mayRead(id), "\(id)")
        }
    }

    // The words for one channel read as one.
    @Test func theLineForOneChannelIsSingular() {
        expectEqual(
            SlackReader.unprovenLine(1),
            "Slack: left 1 channel out of the list, as Slack didn't say if it's public.")
    }

    // A list with channels left out because Slack didn't send is_private or is_mpim says how many
    // on one line, with no name or id. One that's private, or isn't a channel, isn't counted.
    @Test func aListSaysHowManyHadNoFlags() async throws {
        let private1 = object("C0EXAMPLE03", ["is_private": true])
        let lists: [(channels: [[String: Any]], next: String)] = [
            (
                [
                    object("C0EXAMPLE01", flags()), object("C0EXAMPLE02", [:]), private1,
                    object("D0EXAMPLE01", [:]),
                ], "bmV4dA=="
            ),
            ([object("C0EXAMPLE04", flags(["is_mpim": nil]))], ""),
        ]
        let clock = ManualClock()
        let web = FakeSlackWeb(clock: clock)
        for list in lists {
            web.answer(.conversationsList, SlackFixtures.list(list.channels, next: list.next))
        }
        web.always(.conversationsList, SlackFixtures.list([object("C0EXAMPLE01", flags())]))
        let lines = Recorder<String>()
        let reader = SlackReader(
            tokens: FakeTokens(), web: web, clock: clock,
            now: { Date(timeIntervalSince1970: 1_800_000_000) }, log: { lines.record($0) })
        let general = SlackChannel(id: "C0EXAMPLE01", name: "team-chat")
        clock.advance(by: .seconds(1))
        let seen = ReaderMark(stops: 0, leaves: 0, connections: 0)
        let reading = Task { await reader.publicChannels(seen: seen) }
        #expect(await waitUntil { web.calls(.conversationsList).count == 1 })
        clock.advance(by: .seconds(3))
        await expectEqual(ended(reading), .success([general]))
        expectEqual(
            lines.values,
            [
                "Slack: left 2 channels out of the list, as Slack didn't say if they're public."
            ])
        // A list with nothing left out for that says nothing.
        clock.advance(by: .seconds(600))
        await expectEqual(reader.publicChannels(seen: seen), .success([general]))
        expectEqual(lines.values.count, 1)
        await reader.stop()
    }
}
