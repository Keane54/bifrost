import BifrostModuleHostCore
import Foundation
import Testing

@testable import Heimdall

// The calls a module can make, with their names and args checked against the caps before
// anything runs.

// The args from their JSON, the way a call line carries them.
private func args(_ json: String) throws -> WireValue {
    try JSONDecoder().decode(WireValue.self, from: Data(json.utf8))
}

private func parse(_ name: String, _ json: String) throws -> Result<ModuleCall, CallRefusal> {
    ModuleCall.parse(name: name, args: try args(json), limits: .standard)
}

private func repeated(_ count: Int, _ unit: String = "a") -> String {
    String(repeating: unit, count: count)
}

@Suite("Module calls")
struct ModuleCallTests {
    @Test func eachCallParses() throws {
        let card = DiscussCard(label: "Finding", text: "Line one\n\tLine two")
        let rows: [(String, String, ModuleCall)] = [
            (
                "discuss.request", #"{"title":"Look at this"}"#,
                .discuss(DiscussRequest(title: "Look at this", cards: []))
            ),
            (
                "discuss.request",
                #"{"title":"Look","cards":[{"label":"Finding","text":"Line one\n\tLine two"}]}"#,
                .discuss(DiscussRequest(title: "Look", cards: [card]))
            ),
            ("slack.channels", "{}", .slackChannels),
            (
                "slack.history", #"{"channel":"C0123ABCD"}"#,
                .slackHistory(channel: "C0123ABCD", limit: 30)
            ),
            (
                "slack.history", #"{"channel":"C0123ABCDEFG","limit":50}"#,
                .slackHistory(channel: "C0123ABCDEFG", limit: 50)
            ),
            (
                "slack.history", #"{"channel":"C0123ABCD","limit":1}"#,
                .slackHistory(channel: "C0123ABCD", limit: 1)
            ),
            (
                "slack.thread", #"{"channel":"C0123ABCD","ts":"1733740000.000100"}"#,
                .slackThread(channel: "C0123ABCD", ts: "1733740000.000100")
            ),
            ("slack.user", #"{"id":"U0123ABCD"}"#, .slackUser(id: "U0123ABCD")),
            ("slack.user", #"{"id":"W0123ABCD"}"#, .slackUser(id: "W0123ABCD")),
        ]
        for (name, json, call) in rows {
            #expect(try parse(name, json) == .success(call), "\(name) \(json)")
        }
    }

    // The Slack calls take only their own keys, and every id has to be of Slack's own form, so a
    // direct message (D), a group message (G) or a made-up ts is bad-input before any check that
    // the channel was chosen.
    @Test func slackCallsParseOnlyTheirKeys() throws {
        let rows: [(String, String)] = [
            ("slack.channels", #"{"channel":"C0123ABCD"}"#),
            ("slack.channels", "[]"),
            ("slack.history", #"{"channel":"C0123ABCD","module":"b"}"#),
            ("slack.history", #"{"channel":"C0123ABCD","limit":0}"#),
            ("slack.history", #"{"channel":"C0123ABCD","limit":51}"#),
            ("slack.history", #"{"channel":"C0123ABCD","limit":2.5}"#),
            ("slack.history", #"{"channel":"C0123ABCD","limit":"10"}"#),
            ("slack.history", #"{"channel":"C0123ABCD","limit":null}"#),
            ("slack.history", #"{"channel":"D0123ABCD"}"#),
            ("slack.history", #"{"channel":"G0123ABCD"}"#),
            ("slack.history", #"{"channel":"c0123abcd"}"#),
            ("slack.history", #"{"channel":"C0123"}"#),
            ("slack.history", #"{"channel":"C0123ABCDEFGHI"}"#),
            ("slack.history", #"{"channel":"C0123ABCD\u200b"}"#),
            ("slack.history", #"{"channel":5}"#),
            ("slack.history", "{}"),
            ("slack.thread", #"{"channel":"C0123ABCD"}"#),
            ("slack.thread", #"{"channel":"C0123ABCD","ts":"1733740000.0001"}"#),
            ("slack.thread", #"{"channel":"C0123ABCD","ts":"1733740000"}"#),
            ("slack.thread", #"{"channel":"C0123ABCD","ts":1733740000.000100}"#),
            ("slack.thread", #"{"channel":"D0123ABCD","ts":"1733740000.000100"}"#),
            ("slack.thread", #"{"channel":"C0123ABCD","ts":"1733740000.000100","x":1}"#),
            ("slack.user", #"{"id":"C0123ABCD"}"#),
            ("slack.user", #"{"id":"U0123"}"#),
            ("slack.user", #"{"id":"U0123ABCD","name":"user-a"}"#),
            ("slack.user", "{}"),
        ]
        for (name, json) in rows {
            #expect(try parse(name, json) == .failure(.badInput), "\(name) \(json)")
        }
    }

    // Every Slack call needs slack-read, and only the two that read a channel name one.
    @Test func slackCallsNeedSlackRead() throws {
        for name in ["slack.channels", "slack.history", "slack.thread", "slack.user"] {
            #expect(ModuleCall.permission(forName: name) == .some(.slackRead), "\(name)")
        }
        let channel = "C0123ABCD"
        let ts = "1733740000.000100"
        #expect(ModuleCall.slackHistory(channel: channel, limit: 30).channel == channel)
        #expect(ModuleCall.slackThread(channel: channel, ts: ts).channel == channel)
        #expect(ModuleCall.slackChannels.channel == nil)
        #expect(ModuleCall.slackUser(id: "U0123ABCD").channel == nil)
        #expect(ModuleCall.bifrostData(.sessions).channel == nil)
    }

    // A key Bifrost doesn't know is refused rather than skipped, as the module of a call only
    // ever comes from the runtime that received it.
    @Test func extraKeysAreRefused() throws {
        let rows: [(String, String)] = [
            ("discuss.request", #"{"title":"Look","module":"b"}"#),
        ]
        for (name, json) in rows {
            #expect(try parse(name, json) == .failure(.badInput), "\(name) \(json)")
        }
    }

    @Test func callNamesMatchExactly() throws {
        let names = [
            "Storage.get", "storage.get ", "storage.GET", "storage.get\u{200B}", "", "claude.job",
            "storage",
        ]
        for name in names {
            #expect(try parse(name, #"{"key":"a"}"#) == .failure(.unknownCall), "\(name)")
            #expect(ModuleCall.permission(forName: name) == nil, "\(name)")
        }
    }

    @Test func eachBadArgIsRefused() throws {
        let nineCards = Array(repeating: #"{"label":"L","text":"T"}"#, count: 9)
            .joined(separator: ",")
        let rows: [(String, String)] = [
            ("discuss.request", #"{"title":"Look","cards":[\#(nineCards)]}"#),
            (
                "discuss.request",
                #"{"title":"Look","cards":[{"label":"\#(repeated(41))","text":"T"}]}"#
            ),
            (
                "discuss.request",
                #"{"title":"Look","cards":[{"label":"L","text":"\#(repeated(4_001))"}]}"#
            ),
            ("discuss.request", #"{"title":"Look","cards":[{"label":"L","text":""}]}"#),
            ("discuss.request", #"{"title":"Look","cards":[{"label":"","text":"T"}]}"#),
            ("discuss.request", #"{"title":"Look","cards":[{"label":"L\nM","text":"T"}]}"#),
            ("discuss.request", #"{"title":"Look","cards":[{"label":"L","text":"T\u200b"}]}"#),
            ("discuss.request", #"{"title":"Look","cards":[{"label":"L","text":"T","x":1}]}"#),
            ("discuss.request", #"{"title":"Look","cards":[{"label":"L"}]}"#),
            ("discuss.request", #"{"title":"Look","cards":["T"]}"#),
            ("discuss.request", #"{"title":"Look","cards":{"label":"L","text":"T"}}"#),
            ("discuss.request", #"{"title":"Look","cards":null}"#),
            ("discuss.request", #"{"title":"\#(repeated(81))"}"#),
            ("discuss.request", #"{"title":"Look\tHere"}"#),
            ("discuss.request", #"{"cards":[]}"#),
        ]
        for (name, json) in rows {
            #expect(try parse(name, json) == .failure(.badInput), "\(name) \(json.prefix(80))")
        }
    }

    // The edges of each cap pass.
    @Test func eachCapItselfFits() throws {
        let eightCards = Array(
            repeating: #"{"label":"\#(repeated(40))","text":"\#(repeated(4_000))"}"#, count: 8
        ).joined(separator: ",")
        let rows: [(String, String)] = [
            ("discuss.request", #"{"title":"\#(repeated(80))","cards":[\#(eightCards)]}"#),
        ]
        for (name, json) in rows {
            #expect(try parse(name, json).map { _ in true } == .success(true), "\(name)")
        }
    }

    // F2: a title, a label or a card's text with a character carrying more than four combining
    // marks is refused, while four pass.
    @Test func aCharacterPiledWithMarksIsRefused() throws {
        let four = "a" + repeated(4, #"\u0316"#)
        let five = "a" + repeated(5, #"\u0316"#)
        let rows: [(String, String)] = [
            ("discuss.request", #"{"title":"\#(five)"}"#),
            ("discuss.request", #"{"title":"Look","cards":[{"label":"\#(five)","text":"T"}]}"#),
            ("discuss.request", #"{"title":"Look","cards":[{"label":"L","text":"\#(five)"}]}"#),
        ]
        for (name, json) in rows {
            #expect(try parse(name, json) == .failure(.badInput), "\(json)")
        }
        let fine = try parse(
            "discuss.request", #"{"title":"\#(four)","cards":[{"label":"\#(four)","text":"T"}]}"#)
        guard case .success(.discuss(let request)) = fine else {
            Issue.record("Four marks were refused: \(fine)")
            return
        }
        #expect(request.title.unicodeScalars.count == 5)
    }

    @Test func theRightPermissionGoesWithEachName() {
        let rows: [(String, ModulePermission?)] = [
            ("storage.get", nil), ("storage.set", nil), ("notify", .notify),
            ("sessions.list", .readSessions), ("usage.get", .readUsage),
            ("serviceStatus.get", .readServiceStatus), ("llm.job", .jobs),
            ("discuss.request", .discuss), ("slack.channels", .slackRead),
            ("slack.history", .slackRead), ("slack.thread", .slackRead),
            ("slack.user", .slackRead),
        ]
        #expect(ModuleCall.Name.allCases.map(\.rawValue) == rows.map { $0.0 })
        for (name, permission) in rows {
            #expect(ModuleCall.permission(forName: name) == .some(permission), "\(name)")
        }
    }

    // The DiscussButton block's cards prop reads the same rule, where a prop that's left out
    // means no cards.
    @Test func cardsLeftOutAreNone() {
        #expect(DiscussRequest.cards(nil, limits: .standard) == [])
        #expect(DiscussRequest.cards(.array([]), limits: .standard) == [])
        #expect(DiscussRequest.cards(.null, limits: .standard) == nil)
        #expect(DiscussRequest.parse(title: nil, cards: nil, limits: .standard) == nil)
        var limits = CallLimits.standard
        limits.discussCards = 1
        let two = WireValue.array(
            Array(
                repeating: .object(["label": .string("L"), "text": .string("T")]), count: 2))
        #expect(DiscussRequest.cards(two, limits: limits) == nil)
        #expect(DiscussRequest.cards(two, limits: .standard)?.count == 2)
    }
}
