// Links to a row and the way back (docs/behaviour/settings.md, "Links and Back"), and what the
// model does with them.
import BifrostDailyUpdate
import BifrostFoundation
import BifrostLayout
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostSettings

@MainActor
@Suite("the way through Settings", .serialized, .testTimeLimit)
struct SettingsNavigatorTests {
    @MainActor
    private final class Origin {
        var returns = 0
        var origin: SettingsOrigin {
            SettingsOrigin(title: "stock-sync #64") { self.returns += 1 }
        }
    }

    private let pause = SettingsTarget(SettingsRow.reviews(.pauseTime))

    @Test func aLinkEndsTheSearchAndMarksTheRow() {
        let navigator = SettingsNavigator(page: .appearance)
        navigator.entries = { SettingsEntries.all(Settings()) }
        navigator.search("zoom")
        expectEqual(navigator.results?.isEmpty, false)
        let origin = Origin()
        navigator.open(pause, from: origin.origin)
        #expect(navigator.query.isEmpty)
        #expect(navigator.results == nil)
        expectEqual(navigator.page, .pullRequests)
        expectEqual(navigator.marked, pause)
        expectEqual(navigator.arrivals, 1)
        expectEqual(navigator.backTitle, "stock-sync #64")
        navigator.back()
        expectEqual(origin.returns, 1)
        #expect(navigator.backTitle == nil)
        #expect(navigator.marked == nil)
    }

    // A second link to the row you're on has to scroll there again.
    @Test func theSameLinkTwiceArrivesTwice() {
        let navigator = SettingsNavigator()
        navigator.open(pause)
        navigator.open(pause)
        expectEqual(navigator.arrivals, 2)
        #expect(navigator.backTitle == nil)
    }

    @Test func aResultLeadsBackToTheSearch() {
        let navigator = SettingsNavigator(page: .keyboard)
        navigator.search(" pause ")
        navigator.follow(pause)
        expectEqual(navigator.page, .pullRequests)
        expectEqual(navigator.backTitle, #""pause""#)
        navigator.back()
        expectEqual(navigator.page, .keyboard)
        expectEqual(navigator.query, " pause ")
        #expect(navigator.backTitle == nil)
    }

    // Down and Up choose a result, a new search starts at the best one again, and Back brings back
    // the choice with the search.
    @Test func theChosenResultMovesAndComesBack() throws {
        let navigator = SettingsNavigator()
        navigator.entries = { SettingsEntries.all(Settings()) }
        navigator.moveChoice(by: 1)
        navigator.search("automation")
        let results = try #require(navigator.results)
        #expect(results.count > 2)
        expectEqual(navigator.chosen(in: results), results[0])
        navigator.moveChoice(by: -1)
        expectEqual(navigator.chosen(in: results), results[0])
        navigator.moveChoice(by: 1)
        expectEqual(navigator.chosen(in: results), results[1])
        navigator.follow(pause)
        navigator.back()
        expectEqual(navigator.chosen(in: results), results[1])
        navigator.search("automatio")
        expectEqual(navigator.chosen(in: navigator.results ?? []), navigator.results?.first)
    }

    // From outside, to a row, to what it needs: each Back is one step.
    @Test func backGoesOneStepAtATime() {
        let navigator = SettingsNavigator()
        let origin = Origin()
        navigator.open(SettingsTarget(SettingsRow.reviews(.ticketEdits)), from: origin.origin)
        navigator.follow(SettingsTarget(SettingsRow.dailyUpdate(.source)))
        expectEqual(navigator.page, .dailyUpdate)
        expectEqual(navigator.backTitle, "Pull requests")
        navigator.back()
        expectEqual(navigator.page, .pullRequests)
        expectEqual(origin.returns, 0)
        navigator.back()
        expectEqual(origin.returns, 1)
    }

    // What a row needs is often on the same page, so Back has to go to the row itself.
    @Test func backGoesToTheRowThatHadTheLink() {
        let navigator = SettingsNavigator(page: .pullRequests)
        let watch = SettingsTarget(SettingsRow.reviews(.watch))
        navigator.follow(watch, from: pause)
        expectEqual(navigator.marked, watch)
        navigator.back()
        expectEqual(navigator.page, .pullRequests)
        expectEqual(navigator.marked, pause)
        expectEqual(navigator.arrivals, 2)
        #expect(navigator.backTitle == nil)
        // From a result, Back is still the search.
        navigator.search("snooze")
        navigator.follow(watch, from: pause)
        navigator.back()
        expectEqual(navigator.query, "snooze")
        #expect(navigator.marked == nil)
    }

    // A value that doesn't count yet isn't called changed, on its row or in the list.
    @Test func aRowThatCannotWorkYetIsNotChanged() async throws {
        let w = try await SettingsParts()
        let pauseTime = SettingsRow.reviews(.pauseTime)
        try await w.model.store.edit { $0.reviewsPauseMinutes = 30 }
        #expect(w.model.change(of: pauseTime) == nil)
        try await w.model.store.edit { $0.reviewsWatch = true }
        #expect(w.model.change(of: pauseTime) != nil)
        #expect(w.model.changes().contains { $0.target?.row == pauseTime })
    }

    @Test func aPickInTheSidebarIsANewStart() {
        let navigator = SettingsNavigator()
        navigator.open(pause, from: Origin().origin)
        navigator.pick(.alerts)
        expectEqual(navigator.page, .alerts)
        #expect(navigator.marked == nil)
        #expect(navigator.backTitle == nil)
    }

    @Test func closingForgetsTheWayBackButNotThePage() {
        let navigator = SettingsNavigator()
        navigator.open(pause, from: Origin().origin)
        navigator.search("zoom")
        navigator.closed()
        expectEqual(navigator.page, .pullRequests)
        #expect(navigator.query.isEmpty)
        #expect(navigator.backTitle == nil)
    }

    // MARK: - The remembered page

    @Test func thePageIsRemembered() throws {
        let name = "settings-navigator-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        expectEqual(RememberedPage.read(defaults), .general)
        let navigator = SettingsNavigator { RememberedPage.write($0, defaults) }
        navigator.pick(.sessions)
        expectEqual(RememberedPage.read(defaults), .sessions)
        // A page that a later version had, or none to read, is General.
        defaults.set("a-later-page", forKey: RememberedPage.key)
        expectEqual(RememberedPage.read(defaults), .general)
        expectEqual(RememberedPage.read(nil), .general)
    }

    // MARK: - The model

    @Test func theSameLinkOpensTheWindowAtTheRow() async throws {
        let w = try await SettingsParts()
        w.model.open(pause, from: Origin().origin)
        expectEqual(w.shows, 2)
        expectEqual(w.model.navigator.marked, pause)
        w.model.open(SettingsTarget(SettingsPage.keyboard))
        expectEqual(w.shows, 3)
        expectEqual(w.model.navigator.page, .keyboard)
        #expect(w.model.navigator.backTitle == nil)
    }

    // A link to a module opens its permissions and jobs, and what's elsewhere opens its panel and
    // leaves the search as it is.
    @Test func whatIsFoldedOpensAndWhatIsElsewhereOpensThere() async throws {
        let w = try await SettingsParts()
        w.model.navigator.follow(SettingsTarget(.modules(.installed), item: "stand-in"))
        expectEqual(w.model.modules.openRows, ["stand-in"])
        w.model.navigator.follow(SettingsTarget(.keys, item: "select-row.4:mod"))
        expectEqual(w.model.openRuns, ["Select row"])
        var opened: [PanelID] = []
        w.model.links.openPanel = { opened.append($0) }
        w.model.navigator.search("errors")
        let log = try #require(w.model.navigator.results?.first)
        w.model.follow(log)
        expectEqual(opened, [.eventLog])
        expectEqual(w.model.navigator.query, "errors")
    }

    // A page you leave keeps a refused text and its reason, and the close goes to it.
    @Test func theCloseGoesToTheRowThatWasRefused() async throws {
        let w = try await SettingsParts()
        w.model.refuse(.general(.font), reason: "That's not a font.")
        w.model.navigator.pick(.keyboard)
        expectEqual(w.model.error(of: .general(.font)), "That's not a font.")
        w.model.editDraft(1, row: newSlashRow, text: "/compact", save: slashDraft(w.model))
        #expect(await !w.model.saveAndClose())
        #expect(w.isOpen)
        #expect(w.model.navigator.page != .keyboard)
        #expect(w.model.navigator.marked?.row.flatMap(w.model.problem) != nil)
        // Closing the window keeps the text too.
        w.model.windowClosed()
        expectEqual(w.model.draftText(1), "/compact")
    }

    @Test func theWindowClosesWhenEverythingSaved() async throws {
        let w = try await SettingsParts()
        w.model.save(.general(.rowFlash)) { $0.rowFlash = false }
        #expect(await w.model.saveAndClose())
        #expect(!w.isOpen)
        #expect(!w.model.store.settings.rowFlash)
    }

    @Test func resetSavesTheDefaultAndClearsTheReason() async throws {
        let w = try await SettingsParts()
        let flash = SettingsRow.general(.rowFlash)
        #expect(await w.model.save(.general(.rowFlash)) { $0.rowFlash = false }.value)
        expectEqual(w.model.change(of: flash)?.defaultText, "on")
        w.model.refuse(.general(.rowFlash), reason: "No.")
        w.model.reset(flash)
        #expect(await waitUntil { w.model.store.settings.rowFlash })
        #expect(await waitUntil { w.model.error(of: .general(.rowFlash)) == nil })
        #expect(w.model.change(of: flash) == nil)
        expectEqual(w.model.resets[.general(.rowFlash)], 1)
    }

    // The list has rows, lists and keys that aren't as they came, and leaves out what can't work
    // yet. A link from it leads back to it, and a search goes over it.
    @Test func whatIsChangedIsListed() async throws {
        let w = try await SettingsParts()
        #expect(w.model.changes().isEmpty)
        try await w.model.store.edit {
            $0.rowFlash = false
            $0.slashCommands = ["/compact"]
            $0.keys = ["open:key": "Y"]
            $0.reviewsPauseMinutes = 30
        }
        let navigator = w.model.navigator
        navigator.listChanges()
        let flash = SettingsTarget(SettingsRow.general(.rowFlash))
        expectEqual(
            navigator.results?.map(\.target),
            [
                flash, SettingsTarget(.keys, item: "open:mod"), SettingsTarget(SettingsRow.slash),
            ])
        navigator.follow(flash)
        #expect(navigator.results == nil)
        expectEqual(navigator.backTitle, "Changed")
        navigator.back()
        #expect(navigator.listsChanges)
        navigator.search("zoom")
        expectEqual(navigator.results?.first?.target?.row, .general(.scale))
        navigator.search("")
        expectEqual(navigator.results?.count, 3)
        // A Reset leaves the row where it is, so nothing moves under the pointer. It's gone the
        // next time the list opens.
        w.model.reset(.general(.rowFlash))
        #expect(await waitUntil { w.model.changes().count == 2 })
        expectEqual(navigator.results?.first?.target, flash)
        expectEqual(navigator.results?.count, 3)
        navigator.pick(.general)
        #expect(navigator.results == nil)
        navigator.listChanges()
        expectEqual(navigator.results?.count, 2)
    }

    // Reset asks nothing, so on Address comments it has to end at off.
    @Test func resetOfHandleCommentsEndsAtOff() async throws {
        let w = try await SettingsParts()
        try await w.model.store.edit {
            $0.reviewsWatch = true
            $0.reviewsAutoFix = true
        }
        expectEqual(w.model.change(of: .reviews(.autoFix))?.defaultText, "off")
        w.model.reset(.reviews(.autoFix))
        #expect(await waitUntil { !w.model.store.settings.reviewsAutoFix })
        #expect(w.model.change(of: .reviews(.autoFix)) == nil)
    }

    // With no module host there's no Slack and no list of modules, so the page goes.
    @Test func aPageWithNothingOnItIsNotInTheSidebar() async throws {
        let w = try await SettingsParts()
        #expect(!w.model.has(.modules))
        #expect(!w.model.entries.contains { $0.target?.page == .modules })
        #expect(w.model.has(.sessions))
        #expect(!w.model.exists(.modules(.slack)))
        #expect(!w.model.exists(.explain))
    }
}
