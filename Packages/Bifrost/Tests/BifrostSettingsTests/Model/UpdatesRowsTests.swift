// The rows of Updates in Settings (docs/behaviour/updates.md, "Updates in Settings").
import Foundation
import Testing

@testable import BifrostSettings

@Suite("the rows of Updates in Settings")
struct UpdatesRowsTests {
    @Test func eachRowHasItsExactLabelInOrder() {
        #expect(
            UpdatesRow.allCases.map(\.rawValue) == [
                "Check for updates automatically", "Version", "Last checked", "Check for updates",
                "Release notes",
            ])
    }

    @Test func theVersionTextHasAFallback() {
        #expect(UpdatesRows.versionText("0.4.0") == "0.4.0")
        #expect(UpdatesRows.versionText(nil) == "Unknown")
        #expect(UpdatesRows.versionText("") == "Unknown")
    }

    @Test func theLastCheckIsTheClockToday() throws {
        let now = Date(timeIntervalSince1970: 1_794_301_200 + 3600)
        let check = Date(timeIntervalSince1970: 1_794_301_200)
        #expect(UpdatesRows.lastCheckText(check, now: now, zone: .gmt) == "09:00")
    }

    @Test func theLastCheckOfAnotherDayHasTheDate() {
        let now = Date(timeIntervalSince1970: 1_794_301_200 + 3 * 86_400)
        let check = Date(timeIntervalSince1970: 1_794_301_200)
        #expect(UpdatesRows.lastCheckText(check, now: now, zone: .gmt) == "Tue 10 Nov 09:00")
    }

    @Test func noCheckYetHasItsText() {
        #expect(UpdatesRows.lastCheckText(nil, now: Date(), zone: .gmt) == "Not yet")
    }
}
