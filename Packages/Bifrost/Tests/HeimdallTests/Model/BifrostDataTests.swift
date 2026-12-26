import BifrostModuleHostCore
import BifrostSessions
import BifrostTestSupport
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
        try expectEqual(
            line(session.wire),
            result(
                #"{"branch":null,"folder":"/tmp/repo","name":"Fix the build","state":"needs-you"}"#)
        )
        let onBranch = SessionSummary(
            id: "s-8", shortId: nil, name: "Tidy", state: .working, folder: "/tmp/repo",
            branch: "main", lastActivity: 1)
        try expectEqual(
            line(onBranch.wire),
            result(
                #"{"branch":"main","folder":"/tmp/repo","name":"Tidy","state":"working"}"#))

        let usage = UsageSummary(
            source: "account", updatedAt: 1_764_633_600_000,
            fiveHour: UsageWindow(usedPercent: 42, resetsAt: 1_764_640_800_000),
            sevenDay: UsageWindow(usedPercent: 0, resetsAt: nil))
        try expectEqual(
            line(usage.wire),
            result(
                #"{"fiveHour":{"resetsAt":1764640800000,"usedPercent":42},"#
                    + #""sevenDay":{"resetsAt":null,"usedPercent":0},"#
                    + #""source":"account","updatedAt":1764633600000}"#))
        let noWindows = UsageSummary(source: "session", updatedAt: 5, fiveHour: nil, sevenDay: nil)
        try expectEqual(
            line(noWindows.wire),
            result(
                #"{"fiveHour":null,"sevenDay":null,"source":"session","updatedAt":5}"#))

        let incident = IncidentSummary(
            name: "Slow answers", impact: "minor", status: "investigating",
            startedAt: 1_764_630_000_000)
        let service = ServiceSummary(
            id: "api", name: "API", level: "minor", since: 1_764_630_000_000,
            checkedAt: 1_764_633_600_000, incidents: [incident])
        try expectEqual(
            line(service.wire),
            result(
                #"{"checkedAt":1764633600000,"id":"api","incidents":[{"impact":"minor","#
                    + #""name":"Slow answers","startedAt":1764630000000,"#
                    + #""status":"investigating"}],"#
                    + #""level":"minor","name":"API","since":1764630000000}"#))
        let quiet = ServiceSummary(
            id: "web", name: "Web", level: "unknown", since: nil, checkedAt: nil,
            incidents: [IncidentSummary(name: "Old", impact: "none", status: "x", startedAt: nil)])
        try expectEqual(
            line(quiet.wire),
            result(
                #"{"checkedAt":null,"id":"web","incidents":[{"impact":"none","name":"Old","#
                    + #""startedAt":null,"status":"x"}],"level":"unknown","#
                    + #""name":"Web","since":null}"#))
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
            expectEqual(row.wire, .object(fields))
        }
    }

    // R30: each summary's wire reads back as the same wire, which is how a sample file answers.
    // A session's id and time aren't on the wire, so the reader takes them, and it takes no
    // short id. Anything a real answer couldn't hold reads as nil.
    @Test func eachSummaryRoundTripsThroughItsWire() throws {
        let sessions = [
            SessionSummary(
                id: "s-7", shortId: "abcd1234", name: "Fix the build", state: .needsYou,
                folder: "/tmp/repo", branch: nil, lastActivity: 1_764_633_600_000),
            SessionSummary(
                id: "s-8", shortId: nil, name: "Tidy", state: .parked, folder: "/tmp/repo",
                branch: "main", lastActivity: 1),
        ]
        for session in sessions {
            let read = try #require(SessionSummary(wire: session.wire, id: "sample-0"))
            expectEqual(read.wire, session.wire)
            #expect(read.id == "sample-0" && read.shortId == nil && read.lastActivity == 0)
            #expect(read.state == session.state && read.branch == session.branch)
        }
        let usages = [
            UsageSummary(
                source: "account", updatedAt: 1_764_633_600_000,
                fiveHour: UsageWindow(usedPercent: 100, resetsAt: 1_764_640_800_000),
                sevenDay: UsageWindow(usedPercent: 0, resetsAt: nil)),
            UsageSummary(source: "session", updatedAt: 0, fiveHour: nil, sevenDay: nil),
        ]
        for usage in usages {
            let read = try #require(UsageSummary(wire: usage.wire))
            #expect(read == usage && read.wire == usage.wire)
        }
        let services = [
            ServiceSummary(
                id: "api", name: "API", level: "minor", since: 1_764_630_000_000,
                checkedAt: 1_764_633_600_000,
                incidents: [
                    IncidentSummary(
                        name: "Slow answers", impact: "major", status: "investigating",
                        startedAt: 1_764_630_000_000),
                    IncidentSummary(name: "Old", impact: "none", status: "x", startedAt: nil),
                ]),
            ServiceSummary(
                id: "web", name: "Web", level: "maintenance", since: nil, checkedAt: nil,
                incidents: []),
        ]
        for service in services {
            let read = try #require(ServiceSummary(wire: service.wire))
            #expect(read == service && read.wire == service.wire)
        }

        // A key the wire doesn't give, as a later Bifrost's sample file can, is left out, while a
        // key that's missing, a state or level it doesn't name, a percent over 100 and a time that
        // isn't whole are each nil.
        guard case .object(var row) = sessions[0].wire else { return }
        row["id"] = .string("s-1")
        expectEqual(SessionSummary(wire: .object(row))?.wire, sessions[0].wire)
        row["id"] = nil
        row["branch"] = nil
        #expect(SessionSummary(wire: .object(row)) == nil)
        row["branch"] = .null
        row["state"] = .string("busy")
        #expect(SessionSummary(wire: .object(row)) == nil)
        let over = UsageWindow(usedPercent: 101, resetsAt: nil)
        #expect(UsageWindow(wire: over.wire) == nil)
        let half: WireValue = .object(["resetsAt": .number(1.5), "usedPercent": .number(5)])
        #expect(UsageWindow(wire: half) == nil)
        guard case .object(var service) = services[1].wire else { return }
        service["level"] = .string("down")
        #expect(ServiceSummary(wire: .object(service)) == nil)
    }
}
