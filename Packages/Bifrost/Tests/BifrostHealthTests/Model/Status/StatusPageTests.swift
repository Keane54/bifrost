// The rules of the status pages (docs/behaviour/health.md, "Service status"). The answers are the
// files of Fixtures. No test reaches the network.
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostHealth

private let now = wall(2026, 11, 18, 10, 5)

@Suite("status page rules")
struct StatusPageTests {
    private func status(
        _ id: ServiceID, _ status: String?, components: String? = nil, incidents: String? = nil
    ) throws -> ServiceStatus {
        StatusPage.status(
            id, status: try status.map(fixture), components: try components.map(fixture),
            incidents: try incidents.map(fixture), now: now)
    }

    @Test func anOperationalPageIsNone() throws {
        let result = try status(
            .claude, "status-none.json", components: "components-all-operational.json",
            incidents: "incidents-none.json")
        expectEqual(
            result,
            ServiceStatus(
                id: .claude, level: .none, since: nil, incidents: [], checkedAt: now))
    }

    @Test func anIgnoredComponentDoesNotCount() throws {
        // The indicator says major, but only parts that Claude Code does not use are down: the
        // components answer replaces the indicator.
        let result = try status(
            .claude, "status-major.json", components: "components-ignored-down.json",
            incidents: "incidents-none.json")
        #expect(result.level == .none)
        // An incident that names only an ignored part does not show. An incident that names no
        // part shows.
        let incidents = try status(
            .claude, "status-none.json", components: "components-ignored-down.json",
            incidents: "incidents-ignored.json")
        expectEqual(incidents.incidents.map(\.name), ["No components named"])
        expectEqual(incidents.level, .minor)
        // Sentry ignores no part, so it reads no components answer and keeps its indicator.
        let sentry = try status(
            .sentry, "status-major.json", components: "components-ignored-down.json")
        expectEqual(sentry.level, .major)
        #expect(StatusPage.urls(.sentry).components == nil)
        #expect(StatusPage.urls(.claude).components != nil)
    }

    // An outage that just began isn't as old as a milder incident that's been open for a while.
    @Test func aLevelThatNoIncidentGivesHasNoStart() throws {
        let result = StatusPage.status(
            .sentry, status: Data(#"{"status":{"indicator":"critical"}}"#.utf8), components: nil,
            incidents: try fixture("incidents-major.json"), now: now)
        #expect(result.level == .critical && result.since == nil)
        expectEqual(result.incidents.count, 2)
    }

    @Test func theComponentsGiveTheLevelOfTheKeptParts() throws {
        let partial = try status(
            .claude, "status-none.json", components: "components-api-partial.json")
        expectEqual(partial.level, .major)
        let maintenance = try status(
            .github, "status-none.json", components: "components-maintenance.json")
        expectEqual(maintenance.level, .maintenance)
    }

    @Test func theWorseOfTheIndicatorAndTheIncidentsShows() throws {
        let result = try status(.github, "status-minor.json", incidents: "incidents-major.json")
        expectEqual(result.level, .major)
        // The oldest incident at the level gives the start: the major one.
        expectEqual(result.since, wall(2026, 11, 18, 9, 3))
        // The list has the heavier incident first.
        expectEqual(result.incidents.map(\.name), ["Elevated errors on the API", "Slow logins"])
        expectEqual(result.incidents.map(\.impact), [.major, .minor])
        expectEqual(result.incidents[1].startedAt, wall(2026, 11, 18, 8, 0))
        // An indicator that is worse than each incident stays.
        let worse = try status(.sentry, "status-major.json", incidents: "incidents-major.json")
        expectEqual(worse.level, .major)
        let better = try status(.sentry, "status-none.json", incidents: "incidents-major.json")
        expectEqual(better.level, .major)
    }

    @Test func anIncidentThatClaudeMonitorsWeighsAtMostAMinorIssue() throws {
        let result = try status(.sentry, "status-none.json", incidents: "incidents-monitoring.json")
        expectEqual(result.level, .minor)
        expectEqual(result.incidents.map(\.impact), [.critical])
    }

    @Test func aBadAnswerIsUnknown() throws {
        let unknown = ServiceStatus(id: .sentry, level: .unknown, checkedAt: now)
        try expectEqual(status(.sentry, nil), unknown)
        try expectEqual(status(.sentry, "not-json.txt"), unknown)
        try expectEqual(status(.sentry, "status-unknown-indicator.json"), unknown)
        // A bad components or incidents answer only leaves out its part.
        let leftOut = try status(
            .claude, "status-minor.json", components: "not-json.txt", incidents: "not-json.txt")
        expectEqual(leftOut.level, .minor)
        #expect(leftOut.incidents.isEmpty)
    }

    @Test func eachServiceHasItsPages() {
        expectEqual(
            StatusPage.urls(.claude).status.absoluteString,
            "https://status.claude.com/api/v2/status.json")
        expectEqual(
            StatusPage.urls(.github).components?.absoluteString,
            "https://www.githubstatus.com/api/v2/components.json")
        expectEqual(
            StatusPage.urls(.sentry).incidents.absoluteString,
            "https://status.sentry.io/api/v2/incidents/unresolved.json")
        expectEqual(ServiceID.allCases.map(\.name), ["Claude", "GitHub", "Sentry"])
        expectEqual(StatusPage.maxBytes, 1_000_000)
        expectEqual(StatusPage.timeout, .seconds(5))
    }
}
