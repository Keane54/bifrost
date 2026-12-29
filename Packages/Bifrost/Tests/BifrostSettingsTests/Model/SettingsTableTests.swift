// The table of Settings (docs/behaviour/settings.md, "Where each row lives"): every row is in it
// once, the sidebar has every page once, and what a row needs.
import BifrostDailyUpdate
import BifrostLayout
import BifrostTestSupport
import Testing

@testable import BifrostSettings

@MainActor
@Suite("the table of Settings")
struct SettingsTableTests {
    private var placed: [SettingsRow] { SettingsPage.allCases.flatMap(SettingsTable.rows) }

    // The row lists are the ones the old panel draws from, so a row that's new there has to get a
    // place here too.
    @Test func everyRowIsInOnePageOnce() {
        for row in SettingsRow.all {
            expectEqual(placed.filter { $0 == row }.count, 1, "\(row.name)")
        }
        expectEqual(placed.count, SettingsRow.all.count)
        expectEqual(Set(SettingsRow.all).count, SettingsRow.all.count)
    }

    // Two sections have a row called "Model", so the ID is what a save and an error go by.
    @Test func everyRowThatSavesHasAnIDOfItsOwn() {
        let ids = SettingsRow.all.flatMap(\.ids)
        expectEqual(Set(ids).count, ids.count)
        for row in SettingsRow.all {
            for id in row.ids { expectEqual(SettingsRow(id), row, "\(row.name)") }
        }
        #expect(SettingsRow(SettingsRowID(.general, "not a row")) == nil)
    }

    @Test func theSidebarHasEveryPageOnceAndNoneIsEmpty() {
        expectEqual(
            SettingsPage.groups.flatMap(\.self).map(\.title),
            [
                "General", "Appearance", "Alerts", "Keyboard", "Sessions", "Pull requests",
                "Daily update", "Connections", "Modules",
            ])
        expectEqual(SettingsPage.groups.flatMap(\.self), SettingsPage.allCases)
        for page in SettingsPage.allCases {
            #expect(!SettingsTable.groups(page).isEmpty, "\(page)")
            for group in SettingsTable.groups(page) {
                #expect(!group.rows.isEmpty, "\(page), \(group.title ?? "no title")")
            }
        }
    }

    @Test func theFourAutomaticSettingsAreInOneGroup() {
        let row = SettingsRow.reviews(.autoFix)
        expectEqual(SettingsTable.page(of: row), .pullRequests)
        expectEqual(
            SettingsTable.group(of: row)?.rows,
            [ReviewsSettingsRow.autoFix, .resolveConflicts, .pushMerges, .fixCI]
                .map(SettingsRow.reviews))
    }

    @Test func aPathNamesTheGroupUnlessItIsTheRowItself() {
        expectEqual(SettingsTable.path(of: .reviews(.pauseTime)), "Pull requests › Review requests")
        expectEqual(SettingsTable.path(of: .live), "Sessions")
        expectEqual(SettingsTable.path(of: .slash), "Sessions")
        expectEqual(SettingsTable.path(of: .general(.scale)), "Appearance › Text")
    }

    // MARK: - What a row needs

    @Test func aRowSaysTheFirstThingItNeeds() {
        var settings = Settings()
        let push = SettingsRow.reviews(.pushMerges)
        expectEqual(push.unmet(settings, layout: .panels), .watchGitHub)
        settings.reviewsWatch = true
        expectEqual(push.unmet(settings, layout: .panels), .resolveConflicts)
        settings.reviewsResolveConflicts = true
        #expect(push.unmet(settings, layout: .panels) == nil)

        let edits = SettingsRow.reviews(.ticketEdits)
        expectEqual(edits.unmet(settings, layout: .panels), .ticketSource)
        settings.dailyUpdate = .defaults
        expectEqual(edits.unmet(settings, layout: .panels), .ticketSource)
        settings.dailyUpdate?.source.server = "board"
        #expect(edits.unmet(settings, layout: .panels) == nil)

        #expect(SettingsRow.general(.snap).unmet(settings, layout: .panels) == nil)
        expectEqual(SettingsRow.general(.snap).unmet(settings, layout: .fixed), .panels)
    }

    // What helps always works, or the link would lead to another row that can't.
    @Test func whatARowNeedsNeedsNothingItLacks() {
        var settings = Settings()
        settings.reviewsWatch = true
        for need in SettingsNeed.allCases {
            #expect(need.row.unmet(settings, layout: .panels) == nil, "\(need)")
            #expect(!need.text.isEmpty)
        }
        // Copies stay on the disk with Watch GitHub off, so the way to them does too.
        #expect(SettingsRow.reviews(.savedCopies).needs.isEmpty)
        #expect(SettingsRow.reviews(.removeClones).needs.isEmpty)
    }

    // MARK: - The defaults

    // A new list of settings changes nothing, so nothing says "Changed".
    @Test func theDefaultsAreNotChanged() {
        for row in SettingsRow.all { #expect(!row.isChanged(Settings()), "\(row.name)") }
        var settings = Settings()
        for row in SettingsRow.all {
            #expect(row.value?.isDefault(settings) ?? true, "\(row.name)")
        }
        settings.dailyUpdate = .defaults
        for row in SettingsRow.all {
            #expect(row.value?.isDefault(settings) ?? true, "\(row.name)")
        }
    }

    // A list or a text has no Reset, but it does count as changed. The format's own default can
    // change with a new version, so it's never written out here.
    @Test func whatYouAddToTheDailyUpdateCounts() {
        let changes: [(DailyUpdateRow, (inout DailySettings) -> Void)] = [
            (.repos, { $0.repos = [DailyRepo(path: "/tmp/repo-a")] }),
            (.emails, { $0.emails = ["me@example.com"] }),
            (.examples, { $0.style = "Short." }),
            (.examples, { $0.allExamples = ["Today I fixed it."] }),
            (.format, { $0.format.template += "\n**More**" }),
        ]
        for (row, change) in changes {
            var settings = Settings()
            var daily = DailySettings.defaults
            change(&daily)
            settings.dailyUpdate = daily
            let changed = SettingsRow.all.filter { $0.isChanged(settings) }
            expectEqual(changed, [.dailyUpdate(row)], "\(row)")
        }
    }

    // What asks before it's turned on has to be off by default, as Reset asks nothing.
    @Test func resetNeverTurnsOnWhatAsksFirst() {
        for row in [
            ReviewsSettingsRow.watch, .autoFix, .resolveConflicts, .pushMerges, .fixCI,
        ] {
            expectEqual(SettingsRow.reviews(row).value?.defaultText, "off", "\(row)")
        }
        expectEqual(SettingsRow.general(.accountUsage).value?.defaultText, "off")
    }

    @Test func resetChangesOnlyItsRow() throws {
        var settings = Settings()
        settings.pollSeconds = 10
        settings.rowFlash = false
        let poll = try #require(SettingsRow.general(.poll).value)
        #expect(!poll.isDefault(settings))
        poll.reset(&settings)
        expectEqual(settings.pollSeconds, Settings().pollSeconds)
        #expect(!settings.rowFlash)
        // A list and a typed text have none, since it would throw away what somebody wrote.
        for row in [
            SettingsRow.slash, .keys, .reviews(.ignore), .reviews(.folders),
            .dailyUpdate(.format), .dailyUpdate(.examples), .dailyUpdate(.areas),
        ] {
            #expect(row.value == nil, "\(row.name)")
        }
    }

    // The draft time has to come before the deadline, so its default isn't always allowed.
    @Test func aDefaultThatDoesNotFitSaysWhy() throws {
        var settings = Settings()
        settings.dailyUpdate = .defaults
        settings.dailyUpdate?.draftTime = ClockTime(hour: 7, minute: 0)
        settings.dailyUpdate?.deadline = ClockTime(hour: 8, minute: 0)
        let draft = try #require(SettingsRow.dailyUpdate(.draftTime).value)
        #expect(!draft.isDefault(settings))
        #expect(draft.refusal(settings) != nil)
        settings.dailyUpdate?.deadline = ClockTime(hour: 11, minute: 0)
        #expect(draft.refusal(settings) == nil)
    }

    // MARK: - Automatic work

    @Test func theAutomaticWorkReadsAsOneSentence() {
        var settings = Settings()
        settings.reviewsAutoFix = false
        settings.reviewsFixCI = true
        expectEqual(AutomaticWork.line(settings), "Off, requires Watch GitHub.")
        settings.reviewsWatch = true
        expectEqual(
            AutomaticWork.line(settings),
            "On your own pull requests, Bifrost fixes failed checks without asking.")
        settings.reviewsAutoFix = true
        settings.reviewsResolveConflicts = true
        expectEqual(
            AutomaticWork.line(settings),
            "On your own pull requests, Bifrost addresses new review comments, resolves "
                + "merge conflicts and fixes failed checks without asking.")
        // Pushing a merge does nothing without the merge.
        settings = Settings()
        settings.reviewsWatch = true
        settings.reviewsAutoFix = false
        settings.reviewsPushMerges = true
        expectEqual(AutomaticWork.line(settings), AutomaticWork.nothing)
    }
}
