import BifrostModuleHostCore
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// A dev module's sample-data.json read into the answers sample mode gives. Each file is JSON
// text, as an author writes it.

private func parse(_ text: String, limits: CallLimits = .standard)
    -> Result<SampleData, SampleRefusal>
{
    SampleData.parse(Data(text.utf8), limits: limits)
}

// A file of version 1 with these calls and nothing else.
private func calls(_ calls: String) -> String {
    #"{"version":1,"calls":{\#(calls)}}"#
}

private let fullFile = #"""
    {"version": 1,
     "storage": {"count": 3, "draft": {"title": "Ideas", "tags": ["a", "b"]}, "gone": null},
     "calls": {
       "sessions.list": [
         {"branch": "main", "folder": "/tmp/site", "name": "Fix the page", "state": "working"},
         {"branch": null, "folder": "/tmp/notes", "name": "Notes", "state": "needs-you"}
       ],
       "usage.get": {
         "fiveHour": {"resetsAt": 1765112400000, "usedPercent": 42},
         "sevenDay": null, "source": "account", "updatedAt": 1765101600000
       },
       "serviceStatus.get": [
         {"checkedAt": 1765101600000, "id": "api", "level": "minor", "name": "API",
          "since": null,
          "incidents": [{"impact": "minor", "name": "Slow", "startedAt": null,
                         "status": "investigating"}]}
       ],
       "llm.job": {"text": "A sample answer.", "json": {"items": [1, 2]}}
     }}
    """#

@Suite("Sample data")
struct SampleDataTests {
    // Every key there is, each read into the value the real call would give. The rows keep the
    // file's order, and a null in storage is no value.
    @Test func aFullFileParses() throws {
        let sample = try parse(fullFile).get()
        expectEqual(
            sample.storage,
            [
                "count": .number(3),
                "draft": .object([
                    "title": .string("Ideas"), "tags": .array([.string("a"), .string("b")]),
                ]),
            ])
        expectEqual(
            sample.sessions,
            [
                Session(
                    name: "Fix the page", state: "working", folder: "/tmp/site", branch: "main"),
                Session(name: "Notes", state: "needs-you", folder: "/tmp/notes", branch: nil),
            ])
        // The rows go out in the file's order, through the cut every session list takes.
        let rows = SessionSummary.fitted(try #require(sample.sessions))
        expectEqual(rows, .array(try #require(sample.sessions).map(\.wire)))
        expectEqual(
            sample.usage,
            .some(
                UsageSummary(
                    source: "account", updatedAt: 1_765_101_600_000,
                    fiveHour: UsageWindow(usedPercent: 42, resetsAt: 1_765_112_400_000),
                    sevenDay: nil)))
        expectEqual(
            sample.serviceStatus,
            [
                ServiceSummary(
                    id: "api", name: "API", level: "minor", since: nil,
                    checkedAt: 1_765_101_600_000,
                    incidents: [
                        IncidentSummary(
                            name: "Slow", impact: "minor", status: "investigating",
                            startedAt: nil)
                    ])
            ])
        expectEqual(sample.jobText, "A sample answer.")
        expectEqual(sample.jobJSON, .object(["items": .array([.number(1), .number(2)])]))
    }

    // R31: each file Bifrost won't use, with the refusal it gives and the text the row shows.
    @Test func eachBadFileIsRefused() {
        let deep = String(repeating: "[", count: 17) + String(repeating: "]", count: 17)
        let huge = #"{"version":1,"storage":{"big":""#
            + String(repeating: "x", count: 1_048_576) + #""}}"#
        let rows: [(String, SampleRefusal, String)] = [
            ("not json", .notJSON, "sample-data.json isn't valid JSON."),
            ("[1]", .notJSON, "sample-data.json isn't valid JSON."),
            (#"{"version":1,"storage":\#(deep)}"#, .notJSON, "sample-data.json isn't valid JSON."),
            (huge, .notJSON, "sample-data.json isn't valid JSON."),
            (
                #"{"version":2,"colour":"red"}"#, .badAnswer("version"),
                "sample-data.json has an answer that isn't the shape the real call gives: version"
            ),
            (#"{"calls":{}}"#, .badAnswer("version"), ""),
            (
                #"{"version":1,"colour":"red","zebra":1}"#, .unknownKey("colour"),
                "sample-data.json has a key Bifrost doesn't know: colour"
            ),
            (
                #"{"version":1,"":1}"#, .unknownKey("\"\""),
                "sample-data.json has a key Bifrost doesn't know: \"\""
            ),
            (#"{"version":1,"storage":{"":1}}"#, .badAnswer("storage.\"\""), ""),
            (#"{"version":1,"calls":[]}"#, .badAnswer("calls"), ""),
            (#"{"version":1,"storage":[]}"#, .badAnswer("storage"), ""),
            (#"{"version":1,"storage":{"Count":1}}"#, .badAnswer("storage.Count"), ""),
            // A state can be one this build doesn't know, but never empty.
            (
                calls(
                    #""sessions.list":[{"branch":null,"folder":"/","name":"n","state":""}]"#
                ),
                .badAnswer("sessions.list"),
                "sample-data.json has an answer that isn't the shape the real call gives: "
                    + "sessions.list"
            ),
            (
                calls(#""sessions.list":[{"folder":"/","name":"n","state":"idle"}]"#),
                .badAnswer("sessions.list"), ""
            ),
            (
                calls(
                    #""usage.get":{"fiveHour":{"resetsAt":null,"usedPercent":101},"#
                        + #""sevenDay":null,"source":"account","updatedAt":1}"#),
                .badAnswer("usage.get"), ""
            ),
            (
                calls(#""serviceStatus.get":[{"id":"api"}]"#), .badAnswer("serviceStatus.get"),
                ""
            ),
            (calls(#""llm.job":{}"#), .badAnswer("llm.job"), ""),
            (calls(#""llm.job":{"text":3}"#), .badAnswer("llm.job"), ""),
        ]
        for (text, refusal, shown) in rows {
            expectEqual(parse(text), .failure(refusal), "\(text.prefix(80))")
            if !shown.isEmpty { expectEqual(refusal.text, shown) }
        }
        expectEqual(SampleRefusal.missing.text, "This module's folder has no sample-data.json.")

        // Storage that a real module couldn't hold is refused too, against the call caps.
        var limits = CallLimits.standard
        limits.storageBytes = 20
        #expect(parse(#"{"version":1,"storage":{"k":"0123456789"}}"#, limits: limits).isSuccess)
        expectEqual(
            parse(#"{"version":1,"storage":{"k":"0123456789abcd"}}"#, limits: limits),
            .failure(.badAnswer("storage")))
    }

    // A file written for a later Bifrost, with calls and fields this one hasn't got, still loads.
    // They make no difference to what it does have, and each is named for the Event log. The SDK's
    // build refuses them, so a typo is caught there.
    @Test func aNewerSampleLoadsOnAnOlderHost() throws {
        let row = #"{"branch":null,"folder":"/","name":"n","state":"idle"}"#
        let message = #"{"edited":false,"replies":0,"text":"Hi","threadTs":null,"#
            + #""ts":"1733740000.000100","user":null}"#
        func with(_ extra: String, _ object: String) -> String { "{\(extra),\(object.dropFirst())" }
        let older = try parse(
            calls(
                #""sessions.list":[\#(row),\#(row)],"usage.get":\#(Self.usage),"#
                    + #""serviceStatus.get":[\#(Self.service("{}"))],"llm.job":{"text":"hi"},"#
                    + #""slack.channels":[{"id":"C0123ABCD","name":"general"}],"#
                    + #""slack.history":{"C0123ABCD":[\#(message)]},"#
                    + #""slack.thread":{"C0123ABCD/1733740000.000100":[\#(message)]}"#)
        ).get()
        var newer = try parse(
            calls(
                #""calendar.upcoming":[],"notify":{},"séssions":[],"#
                    + #""sessions.list":[\#(row),\#(with(#""pins":2,"icon":{}"#, row))],"#
                    + #""usage.get":\#(with(#""weeks":null"#, Self.usage)),"#
                    + #""serviceStatus.get":[\#(Self.service(#"{"url":"x"}"#))],"#
                    + #""llm.job":{"text":"hi","picture":1},"#
                    + #""slack.channels":[{"id":"C0123ABCD","name":"general","topic":""}],"#
                    + #""slack.history":{"C0123ABCD":[\#(with(#""reactions":3"#, message))]},"#
                    + #""slack.thread":{"C0123ABCD/1733740000.000100":["#
                    + #"\#(with(#""reactions":3"#, message))]}"#)
        ).get()
        #expect(older.unused.isEmpty)
        expectEqual(
            newer.unused,
            [
                "calendar.upcoming", "icon in sessions.list", "notify", "picture in llm.job",
                "pins in sessions.list", "reactions in slack.history",
                "reactions in slack.thread", "s?ssions", "topic in slack.channels",
                "url in serviceStatus.get", "weeks in usage.get",
            ])
        newer.unused = []
        expectEqual(newer, older)

        // A job with only an answer of a later kind has none this Bifrost can give.
        let picture = try parse(calls(#""llm.job":{"picture":1}"#)).get()
        #expect(picture.jobText == nil && picture.jobJSON == nil)
        expectEqual(picture.unused, ["picture in llm.job"])

        // The note names the first eight, so a file full of them can't fill the Event log.
        #expect(older.unusedNote == nil)
        expectEqual(
            picture.unusedNote,
            "sample-data.json has answers this version doesn't use: picture in llm.job.")
        let many = (1...10).map { #""later.\#($0 + 10)":1"# }.joined(separator: ",")
        try expectEqual(
            parse(calls(many)).get().unusedNote,
            "sample-data.json has answers this version doesn't use: later.11, later.12, "
                + "later.13, later.14, later.15, later.16, later.17, later.18 and 2 more.")
    }

    private static let usage = #"{"fiveHour":{"resetsAt":null,"usedPercent":1},"#
        + #""sevenDay":null,"source":"account","updatedAt":1}"#

    // A service with one incident, with the incident's extra keys given.
    private static func service(_ extra: String) -> String {
        let more = extra.dropFirst().dropLast()
        return #"{"checkedAt":1,"id":"api","level":"none","name":"API","since":null,"incidents":["#
            + #"{"impact":"minor","name":"Slow","startedAt":null,"status":"s""#
            + (more.isEmpty ? "" : ",\(more)") + "}]}"
    }

    // Slack's answers: the channels, each channel's messages, each thread's, and each user's
    // name, in the shapes the real calls give, with names and text cleaned as Slack's are.
    @Test func slackAnswersParse() throws {
        let message = #"{"edited":false,"replies":2,"text":"Hello\u202e there","#
            + #""threadTs":"1733740000.000100","ts":"1733740000.000100","user":"U0123ABCD"}"#
        let reply = #"{"edited":true,"replies":0,"text":"Hi","threadTs":"1733740000.000100","#
            + #""ts":"1733740060.000100","user":null}"#
        let text = calls(
            #""slack.channels":[{"id":"C0123ABCD","name":" general\n"}],"#
                + #""slack.history":{"C0123ABCD":[\#(message)]},"#
                + #""slack.thread":{"C0123ABCD/1733740000.000100":[\#(message),\#(reply)]},"#
                + #""slack.user":{"U0123ABCD":"user-a","W0123ABCD":"user-b"}"#)
        let sample = try parse(text).get()
        let parent = SlackMessage(
            ts: "1733740000.000100", user: "U0123ABCD", text: "Hello there",
            threadTs: "1733740000.000100", replies: 2, edited: false)
        let answer = SlackMessage(
            ts: "1733740060.000100", user: nil, text: "Hi", threadTs: "1733740000.000100",
            replies: 0, edited: true)
        expectEqual(sample.slackChannels, [SlackChannel(id: "C0123ABCD", name: "general")])
        expectEqual(sample.slackHistory, ["C0123ABCD": [parent]])
        expectEqual(sample.slackThreads, ["C0123ABCD/1733740000.000100": [parent, answer]])
        expectEqual(sample.slackUsers, ["U0123ABCD": "user-a", "W0123ABCD": "user-b"])
        #expect(try parse(#"{"version":1}"#).get().slackChannels == nil)
    }

    // Each Slack answer a real call couldn't give is refused, naming its call.
    @Test func aSampleFileWithABadSlackAnswerIsRefused() throws {
        let message = #"{"edited":false,"replies":0,"text":"Hi","threadTs":null,"#
            + #""ts":"1733740000.000100","user":null}"#
        let noTs = #"{"edited":false,"replies":0,"text":"Hi","threadTs":null,"user":null}"#
        let rows: [(String, String)] = [
            (#""slack.channels":[{"id":"general","name":"general"}]"#, "slack.channels"),
            (#""slack.channels":[{"id":"C0123ABCD"}]"#, "slack.channels"),
            (#""slack.channels":[{"id":"C0123ABCD","name":" "}]"#, "slack.channels"),
            (#""slack.channels":{"C0123ABCD":"general"}"#, "slack.channels"),
            (#""slack.history":{"C0123":[\#(message)]}"#, "slack.history"),
            (#""slack.history":{"general":[\#(message)]}"#, "slack.history"),
            (#""slack.history":{"C0123ABCD":[\#(noTs)]}"#, "slack.history"),
            (#""slack.history":{"C0123ABCD":\#(message)}"#, "slack.history"),
            (
                #""slack.history":{"C0123ABCD":["#
                    + #"{"edited":false,"replies":1.5,"text":"Hi","threadTs":null,"#
                    + #""ts":"1733740000.000100","user":null}]}"#,
                "slack.history"
            ),
            (
                #""slack.history":{"C0123ABCD":["#
                    + #"{"edited":false,"replies":0,"text":"Hi","threadTs":null,"#
                    + #""ts":"1733740000.000100","user":"C0123ABCD"}]}"#,
                "slack.history"
            ),
            (#""slack.thread":{"C0123ABCD":[\#(message)]}"#, "slack.thread"),
            (#""slack.thread":{"C0123ABCD/1733740000":[\#(message)]}"#, "slack.thread"),
            (
                #""slack.thread":{"C0123ABCD/1733740000.000100/x":[\#(message)]}"#,
                "slack.thread"
            ),
            (#""slack.user":{"C0123ABCD":"user-a"}"#, "slack.user"),
            (#""slack.user":{"U0123ABCD":null}"#, "slack.user"),
            (#""slack.user":{"U0123ABCD":""}"#, "slack.user"),
            (#""slack.user":["U0123ABCD"]"#, "slack.user"),
        ]
        for (answer, call) in rows {
            expectEqual(parse(calls(answer)), .failure(.badAnswer(call)), "\(answer.prefix(80))")
        }

        // At most the 20 channels a module can have chosen, each once, as the real call gives.
        func channels(_ count: Int, repeating: Bool = false) -> String {
            let list = (0..<count).map { index in
                let id = String(format: "C0TEST%04d", repeating ? 0 : index)
                return #"{"id":"\#(id)","name":"c\#(index)"}"#
            }
            return calls(#""slack.channels":[\#(list.joined(separator: ","))]"#)
        }
        try expectEqual(parse(channels(20)).get().slackChannels?.count, 20)
        expectEqual(parse(channels(21)), .failure(.badAnswer("slack.channels")))
        expectEqual(parse(channels(2, repeating: true)), .failure(.badAnswer("slack.channels")))
    }

    // A call the file leaves out has no answer, while the file's null is usage.get's own null.
    @Test func aMissingCallIsNil() throws {
        let empty = try parse(#"{"version":1}"#).get()
        expectEqual(empty, SampleData())
        #expect(empty.sessions == nil && empty.serviceStatus == nil)
        #expect(empty.usage == nil && empty.jobText == nil && empty.jobJSON == nil)
        let onlyNull = try parse(calls(#""usage.get":null"#)).get()
        expectEqual(onlyNull.usage, .some(nil))
        let textOnly = try parse(calls(#""llm.job":{"text":"hi"}"#)).get()
        #expect(textOnly.jobText == "hi" && textOnly.jobJSON == nil)
        let nullJSON = try parse(calls(#""llm.job":{"json":null}"#)).get()
        #expect(nullJSON.jobText == nil && nullJSON.jobJSON == .some(.null))
    }
}

extension Result {
    fileprivate var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }
}
