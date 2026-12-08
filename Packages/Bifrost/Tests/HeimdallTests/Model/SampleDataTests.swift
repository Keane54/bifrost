import BifrostModuleHostCore
import BifrostSessions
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
        #expect(
            sample.storage == [
                "count": .number(3),
                "draft": .object([
                    "title": .string("Ideas"), "tags": .array([.string("a"), .string("b")]),
                ]),
            ])
        #expect(
            sample.sessions == [
                SessionSummary(
                    id: "sample-0", shortId: nil, name: "Fix the page", state: .working,
                    folder: "/tmp/site", branch: "main", lastActivity: 2),
                SessionSummary(
                    id: "sample-1", shortId: nil, name: "Notes", state: .needsYou,
                    folder: "/tmp/notes", branch: nil, lastActivity: 1),
            ])
        let rows = SessionSummary.list(try #require(sample.sessions))
        #expect(rows == .array(try #require(sample.sessions).map(\.wire)))
        #expect(
            sample.usage
                == .some(
                    UsageSummary(
                        source: "account", updatedAt: 1_765_101_600_000,
                        fiveHour: UsageWindow(usedPercent: 42, resetsAt: 1_765_112_400_000),
                        sevenDay: nil)))
        #expect(
            sample.serviceStatus == [
                ServiceSummary(
                    id: "api", name: "API", level: "minor", since: nil,
                    checkedAt: 1_765_101_600_000,
                    incidents: [
                        IncidentSummary(
                            name: "Slow", impact: "minor", status: "investigating",
                            startedAt: nil)
                    ])
            ])
        #expect(sample.jobText == "A sample answer.")
        #expect(sample.jobJSON == .object(["items": .array([.number(1), .number(2)])]))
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
            (calls(#""session.list":[]"#), .unknownKey("calls.session.list"), ""),
            (calls(#""séssions":[]"#), .unknownKey("calls.s?ssions"), ""),
            (
                #"{"version":1,"":1}"#, .unknownKey("\"\""),
                "sample-data.json has a key Bifrost doesn't know: \"\""
            ),
            (#"{"version":1,"storage":{"":1}}"#, .badAnswer("storage.\"\""), ""),
            (#"{"version":1,"calls":[]}"#, .badAnswer("calls"), ""),
            (#"{"version":1,"storage":[]}"#, .badAnswer("storage"), ""),
            (#"{"version":1,"storage":{"Count":1}}"#, .badAnswer("storage.Count"), ""),
            (
                calls(
                    #""sessions.list":[{"branch":null,"folder":"/","name":"n","state":"busy"}]"#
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
            (calls(#""llm.job":{"answer":"hi"}"#), .badAnswer("llm.job"), ""),
            (calls(#""llm.job":{"text":3}"#), .badAnswer("llm.job"), ""),
        ]
        for (text, refusal, shown) in rows {
            #expect(parse(text) == .failure(refusal), "\(text.prefix(80))")
            if !shown.isEmpty { #expect(refusal.text == shown) }
        }
        #expect(SampleRefusal.missing.text == "This module's folder has no sample-data.json.")

        // Storage that a real module couldn't hold is refused too, against the call caps.
        var limits = CallLimits.standard
        limits.storageBytes = 20
        #expect(parse(#"{"version":1,"storage":{"k":"0123456789"}}"#, limits: limits).isSuccess)
        #expect(
            parse(#"{"version":1,"storage":{"k":"0123456789abcd"}}"#, limits: limits)
                == .failure(.badAnswer("storage")))
    }

    // A call the file leaves out has no answer, while the file's null is usage.get's own null.
    @Test func aMissingCallIsNil() throws {
        let empty = try parse(#"{"version":1}"#).get()
        #expect(empty == SampleData())
        #expect(empty.sessions == nil && empty.serviceStatus == nil)
        #expect(empty.usage == nil && empty.jobText == nil && empty.jobJSON == nil)
        let onlyNull = try parse(calls(#""usage.get":null"#)).get()
        #expect(onlyNull.usage == .some(nil))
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
