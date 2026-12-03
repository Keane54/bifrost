import BifrostModuleHostCore
import BifrostSessions
import Foundation
import Testing

@testable import Heimdall

// The Bifrost data a module can read, pinned as the result line its host gets, byte for byte, so
// a change to a shape can't slip through. Keys go out sorted and an empty field as null.

private func line(_ value: WireValue) throws -> String {
    let data = try HostMessage.result(id: 1, outcome: .value(value)).encoded()
    return String(decoding: data, as: UTF8.self)
}

private func result(_ value: String) -> String {
    #"{"id":1,"type":"result","value":"# + value + "}"
}

@Suite("Bifrost data")
struct BifrostDataTests {
    // A session's ids never go out, and neither does its activity time.
    @Test func theWireShapesAreExact() throws {
        let session = SessionSummary(
            id: "s-7", shortId: "abcd1234", name: "Fix the build", state: .needsYou,
            folder: "/tmp/repo", branch: nil, lastActivity: 1_764_633_600_000)
        #expect(try line(session.wire) == result(
            #"{"branch":null,"folder":"/tmp/repo","name":"Fix the build","state":"needs-you"}"#))
        let onBranch = SessionSummary(
            id: "s-8", shortId: nil, name: "Tidy", state: .working, folder: "/tmp/repo",
            branch: "main", lastActivity: 1)
        #expect(try line(onBranch.wire) == result(
            #"{"branch":"main","folder":"/tmp/repo","name":"Tidy","state":"working"}"#))

        let usage = UsageSummary(
            source: "account", updatedAt: 1_764_633_600_000,
            fiveHour: UsageWindow(usedPercent: 42, resetsAt: 1_764_640_800_000),
            sevenDay: UsageWindow(usedPercent: 0, resetsAt: nil))
        #expect(try line(usage.wire) == result(
            #"{"fiveHour":{"resetsAt":1764640800000,"usedPercent":42},"#
                + #""sevenDay":{"resetsAt":null,"usedPercent":0},"#
                + #""source":"account","updatedAt":1764633600000}"#))
        let noWindows = UsageSummary(source: "session", updatedAt: 5, fiveHour: nil, sevenDay: nil)
        #expect(try line(noWindows.wire) == result(
            #"{"fiveHour":null,"sevenDay":null,"source":"session","updatedAt":5}"#))

        let incident = IncidentSummary(
            name: "Slow answers", impact: "minor", status: "investigating",
            startedAt: 1_764_630_000_000)
        let service = ServiceSummary(
            id: "api", name: "API", level: "minor", since: 1_764_630_000_000,
            checkedAt: 1_764_633_600_000, incidents: [incident])
        #expect(try line(service.wire) == result(
            #"{"checkedAt":1764633600000,"id":"api","incidents":[{"impact":"minor","#
                + #""name":"Slow answers","startedAt":1764630000000,"status":"investigating"}],"#
                + #""level":"minor","name":"API","since":1764630000000}"#))
        let quiet = ServiceSummary(
            id: "web", name: "Web", level: "unknown", since: nil, checkedAt: nil,
            incidents: [IncidentSummary(name: "Old", impact: "none", status: "x", startedAt: nil)])
        #expect(try line(quiet.wire) == result(
            #"{"checkedAt":null,"id":"web","incidents":[{"impact":"none","name":"Old","#
                + #""startedAt":null,"status":"x"}],"level":"unknown","name":"Web","since":null}"#))
    }

    @Test func eachStateHasItsWireName() {
        let states: [(SessionState, String)] = [
            (.working, "working"), (.needsYou, "needs-you"), (.error, "error"), (.idle, "idle"),
            (.parked, "parked"),
        ]
        for (state, name) in states {
            let row = SessionSummary(
                id: "s", shortId: nil, name: "n", state: state, folder: "/", branch: nil,
                lastActivity: 0)
            let fields: [String: WireValue] = [
                "branch": .null, "folder": .string("/"), "name": .string("n"),
                "state": .string(name),
            ]
            #expect(row.wire == .object(fields))
        }
    }
}
