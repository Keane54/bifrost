import BifrostFoundation
import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Reading Slack's messages, channels and users, from the shapes in SlackFixtures.
@Suite("Slack messages")
struct SlackMessageTests {
    private func read(_ reply: SlackReply) throws -> SlackReads.Page {
        guard case .body(let data) = reply else { throw SlackProblem.badAnswer }
        return try SlackReads.page(data).get()
    }

    // A mention's id can be as long as any other of Slack's, so its name can be read too.
    @Test func aMentionsIDCanBeLong() {
        let long = "U" + String(repeating: "A", count: 30)
        let message = SlackMessage(
            ts: SlackFixtures.ts(5), user: nil, text: "Ask <@\(long)|sam> or <@\(long)A>.",
            threadTs: nil, replies: 0, edited: false)
        expectEqual(message.users, [long])
    }

    // An ordinary message keeps its ts, user, text, thread, replies and edit, and goes to a
    // module with exactly those keys.
    @Test func anOrdinaryMessageReadsWithEveryKey() throws {
        let parent = SlackFixtures.message(
            5, text: "Parent <@U0EXAMPLE3>", replies: 2, edited: true)
        let reply = SlackFixtures.message(6, thread: SlackFixtures.ts(5))
        let page = try read(SlackFixtures.page([parent, reply], more: "bmV4dF90czox"))
        #expect(page.hasMore && page.cursor == "bmV4dF90czox")
        expectEqual(
            page.messages,
            [
                SlackMessage(
                    ts: SlackFixtures.ts(5), user: SlackFixtures.author,
                    text: "Parent <@U0EXAMPLE3>", threadTs: SlackFixtures.ts(5), replies: 2,
                    edited: true),
                SlackMessage(
                    ts: SlackFixtures.ts(6), user: SlackFixtures.author,
                    text: "Message 6 in the channel.", threadTs: SlackFixtures.ts(5), replies: 0,
                    edited: false),
            ])
        expectEqual(page.messages[0].users, [SlackFixtures.author, "U0EXAMPLE3"])
        expectEqual(
            page.messages[1].wire,
            .object([
                "edited": .bool(false), "replies": .number(0),
                "text": .string("Message 6 in the channel."),
                "threadTs": .string(SlackFixtures.ts(5)), "ts": .string(SlackFixtures.ts(6)),
                "user": .string(SlackFixtures.author),
            ]))
        let last = try read(SlackFixtures.page([reply]))
        #expect(!last.hasMore && last.cursor == nil)
    }

    // Joins, leaves, topic, purpose, name and pin messages aren't anyone's, so they're left out;
    // a bot's message and a reply sent to the channel too stay.
    @Test func joinsAndTopicChangesAreLeftOut() throws {
        let left = [
            "channel_join", "channel_leave", "channel_topic", "channel_purpose", "channel_name",
            "pinned_item", "unpinned_item",
        ]
        var objects = left.enumerated().map {
            SlackFixtures.message($0.offset, subtype: $0.element)
        }
        var bot = SlackFixtures.message(20, subtype: "bot_message")
        bot["user"] = nil
        bot["bot_id"] = "B0EXAMPLE1"
        objects += [bot, SlackFixtures.message(21, subtype: "thread_broadcast")]
        var odd = SlackFixtures.message(30)
        odd["ts"] = "not a ts"
        let page = try read(SlackFixtures.page(objects + [odd]))
        expectEqual(page.messages.map(\.ts), [SlackFixtures.ts(20), SlackFixtures.ts(21)])
        #expect(page.messages[0].user == nil)
        // The page still knows how far it reached, the messages it left out included, but only
        // by a ts of Slack's form (Task 5 review, Important 1).
        expectEqual(page.stamps, (Array(0..<7) + [20, 21]).map(SlackFixtures.ts))
    }

    // A text longer than 4,000 UTF-16 units is cut to 4,000 with "…" at the end, never in the
    // middle of a character, and a character that could change how it reads goes, though tabs
    // and line breaks stay.
    @Test func aLongMessageIsCut() throws {
        let long = String(repeating: "a", count: 3_998) + "\u{1F600}\u{1F600}" + "tail"
        let page = try read(SlackFixtures.page([SlackFixtures.message(1, text: long)]))
        let text = try #require(page.messages.first?.text)
        #expect(text.utf16.count <= SlackMessage.textUnits)
        expectEqual(text, String(repeating: "a", count: 3_998) + "\u{2026}")
        let fits = String(repeating: "b", count: 4_000)
        expectEqual(SlackMessage.clean(fits), fits)
        expectEqual(SlackMessage.clean("one\u{202E}\ttwo\nthree\u{200B}"), "one\ttwo\nthree")
    }

    // Anything not in Slack's shapes is dropped rather than passed on: a ts, user or thread of the
    // wrong form, or a reply count that isn't a whole number.
    @Test func whatIsntSlacksIsDropped() throws {
        var badTS = SlackFixtures.message(1)
        badTS["ts"] = "1800000001"
        var odd = SlackFixtures.message(2, replies: 1)
        odd["user"] = "D0EXAMPLE1"
        odd["thread_ts"] = "../x"
        odd["reply_count"] = 2.5
        let page = try read(SlackFixtures.page([badTS, odd]))
        expectEqual(
            page.messages,
            [
                SlackMessage(
                    ts: SlackFixtures.ts(2), user: nil, text: "Message 2 in the channel.",
                    threadTs: nil, replies: 0, edited: false)
            ])
        expectEqual(SlackReads.page(Data("{\"ok\":true}".utf8)), .failure(.badAnswer))
        expectEqual(
            SlackReads.page(SlackFixtures.error("channel_not_found")),
            .failure(.slack("channel_not_found")))
        expectEqual(
            SlackReads.page(SlackFixtures.error("Not <a> code")), .failure(.slack("unknown")))
    }

    // A page's wire has the messages, the time and pending, with null before any read.
    @Test func aPageGoesOutWithEveryKey() {
        let message = SlackMessage(
            ts: SlackFixtures.ts(1), user: nil, text: "x", threadTs: nil, replies: 0, edited: false)
        expectEqual(
            SlackPage(messages: [message], fetchedAt: nil, pending: true).wire,
            .object([
                "fetchedAt": .null, "messages": .array([message.wire]), "pending": .bool(true),
            ]))
        expectEqual(
            SlackPage(messages: [], fetchedAt: 1_800_000_000_000, pending: false).wire,
            .object([
                "fetchedAt": .number(1_800_000_000_000), "messages": .array([]),
                "pending": .bool(false),
            ]))
    }

    // Only a public channel with a C id comes through, with its name cleaned.
    @Test func onlyPublicChannelsAreRead() throws {
        let channels = [
            SlackFixtures.channelObject(SlackFixtures.channel, name: "general\u{202E}"),
            SlackFixtures.channelObject("C0EXAMPLE03", name: "secret", isPrivate: true),
            SlackFixtures.channelObject("C0EXAMPLE04", name: "mpim", flag: "is_mpim"),
            SlackFixtures.channelObject("C0EXAMPLE05", name: "im", flag: "is_im"),
            SlackFixtures.channelObject("C0EXAMPLE06", name: "group", flag: "is_group"),
            SlackFixtures.channelObject("D0EXAMPLE01", name: "direct"),
            SlackFixtures.channelObject("G0EXAMPLE01", name: "old-group"),
        ]
        guard case .body(let data) = SlackFixtures.list(channels, next: "dGVhbTpD") else {
            throw SlackProblem.badAnswer
        }
        let read = try SlackReads.channels(data).get()
        expectEqual(read.channels, [SlackChannel(id: SlackFixtures.channel, name: "general")])
        expectEqual(read.cursor, "dGVhbTpD")
    }

    // A user's name is the display name, else the real name, else the user name.
    @Test func aUsersNameIsTheDisplayNameFirst() throws {
        func name(_ reply: SlackReply) throws -> String? {
            guard case .body(let data) = reply else { throw SlackProblem.badAnswer }
            return try SlackReads.userName(data).get()
        }
        let id = SlackFixtures.author
        try expectEqual(name(SlackFixtures.user(id, display: "user-a", real: "User A")), "user-a")
        try expectEqual(name(SlackFixtures.user(id, display: " ", real: "User A")), "User A")
        try expectEqual(name(SlackFixtures.user(id, display: "", name: "user.a")), "user.a")
    }

    // A message and a channel read back from the shape a module gets them in are the same
    // message and channel, which is how a sample file gives them.
    @Test func aMessageAndAChannelReadBackFromTheirWire() {
        let message = SlackMessage(
            ts: SlackFixtures.ts(5), user: nil, text: "Hi", threadTs: SlackFixtures.ts(4),
            replies: 3, edited: true)
        expectEqual(SlackMessage(wire: message.wire), message)
        let channel = SlackChannel(id: SlackFixtures.channel, name: "general")
        expectEqual(SlackChannel(wire: channel.wire), channel)
        let named = WireValue.object(["id": .string("general"), "name": .string("a")])
        #expect(SlackChannel(wire: named) == nil)
    }

    // R3: a page is cut to fit the host's line. A channel's keeps its newest messages, and a
    // thread's keeps its parent and then its newest replies, oldest first, and either fits.
    @Test func aPageIsCutToFitTheLine() throws {
        let text = String(repeating: "\u{20AC}", count: SlackMessage.textUnits)
        func message(_ n: Int, thread: Int? = nil) -> SlackMessage {
            SlackMessage(
                ts: SlackFixtures.ts(n), user: SlackFixtures.author, text: text,
                threadTs: thread.map(SlackFixtures.ts), replies: 0, edited: false)
        }
        func kept(_ value: WireValue) -> [String] {
            guard case .object(let page) = value, case .array(let messages)? = page["messages"]
            else { return [] }
            return messages.compactMap { item in
                guard case .object(let fields) = item, case .string(let ts)? = fields["ts"] else {
                    return nil
                }
                return ts
            }
        }
        let newest = (0..<50).map { message(60 - $0) }
        let channel = SlackPage(messages: newest, fetchedAt: 1, pending: true).fitted()
        let fromChannel = kept(channel)
        #expect(!fromChannel.isEmpty && fromChannel.count < 50)
        expectEqual(fromChannel, newest.prefix(fromChannel.count).map(\.ts))
        #expect(try JSONFile.encode(channel, form: .compact).count <= SlackPage.answerBytes)

        let replies = (1...50).map { message($0, thread: 0) }
        let whole = SlackPage(
            messages: [message(0, thread: 0)] + replies, fetchedAt: 1, pending: false)
        let thread = whole.fitted(thread: true)
        let fromThread = kept(thread)
        expectEqual(fromThread.first, SlackFixtures.ts(0))
        #expect(fromThread.count > 1 && fromThread.count < 51)
        expectEqual(Array(fromThread.dropFirst()), replies.suffix(fromThread.count - 1).map(\.ts))
        #expect(try JSONFile.encode(thread, form: .compact).count <= SlackPage.answerBytes)

        // A short page goes out whole.
        let short = SlackPage(messages: Array(newest.prefix(2)), fetchedAt: nil, pending: false)
        expectEqual(short.fitted(), short.wire)
        expectEqual(short.fitted(thread: true), short.wire)
    }
}
