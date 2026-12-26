import AppKit
import BifrostDailyUpdate
import BifrostSessions
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostSettings

// Settings > Daily update (docs/behaviour/daily-update.md, "Settings > Daily update"): the ticket
// source picker, the proposal of the tools, the work areas and the examples. The read of the MCP
// servers is a fake link, so no claude runs.

private let boardTools = [
    "mcp__board__list_items", "mcp__board__get_item", "mcp__board__update_item",
]
private let slackTools = ["mcp__plugin_slack_slack__slack_read_channel"]

private let inventory = MCPInventory(
    servers: [
        MCPServer(name: "board", status: "connected", tools: boardTools),
        MCPServer(name: "plugin:slack:slack", status: "connected", tools: slackTools),
        MCPServer(name: "claude.ai Claude Docs", status: "needs-auth"),
    ], tools: boardTools + slackTools)

// The texts that a field gave at the end of its edits.
@MainActor
private final class Ends {
    var texts: [String] = []
    var reverts = 0
}

// The text views of the many-line fields under the view.
@MainActor
private func areaViews(in view: NSView) -> [AreaTextView] {
    var found: [AreaTextView] = []
    var next: [NSView] = [view]
    while let item = next.popLast() {
        if let area = item as? AreaTextView { found.append(area) }
        next += item.subviews
    }
    return found
}

// The texts of the example boxes under the view, in sorted order: each many-line field but the
// format, which has the default template. "How you write" isn't there without a repository.
@MainActor
private func exampleTexts(in view: NSView) -> [String] {
    areaViews(in: view).map(\.string).filter { $0 != DailySettings.defaultTemplate }.sorted()
}

// What the fake links did.
@MainActor
private final class Calls {
    var reads = 0
    var panels = 0
    var asked: [ConfirmText] = []
    var answer = true
}

@MainActor
private func links(_ calls: Calls, read: InventoryRead = .found(inventory)) -> SettingsLinks {
    SettingsLinks(
        confirm: { text in
            calls.asked.append(text)
            return calls.answer
        },
        dailyUpdate: DailyUpdateLinks(
            readInventory: {
                calls.reads += 1
                return read
            }, openPanel: { calls.panels += 1 }))
}

@MainActor
@Suite("Settings > Daily update", .serialized, .testTimeLimit, .tags(.window))
struct DailyUpdateSectionTests {
    @Test func theRowsAreInOrder() async throws {
        let p = try await SettingsParts()
        await expectEqual(
            shownLabels(DailyUpdateSection(model: p.model)),
            DailyUpdateRow.allCases.map(\.rawValue))
    }

    // Every server is offered, also a Slack server (user decision, 2026-11-18). A server that
    // is not connected is refused with its status.
    @Test func everyServerIsOffered() async throws {
        let calls = Calls()
        let p = try await SettingsParts()
        p.model.links = links(calls)
        let section = DailyUpdateSection(model: p.model)
        expectEqual(section.sourceChoices.map(\.name), [""])
        await section.findServers()
        expectEqual(calls.reads, 1)
        expectEqual(
            section.sourceChoices.map(\.name),
            [
                "", "board", "plugin:slack:slack", "claude.ai Claude Docs",
            ])
        await expectEqual(section.choose(server: "plugin:slack:slack")?.value, true)
        expectEqual(p.store.settings.dailyUpdate?.source.server, "plugin:slack:slack")
        #expect(section.choose(server: "claude.ai Claude Docs") == nil)
        expectEqual(p.model.error(of: section.id(.source))?.contains("needs sign-in"), true)
        expectEqual(p.store.settings.dailyUpdate?.source.server, "plugin:slack:slack")
    }

    @Test func theProposedToolsWaitForTheConfirm() async throws {
        let calls = Calls()
        let p = try await SettingsParts()
        p.model.links = links(calls)
        let section = DailyUpdateSection(model: p.model)
        await section.findServers()
        await expectEqual(section.choose(server: "board")?.value, true)
        // The server saves with no tools. The read tools wait, ticked.
        expectEqual(p.store.settings.dailyUpdate?.source.tools, [])
        let proposed = ["mcp__board__list_items", "mcp__board__get_item"]
        expectEqual(section.currentProposal?.tools, proposed)
        expectEqual(section.toolRows.map(\.on), [true, true, false])
        // A tick changes the proposal only.
        let get = try #require(section.toolRows.first { $0.name == "get_item" })
        #expect(section.set(tool: get, on: false) == nil)
        expectEqual(section.currentProposal?.tools, ["mcp__board__list_items"])
        expectEqual(p.store.settings.dailyUpdate?.source.tools, [])
        // The confirm saves the proposal, and then each tick saves at once.
        await expectEqual(section.useProposedTools()?.value, true)
        expectEqual(p.store.settings.dailyUpdate?.source.tools, ["mcp__board__list_items"])
        #expect(section.currentProposal == nil)
        let again = try #require(section.toolRows.first { $0.name == "get_item" })
        await expectEqual(section.set(tool: again, on: true)?.value, true)
        expectEqual(
            p.store.settings.dailyUpdate?.source.tools,
            [
                "mcp__board__list_items", "mcp__board__get_item",
            ])
        // A tool with a write word never gets a tick.
        let update = try #require(section.toolRows.first { $0.name == "update_item" })
        #expect(update.write)
        #expect(section.set(tool: update, on: true) == nil)
    }

    // The proposal is only in memory, so after a restart the source has no tools and nothing to
    // confirm. The next read of the servers proposes them again.
    @Test func aSourceWithNoToolsGetsTheProposalAgain() async throws {
        let p = try await SettingsParts()
        p.model.links = links(Calls())
        let section = DailyUpdateSection(model: p.model)
        await section.findServers()
        await expectEqual(section.choose(server: "board")?.value, true)
        let proposed = try #require(section.currentProposal)
        p.model.dailyUpdate.proposal = nil
        await section.findServers()
        expectEqual(section.currentProposal, proposed)
        // With its tools saved there's nothing to propose.
        await expectEqual(section.useProposedTools()?.value, true)
        await section.findServers()
        #expect(section.currentProposal == nil)
    }

    // The write tools of Ticket edits (Settings > Pull requests) belong to the board, so a new
    // ticket source, or none, takes them away. The ticked fields stay.
    @Test func aNewSourceClearsTheWriteTools() async throws {
        let calls = Calls()
        let p = try await SettingsParts()
        p.model.links = links(calls)
        let section = DailyUpdateSection(model: p.model)
        await section.findServers()
        let edits = TicketEdits(
            fields: [.criteria, .title], tools: [.criteria: "mcp__board__update_item"])
        for next in ["plugin:slack:slack", ""] {
            await expectEqual(section.choose(server: "board")?.value, true)
            let saving = p.model.save(section.id(.source)) { settings in
                DailyUpdateSection.change(&settings) { $0.ticketEdits = edits }
            }
            #expect(await saving.value)
            expectEqual(p.store.settings.dailyUpdate?.ticketEdits, edits)
            await expectEqual(section.choose(server: next)?.value, true)
            expectEqual(p.store.settings.dailyUpdate?.ticketEdits.tools, [:])
            expectEqual(p.store.settings.dailyUpdate?.ticketEdits.fields, [.criteria, .title])
        }
    }

    @Test func aFailedReadSaysWhy() async throws {
        let p = try await SettingsParts()
        p.model.links = links(Calls(), read: .failed)
        let section = DailyUpdateSection(model: p.model)
        await section.findServers()
        expectEqual(p.model.dailyUpdate.readError, DailyUpdateRows.readFailed)
        p.model.links = links(Calls(), read: .noClaude)
        await section.findServers()
        expectEqual(p.model.dailyUpdate.readError, "Bifrost couldn't find Claude Code.")
        // The default link has no claude.
        p.model.links = SettingsLinks()
        await section.findServers()
        expectEqual(p.model.dailyUpdate.readError, DailyUpdateRows.noClaude)
    }

    @Test func aSecondAreaThatTakesAllIsRefused() async throws {
        let p = try await SettingsParts()
        let section = DailyUpdateSection(model: p.model)
        await expectEqual(section.addArea(id: "a1")?.value, true)
        await expectEqual(section.addArea(id: "a2")?.value, true)
        expectEqual(
            p.store.settings.dailyUpdate?.areas.map(\.name), ["Work area 1", "Work area 2"])
        await expectEqual(section.set(area: "a1", takesRest: true)?.value, true)
        #expect(section.set(area: "a2", takesRest: true) == nil)
        expectEqual(p.model.error(of: section.id(.areas)), DailyUpdateRows.restReason)
        expectEqual(p.store.settings.dailyUpdate?.areas.map(\.takesRest), [true, false])
        // The flag can move after the first area gives it up.
        await expectEqual(section.set(area: "a1", takesRest: false)?.value, true)
        await expectEqual(section.set(area: "a2", takesRest: true)?.value, true)
        expectEqual(p.store.settings.dailyUpdate?.areas.map(\.takesRest), [false, true])
    }

    @Test func atMostTwentyExamples() async throws {
        let p = try await SettingsParts()
        let section = DailyUpdateSection(model: p.model)
        for _ in 0..<20 { await expectEqual(section.addExample()?.value, true) }
        // An older Bifrost still finds its three.
        expectEqual(p.store.settings.dailyUpdate?.format.examples.count, 3)
        expectEqual(p.store.settings.dailyUpdate?.moreExamples.count, 17)
        var ids = p.model.dailyUpdate.exampleIDs
        expectEqual(Set(ids).count, 20)
        #expect(!section.canAddExample)
        #expect(section.addExample() == nil)
        expectEqual(p.model.error(of: section.id(.examples)), DailyUpdateRows.examplesReason)
        expectEqual(p.store.settings.dailyUpdate?.allExamples.count, 20)
        // The edit of an open field ends before the remove.
        let ended = Ends()
        p.model.endEditing = { ended.reverts += 1 }
        await expectEqual(section.removeExample(at: 1)?.value, true)
        expectEqual(ended.reverts, 1)
        #expect(section.canAddExample)
        // The other boxes keep their identity.
        ids.remove(at: 1)
        expectEqual(p.model.dailyUpdate.exampleIDs, ids)
        expectEqual(section.exampleItems.map(\.id), ids.map(\.uuidString))
        #expect(p.model.dailyUpdate.pendingExamples == nil)
    }

    // MARK: - The repositories and how the user writes

    @Test func aRepositoryIsPickedAndRemoved() async throws {
        let p = try await SettingsParts()
        @MainActor func answer(_ pick: RepositoryPick) {
            p.model.links = SettingsLinks(dailyUpdate: DailyUpdateLinks(pickRepository: { pick }))
        }
        answer(.found("/work/shop"))
        let section = DailyUpdateSection(model: p.model)
        await section.addRepo()
        expectEqual(p.store.settings.dailyUpdate?.repos, [DailyRepo(path: "/work/shop")])
        // Twice the same, a folder with no repository and a cancel change nothing.
        await section.addRepo()
        expectEqual(p.model.error(of: section.id(.repos)), DailyUpdateRows.repoThere)
        answer(.notARepository("Pictures"))
        await section.addRepo()
        expectEqual(p.model.error(of: section.id(.repos)), "Pictures isn't in a Git repository.")
        answer(.cancelled)
        await section.addRepo()
        expectEqual(p.store.settings.dailyUpdate?.repos.count, 1)
        await expectEqual(section.set(repo: "/work/shop", area: "a1")?.value, true)
        expectEqual(p.store.settings.dailyUpdate?.repos.first?.area, "a1")
        await expectEqual(section.removeRepo("/work/shop")?.value, true)
        expectEqual(p.store.settings.dailyUpdate?.repos, [])
    }

    // Only a repository that git could read is said not to be on GitHub.
    @Test func theRepositoriesThatArentOnGitHubAreFound() async throws {
        let p = try await SettingsParts()
        let answers = ["/work/shop": true, "/work/ferns": false]
        p.model.links = SettingsLinks(
            dailyUpdate: DailyUpdateLinks(isOnGitHub: { answers[$0] }))
        let section = DailyUpdateSection(model: p.model)
        await expectEqual(section.reposNotOnGitHub(), [])
        _ = try await p.store.edit { settings in
            var daily = DailySettings.defaults
            daily.repos = ["/work/shop", "/work/ferns", "/work/gone"].map { DailyRepo(path: $0) }
            settings.dailyUpdate = daily
        }
        await expectEqual(section.reposNotOnGitHub(), ["/work/ferns"])
    }

    // The run without a repository sends neither the style nor the examples after the third.
    @Test func theStyleIsThereWithARepositoryOnly() async throws {
        let p = try await SettingsParts()
        let section = DailyUpdateSection(model: p.model)
        #expect(!section.showsStyle)
        #expect(DailyUpdateRows.examplesHint(hasRepos: false).contains("only the first three"))
        try await p.store.edit {
            $0.dailyUpdate = .defaults
            $0.dailyUpdate?.repos = [DailyRepo(path: "/work/shop")]
        }
        #expect(section.showsStyle)
        #expect(!DailyUpdateRows.examplesHint(hasRepos: true).contains("three"))
    }

    // A suggestion is only shown. Keep saves it as it was changed, and Discard leaves what was
    // there.
    @Test func nothingIsKeptWithoutAClick() async throws {
        let p = try await SettingsParts()
        p.model.links = SettingsLinks(
            dailyUpdate: DailyUpdateLinks(suggestStyle: { .made("Short and friendly.") }))
        let section = DailyUpdateSection(model: p.model)
        #expect(!section.canSuggestStyle)
        try await p.store.edit {
            $0.dailyUpdate = .defaults
            $0.dailyUpdate?.style = "My own."
            $0.dailyUpdate?.allExamples = ["Morning all!"]
        }
        await section.suggestStyle()
        expectEqual(p.model.dailyUpdate.suggestion, "Short and friendly.")
        expectEqual(p.store.settings.dailyUpdate?.style, "My own.")
        section.discardSuggestion()
        expectEqual(p.store.settings.dailyUpdate?.style, "My own.")
        await section.suggestStyle()
        p.model.dailyUpdate.suggestion? += " Never excited."
        await expectEqual(section.keepSuggestion()?.value, true)
        expectEqual(p.store.settings.dailyUpdate?.style, "Short and friendly. Never excited.")
        #expect(p.model.dailyUpdate.suggestion == nil)
    }

    // The suggestion takes the box away, so what's typed there saves before the agent is asked, and
    // a text that was refused is there again after Discard.
    @Test func aSuggestionLosesNothingThatWasTyped() async throws {
        let shown = try await ShownSettings(.dailyUpdate)
        defer { shown.close() }
        let saved = Recorder<String?>()
        shown.model.links = SettingsLinks(
            dailyUpdate: DailyUpdateLinks(suggestStyle: { [store = shown.store] in
                await waitUntil { store.settings.dailyUpdate?.style != "My own." }
                saved.record(store.settings.dailyUpdate?.style)
                return .made("Short and friendly.")
            }))
        try await shown.store.edit {
            $0.dailyUpdate = .defaults
            $0.dailyUpdate?.style = "My own."
            $0.dailyUpdate?.allExamples = ["Morning all!"]
            $0.dailyUpdate?.repos = [DailyRepo(path: "/tmp/shop")]
        }
        let section = DailyUpdateSection(model: shown.model)
        func type(_ text: String, over old: String) async throws {
            var found: AreaTextView?
            await render(shown.host) {
                found = areaViews(in: shown.host).first { $0.string == old }
                return found != nil
            }
            let box = try #require(found)
            #expect(shown.window.makeFirstResponder(box))
            box.selectAll(nil)
            box.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        try await type("Mine, but shorter.", over: "My own.")
        await section.suggestStyle()
        expectEqual(saved.values, ["Mine, but shorter."])
        section.discardSuggestion()
        let long = String(repeating: "s", count: DailySettings.maxStyle + 1)
        try await type(long, over: "Mine, but shorter.")
        await section.suggestStyle()
        section.discardSuggestion()
        await render(shown.host) { areaViews(in: shown.host).contains { $0.string == long } }
        #expect(shown.model.error(of: section.id(.examples)) != nil)
        await section.suggestStyle()
        await expectEqual(section.keepSuggestion()?.value, true)
        #expect(shown.model.error(of: section.id(.examples)) == nil)
        expectEqual(shown.store.settings.dailyUpdate?.style, "Short and friendly.")
    }

    // The tools for ticket edits go with the old board, and the row says so.
    @Test func aNewSourceSaysWhatElseItChanged() async throws {
        let p = try await SettingsParts()
        let section = DailyUpdateSection(model: p.model)
        await expectEqual(section.choose(server: "board")?.value, true)
        #expect(p.model.dailyUpdate.sourceNote == nil)
        try await p.store.edit {
            $0.dailyUpdate?.ticketEdits.tools = [.title: "mcp__board__update_item"]
        }
        await expectEqual(section.choose(server: "other")?.value, true)
        expectEqual(p.model.dailyUpdate.sourceNote, DailyUpdateRows.editToolsGone)
        expectEqual(p.store.settings.dailyUpdate?.ticketEdits.tools, [:])
        // A new write tool makes that old news, and so does a close.
        let pick = ReviewsSection(model: p.model).choose(tool: "mcp__other__edit", for: .title)
        await expectEqual(pick?.value, true)
        #expect(p.model.dailyUpdate.sourceNote == nil)
        await expectEqual(section.choose(server: "board")?.value, true)
        #expect(p.model.dailyUpdate.sourceNote != nil)
        p.model.windowClosed()
        #expect(p.model.dailyUpdate.sourceNote == nil)
    }

    // A remove takes its box with the text that the box kept. Box 2 of 3 holds a refused text;
    // after the remove of example 2, the box of the 3rd example shows its own text, and the end
    // of an edit there saves nothing over it.
    @Test func aRemoveTakesTheBoxAndItsRefusedText() async throws {
        let shown = try await ShownSettings(.dailyUpdate)
        defer { shown.close() }
        var daily = DailySettings.defaults
        daily.format.examples = ["one", "two", "three"]
        try await shown.store.edit { $0.dailyUpdate = daily }
        shown.model.dailyUpdate.syncExamples(daily.format.examples)
        var found: AreaTextView?
        await render(shown.host) {
            found = areaViews(in: shown.host).first { $0.string == "two" }
            return found != nil
        }
        let box = try #require(found)
        let long = String(repeating: "e", count: 4001)
        #expect(shown.window.makeFirstResponder(box))
        box.selectAll(nil)
        box.insertText(long, replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(shown.window.makeFirstResponder(shown.other))
        let section = DailyUpdateSection(model: shown.model)
        expectEqual(shown.model.error(of: section.id(.examples)), DailyUpdateRows.examplesReason)
        await expectEqual(section.removeExample(at: 1)?.value, true)
        expectEqual(shown.store.settings.dailyUpdate?.format.examples, ["one", "three"])
        await render(shown.host) { exampleTexts(in: shown.host) == ["one", "three"] }
        expectEqual(exampleTexts(in: shown.host), ["one", "three"])
        let third = try #require(areaViews(in: shown.host).first { $0.string == "three" })
        #expect(shown.window.makeFirstResponder(third))
        #expect(shown.window.makeFirstResponder(shown.other))
        expectEqual(shown.store.settings.dailyUpdate?.format.examples, ["one", "three"])
    }

    @Test func theTextRowsCheckTheirValues() async throws {
        let p = try await SettingsParts()
        let section = DailyUpdateSection(model: p.model)
        guard case .refused(let reason) = section.saveTime("9.30", deadline: false) else {
            Issue.record("A bad time saved.")
            return
        }
        expectEqual(reason, DailyUpdateRows.timeReason)
        guard case .refused(let gap) = section.saveTime("09:55", deadline: false) else {
            Issue.record("A time 5 minutes before the deadline saved.")
            return
        }
        expectEqual(gap, DailyUpdateRows.gapReason)
        guard case .edit(let change) = section.saveTime("10:30", deadline: true) else {
            Issue.record("A good deadline was refused.")
            return
        }
        try await p.store.edit(change)
        expectEqual(p.store.settings.dailyUpdate?.deadline, ClockTime(hour: 10, minute: 30))
        // The last day cannot go.
        var days = DailySettings.defaults
        days.days = [3]
        try await p.store.edit { $0.dailyUpdate = days }
        #expect(section.toggle(day: 3) == nil)
        expectEqual(p.model.error(of: section.id(.days)), DailyUpdateRows.daysReason)
    }

    // Remove takes the area away without a question, and Undo puts it back whole and in its place.
    @Test func aRemovedAreaComesBackWithUndo() async throws {
        let p = try await SettingsParts()
        let section = DailyUpdateSection(model: p.model)
        for id in ["a1", "a2", "a3"] { await expectEqual(section.addArea(id: id)?.value, true) }
        try await p.store.edit { settings in
            settings.dailyUpdate?.areas[1].description = "The payments work."
            settings.dailyUpdate?.areas[1].takesRest = true
        }
        let before = p.store.settings.dailyUpdate?.areas
        await expectEqual(section.removeArea("a2")?.value, true)
        expectEqual(p.store.settings.dailyUpdate?.areas.map(\.id), ["a1", "a3"])
        // Another area takes all other work by now, so Undo says why it can't, and waits.
        await expectEqual(section.set(area: "a1", takesRest: true)?.value, true)
        #expect(section.undoRemoval() == nil)
        expectEqual(p.model.error(of: section.id(.areas)), DailyUpdateRows.restReason)
        await expectEqual(section.set(area: "a1", takesRest: false)?.value, true)
        await expectEqual(section.undoRemoval()?.value, true)
        expectEqual(p.store.settings.dailyUpdate?.areas, before)
        #expect(p.model.removedArea == nil)
    }

    // Closing Settings ends the chance of an Undo.
    @Test func closingForgetsTheRemovedArea() async throws {
        let p = try await SettingsParts()
        let section = DailyUpdateSection(model: p.model)
        await expectEqual(section.addArea(id: "a1")?.value, true)
        await expectEqual(section.removeArea("a1")?.value, true)
        #expect(p.model.removedArea != nil)
        p.model.windowClosed()
        #expect(section.undoRemoval() == nil)
    }

    // A removed example comes back in its place with Undo, as a work area does. An empty box has
    // nothing to bring back, so it leaves the Undo of an earlier one alone.
    @Test func aRemovedExampleComesBackWithUndo() async throws {
        let p = try await SettingsParts()
        let section = DailyUpdateSection(model: p.model)
        let texts = ["One.", "Two.", "Three.", "Four."]
        try await p.store.edit {
            $0.dailyUpdate = .defaults
            $0.dailyUpdate?.allExamples = texts
        }
        await expectEqual(section.removeExample(at: 1)?.value, true)
        await expectEqual(section.addExample()?.value, true)
        await expectEqual(section.removeExample(at: 3)?.value, true)
        expectEqual(p.store.settings.dailyUpdate?.allExamples, ["One.", "Three.", "Four."])
        await expectEqual(section.undoExample()?.value, true)
        expectEqual(p.store.settings.dailyUpdate?.allExamples, texts)
        expectEqual(section.exampleItems.map(\.text), texts)
        expectEqual(Set(section.exampleItems.map(\.id)).count, 4)
        #expect(section.undoExample() == nil)
        await expectEqual(section.removeExample(at: 0)?.value, true)
        p.model.windowClosed()
        #expect(section.undoExample() == nil)
    }

    // The format, an example and the description of an area each refuse a text over their
    // limit with their reason. A text that is the saved value saves nothing.
    @Test func theManyLineFieldsRefuseATextOverTheirLimit() async throws {
        let p = try await SettingsParts()
        let section = DailyUpdateSection(model: p.model)
        await expectEqual(section.addExample()?.value, true)
        await expectEqual(section.addArea(id: "a1")?.value, true)
        let template = DailySettings.defaultTemplate
        let cases: [(String, String, (String) -> TextSave, String)] = [
            (String(repeating: "f", count: 2001), template, section.saveTemplate,
             DailyUpdateRows.formatReason),
            (String(repeating: "e", count: 4001), "", { section.saveExample($0, at: 0) },
             DailyUpdateRows.examplesReason),
            (String(repeating: "d", count: 501), "", { section.saveArea("a1", \.description, $0) },
             DailyUpdateRows.descriptionReason),
        ]
        for (text, saved, save, reason) in cases {
            guard case .refused(let given) = DraftArea.end(text, saved: saved, save: save) else {
                Issue.record("A text over the limit saved: \(reason)")
                continue
            }
            expectEqual(given, reason)
        }
        let same = DraftArea.end(template + "\n", saved: template, save: section.saveTemplate)
        guard case .nothing = same else {
            Issue.record("The saved template saved again.")
            return
        }
        guard case .save = DraftArea.end("**Mine**", saved: template, save: section.saveTemplate)
        else {
            Issue.record("A good template did not save.")
            return
        }
    }

    // A refused text stays in the field after the next update of the view, here a new Interface
    // scale, so the user can correct it.
    @Test func aRefusedFormatStaysInTheField() async throws {
        let shown = try await ShownSettings(.dailyUpdate)
        defer { shown.close() }
        let template = DailySettings.defaultTemplate
        var found: AreaTextView?
        await render(shown.host) {
            found = areaViews(in: shown.host).first { $0.string == template }
            return found != nil
        }
        let view = try #require(found)
        let long = String(repeating: "f", count: 2001)
        #expect(shown.window.makeFirstResponder(view))
        view.selectAll(nil)
        view.insertText(long, replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(shown.window.makeFirstResponder(shown.other))
        let row = SettingsRowID(.dailyUpdate, DailyUpdateRow.format.rawValue)
        expectEqual(shown.model.error(of: row), DailyUpdateRows.formatReason)
        let size = view.font?.pointSize
        try await shown.store.edit { $0.interfaceScale = 120 }
        await render(shown.host) { view.font?.pointSize != size }
        expectEqual(view.string, long)
        expectEqual(shown.store.settings.dailyUpdate?.format.template ?? template, template)
    }

    // A many-line field has its own undo. Esc puts the saved text back and saves nothing, and Undo
    // brings back what it took away. A new saved value clears the undo.
    @Test func undoBringsBackWhatEscTookAway() async {
        UITestApp.prepare()
        let ends = Ends()
        let area = SettingsTextArea(
            shown: "Saved", saved: "Saved", enabled: true, font: .systemFont(ofSize: 12),
            onEnd: { ends.texts.append($0) }, onRevert: { ends.reverts += 1 })
        let coordinator = area.makeCoordinator()
        let view = SettingsTextArea.makeTextView()
        view.delegate = coordinator
        view.show("Saved")
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        window.contentView?.addSubview(view)
        #expect(window.makeFirstResponder(view))
        let escape = #selector(NSResponder.cancelOperation(_:))
        // With nothing typed Esc is the window's.
        #expect(!coordinator.textView(view, doCommandBy: escape))
        view.insertText(" more", replacementRange: NSRange(location: 5, length: 0))
        expectEqual(view.undoManager?.canUndo, true)
        // What's typed and the Esc are two events, and each has its own undo.
        await waitUntil { view.undo.groupingLevel == 0 }
        #expect(coordinator.textView(view, doCommandBy: escape))
        expectEqual(view.string, "Saved")
        #expect(ends.texts.isEmpty)
        expectEqual(ends.reverts, 1)
        await waitUntil { view.undo.groupingLevel == 0 }
        #expect(window.makeFirstResponder(view))
        view.undoManager?.undo()
        expectEqual(view.string, "Saved more")
        #expect(window.makeFirstResponder(nil))
        expectEqual(ends.texts, ["Saved more"])
        view.show("Other")
        expectEqual(view.undoManager?.canUndo, false)
    }

    @Test func theNoticeAndThePanelButton() async throws {
        let calls = Calls()
        let p = try await SettingsParts()
        p.model.links = SettingsLinks(
            dailyUpdate: DailyUpdateLinks(
                unavailable: { DailyStoreError.otherCopy.message },
                openPanel: { calls.panels += 1 }))
        let section = DailyUpdateSection(model: p.model)
        expectEqual(section.notice, "Daily update is running in another copy of Bifrost.")
        section.openPanel()
        expectEqual(calls.panels, 1)
    }
}
