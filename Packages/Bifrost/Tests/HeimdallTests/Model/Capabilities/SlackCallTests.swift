import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Slack's calls as a module makes them, with their names and args checked against the caps before
// anything runs, read through ModuleCall's parse as the router reads them.

// The args from their JSON, the way a call line carries them.
private func args(_ json: String) throws -> WireValue {
    try JSONDecoder().decode(WireValue.self, from: Data(json.utf8))
}

private func parse(_ name: String, _ json: String) throws -> Result<ModuleCall, CallRefusal> {
    ModuleCall.parse(name: name, args: try args(json), limits: .standard)
}

@Suite("Slack calls")
struct SlackCallTests {
    @Test func eachCallParses() throws {
        let rows: [(String, String, ModuleCall)] = [
            ("slack.channels", "{}", .slack(.channels)),
            (
                "slack.history", #"{"channel":"C0123ABCD"}"#,
                .slack(.history(channel: "C0123ABCD", limit: 30))
            ),
            (
                "slack.history", #"{"channel":"C0123ABCDEFG","limit":50}"#,
                .slack(.history(channel: "C0123ABCDEFG", limit: 50))
            ),
            (
                "slack.history", #"{"channel":"C0123ABCD","limit":1}"#,
                .slack(.history(channel: "C0123ABCD", limit: 1))
            ),
            (
                "slack.thread", #"{"channel":"C0123ABCD","ts":"1733740000.000100"}"#,
                .slack(.thread(channel: "C0123ABCD", ts: "1733740000.000100"))
            ),
            ("slack.user", #"{"id":"U0123ABCD"}"#, .slack(.user(id: "U0123ABCD"))),
            ("slack.user", #"{"id":"W0123ABCD"}"#, .slack(.user(id: "W0123ABCD"))),
            // A direct or a group message's id parses, and is refused as a channel that wasn't
            // chosen.
            (
                "slack.history", #"{"channel":"D0123ABCD"}"#,
                .slack(.history(channel: "D0123ABCD", limit: 30))
            ),
            (
                "slack.thread", #"{"channel":"G0123ABCD","ts":"1733740000.000100"}"#,
                .slack(.thread(channel: "G0123ABCD", ts: "1733740000.000100"))
            ),
        ]
        for (name, json, call) in rows {
            try expectEqual(parse(name, json), .success(call), "\(name) \(json)")
        }
    }

    // The Slack calls take only their own keys, and every id has to be of Slack's own form, so a
    // name, a number or a made-up ts is bad-input before any check that the channel was chosen.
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
            ("slack.history", #"{"channel":"general"}"#),
            ("slack.history", #"{"channel":"0C123ABCD"}"#),
            ("slack.history", #"{"channel":"c0123abcd"}"#),
            ("slack.history", #"{"channel":"C0123"}"#),
            ("slack.history", #"{"channel":"C0123456789ABCDEFGHIJKLMNOPQRSTU"}"#),
            ("slack.history", #"{"channel":"C0123ABCD\u200b"}"#),
            ("slack.history", #"{"channel":5}"#),
            ("slack.history", "{}"),
            ("slack.thread", #"{"channel":"C0123ABCD"}"#),
            ("slack.thread", #"{"channel":"C0123ABCD","ts":"1733740000.0001"}"#),
            ("slack.thread", #"{"channel":"C0123ABCD","ts":"1733740000"}"#),
            ("slack.thread", #"{"channel":"C0123ABCD","ts":1733740000.000100}"#),
            ("slack.thread", #"{"channel":"general","ts":"1733740000.000100"}"#),
            ("slack.thread", #"{"channel":"C0123ABCD","ts":"1733740000.000100","x":1}"#),
            ("slack.user", #"{"id":"C0123ABCD"}"#),
            ("slack.user", #"{"id":"U0123"}"#),
            ("slack.user", #"{"id":"U0123ABCD","name":"user-a"}"#),
            ("slack.user", "{}"),
        ]
        for (name, json) in rows {
            try expectEqual(parse(name, json), .failure(.badInput), "\(name) \(json)")
        }
    }

    // Every Slack call needs slack-read, and only the two that read a channel name one.
    @Test func slackCallsNeedSlackRead() throws {
        for name in ["slack.channels", "slack.history", "slack.thread", "slack.user"] {
            expectEqual(ModuleCall.permission(forName: name), .some(.slackRead), "\(name)")
        }
        let channel = "C0123ABCD"
        let ts = "1733740000.000100"
        let chosen = CallTarget(permission: .slackRead, value: channel, refusal: .channelNotChosen)
        expectEqual(ModuleCall.slack(.history(channel: channel, limit: 30)).target, chosen)
        expectEqual(ModuleCall.slack(.thread(channel: channel, ts: ts)).target, chosen)
        #expect(ModuleCall.slack(.channels).target == nil)
        #expect(ModuleCall.slack(.user(id: "U0123ABCD")).target == nil)
        #expect(try parse("sessions.list", "{}").get().target == nil)
    }
}
